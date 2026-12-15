use std::collections::HashMap;

use md5::{Digest, Md5};
use num_traits::ToPrimitive;
use serde::Serialize;

use crate::bytes::{be_i32, be_u16, be_u32, offset, slice};
use crate::refusal::{Refusal, Remedy};

type Matrix = [[f64; 3]; 3];
type Chromaticity = (f64, f64);

pub(crate) const D65: Chromaticity = (0.3127, 0.329);
const D50: Chromaticity = (0.3457, 0.3585);
const COLORANT_TOLERANCE: f64 = 0.003;
const CURVE_TOLERANCE: f64 = 0.004;
const CURVE_SAMPLES: [f64; 7] = [0.02, 0.05, 0.1, 0.25, 0.5, 0.75, 1.0];
const ENCODE_STEPS: u16 = 65535;
const PUBLISHED_SRGB_PROFILE_ID: &str = "34562abf994ccd066d2c5721d0d68c5d";
const EXIF_ADOBE_RGB: &str = "Adobe RGB (1998) by EXIF (ColorSpace uncalibrated, InteropIndex R03)";
const BRADFORD: Matrix = [
    [0.8951, 0.2664, -0.1614],
    [-0.7502, 1.7135, 0.0367],
    [0.0389, -0.0685, 1.0296],
];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Space {
    Srgb,
    DisplayP3,
    AdobeRgb,
}

impl Space {
    const RECOGNISED: [Space; 3] = [Space::Srgb, Space::DisplayP3, Space::AdobeRgb];

    fn name(self) -> &'static str {
        match self {
            Space::Srgb => "sRGB",
            Space::DisplayP3 => "Display P3",
            Space::AdobeRgb => "Adobe RGB (1998)",
        }
    }

    fn primaries(self) -> [Chromaticity; 3] {
        match self {
            Space::Srgb => [(0.64, 0.33), (0.3, 0.6), (0.15, 0.06)],
            Space::DisplayP3 => [(0.68, 0.32), (0.265, 0.69), (0.15, 0.06)],
            Space::AdobeRgb => [(0.64, 0.33), (0.21, 0.71), (0.15, 0.06)],
        }
    }

    fn decode(self, encoded: f64) -> f64 {
        match self {
            Space::Srgb | Space::DisplayP3 => srgb_decode(encoded),
            Space::AdobeRgb => encoded.powf(563.0 / 256.0),
        }
    }

    fn conversion(self) -> Option<String> {
        (self != Space::Srgb).then(|| {
            format!(
                "{} to sRGB by the standard primaries and curves; out-of-gamut values clipped",
                self.name()
            )
        })
    }
}

#[derive(Debug, Serialize)]
pub(crate) struct ProfileReport {
    name: Option<String>,
    space: &'static str,
    assumed: bool,
    conversion: Option<String>,
}

#[derive(Debug)]
pub(crate) struct Reading {
    pub(crate) space: Space,
    pub(crate) report: ProfileReport,
}

#[derive(Debug)]
pub(crate) struct ColourSource<'a> {
    pub(crate) icc: Option<&'a [u8]>,
    pub(crate) srgb_chunk: bool,
    pub(crate) exif_adobe_rgb: bool,
}

pub(crate) fn srgb_decode(v: f64) -> f64 {
    if v <= 0.04045 {
        v / 12.92
    } else {
        ((v + 0.055) / 1.055).powf(2.4)
    }
}

fn srgb_encode(v: f64) -> f64 {
    if v <= 0.003_130_8 {
        v * 12.92
    } else {
        1.055 * v.powf(1.0 / 2.4) - 0.055
    }
}

pub(crate) fn xyz_of((x, y): Chromaticity) -> [f64; 3] {
    [x / y, 1.0, (1.0 - x - y) / y]
}

fn dot(a: &[f64; 3], b: &[f64; 3]) -> f64 {
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}

fn transpose(m: &Matrix) -> Matrix {
    [
        [m[0][0], m[1][0], m[2][0]],
        [m[0][1], m[1][1], m[2][1]],
        [m[0][2], m[1][2], m[2][2]],
    ]
}

pub(crate) fn applied(m: &Matrix, v: &[f64; 3]) -> [f64; 3] {
    m.map(|row| dot(&row, v))
}

fn multiply(a: &Matrix, b: &Matrix) -> Matrix {
    let columns = transpose(b);
    a.map(|row| columns.map(|column| dot(&row, &column)))
}

fn diagonal(v: [f64; 3]) -> Matrix {
    [[v[0], 0.0, 0.0], [0.0, v[1], 0.0], [0.0, 0.0, v[2]]]
}

fn inverse(m: &Matrix) -> Matrix {
    let [[m00, m01, m02], [m10, m11, m12], [m20, m21, m22]] = *m;
    let det = m00 * (m11 * m22 - m12 * m21) - m01 * (m10 * m22 - m12 * m20)
        + m02 * (m10 * m21 - m11 * m20);
    [
        [
            (m11 * m22 - m12 * m21) / det,
            (m02 * m21 - m01 * m22) / det,
            (m01 * m12 - m02 * m11) / det,
        ],
        [
            (m12 * m20 - m10 * m22) / det,
            (m00 * m22 - m02 * m20) / det,
            (m02 * m10 - m00 * m12) / det,
        ],
        [
            (m10 * m21 - m11 * m20) / det,
            (m01 * m20 - m00 * m21) / det,
            (m00 * m11 - m01 * m10) / det,
        ],
    ]
}

pub(crate) fn to_xyz(space: Space) -> Matrix {
    let m = transpose(&space.primaries().map(xyz_of));
    multiply(&m, &diagonal(applied(&inverse(&m), &xyz_of(D65))))
}

fn colorants_d50(space: Space) -> Matrix {
    let cone = |white| applied(&BRADFORD, &xyz_of(white));
    let (to, from) = (cone(D50), cone(D65));
    let ratio = [to[0] / from[0], to[1] / from[1], to[2] / from[2]];
    let adapt = multiply(&inverse(&BRADFORD), &multiply(&diagonal(ratio), &BRADFORD));
    multiply(&adapt, &to_xyz(space))
}

struct Tag<'a> {
    kind: &'a [u8],
    body: &'a [u8],
}

fn tags_of(profile: &[u8]) -> HashMap<&[u8], Tag<'_>> {
    let Some(count) = be_u32(profile, 128).and_then(offset) else {
        return HashMap::new();
    };
    (0..count)
        .map_while(|i| {
            i.checked_mul(12)?
                .checked_add(132)
                .filter(|&at| slice(profile, at, 12).is_some())
        })
        .filter_map(|at| {
            let start = be_u32(profile, at + 4).and_then(offset)?;
            let size = be_u32(profile, at + 8).and_then(offset)?;
            if size < 8 {
                return None;
            }
            let body = slice(profile, start, size)?;
            Some((
                profile.get(at..at + 4)?,
                Tag {
                    kind: body.get(0..4)?,
                    body,
                },
            ))
        })
        .collect()
}

fn latin1(bytes: &[u8]) -> String {
    bytes.iter().copied().map(char::from).collect()
}

fn description_of(tag: Option<&Tag>) -> Option<String> {
    let Tag { kind, body } = tag?;
    let text = match *kind {
        b"desc" => {
            let length = be_u32(body, 8)
                .and_then(offset)?
                .min(body.len().checked_sub(12)?);
            let raw = latin1(body.get(12..12 + length)?);
            raw.split('\0').next().unwrap_or_default().trim().to_owned()
        }
        b"mluc" if be_u32(body, 8)? > 0 => {
            let length = be_u32(body, 20).and_then(offset)?;
            let start = be_u32(body, 24).and_then(offset)?;
            let units: Vec<u16> = slice(body, start, length)?
                .as_chunks::<2>()
                .0
                .iter()
                .map(|&pair| u16::from_be_bytes(pair))
                .collect();
            String::from_utf16_lossy(&units)
                .trim_end_matches('\0')
                .trim()
                .to_owned()
        }
        _ => return None,
    };
    (!text.is_empty()).then_some(text)
}

#[derive(Debug, Clone, Copy)]
enum Parametric {
    Power,
    Cie122,
    Iec61966_3,
    Iec61966_2_1,
    Full,
}

impl Parametric {
    fn of(kind: u16) -> Option<Self> {
        Some(match kind {
            0 => Self::Power,
            1 => Self::Cie122,
            2 => Self::Iec61966_3,
            3 => Self::Iec61966_2_1,
            4 => Self::Full,
            _ => return None,
        })
    }

    fn parameters(self) -> usize {
        match self {
            Self::Power => 1,
            Self::Cie122 => 3,
            Self::Iec61966_3 => 4,
            Self::Iec61966_2_1 => 5,
            Self::Full => 7,
        }
    }
}

enum Curve {
    Identity,
    Gamma(f64),
    Table(Vec<f64>),
    Parametric {
        kind: Parametric,
        g: f64,
        a: f64,
        b: f64,
        c: f64,
        d: f64,
        e: f64,
        f: f64,
    },
}

impl Curve {
    fn eval(&self, x: f64) -> Option<f64> {
        Some(match self {
            Curve::Identity => x,
            Curve::Gamma(gamma) => x.powf(*gamma),
            Curve::Table(entries) => {
                let last = entries.len().checked_sub(1)?;
                let position = x * f64::from(u32::try_from(last).ok()?);
                let low = position.floor().to_usize()?;
                let high = (low + 1).min(last);
                let (lo, hi) = (*entries.get(low)?, *entries.get(high)?);
                lo + (hi - lo) * (position - position.floor())
            }
            Curve::Parametric {
                kind,
                g,
                a,
                b,
                c,
                d,
                e,
                f,
            } => {
                let power = |x: f64| (a * x + b).max(0.0).powf(*g);
                match kind {
                    Parametric::Power => x.powf(*g),
                    Parametric::Cie122 => {
                        if x >= -b / a {
                            power(x)
                        } else {
                            0.0
                        }
                    }
                    Parametric::Iec61966_3 => {
                        if x >= -b / a {
                            power(x) + c
                        } else {
                            *c
                        }
                    }
                    Parametric::Iec61966_2_1 => {
                        if x >= *d {
                            power(x)
                        } else {
                            c * x
                        }
                    }
                    Parametric::Full => {
                        if x >= *d {
                            power(x) + e
                        } else {
                            c * x + f
                        }
                    }
                }
            }
        })
    }
}

fn s15_fixed16(bytes: &[u8], at: usize) -> Option<f64> {
    be_i32(bytes, at).map(|value| f64::from(value) / 65536.0)
}

fn curve_of(tag: Option<&Tag>) -> Option<Curve> {
    let Tag { kind, body } = tag?;
    match *kind {
        b"curv" => {
            let count = be_u32(body, 8).and_then(offset)?;
            Some(match count {
                0 => Curve::Identity,
                1 => Curve::Gamma(f64::from(be_u16(body, 12)?) / 256.0),
                _ => {
                    let samples = body.get(12..)?.as_chunks::<2>().0.get(..count)?;
                    Curve::Table(
                        samples
                            .iter()
                            .map(|&pair| f64::from(u16::from_be_bytes(pair)) / 65535.0)
                            .collect(),
                    )
                }
            })
        }
        b"para" => {
            let kind = Parametric::of(be_u16(body, 8)?)?;
            let p: Vec<f64> = (0..kind.parameters())
                .map(|i| s15_fixed16(body, 12 + i * 4))
                .collect::<Option<_>>()?;
            let at = |i: usize, default: f64| p.get(i).copied().unwrap_or(default);
            Some(Curve::Parametric {
                kind,
                g: at(0, 1.0),
                a: at(1, 1.0),
                b: at(2, 0.0),
                c: at(3, 0.0),
                d: at(4, 0.0),
                e: at(5, 0.0),
                f: at(6, 0.0),
            })
        }
        _ => None,
    }
}

fn xyz_tag(tag: Option<&Tag>) -> Option<[f64; 3]> {
    let tag = tag.filter(|tag| tag.kind == b"XYZ ")?;
    Some([
        s15_fixed16(tag.body, 8)?,
        s15_fixed16(tag.body, 12)?,
        s15_fixed16(tag.body, 16)?,
    ])
}

fn profile_id(profile: &[u8]) -> Option<String> {
    let size = be_u32(profile, 0).and_then(offset)?;
    let end = if (128..=profile.len()).contains(&size) {
        size
    } else {
        profile.len()
    };
    let mut bytes = profile.get(..end)?.to_vec();
    for range in [44..48, 64..68, 84..100] {
        bytes.get_mut(range)?.fill(0);
    }
    Md5::digest(&bytes)
        .iter()
        .flat_map(|byte| [byte >> 4, byte & 0xf])
        .map(|nibble| char::from_digit(u32::from(nibble), 16))
        .collect::<Option<String>>()
}

fn recognised(profile: &[u8], tags: &HashMap<&[u8], Tag>) -> Option<Space> {
    if profile_id(profile).as_deref() == Some(PUBLISHED_SRGB_PROFILE_ID) {
        return Some(Space::Srgb);
    }
    if profile.get(16..20)? != b"RGB " || profile.get(20..24)? != b"XYZ " {
        return None;
    }
    let colorants: Vec<[f64; 3]> = [&b"rXYZ"[..], b"gXYZ", b"bXYZ"]
        .iter()
        .map(|s| xyz_tag(tags.get(s)))
        .collect::<Option<_>>()?;
    let curves: Vec<Curve> = [&b"rTRC"[..], b"gTRC", b"bTRC"]
        .iter()
        .map(|s| curve_of(tags.get(s)))
        .collect::<Option<_>>()?;
    Space::RECOGNISED.into_iter().find(|&space| {
        let expected = transpose(&colorants_d50(space));
        let colorants_match = colorants.iter().zip(expected.iter()).all(|(column, want)| {
            column
                .iter()
                .zip(want)
                .all(|(v, w)| (v - w).abs() <= COLORANT_TOLERANCE)
        });
        colorants_match
            && curves.iter().all(|curve| {
                CURVE_SAMPLES.iter().all(|&x| {
                    curve
                        .eval(x)
                        .is_some_and(|y| (y - space.decode(x)).abs() <= CURVE_TOLERANCE)
                })
            })
    })
}

pub(crate) fn read_profile(source: &ColourSource) -> Result<Reading, Refusal> {
    if let Some(icc) = source.icc {
        let tags = tags_of(icc);
        let name = description_of(tags.get(&b"desc"[..]));
        let Some(space) = recognised(icc, &tags) else {
            return Err(Refusal::remedied(
                format!(
                    "The image carries the colour profile {}, which is neither sRGB, Display P3 nor Adobe RGB (1998).",
                    name.map_or_else(
                        || "of an unnamed ICC profile".to_owned(),
                        |n| format!("\"{n}\"")
                    )
                ),
                Remedy::Srgb,
            ));
        };
        return Ok(Reading {
            space,
            report: ProfileReport {
                name: Some(name.unwrap_or_else(|| space.name().to_owned())),
                space: space.name(),
                assumed: false,
                conversion: space.conversion(),
            },
        });
    }
    let (space, name, assumed) = if source.srgb_chunk {
        (Space::Srgb, Some("sRGB".to_owned()), false)
    } else if source.exif_adobe_rgb {
        (Space::AdobeRgb, Some(EXIF_ADOBE_RGB.to_owned()), false)
    } else {
        (Space::Srgb, None, true)
    };
    Ok(Reading {
        space,
        report: ProfileReport {
            name,
            space: space.name(),
            assumed,
            conversion: space.conversion(),
        },
    })
}

#[derive(Debug)]
pub(crate) enum ToSrgb {
    Identity,
    Scale(f64),
    Matrix {
        m: Matrix,
        linear: Vec<f64>,
        encoded: Vec<u8>,
    },
}

fn level_of(value: f64) -> Option<u8> {
    (value + 0.5).floor().to_u8()
}

impl ToSrgb {
    pub(crate) fn new(space: Space, max_level: u16) -> Option<Self> {
        let max = f64::from(max_level);
        if space == Space::Srgb {
            return Some(if max_level == 255 {
                Self::Identity
            } else {
                Self::Scale(255.0 / max)
            });
        }
        let m = multiply(&inverse(&to_xyz(Space::Srgb)), &to_xyz(space));
        let linear = (0..=max_level)
            .map(|level| space.decode(f64::from(level) / max))
            .collect();
        let encoded = (0..=ENCODE_STEPS)
            .map(|step| level_of(255.0 * srgb_encode(f64::from(step) / f64::from(ENCODE_STEPS))))
            .collect::<Option<_>>()?;
        Some(Self::Matrix { m, linear, encoded })
    }

    pub(crate) fn convert_pixels(&self, pixels: &mut [[u8; 3]]) -> Option<()> {
        match self {
            Self::Identity => Some(()),
            Self::Scale(_) | Self::Matrix { .. } => pixels.iter_mut().try_for_each(|pixel| {
                *pixel = self.convert(pixel.map(u16::from))?;
                Some(())
            }),
        }
    }

    pub(crate) fn convert(&self, [red, green, blue]: [u16; 3]) -> Option<[u8; 3]> {
        match self {
            Self::Identity => Some([
                u8::try_from(red).ok()?,
                u8::try_from(green).ok()?,
                u8::try_from(blue).ok()?,
            ]),
            Self::Scale(scale) => Some([
                level_of(f64::from(red) * scale)?,
                level_of(f64::from(green) * scale)?,
                level_of(f64::from(blue) * scale)?,
            ]),
            Self::Matrix { m, linear, encoded } => {
                let lin = |level: u16| linear.get(usize::from(level)).copied();
                let v = [lin(red)?, lin(green)?, lin(blue)?];
                let clip = |x: f64| {
                    (x.clamp(0.0, 1.0) * f64::from(ENCODE_STEPS) + 0.5)
                        .floor()
                        .to_usize()
                        .and_then(|step| encoded.get(step).copied())
                };
                Some([
                    clip(dot(&m[0], &v))?,
                    clip(dot(&m[1], &v))?,
                    clip(dot(&m[2], &v))?,
                ])
            }
        }
    }
}

#[cfg(test)]
mod tests {
    mod curves;

    use super::*;

    #[test]
    fn srgb_transfer_at_the_limits_and_adjacent_byte_levels() -> Result<(), serde_json::Error> {
        #[derive(serde::Deserialize)]
        struct Vector {
            green: u8,
            linear: f64,
        }
        let vectors: Vec<Vector> = serde_json::from_str(include_str!(
            "../../server/tests/fixtures/srgb-transfer.json"
        ))?;
        assert!((srgb_decode(0.04045) - 0.003_130_804_953_560_371_3).abs() < 1e-14);
        assert!((srgb_encode(0.003_130_8) - 0.040_449_936).abs() < 1e-14);
        for Vector { green, linear } in vectors {
            let encoded = f64::from(green) / 255.0;
            assert!(
                (srgb_decode(encoded) - linear).abs() < 1e-14,
                "decode {green}"
            );
            assert!(
                (srgb_encode(linear) - encoded).abs() < 1e-14,
                "encode {green}"
            );
        }
        Ok(())
    }

    type ProfileTag = (&'static [u8; 4], Option<u32>, Vec<u8>);

    fn profile(tags: &[ProfileTag]) -> Vec<u8> {
        let mut header = vec![0u8; 128];
        if let Some(space) = header.get_mut(16..24) {
            space.copy_from_slice(b"RGB XYZ ");
        }
        let count = u32::try_from(tags.len()).unwrap_or_default();
        let mut table = count.to_be_bytes().to_vec();
        let mut data = Vec::new();
        let mut at = 132 + 12 * count;
        for (signature, start, body) in tags {
            let size = u32::try_from(body.len()).unwrap_or_default();
            table.extend(*signature);
            table.extend(start.unwrap_or(at).to_be_bytes());
            table.extend(size.to_be_bytes());
            data.extend(body);
            at += size;
        }
        [header, table, data].concat()
    }

    fn refusal(icc: &[u8]) -> String {
        match read_profile(&ColourSource {
            icc: Some(icc),
            srgb_chunk: false,
            exif_adobe_rgb: false,
        }) {
            Ok(reading) => format!("read as {}", reading.space.name()),
            Err(Refusal::TooManyPixels { .. }) => "too many pixels".to_owned(),
            Err(Refusal::Unmeasurable { reason, .. }) => reason,
        }
    }

    fn desc(text: &str) -> Vec<u8> {
        let mut body = b"desc\0\0\0\0".to_vec();
        body.extend(
            u32::try_from(text.len() + 1)
                .unwrap_or_default()
                .to_be_bytes(),
        );
        body.extend(text.as_bytes());
        body.push(0);
        body
    }

    const UNNAMED: &str = "The image carries the colour profile of an unnamed ICC profile, which is neither sRGB, Display P3 nor Adobe RGB (1998).";
    const PROBE_REFUSAL: &str = "The image carries the colour profile \"Probe\", which is neither sRGB, Display P3 nor Adobe RGB (1998).";

    #[test]
    fn ignores_a_tag_that_ends_past_the_address_space() {
        let icc = profile(&[(b"desc", Some(u32::MAX - 7), desc("Probe"))]);
        assert_eq!(refusal(&icc), UNNAMED);
    }

    #[test]
    fn ignores_absent_or_out_of_bounds_description_records() {
        for (count, length, start) in [(0, 2, 28), (1, 0x20, u32::MAX - 15)] {
            let mut mluc = b"mluc\0\0\0\0".to_vec();
            for value in [count, 12, 0x656e_5553, length, start] {
                mluc.extend(u32::to_be_bytes(value));
            }
            mluc.extend(b"\0A");
            let icc = profile(&[(b"desc", None, mluc)]);
            assert_eq!(refusal(&icc), UNNAMED, "count {count}, offset {start}");
        }
    }

    #[test]
    fn refuses_a_curve_whose_table_size_passes_the_address_space() {
        let xyz = || [b"XYZ ".to_vec(), vec![0; 16]].concat();
        let curve = || {
            [
                b"curv\0\0\0\0".to_vec(),
                0x8000_0000_u32.to_be_bytes().to_vec(),
            ]
            .concat()
        };
        let icc = profile(&[
            (b"desc", None, desc("Probe")),
            (b"rXYZ", None, xyz()),
            (b"gXYZ", None, xyz()),
            (b"bXYZ", None, xyz()),
            (b"rTRC", None, curve()),
            (b"gTRC", None, curve()),
            (b"bTRC", None, curve()),
        ]);
        assert_eq!(PROBE_REFUSAL, refusal(&icc));
    }
}
