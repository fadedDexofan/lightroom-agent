use miniz_oxide::inflate::core::inflate_flags::{
    TINFL_FLAG_HAS_MORE_INPUT, TINFL_FLAG_PARSE_ZLIB_HEADER,
    TINFL_FLAG_USING_NON_WRAPPING_OUTPUT_BUF,
};
use miniz_oxide::inflate::core::{DecompressorOxide, decompress};
use miniz_oxide::inflate::{TINFLStatus, decompress_to_vec_zlib_with_limit};

use crate::bytes::be_u32;
use crate::grid::Accumulator;
use crate::profile::ToSrgb;
use crate::refusal::Refusal;

pub(crate) const SIGNATURE: [u8; 8] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
const MAX_PROFILE_BYTES: usize = 16 * 1024 * 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Colour {
    Grey,
    Rgb,
    Palette,
    GreyAlpha,
    Rgba,
}

impl Colour {
    fn of(code: u8, depth: u8) -> Option<Self> {
        let colour = match code {
            0 => Self::Grey,
            2 => Self::Rgb,
            3 => Self::Palette,
            4 => Self::GreyAlpha,
            6 => Self::Rgba,
            _ => return None,
        };
        let depths: &[u8] = match colour {
            Self::Palette => &[8],
            Self::Grey | Self::Rgb | Self::GreyAlpha | Self::Rgba => &[8, 16],
        };
        depths.contains(&depth).then_some(colour)
    }

    fn channels(self) -> usize {
        match self {
            Self::Grey | Self::Palette => 1,
            Self::GreyAlpha => 2,
            Self::Rgb => 3,
            Self::Rgba => 4,
        }
    }
}

#[derive(Debug, Clone, Copy)]
struct Header {
    width: usize,
    height: usize,
    depth: u8,
    colour: Colour,
}

#[derive(Debug)]
pub(crate) struct Png<'a> {
    pub(crate) width: usize,
    pub(crate) height: usize,
    pub(crate) icc: Option<Vec<u8>>,
    pub(crate) srgb_chunk: bool,
    pub(crate) exif: Option<&'a [u8]>,
    header: Header,
    palette: Option<&'a [u8]>,
    data: Vec<&'a [u8]>,
}

fn unreadable(reason: impl Into<String>) -> Refusal {
    Refusal::because(reason)
}

#[derive(Debug)]
struct Crc(Vec<u32>);

impl Crc {
    fn new() -> Self {
        Self(
            (0..256u32)
                .map(|n| {
                    (0..8).fold(n, |c, _| {
                        if c & 1 == 1 {
                            0xedb8_8320 ^ (c >> 1)
                        } else {
                            c >> 1
                        }
                    })
                })
                .collect(),
        )
    }

    fn of(&self, bytes: &[u8]) -> u32 {
        !bytes.iter().fold(!0u32, |c, &byte| {
            let [low, ..] = (c ^ u32::from(byte)).to_le_bytes();
            self.0.get(usize::from(low)).copied().unwrap_or_default() ^ (c >> 8)
        })
    }
}

fn header_of(data: &[u8]) -> Result<Header, Refusal> {
    let (Some(width), Some(height), Some(&[depth, code, compression, filter, interlace])) =
        (be_u32(data, 0), be_u32(data, 4), data.get(8..13))
    else {
        return Err(unreadable("The PNG header is cut short."));
    };
    if interlace != 0 {
        return Err(unreadable(
            "The PNG is interlaced, which this tool does not read; save it without interlacing.",
        ));
    }
    let colour = Colour::of(code, depth)
        .filter(|_| compression == 0 && filter == 0)
        .ok_or_else(|| {
            unreadable(format!(
                "The PNG has colour type {code} at {depth} bits; only 8- and 16-bit grey, grey with alpha, RGB and RGBA and 8-bit palette images are read."
            ))
        })?;
    if width == 0 || height == 0 {
        return Err(unreadable("The PNG has no pixels."));
    }
    let side = |v: u32| usize::try_from(v).map_err(|_| unreadable("The PNG is too large."));
    Ok(Header {
        width: side(width)?,
        height: side(height)?,
        depth,
        colour,
    })
}

fn zlib_words(status: TINFLStatus) -> &'static str {
    match status {
        TINFLStatus::FailedCannotMakeProgress | TINFLStatus::NeedsMoreInput => {
            "unexpected end of file"
        }
        TINFLStatus::Adler32Mismatch => "incorrect data check",
        TINFLStatus::Failed
        | TINFLStatus::BadParam
        | TINFLStatus::Done
        | TINFLStatus::HasMoreOutput => "invalid compressed data",
    }
}

fn inflated(data: &[u8], limit: usize, too_large: &str) -> Result<Vec<u8>, Refusal> {
    decompress_to_vec_zlib_with_limit(data, limit).map_err(|error| match error.status {
        TINFLStatus::HasMoreOutput => unreadable(too_large),
        status => unreadable(zlib_words(status)),
    })
}

fn image_data(parts: &[&[u8]], expected: usize, too_large: &str) -> Result<Vec<u8>, Refusal> {
    let room = expected + 1;
    let mut out = Vec::new();
    out.try_reserve_exact(room)
        .map_err(|_| Refusal::OutOfMemory)?;
    out.resize(room, 0);
    let mut decompressor = Box::<DecompressorOxide>::default();
    let mut written = 0;
    let base = TINFL_FLAG_PARSE_ZLIB_HEADER | TINFL_FLAG_USING_NON_WRAPPING_OUTPUT_BUF;
    for (index, part) in parts.iter().enumerate() {
        let flags = if index + 1 == parts.len() {
            base
        } else {
            base | TINFL_FLAG_HAS_MORE_INPUT
        };
        let (status, _, produced) = decompress(&mut decompressor, part, &mut out, written, flags);
        written += produced;
        if written > expected {
            return Err(unreadable(too_large));
        }
        match status {
            TINFLStatus::Done => {
                out.truncate(written);
                return Ok(out);
            }
            TINFLStatus::NeedsMoreInput if flags & TINFL_FLAG_HAS_MORE_INPUT != 0 => {}
            TINFLStatus::HasMoreOutput => return Err(unreadable(too_large)),
            status => return Err(unreadable(zlib_words(status))),
        }
    }
    Err(unreadable(zlib_words(TINFLStatus::NeedsMoreInput)))
}

pub(crate) fn read(file: &[u8]) -> Result<Png<'_>, Refusal> {
    let mut header = None;
    let mut palette = None;
    let mut icc = None;
    let mut exif = None;
    let mut srgb_chunk = false;
    let mut data = Vec::new();
    let mut ended = false;
    let mut at = SIGNATURE.len();
    let crc = Crc::new();
    while at + 12 <= file.len() {
        let length = be_u32(file, at)
            .and_then(|length| usize::try_from(length).ok())
            .unwrap_or(usize::MAX);
        let kind = file.get(at + 4..at + 8).unwrap_or_default();
        let name = String::from_utf8_lossy(kind);
        let Some(end) = length.checked_add(at + 12).filter(|&end| end <= file.len()) else {
            return Err(unreadable(format!("The PNG chunk {name} is cut short.")));
        };
        let checked = file.get(at + 4..end - 4).unwrap_or_default();
        if Some(crc.of(checked)) != be_u32(file, end - 4) {
            return Err(unreadable(format!(
                "The PNG chunk {name} fails its CRC check; the file is damaged."
            )));
        }
        let body = file.get(at + 8..end - 4).unwrap_or_default();
        at = end;
        match kind {
            b"IHDR" => header = Some(header_of(body)?),
            b"PLTE" => palette = Some(body),
            b"IDAT" => data.push(body),
            b"sRGB" => srgb_chunk = true,
            b"eXIf" => exif = Some(body),
            b"iCCP" => {
                let profile = body
                    .iter()
                    .position(|&b| b == 0)
                    .filter(|&name_end| body.get(name_end + 1) == Some(&0))
                    .and_then(|name_end| body.get(name_end + 2..))
                    .ok_or_else(|| unreadable("The PNG colour profile cannot be read."))?;
                icc = Some(inflated(
                    profile,
                    MAX_PROFILE_BYTES,
                    "The PNG colour profile inflates past 16 MiB.",
                )?);
            }
            b"IEND" => {
                ended = true;
                break;
            }
            _ => {}
        }
    }
    if !ended {
        return Err(unreadable(
            "The PNG ends before its IEND chunk; the file is cut short or damaged.",
        ));
    }
    let header = header.ok_or_else(|| unreadable("The PNG has no header chunk."))?;
    if header.colour == Colour::Palette && palette.is_none() {
        return Err(unreadable("The palette PNG has no palette."));
    }
    Ok(Png {
        width: header.width,
        height: header.height,
        icc,
        srgb_chunk,
        exif,
        header,
        palette,
        data,
    })
}

fn paeth(left: u8, up: u8, up_left: u8) -> u8 {
    let estimate = i16::from(left) + i16::from(up) - i16::from(up_left);
    let to_left = (estimate - i16::from(left)).abs();
    let to_up = (estimate - i16::from(up)).abs();
    let to_up_left = (estimate - i16::from(up_left)).abs();
    if to_left <= to_up && to_left <= to_up_left {
        left
    } else if to_up <= to_up_left {
        up
    } else {
        up_left
    }
}

fn unfilter(
    row: &mut [u8],
    previous: Option<&[u8]>,
    filter: u8,
    bpp: usize,
    y: usize,
) -> Result<(), Refusal> {
    for i in 0..row.len() {
        let left = i
            .checked_sub(bpp)
            .and_then(|at| row.get(at))
            .copied()
            .unwrap_or(0);
        let up = previous.and_then(|p| p.get(i)).copied().unwrap_or(0);
        let up_left = previous
            .zip(i.checked_sub(bpp))
            .and_then(|(p, at)| p.get(at))
            .copied()
            .unwrap_or(0);
        let predictor = match filter {
            0 => 0,
            1 => left,
            2 => up,
            3 => left.midpoint(up),
            4 => paeth(left, up, up_left),
            _ => {
                return Err(unreadable(format!(
                    "The PNG row {y} has an unknown filter type {filter}."
                )));
            }
        };
        if let Some(byte) = row.get_mut(i) {
            *byte = byte.wrapping_add(predictor);
        }
    }
    Ok(())
}

pub(crate) fn max_level(png: &Png) -> u16 {
    match (png.header.colour, png.header.depth) {
        (Colour::Palette, _) | (_, 8) => 255,
        _ => u16::MAX,
    }
}

pub(crate) fn accumulate(
    png: &Png,
    cells: (usize, usize),
    to_srgb: &ToSrgb,
) -> Result<Accumulator, Refusal> {
    let Header {
        width,
        height,
        depth,
        colour,
    } = png.header;
    let channels = colour.channels();
    let bytes = usize::from(depth / 8);
    let row_bytes = width * channels * bytes;
    let stride = row_bytes + 1;
    let expected = height * stride;
    let mut samples = image_data(
        &png.data,
        expected,
        &format!("The PNG image data is larger than its header's {width}×{height} pixels allow."),
    )?;
    if samples.len() < expected {
        return Err(unreadable("The PNG image data is cut short."));
    }
    let mut grid = Accumulator::new((width, height), cells)?;
    let mut rgb = vec![0u8; width * 3];
    let pixel_bytes = channels * bytes;
    let level = |pixel: &[u8], channel: usize| -> u16 {
        let at = channel * bytes;
        if bytes == 2 {
            pixel
                .get(at..at + 2)
                .and_then(|pair| <[u8; 2]>::try_from(pair).ok())
                .map_or(0, u16::from_be_bytes)
        } else {
            pixel.get(at).copied().map_or(0, u16::from)
        }
    };
    for y in 0..height {
        let cut_short = || unreadable("The PNG image data is cut short.");
        let (done, rest) = samples
            .split_at_mut_checked(y * stride)
            .ok_or_else(cut_short)?;
        let previous = y
            .checked_sub(1)
            .and_then(|above| done.get(above * stride + 1..y * stride));
        let (&mut filter, row) = rest
            .get_mut(..stride)
            .and_then(<[u8]>::split_first_mut)
            .ok_or_else(cut_short)?;
        unfilter(row, previous, filter, pixel_bytes, y)?;
        for (pixel, out) in row
            .chunks_exact(pixel_bytes)
            .zip(rgb.as_chunks_mut::<3>().0.iter_mut())
        {
            let levels = match colour {
                Colour::Palette => {
                    let index = usize::from(pixel.first().copied().unwrap_or_default()) * 3;
                    let entry = png
                        .palette
                        .and_then(|palette| palette.get(index..index + 3))
                        .and_then(|entry| <[u8; 3]>::try_from(entry).ok())
                        .ok_or_else(|| unreadable("The PNG uses a colour outside its palette."))?;
                    entry.map(u16::from)
                }
                Colour::Grey | Colour::GreyAlpha => [level(pixel, 0); 3],
                Colour::Rgb | Colour::Rgba => [level(pixel, 0), level(pixel, 1), level(pixel, 2)],
            };
            out.copy_from_slice(
                &to_srgb.convert(levels).ok_or_else(|| {
                    unreadable("The PNG's colours could not be converted to sRGB.")
                })?,
            );
        }
        grid.add_rows(y, &rgb)?;
    }
    Ok(grid)
}
