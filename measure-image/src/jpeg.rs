use jpeg_decoder::{Decoder, PixelFormat};

use crate::bytes::{be_u16, slice};
use crate::profile::ToSrgb;
use crate::refusal::{Refusal, Remedy};
use crate::source::{RowBlock, Rows, Stored};
use crate::strips::{self, Frame, Scan};

const EXIF_HEADER: &[u8] = b"Exif\0\0";
const ICC_HEADER: &[u8] = b"ICC_PROFILE\0";

#[derive(Debug)]
pub(crate) struct Headers<'a> {
    pub(crate) width: usize,
    pub(crate) height: usize,
    pub(crate) exif: Option<&'a [u8]>,
    pub(crate) icc: Option<Vec<u8>>,
    scan: Option<Scan>,
}

#[derive(Debug)]
struct FrameHeader {
    precision: u8,
    height: usize,
    width: usize,
    components: u8,
    sampling: Option<(usize, usize)>,
}

fn frame_header(body: &[u8]) -> Option<FrameHeader> {
    let (&precision, &components) = (body.first()?, body.get(5)?);
    let sampling = (0..usize::from(components))
        .map(|i| {
            body.get(7 + i * 3)
                .map(|&s| (usize::from(s >> 4), usize::from(s & 15)))
        })
        .collect::<Option<Vec<_>>>()
        .map(|sampling| {
            if components == 1 {
                (1, 1)
            } else {
                sampling
                    .iter()
                    .fold((1, 1), |(h, v), &(sh, sv)| (h.max(sh), v.max(sv)))
            }
        });
    Some(FrameHeader {
        precision,
        height: usize::from(be_u16(body, 1)?),
        width: usize::from(be_u16(body, 3)?),
        components,
        sampling,
    })
}

#[derive(Debug)]
struct StripHeader {
    header: Vec<u8>,
    frame: Option<Frame>,
    restart: usize,
}

impl StripHeader {
    fn with(mut self, marker: u8, segment: &[u8]) -> Option<Self> {
        let body = segment.get(4..)?;
        match marker {
            0xc0 | 0xc1 => {
                let frame = frame_header(body).filter(|frame| frame.precision == 8)?;
                let (h, v) = frame.sampling?;
                if frame.width == 0 || frame.height == 0 {
                    return None;
                }
                self.frame = Some(Frame {
                    width: frame.width,
                    height: frame.height,
                    components: frame.components,
                    mcu_width: 8 * h,
                    mcu_height: 8 * v,
                    sof_at: self.header.len(),
                });
                self.header.extend_from_slice(segment);
            }
            0xc2 | 0xc3 | 0xc5..=0xc7 | 0xc9..=0xcb | 0xcd..=0xcf => return None,
            0xdd => {
                self.restart = usize::from(be_u16(body, 0)?);
                self.header.extend_from_slice(segment);
            }
            0xe0..=0xed | 0xef => {}
            _ => self.header.extend_from_slice(segment),
        }
        Some(self)
    }

    fn scan(mut self, segment: &[u8], entropy: usize) -> Option<Scan> {
        let frame = self.frame?;
        if self.restart == 0 || *segment.get(4)? != frame.components {
            return None;
        }
        self.header.extend_from_slice(segment);
        Some(Scan {
            header: self.header,
            frame,
            restart: self.restart,
            entropy,
        })
    }
}

fn is_frame(marker: u8) -> bool {
    matches!(marker, 0xc0..=0xc3 | 0xc5..=0xc7 | 0xc9..=0xcb | 0xcd..=0xcf)
}

pub(crate) fn headers(file: &[u8]) -> Result<Headers<'_>, Refusal> {
    let mut chunks: Vec<Option<&[u8]>> = Vec::new();
    let mut chunk_count = 0usize;
    let mut exif = None;
    let mut frame = None;
    let mut strip_header = Some(StripHeader {
        header: vec![0xff, 0xd8],
        frame: None,
        restart: 0,
    });
    let mut scan = None;
    let mut at = 2;
    while at + 4 <= file.len() && file.get(at) == Some(&0xff) {
        let Some(&marker) = file.get(at + 1) else {
            break;
        };
        if marker == 0xff {
            at += 1;
            continue;
        }
        if marker == 0x01 || (0xd0..=0xd8).contains(&marker) {
            strip_header = None;
            at += 2;
            continue;
        }
        let length = usize::from(be_u16(file, at + 2).unwrap_or(0));
        let segment = slice(file, at, 2 + length).filter(|_| length >= 2);
        if marker == 0xda {
            scan = strip_header
                .zip(segment)
                .and_then(|(strip_header, segment)| strip_header.scan(segment, at + 2 + length));
            break;
        }
        if marker == 0xd9 {
            break;
        }
        strip_header = strip_header
            .zip(segment)
            .and_then(|(strip_header, segment)| strip_header.with(marker, segment));
        let body = file
            .get(at + 4..(at + 2 + length).min(file.len()))
            .unwrap_or_default();
        if marker == 0xe1 && exif.is_none() && body.starts_with(EXIF_HEADER) {
            exif = body.get(EXIF_HEADER.len()..);
        }
        if marker == 0xe2
            && body.starts_with(ICC_HEADER)
            && let (Some(&sequence), Some(&count)) = (body.get(12), body.get(13))
            && let Some(index) = usize::from(sequence).checked_sub(1)
        {
            if chunks.len() <= index {
                chunks.resize(index + 1, None);
            }
            if let Some(slot) = chunks.get_mut(index) {
                *slot = body.get(14..);
            }
            chunk_count = usize::from(count);
        }
        if is_frame(marker) && frame.is_none() {
            frame = frame_header(body)
                .filter(|frame| body.len() >= 6 + usize::from(frame.components) * 3)
                .map(|frame| (frame.width, frame.height));
        }
        at += 2 + length;
    }
    let (width, height) = frame
        .ok_or_else(|| Refusal::because("The JPEG has no frame header before its image data."))?;
    if width == 0 || height == 0 {
        return Err(Refusal::because("The JPEG has no pixels."));
    }
    let parts: Option<Vec<&[u8]>> = (0..chunk_count)
        .map(|index| chunks.get(index).copied().flatten())
        .collect();
    let icc = match parts {
        Some(parts) if chunks.len() <= chunk_count => (chunk_count > 0).then(|| parts.concat()),
        _ => {
            return Err(Refusal::remedied(
                "The JPEG's ICC profile is split into parts that do not join.",
                Remedy::Srgb,
            ));
        }
    };
    Ok(Headers {
        width,
        height,
        exif,
        icc,
        scan,
    })
}

fn undecodable(error: &jpeg_decoder::Error) -> Refusal {
    Refusal::because(format!("The JPEG image data cannot be decoded: {error}."))
}

fn rgb_of(
    part: &[u8],
    (width, height): (usize, usize),
    to_srgb: &ToSrgb,
) -> Result<Vec<u8>, Refusal> {
    let mut decoder = Decoder::new(part);
    decoder.read_info().map_err(|error| undecodable(&error))?;
    let info = decoder
        .info()
        .ok_or_else(|| Refusal::because("The JPEG has no frame header before its image data."))?;
    let grey = match info.pixel_format {
        PixelFormat::L8 => true,
        PixelFormat::RGB24 => false,
        PixelFormat::CMYK32 => {
            return Err(Refusal::remedied(
                "The JPEG holds CMYK colour, which the image codec does not read.",
                Remedy::SrgbJpegOrPng,
            ));
        }
        PixelFormat::L16 => {
            return Err(Refusal::remedied(
                "The JPEG holds 16-bit samples, which the image codec does not read.",
                Remedy::EightBit,
            ));
        }
    };
    let pixels = decoder.decode().map_err(|error| undecodable(&error))?;
    let returned = (usize::from(info.width), usize::from(info.height));
    if returned != (width, height) {
        return Err(Refusal::because(format!(
            "The JPEG decoder returned {}×{} pixels where the frame gives {width}×{height}.",
            returned.0, returned.1
        )));
    }
    let mut rgb = if grey {
        pixels.iter().flat_map(|&level| [level; 3]).collect()
    } else {
        pixels
    };
    if !to_srgb.is_identity() {
        for pixel in rgb.as_chunks_mut::<3>().0 {
            *pixel = to_srgb.convert(pixel.map(u16::from)).ok_or_else(|| {
                Refusal::because("The JPEG's colours could not be converted to sRGB.")
            })?;
        }
    }
    Ok(rgb)
}

fn strip_rows(strip: &strips::Strip, width: usize, to_srgb: &ToSrgb) -> Result<Vec<u8>, Refusal> {
    let rows = rgb_of(&strip.jpeg, (width, strip.decoded_height), to_srgb)?;
    let row_bytes = width * 3;
    rows.get(strip.above * row_bytes..(strip.above + strip.height) * row_bytes)
        .map(<[u8]>::to_vec)
        .ok_or_else(|| {
            Refusal::because("The JPEG decoder returned a strip shorter than its overlap.")
        })
}

pub(crate) fn feed(
    file: &[u8],
    headers: &Headers,
    stored: Stored,
    rows: &mut impl Rows,
    to_srgb: &ToSrgb,
) -> Result<(), Refusal> {
    if let Some(strips) = headers
        .scan
        .as_ref()
        .and_then(|scan| strips::split(file, scan))
    {
        for strip in strips {
            let rgb = strip_rows(&strip, stored.width, to_srgb)?;
            rows.add_rows(RowBlock::new(stored, strip.row, &rgb)?)?;
        }
    } else {
        let rgb = rgb_of(file, (stored.width, stored.height), to_srgb)?;
        rows.add_rows(RowBlock::new(stored, 0, &rgb)?)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    const RESTART_ROWS_444: &[u8] = include_bytes!("../fixtures/restart-rows-444.jpg");
    const RESTART_ROWS_420: &[u8] = include_bytes!("../fixtures/restart-rows-420.jpg");
    const ROTATED: &[u8] = include_bytes!("../fixtures/rotated-6.jpg");
    const UNALIGNED: &[u8] = include_bytes!("../fixtures/restart-blocks-unaligned.jpg");
    const NO_RESTART: &[u8] = include_bytes!("../fixtures/no-restart.jpg");
    const PROGRESSIVE: &[u8] = include_bytes!("../fixtures/progressive.jpg");
    const SHORT_ONE_ROW: &[u8] = include_bytes!("../fixtures/short-strip-2048x241.jpg");
    const SHORT_TWO_ROWS: &[u8] = include_bytes!("../fixtures/short-strip-1600x962.jpg");
    const SHORT_EIGHT_ROWS: &[u8] = include_bytes!("../fixtures/short-strip-3000x1921.jpg");

    fn split(file: &[u8]) -> Option<Vec<strips::Strip>> {
        headers(file)
            .ok()?
            .scan
            .and_then(|scan| strips::split(file, &scan))
    }

    fn stripped_pixels(file: &[u8]) -> Result<Vec<u8>, Refusal> {
        let headers = headers(file)?;
        let strips = split(file).ok_or_else(|| Refusal::because("not split"))?;
        let mut rows = Vec::new();
        for strip in &strips {
            rows.extend(strip_rows(strip, headers.width, &ToSrgb::Scale(1.0))?);
        }
        Ok(rows)
    }

    #[test]
    fn restart_strips_give_the_whole_decode_pixel_for_pixel() -> Result<(), Refusal> {
        for (name, file) in [
            ("4:2:0", RESTART_ROWS_420),
            ("4:4:4", RESTART_ROWS_444),
            ("4:2:0 ending in a one-row strip", SHORT_ONE_ROW),
            ("4:2:0 ending in a two-row strip", SHORT_TWO_ROWS),
            (
                "4:2:0 in 8-row units ending in a one-row strip",
                SHORT_EIGHT_ROWS,
            ),
        ] {
            let headers = headers(file)?;
            let whole = rgb_of(file, (headers.width, headers.height), &ToSrgb::Scale(1.0))?;
            let stripped = stripped_pixels(file)?;
            let differing = whole.iter().zip(&stripped).filter(|(a, b)| a != b).count();
            assert_eq!(
                (stripped.len(), differing),
                (whole.len(), 0),
                "{name}: strip and whole decodes differ"
            );
        }
        Ok(())
    }

    #[test]
    fn splits_baseline_jpegs_with_restart_markers_every_row_into_sixteen_strips() {
        for (name, file) in [
            ("4:4:4", RESTART_ROWS_444),
            ("4:2:0", RESTART_ROWS_420),
            ("rotated", ROTATED),
        ] {
            let strips = split(file).map(|strips| strips.len());
            assert_eq!(strips, Some(16), "{name}");
        }
    }

    #[test]
    fn ends_a_split_with_the_rows_left_past_the_last_whole_unit() {
        for (name, file, last) in [
            ("one row past 16-row units", SHORT_ONE_ROW, (240, 1)),
            ("two rows past 64-row units", SHORT_TWO_ROWS, (960, 2)),
            ("one row past 128-row units", SHORT_EIGHT_ROWS, (1920, 1)),
        ] {
            let last_strip =
                split(file).and_then(|strips| strips.last().map(|strip| (strip.row, strip.height)));
            assert_eq!(last_strip, Some(last), "{name}");
        }
    }

    #[test]
    fn leaves_jpegs_without_row_aligned_restart_markers_whole() {
        for (name, file) in [
            ("unaligned restart markers", UNALIGNED),
            ("no restart markers", NO_RESTART),
            ("progressive", PROGRESSIVE),
        ] {
            assert!(split(file).is_none(), "{name} was split");
        }
    }
}
