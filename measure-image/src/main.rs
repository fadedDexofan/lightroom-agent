mod bytes;
mod exif;
mod grid;
mod jpeg;
mod png;
mod profile;
mod refusal;
mod strips;

use std::io::{Read, Write};
use std::process::ExitCode;

use serde::Serialize;

use crate::exif::{ExifFacts, read_exif};
use crate::grid::{Accumulator, Grid, target_size};
use crate::profile::{ColourSource, ProfileReport, ToSrgb, read_profile};
use crate::refusal::Refusal;

#[derive(Debug)]
struct Measured {
    width: usize,
    height: usize,
    profile: ProfileReport,
    grid: Grid,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "snake_case")]
enum Reply<'a> {
    Measured {
        width: usize,
        height: usize,
        profile: &'a ProfileReport,
        grid_width: usize,
        grid_height: usize,
    },
    TooManyPixels {
        width: usize,
        height: usize,
    },
    OutOfMemory,
    Unmeasurable {
        reason: &'a str,
    },
}

#[derive(Debug, Clone, Copy)]
struct Stored {
    width: usize,
    height: usize,
}

impl Stored {
    fn admitted(self, max_pixels: u64) -> Result<Self, Refusal> {
        let pixels = u64::try_from(self.width)
            .ok()
            .zip(u64::try_from(self.height).ok())
            .and_then(|(width, height)| width.checked_mul(height));
        match pixels {
            Some(pixels) if pixels <= max_pixels => Ok(self),
            _ => Err(Refusal::TooManyPixels {
                width: self.width,
                height: self.height,
            }),
        }
    }

    fn cells(self, exif: ExifFacts) -> Result<(usize, usize), Refusal> {
        let turned = exif.orientation.swaps_sides();
        let (upright_width, upright_height) = if turned {
            (self.height, self.width)
        } else {
            (self.width, self.height)
        };
        let (width, height) = target_size(upright_width, upright_height)
            .ok_or_else(|| Refusal::because("The image is too large to measure."))?;
        Ok(if turned {
            (height, width)
        } else {
            (width, height)
        })
    }

    fn measured(
        self,
        exif: ExifFacts,
        profile: ProfileReport,
        grid: Accumulator,
    ) -> Result<Measured, Refusal> {
        let (width, height) = if exif.orientation.swaps_sides() {
            (self.height, self.width)
        } else {
            (self.width, self.height)
        };
        Ok(Measured {
            width,
            height,
            profile,
            grid: grid.finish(exif.orientation)?,
        })
    }
}

fn converter(space: profile::Space, max_level: u16) -> Result<ToSrgb, Refusal> {
    ToSrgb::new(space, max_level)
        .ok_or_else(|| Refusal::because("The image's colours could not be converted to sRGB."))
}

fn measure_jpeg(file: &[u8], max_pixels: u64) -> Result<Measured, Refusal> {
    let headers = jpeg::headers(file)?;
    let stored = Stored {
        width: headers.width,
        height: headers.height,
    }
    .admitted(max_pixels)?;
    let exif = read_exif(headers.exif);
    let reading = read_profile(&ColourSource {
        icc: headers.icc.as_deref(),
        srgb_chunk: false,
        exif_adobe_rgb: exif.adobe_rgb,
    })?;
    let grid = jpeg::accumulate(
        file,
        &headers,
        stored.cells(exif)?,
        &converter(reading.space, 255)?,
    )?;
    stored.measured(exif, reading.report, grid)
}

fn measure_png(file: &[u8], max_pixels: u64) -> Result<Measured, Refusal> {
    let png = png::read(file)?;
    let stored = Stored {
        width: png.width,
        height: png.height,
    }
    .admitted(max_pixels)?;
    let reading = read_profile(&ColourSource {
        icc: png.icc.as_deref(),
        srgb_chunk: png.srgb_chunk,
        exif_adobe_rgb: false,
    })?;
    let exif = read_exif(png.exif);
    let to_srgb = converter(reading.space, png::max_level(&png))?;
    let grid = png::accumulate(&png, stored.cells(exif)?, &to_srgb)?;
    stored.measured(exif, reading.report, grid)
}

fn measure(file: &[u8], max_pixels: u64) -> Result<Measured, Refusal> {
    if file.starts_with(&png::SIGNATURE) {
        measure_png(file, max_pixels)
    } else if file.starts_with(&[0xff, 0xd8]) {
        measure_jpeg(file, max_pixels)
    } else {
        Err(Refusal::because(
            "The decoder was given neither a JPEG nor a PNG.",
        ))
    }
}

fn reply(file: &[u8], max_pixels: u64) -> Result<Vec<u8>, serde_json::Error> {
    let (head, pixels) = match measure(file, max_pixels) {
        Ok(measured) => (
            serde_json::to_vec(&Reply::Measured {
                width: measured.width,
                height: measured.height,
                profile: &measured.profile,
                grid_width: measured.grid.width,
                grid_height: measured.grid.height,
            })?,
            measured.grid.rgba,
        ),
        Err(Refusal::TooManyPixels { width, height }) => (
            serde_json::to_vec(&Reply::TooManyPixels { width, height })?,
            Vec::new(),
        ),
        Err(Refusal::OutOfMemory) => (serde_json::to_vec(&Reply::OutOfMemory)?, Vec::new()),
        Err(Refusal::Unmeasurable(reason)) => (
            serde_json::to_vec(&Reply::Unmeasurable { reason: &reason })?,
            Vec::new(),
        ),
    };
    Ok([head, b"\n".to_vec(), pixels].concat())
}

fn input(stdin: &mut impl Read, length: usize) -> Result<Result<Vec<u8>, Refusal>, String> {
    let mut file = Vec::new();
    if file.try_reserve_exact(length).is_err() {
        return Ok(Err(Refusal::OutOfMemory));
    }
    stdin
        .read_to_end(&mut file)
        .map_err(|error| format!("the image could not be read from standard input: {error}"))?;
    Ok(Ok(file))
}

fn run() -> Result<(), String> {
    let numbers: Vec<u64> = std::env::args()
        .skip(1)
        .map(|argument| argument.parse::<u64>())
        .collect::<Result<_, _>>()
        .map_err(|error| error.to_string())?;
    let [max_pixels, length] = numbers.as_slice() else {
        return Err("usage: measure-image <max pixels> <file bytes> < image".to_owned());
    };
    let length = usize::try_from(*length).map_err(|error| error.to_string())?;
    let out = match input(&mut std::io::stdin().lock(), length)? {
        Ok(file) => reply(&file, *max_pixels),
        Err(_) => {
            serde_json::to_vec(&Reply::OutOfMemory).map(|head| [head, b"\n".to_vec()].concat())
        }
    }
    .map_err(|error| error.to_string())?;
    std::io::stdout()
        .lock()
        .write_all(&out)
        .map_err(|error| format!("the reply could not be written: {error}"))
}

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(message) => {
            let _ = writeln!(std::io::stderr(), "{message}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const CMYK: &[u8] = include_bytes!("../fixtures/cmyk.jpg");
    const PROGRESSIVE: &[u8] = include_bytes!("../fixtures/progressive.jpg");

    fn reason(result: Result<Measured, Refusal>) -> String {
        match result {
            Ok(measured) => format!("measured {}×{}", measured.width, measured.height),
            Err(Refusal::TooManyPixels { width, height }) => {
                format!("too many pixels {width}×{height}")
            }
            Err(Refusal::OutOfMemory) => "out of memory".to_owned(),
            Err(Refusal::Unmeasurable(reason)) => reason,
        }
    }

    #[test]
    fn answers_out_of_memory_when_the_file_cannot_be_held() {
        let read = input(&mut std::io::empty(), usize::MAX);
        assert!(matches!(read, Ok(Err(Refusal::OutOfMemory))), "{read:?}");
    }

    #[test]
    fn refuses_a_cmyk_jpeg_with_its_reason() {
        assert_eq!(
            reason(measure(CMYK, 110_000_000)),
            "The JPEG holds CMYK colour, which measure_image does not read; export the reference as an sRGB JPEG or PNG and measure that file."
        );
    }

    #[test]
    fn measures_a_progressive_jpeg_whole() {
        assert_eq!(
            reason(measure(PROGRESSIVE, 110_000_000)),
            "measured 1088×816"
        );
    }

    #[test]
    fn refuses_an_image_over_the_pixel_cap_by_its_stored_size() {
        assert_eq!(
            reason(measure(PROGRESSIVE, 1088 * 816 - 1)),
            "too many pixels 1088×816"
        );
    }
}
