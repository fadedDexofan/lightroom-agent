mod bytes;
mod crop;
mod encode;
mod exif;
mod grid;
mod jpeg;
mod png;
mod profile;
mod refusal;
mod source;
mod strips;

use std::io::{Read, Write};
use std::process::ExitCode;

use serde::{Deserialize, Serialize};

use crate::crop::{Crops, PixelBox};
use crate::encode::{Encoded, encode_within};
use crate::exif::{ExifFacts, Orientation};
use crate::grid::{Accumulator, CellSums, Grid, sized_to_edge};
use crate::profile::ProfileReport;
use crate::refusal::{Refusal, Remedy};
use crate::source::{Source, Stored};

#[derive(Debug, Clone, Copy, Deserialize)]
#[serde(deny_unknown_fields)]
struct Cells {
    width: usize,
    height: usize,
}

#[derive(Debug, Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case", deny_unknown_fields)]
enum GridSize {
    Edge(usize),
    Cells(Cells),
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "snake_case", deny_unknown_fields)]
enum Request {
    Measure {
        max_pixels: u64,
        size: GridSize,
    },
    Sums {
        max_pixels: u64,
        cells: Cells,
    },
    Encode {
        max_pixels: u64,
        crops: Option<Vec<PixelBox>>,
        edge: Option<usize>,
        quality: u8,
        max_bytes: Option<usize>,
    },
}

#[derive(Debug)]
struct Measured {
    width: usize,
    height: usize,
    profile: ProfileReport,
    grid: Grid,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "snake_case")]
enum CropReply {
    Fitted {
        width: usize,
        height: usize,
        quality: u8,
        bytes: usize,
    },
    TooLarge {
        width: usize,
        height: usize,
        quality: u8,
        bytes: usize,
    },
}

#[derive(Debug)]
struct EncodedCrops {
    stored: Stored,
    crops: Vec<CropReply>,
    jpegs: Vec<u8>,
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
    Encoded {
        width: usize,
        height: usize,
        crops: &'a [CropReply],
    },
    Summed {
        width: usize,
        height: usize,
        cells_width: usize,
        cells_height: usize,
        area: u64,
        totals: &'a [u64],
    },
    TooManyPixels {
        width: usize,
        height: usize,
    },
    OutOfMemory,
    Unmeasurable {
        reason: &'a str,
        #[serde(skip_serializing_if = "Option::is_none")]
        remedy: Option<Remedy>,
    },
}

fn upright((width, height): (usize, usize), exif: ExifFacts) -> (usize, usize) {
    if exif.orientation.swaps_sides() {
        (height, width)
    } else {
        (width, height)
    }
}

fn stored_cells(source: &Source, size: GridSize) -> Result<(usize, usize), Refusal> {
    let (width, height) = upright((source.stored.width, source.stored.height), source.exif);
    let wanted = match size {
        GridSize::Cells(Cells { width, height }) if width > 0 && height > 0 => (width, height),
        GridSize::Edge(edge) if edge > 0 => sized_to_edge((width, height), width.max(height), edge)
            .ok_or_else(|| Refusal::because("The image is too large to measure."))?,
        GridSize::Cells(_) | GridSize::Edge(_) => {
            return Err(Refusal::because("The grid has no cells."));
        }
    };
    Ok(upright(wanted, source.exif))
}

#[derive(Debug)]
struct Facts {
    width: usize,
    height: usize,
    profile: ProfileReport,
    orientation: Orientation,
}

fn accumulated(
    file: &[u8],
    max_pixels: u64,
    size: GridSize,
) -> Result<(Facts, Accumulator), Refusal> {
    let source = source::open(file, max_pixels)?;
    let mut grid = Accumulator::new(
        (source.stored.width, source.stored.height),
        stored_cells(&source, size)?,
    )?;
    source.feed(&mut grid)?;
    let (width, height) = upright((source.stored.width, source.stored.height), source.exif);
    Ok((
        Facts {
            width,
            height,
            orientation: source.exif.orientation,
            profile: source.profile,
        },
        grid,
    ))
}

fn measure(file: &[u8], max_pixels: u64, size: GridSize) -> Result<Measured, Refusal> {
    let (facts, grid) = accumulated(file, max_pixels, size)?;
    Ok(Measured {
        width: facts.width,
        height: facts.height,
        grid: grid.finish(facts.orientation)?,
        profile: facts.profile,
    })
}

fn sums(file: &[u8], max_pixels: u64, cells: Cells) -> Result<(Facts, CellSums), Refusal> {
    let (facts, grid) = accumulated(file, max_pixels, GridSize::Cells(cells))?;
    let sums = grid.sums(facts.orientation)?;
    Ok((facts, sums))
}

#[derive(Debug, Clone, Copy)]
struct Encoding {
    quality: u8,
    max_bytes: Option<usize>,
}

fn encode(
    file: &[u8],
    max_pixels: u64,
    areas: Option<&[PixelBox]>,
    edge: Option<usize>,
    encoding: Encoding,
) -> Result<EncodedCrops, Refusal> {
    let source = source::open(file, max_pixels)?;
    let mut crops = Crops::new(source.stored, areas, edge)?;
    source.feed(&mut crops)?;
    let mut replies = Vec::new();
    let mut jpegs = Vec::new();
    for pixels in crops.finish()? {
        let (width, height) = (pixels.width, pixels.height);
        replies.push(
            match encode_within(&pixels, encoding.quality, encoding.max_bytes)? {
                Encoded::Fitted { quality, jpeg } => {
                    let bytes = jpeg.len();
                    jpegs.extend(jpeg);
                    CropReply::Fitted {
                        width,
                        height,
                        quality,
                        bytes,
                    }
                }
                Encoded::TooLarge { quality, bytes } => CropReply::TooLarge {
                    width,
                    height,
                    quality,
                    bytes,
                },
            },
        );
    }
    Ok(EncodedCrops {
        stored: source.stored,
        crops: replies,
        jpegs,
    })
}

fn refused(refusal: &Refusal) -> Result<Vec<u8>, serde_json::Error> {
    match refusal {
        Refusal::TooManyPixels { width, height } => serde_json::to_vec(&Reply::TooManyPixels {
            width: *width,
            height: *height,
        }),
        Refusal::OutOfMemory => serde_json::to_vec(&Reply::OutOfMemory),
        Refusal::Unmeasurable { reason, remedy } => serde_json::to_vec(&Reply::Unmeasurable {
            reason,
            remedy: *remedy,
        }),
    }
}

fn reply(file: &[u8], request: &Request) -> Result<Vec<u8>, serde_json::Error> {
    let (head, body) = match request {
        Request::Measure { max_pixels, size } => match measure(file, *max_pixels, *size) {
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
            Err(refusal) => (refused(&refusal)?, Vec::new()),
        },
        Request::Sums { max_pixels, cells } => match sums(file, *max_pixels, *cells) {
            Ok((facts, sums)) => (
                serde_json::to_vec(&Reply::Summed {
                    width: facts.width,
                    height: facts.height,
                    cells_width: sums.width,
                    cells_height: sums.height,
                    area: sums.area,
                    totals: &sums.totals,
                })?,
                Vec::new(),
            ),
            Err(refusal) => (refused(&refusal)?, Vec::new()),
        },
        Request::Encode {
            max_pixels,
            crops,
            edge,
            quality,
            max_bytes,
        } => match encode(
            file,
            *max_pixels,
            crops.as_deref(),
            *edge,
            Encoding {
                quality: *quality,
                max_bytes: *max_bytes,
            },
        ) {
            Ok(encoded) => (
                serde_json::to_vec(&Reply::Encoded {
                    width: encoded.stored.width,
                    height: encoded.stored.height,
                    crops: &encoded.crops,
                })?,
                encoded.jpegs,
            ),
            Err(refusal) => (refused(&refusal)?, Vec::new()),
        },
    };
    Ok([head, b"\n".to_vec(), body].concat())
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
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    let [request, length] = arguments.as_slice() else {
        return Err("usage: measure-image <request JSON> <file bytes> < image".to_owned());
    };
    let request: Request = serde_json::from_str(request).map_err(|error| error.to_string())?;
    let length = length.parse::<usize>().map_err(|error| error.to_string())?;
    let out = match input(&mut std::io::stdin().lock(), length)? {
        Ok(file) => reply(&file, &request),
        Err(refusal) => refused(&refusal).map(|head| [head, b"\n".to_vec()].concat()),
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
            Err(Refusal::Unmeasurable { reason, .. }) => reason,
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
            reason(measure(CMYK, 110_000_000, GridSize::Edge(512))),
            "The JPEG holds CMYK colour, which the image codec does not read."
        );
    }

    #[test]
    fn measures_a_progressive_jpeg_whole() {
        assert_eq!(
            reason(measure(PROGRESSIVE, 110_000_000, GridSize::Edge(512))),
            "measured 1088×816"
        );
    }

    #[test]
    fn refuses_an_image_over_the_pixel_cap_by_its_stored_size() {
        assert_eq!(
            reason(measure(PROGRESSIVE, 1088 * 816 - 1, GridSize::Edge(512))),
            "too many pixels 1088×816"
        );
    }
}
