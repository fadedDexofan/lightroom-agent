use std::fmt;
use std::io;
use std::num::NonZeroU32;
use std::panic::{self, AssertUnwindSafe};
use std::path::Path;

use num_traits::ToPrimitive;
use rawler::decoders::RawDecodeParams;
use rawler::imgop::develop::{Intermediate, ProcessingStep, RawDevelop};
use rawler::imgop::{Dim2, Point, Rect};
use rawler::rawsource::RawSource;
use rawler::{RawImageData, RawlerError};
use serde::Serialize;

use crate::grid::{Degenerate, Grid};
use crate::orientation::Orientation;

const LIBRAW_NOMINAL_WHITE: u16 = 16383;
const LIBRAW_MAXIMUM_THRESHOLD: f64 = 0.75;
const GAMMA_POWER: f64 = 1.0 / 2.222;
const GAMMA_TOE_SLOPE: f64 = 4.5;
const GAMMA_BISECTION_STEPS: usize = 48;
const CURVE_SIZE: u32 = 0x10000;
const LUMA_WEIGHTS: [f32; 3] = [0.2126, 0.7152, 0.0722];
const DEVELOP_STEPS: [ProcessingStep; 6] = [
    ProcessingStep::Rescale,
    ProcessingStep::Demosaic,
    ProcessingStep::CropActiveArea,
    ProcessingStep::WhiteBalance,
    ProcessingStep::Calibrate,
    ProcessingStep::CropDefault,
];

#[derive(Debug)]
pub(crate) enum DecodeError {
    Unreadable(io::Error),
    Undecodable(RawlerError),
    DevelopPanicked(String),
    NotThreeColour,
    Degenerate(Degenerate),
}

impl fmt::Display for DecodeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Unreadable(cause) => write!(f, "the file cannot be read: {cause}"),
            Self::Undecodable(cause) => write!(f, "the raw cannot be decoded: {cause}"),
            Self::DevelopPanicked(cause) => {
                write!(f, "rawler failed while developing the raw: {cause}")
            }
            Self::NotThreeColour => write!(f, "the raw does not develop to a three-colour image"),
            Self::Degenerate(cause) => write!(f, "the developed image is unusable: {cause}"),
        }
    }
}

impl std::error::Error for DecodeError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Unreadable(cause) => Some(cause),
            Self::Undecodable(cause) => Some(cause),
            Self::DevelopPanicked(_) | Self::NotThreeColour => None,
            Self::Degenerate(cause) => Some(cause),
        }
    }
}

impl From<Degenerate> for DecodeError {
    fn from(cause: Degenerate) -> Self {
        Self::Degenerate(cause)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum RegistrationError {
    UnregisteredCrop,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct DefaultCrop<'a> {
    make: &'a str,
    model: &'a str,
    area: Rect,
}

const REGISTERED_CROPS: &[DefaultCrop<'_>] = &[DefaultCrop {
    make: "Canon",
    model: "EOS R7",
    area: Rect {
        p: Point { x: 156, y: 84 },
        d: Dim2 { w: 6960, h: 4640 },
    },
}];

fn crop_registration(make: &str, model: &str, area: Option<Rect>) -> Result<(), RegistrationError> {
    area.filter(|&area| REGISTERED_CROPS.contains(&DefaultCrop { make, model, area }))
        .map(|_| ())
        .ok_or(RegistrationError::UnregisteredCrop)
}

#[derive(Debug, Clone, PartialEq)]
pub(crate) struct Frame {
    rgb: Grid<[u8; 3]>,
    luma: Grid<f32>,
    pub(crate) projection: Result<Orientation, RegistrationError>,
}

impl Frame {
    pub(crate) fn developed(
        linear: &Grid<[f32; 3]>,
        orientation: Orientation,
        registration: Result<(), RegistrationError>,
    ) -> Result<Self, Degenerate> {
        let curve = libraw_gamma_curve()?;
        let tone = |value: f32| {
            (value.clamp(0.0, 1.0) * 65535.0)
                .to_usize()
                .and_then(|index| curve.get(index).copied())
                .ok_or(Degenerate::OutOfRange)
        };
        let toned = linear.try_map(|pixel| {
            let [red, green, blue] = pixel.map(tone);
            Ok::<_, Degenerate>([red?, green?, blue?])
        })?;
        let rgb = toned.map(|pixel| {
            pixel.map(|value| {
                let [high, _] = value.to_be_bytes();
                high
            })
        });
        let luma = toned.map(|pixel| {
            pixel
                .iter()
                .zip(LUMA_WEIGHTS)
                .fold(0.0_f32, |sum, (&value, weight)| {
                    sum + f32::from(value) / 65535.0 * weight
                })
        });
        Ok(Self {
            rgb: orientation.apply(rgb)?,
            luma: orientation.apply(luma)?,
            projection: registration.map(|()| orientation),
        })
    }

    pub(crate) fn rgb(&self) -> &Grid<[u8; 3]> {
        &self.rgb
    }

    pub(crate) fn luma(&self) -> &Grid<f32> {
        &self.luma
    }
}

pub(crate) fn decode(path: &Path, orientation: Orientation) -> Result<Frame, DecodeError> {
    let source = RawSource::new(path).map_err(DecodeError::Unreadable)?;
    let mut raw =
        rawler::decode(&source, &RawDecodeParams::default()).map_err(DecodeError::Undecodable)?;
    if let RawImageData::Integer(samples) = &raw.data {
        let white = libraw_white_level(samples);
        raw.whitelevel.0.iter_mut().for_each(|level| *level = white);
    }
    let developed = panic::catch_unwind(AssertUnwindSafe(|| {
        RawDevelop::new_with(&DEVELOP_STEPS).develop_intermediate(&raw)
    }))
    .map_err(|payload| {
        DecodeError::DevelopPanicked(
            payload
                .downcast_ref::<&str>()
                .map(|text| (*text).to_owned())
                .or_else(|| payload.downcast_ref::<String>().cloned())
                .unwrap_or_else(|| "a panic without a message".to_owned()),
        )
    })?;
    match developed.map_err(DecodeError::Undecodable)? {
        Intermediate::ThreeColor(image) => {
            let size = |n: usize| {
                u32::try_from(n)
                    .ok()
                    .and_then(NonZeroU32::new)
                    .ok_or(Degenerate::Empty)
            };
            let linear = Grid::new(size(image.width)?, size(image.height)?, image.data)?;
            let registration = crop_registration(
                &raw.clean_make,
                &raw.clean_model,
                raw.crop_area.or(raw.active_area),
            );
            Ok(Frame::developed(&linear, orientation, registration)?)
        }
        Intermediate::Monochrome(_) | Intermediate::FourColor(_) => {
            Err(DecodeError::NotThreeColour)
        }
    }
}

fn libraw_white_level(samples: &[u16]) -> u32 {
    let nominal = LIBRAW_NOMINAL_WHITE;
    u32::from(
        samples
            .iter()
            .copied()
            .max()
            .filter(|&maximum| {
                maximum < nominal
                    && f64::from(maximum) > LIBRAW_MAXIMUM_THRESHOLD * f64::from(nominal)
            })
            .unwrap_or(nominal),
    )
}

fn libraw_gamma_curve() -> Result<Vec<u16>, Degenerate> {
    let (mut low, mut high, mut knee) = (0.0_f64, 1.0_f64, 0.0_f64);
    for _ in 0..GAMMA_BISECTION_STEPS {
        knee = f64::midpoint(low, high);
        if ((knee / GAMMA_TOE_SLOPE).powf(-GAMMA_POWER) - 1.0) / GAMMA_POWER - 1.0 / knee > -1.0 {
            high = knee;
        } else {
            low = knee;
        }
    }
    let toe_end = knee / GAMMA_TOE_SLOPE;
    let offset = knee * (1.0 / GAMMA_POWER - 1.0);
    (0..CURVE_SIZE)
        .map(|i| {
            let r = f64::from(i) / f64::from(CURVE_SIZE);
            let value = if r < toe_end {
                r * GAMMA_TOE_SLOPE
            } else {
                r.powf(GAMMA_POWER) * (1.0 + offset) - offset
            };
            (f64::from(CURVE_SIZE) * value)
                .min(65535.0)
                .to_u16()
                .ok_or(Degenerate::OutOfRange)
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use rawler::imgop::{Dim2, Point, Rect};

    use super::{RegistrationError::UnregisteredCrop, crop_registration};

    #[test]
    fn registers_only_the_r7_default_crop() {
        let area = Rect::new(Point::new(156, 84), Dim2::new(6960, 4640));
        assert_eq!(Ok(()), crop_registration("Canon", "EOS R7", Some(area)));
        for (make, model, crop) in [
            ("Canon", "EOS 200D", Some(area)),
            ("Other", "EOS R7", Some(area)),
            (
                "Canon",
                "EOS R7",
                Some(Rect::new(Point::new(144, 72), area.d)),
            ),
            (
                "Canon",
                "EOS R7",
                Some(Rect::new(area.p, Dim2::new(6982, 4654))),
            ),
            ("Canon", "EOS R7", None),
        ] {
            assert_eq!(
                Err(UnregisteredCrop),
                crop_registration(make, model, crop),
                "{make} {model} {crop:?}"
            );
        }
    }
}
