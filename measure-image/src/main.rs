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
use std::num::NonZeroUsize;
use std::process::ExitCode;

use serde::{Deserialize, Serialize};

use crate::crop::{Crops, PixelBox};
use crate::encode::{Encoded, encode_within};
use crate::grid::{Accumulator, CellSums, Grid, Sampler, sized_to_edge};
use crate::profile::ProfileReport;
use crate::refusal::{Refusal, Remedy};
use crate::source::{Rows, Source, Stored};
use image_orientation::Orientation;

#[derive(Debug, Clone, Copy, Deserialize)]
#[serde(deny_unknown_fields)]
struct Cells {
    width: NonZeroUsize,
    height: NonZeroUsize,
}

#[derive(Debug, Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case", deny_unknown_fields)]
enum GridSize {
    Edge(NonZeroUsize),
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
        max_bytes: usize,
    },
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
    Unmeasurable {
        reason: &'a str,
        #[serde(skip_serializing_if = "Option::is_none")]
        remedy: Option<Remedy>,
    },
}

fn stored_cells(source: &Source, size: GridSize) -> Result<(usize, usize), Refusal> {
    let orientation = source.exif.orientation;
    let (width, height) = orientation.displayed_size((source.stored.width, source.stored.height));
    let wanted = match size {
        GridSize::Cells(Cells { width, height }) => (width.get(), height.get()),
        GridSize::Edge(edge) => sized_to_edge((width, height), width.max(height), edge.get())
            .ok_or_else(|| Refusal::because("The image is too large to measure."))?,
    };
    Ok(orientation.stored_size(wanted))
}

#[derive(Debug)]
struct Facts {
    width: usize,
    height: usize,
    profile: ProfileReport,
    orientation: Orientation,
}

fn fed<R: Rows>(
    file: &[u8],
    max_pixels: u64,
    size: GridSize,
    sink: impl FnOnce((usize, usize), (usize, usize)) -> Result<R, Refusal>,
) -> Result<(Facts, R), Refusal> {
    let source = source::open(file, max_pixels)?;
    let stored = (source.stored.width, source.stored.height);
    let mut rows = sink(stored, stored_cells(&source, size)?)?;
    source.feed(&mut rows)?;
    let (width, height) = source.exif.orientation.displayed_size(stored);
    Ok((
        Facts {
            width,
            height,
            orientation: source.exif.orientation,
            profile: source.profile,
        },
        rows,
    ))
}

fn measure(file: &[u8], max_pixels: u64, size: GridSize) -> Result<(Facts, Grid), Refusal> {
    let (facts, sampler) = fed(file, max_pixels, size, Sampler::new)?;
    let grid = sampler.finish(facts.orientation)?;
    Ok((facts, grid))
}

fn sums(file: &[u8], max_pixels: u64, cells: Cells) -> Result<(Facts, CellSums), Refusal> {
    let (facts, accumulator) = fed(file, max_pixels, GridSize::Cells(cells), Accumulator::new)?;
    let sums = accumulator.sums(facts.orientation)?;
    Ok((facts, sums))
}

fn encode(
    file: &[u8],
    max_pixels: u64,
    areas: Option<&[PixelBox]>,
    edge: Option<usize>,
    quality: u8,
    max_bytes: usize,
) -> Result<EncodedCrops, Refusal> {
    let source = source::open(file, max_pixels)?;
    let mut crops = Crops::new(source.stored, areas, edge)?;
    source.feed(&mut crops)?;
    let mut replies = Vec::new();
    let mut jpegs = Vec::new();
    for pixels in crops.finish()? {
        let (width, height) = (pixels.width, pixels.height);
        replies.push(match encode_within(&pixels, quality, max_bytes)? {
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
        });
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
        Refusal::Unmeasurable { reason, remedy } => serde_json::to_vec(&Reply::Unmeasurable {
            reason,
            remedy: *remedy,
        }),
    }
}

fn reply(file: &[u8], request: &Request) -> Result<Vec<u8>, serde_json::Error> {
    let (head, body) = match request {
        Request::Measure { max_pixels, size } => match measure(file, *max_pixels, *size) {
            Ok((facts, grid)) => (
                serde_json::to_vec(&Reply::Measured {
                    width: facts.width,
                    height: facts.height,
                    profile: &facts.profile,
                    grid_width: grid.width,
                    grid_height: grid.height,
                })?,
                grid.rgba,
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
            *quality,
            *max_bytes,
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

fn input(stdin: &mut impl Read, length: usize) -> Result<Vec<u8>, String> {
    let mut file = Vec::with_capacity(length);
    stdin
        .read_to_end(&mut file)
        .map_err(|error| format!("the image could not be read from standard input: {error}"))?;
    Ok(file)
}

fn run() -> Result<(), String> {
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    let [request, length] = arguments.as_slice() else {
        return Err("usage: measure-image <request JSON> <file bytes> < image".to_owned());
    };
    let request: Request = serde_json::from_str(request).map_err(|error| error.to_string())?;
    let length = length.parse::<usize>().map_err(|error| error.to_string())?;
    let file = input(&mut std::io::stdin().lock(), length)?;
    let out = reply(&file, &request).map_err(|error| error.to_string())?;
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

    const PROGRESSIVE: &[u8] = include_bytes!("../fixtures/progressive.jpg");

    #[test]
    fn refuses_an_image_over_the_pixel_cap_by_its_stored_size() {
        let edge = GridSize::Edge(NonZeroUsize::MIN.saturating_add(511));
        let refusal = measure(PROGRESSIVE, 1088 * 816 - 1, edge).map(|_| ());
        assert!(
            matches!(
                refusal,
                Err(Refusal::TooManyPixels {
                    width: 1088,
                    height: 816
                })
            ),
            "{refusal:?}"
        );
    }
}
