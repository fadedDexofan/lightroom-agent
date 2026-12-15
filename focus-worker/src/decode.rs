use std::fmt;
use std::io;
use std::num::NonZeroU32;
use std::panic::{self, AssertUnwindSafe};
use std::path::Path;

use num_traits::ToPrimitive;
use rawler::decoders::{FormatHint, RawDecodeParams};
use rawler::imgop::develop::{Intermediate, ProcessingStep, RawDevelop};
use rawler::rawimage::RawPhotometricInterpretation;
use rawler::rawsource::RawSource;
use rawler::{RawImageData, RawlerError};

use crate::grid::{Degenerate, Grid};
use crate::orientation::Orientation;

const LIBRAW_MAXIMUM_THRESHOLD: f64 = 0.75;
const GAMMA_POWER: f64 = 1.0 / 2.222;
const GAMMA_TOE_SLOPE: f64 = 4.5;
const GAMMA_BISECTION_STEPS: usize = 48;
const CURVE_SIZE: u32 = 0x10000;
const LUMA_WEIGHTS: [f32; 3] = [0.2126, 0.7152, 0.0722];

#[derive(Debug)]
pub(crate) enum DecodeError {
    Unreadable(io::Error),
    Undecodable(RawlerError),
    RawlerPanicked(String),
    NotThreeColour,
    Degenerate(Degenerate),
}

impl fmt::Display for DecodeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Unreadable(cause) => write!(f, "the file cannot be read: {cause}"),
            Self::Undecodable(cause) => write!(f, "the raw cannot be decoded: {cause}"),
            Self::RawlerPanicked(cause) => {
                write!(f, "rawler failed while processing the raw: {cause}")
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
            Self::RawlerPanicked(_) | Self::NotThreeColour => None,
            Self::Degenerate(cause) => Some(cause),
        }
    }
}

impl From<Degenerate> for DecodeError {
    fn from(cause: Degenerate) -> Self {
        Self::Degenerate(cause)
    }
}

#[derive(Debug, Clone, PartialEq)]
pub(crate) struct Frame {
    rgb: Grid<[u8; 3]>,
    luma: Grid<f32>,
    pub(crate) orientation: Orientation,
}

impl Frame {
    pub(crate) fn developed(
        linear: &Grid<[f32; 3]>,
        orientation: Orientation,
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
            orientation,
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
    let developed = panic::catch_unwind(AssertUnwindSafe(|| {
        let decoder = rawler::get_decoder(&source).map_err(DecodeError::Undecodable)?;
        let mut raw = decoder
            .raw_image(&source, &RawDecodeParams::default(), false)
            .map_err(DecodeError::Undecodable)?;
        if let RawImageData::Integer(samples) = &raw.data {
            let white = raw
                .whitelevel
                .0
                .iter()
                .copied()
                .max()
                .ok_or(Degenerate::Empty)?;
            raw.whitelevel
                .0
                .fill(libraw_white_level(samples, white, decoder.format_hint()));
        }
        let mut steps = vec![ProcessingStep::Rescale];
        if matches!(raw.photometric, RawPhotometricInterpretation::Cfa(_)) {
            steps.extend([ProcessingStep::Demosaic, ProcessingStep::CropActiveArea]);
        }
        steps.extend([
            ProcessingStep::WhiteBalance,
            ProcessingStep::Calibrate,
            ProcessingStep::CropDefault,
        ]);
        RawDevelop { steps }
            .develop_intermediate(&raw)
            .map_err(DecodeError::Undecodable)
    }))
    .map_err(|payload| {
        DecodeError::RawlerPanicked(
            payload
                .downcast_ref::<&str>()
                .map(|text| (*text).to_owned())
                .or_else(|| payload.downcast_ref::<String>().cloned())
                .unwrap_or_else(|| "a panic without a message".to_owned()),
        )
    })?;
    match developed? {
        Intermediate::ThreeColor(image) => {
            let size = |n: usize| {
                u32::try_from(n)
                    .ok()
                    .and_then(NonZeroU32::new)
                    .ok_or(Degenerate::Empty)
            };
            let linear = Grid::new(size(image.width)?, size(image.height)?, image.data)?;
            Ok(Frame::developed(&linear, orientation)?)
        }
        Intermediate::Monochrome(_) | Intermediate::FourColor(_) => {
            Err(DecodeError::NotThreeColour)
        }
    }
}

fn libraw_white_level(samples: &[u16], white: u32, format: FormatHint) -> u32 {
    let nominal = if format == FormatHint::DNG {
        white
    } else {
        u32::MAX.unbounded_shr(white.leading_zeros())
    };
    samples
        .iter()
        .max()
        .copied()
        .map(u32::from)
        .filter(|&maximum| {
            maximum < nominal && f64::from(maximum) > LIBRAW_MAXIMUM_THRESHOLD * f64::from(nominal)
        })
        .unwrap_or(nominal)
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
    use std::fs;

    use rawler::tags::DngTag;

    use crate::orientation::Orientation;
    use crate::test_support::{Outcome, ScratchFolder, dng, linear};

    #[test]
    fn integer_raws_use_the_range_containing_the_reported_white() {
        for (white, maximum, expected) in [
            (4000, 2000, 4095),
            (4000, 3274, 3274),
            (12735, 7436, 16383),
            (15360, 16604, 16383),
            (16383, 10000, 16383),
            (60000, 32768, 65535),
        ] {
            assert_eq!(
                expected,
                super::libraw_white_level(&[maximum], white, super::FormatHint::ORF),
                "white {white}, maximum {maximum}"
            );
        }
    }

    #[test]
    fn cfa_development_preserves_the_r7_margins_before_orientation() -> Outcome {
        use rawler::decoders::Camera;
        use rawler::dng::{CropMode, DngCompression, DngPhotometricConversion};
        use rawler::pixarray::PixU16;
        use rawler::rawimage::{BlackLevel, CFAConfig, RawPhotometricInterpretation, WhiteLevel};
        use rawler::{CFA, RawImage};

        let mut camera = Camera::new();
        camera.cfa = CFA::new("RGGB");
        camera.active_area = Some([144, 72, 2, 6]);
        camera.crop_area = Some([156, 84, 12, 8]);
        let cfa = CFAConfig::new_from_camera(&camera);
        let samples = Vec::from_fn(216 * 124, |i| {
            if (152..164).contains(&(i % 216)) && (80..92).contains(&(i / 216)) {
                15000
            } else {
                1000
            }
        });
        let raw = RawImage::new(
            camera,
            PixU16::new_with(samples, 216, 124),
            1,
            [1.0; 4],
            RawPhotometricInterpretation::Cfa(cfa),
            Some(BlackLevel::zero(2, 2, 1)),
            Some(WhiteLevel::new_bits(14, 1)),
            false,
        );
        let bytes = dng(
            |frame| {
                frame.raw_image(
                    &raw,
                    CropMode::Best,
                    DngCompression::Uncompressed,
                    DngPhotometricConversion::Original,
                    1,
                )?;
                Ok(())
            },
            None,
        )?;
        let folder = ScratchFolder::new()?;
        let path = folder.path().join("cfa.dng");
        fs::write(&path, bytes)?;
        let frame = super::decode(&path, Orientation::RotatedRight)?;
        let rgb = frame.rgb();
        assert_eq!((32, 48), (rgb.width(), rgb.height()));
        assert_eq!(Some([255; 3]), rgb.at(31, 0));
        assert_eq!(Some([57; 3]), rgb.at(15, 24));
        Ok(())
    }

    #[test]
    fn a_linear_dng_starts_at_the_default_crop_inside_the_active_area() -> Outcome {
        let folder = ScratchFolder::new()?;
        let path = folder.path().join("crop.dng");
        let mut pixels = [1000; 24];
        pixels[2 * 6 + 3] = 15000;
        let bytes = linear(
            pixels,
            |ifd| {
                ifd.add_tag(DngTag::WhiteLevel, [16383_u16; 3]);
                ifd.add_tag(DngTag::ActiveArea, [1_u32, 2, 4, 6]);
                ifd.add_tag(DngTag::DefaultCropOrigin, [1_u16, 1]);
                ifd.add_tag(DngTag::DefaultCropSize, [3_u16, 2]);
            },
            None,
        )?;
        fs::write(&path, bytes)?;
        let frame = super::decode(&path, Orientation::Normal)?;
        let rgb = frame.rgb();
        assert_eq!((3, 2), (rgb.width(), rgb.height()));
        assert_eq!(Some([255; 3]), rgb.at(0, 0));
        assert_eq!(Some([57; 3]), rgb.at(1, 0));
        Ok(())
    }
}
