mod bytes;
mod colour;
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
use crate::grid::{Accumulator, CellSums, Grid, GridWithNative, Sampler, sized_to_edge};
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
    Colour(colour::Request),
    Compose(grid::Sheet),
    Measure {
        max_pixels: u64,
        size: GridSize,
    },
    MeasureWithNative {
        max_pixels: u64,
        edge: NonZeroUsize,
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
    Colour(Vec<colour::Measures>),
    Measured {
        width: usize,
        height: usize,
        profile: &'a ProfileReport,
        grid_width: usize,
        grid_height: usize,
    },
    MeasuredWithNative {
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

fn measure_with_native(
    file: &[u8],
    max_pixels: u64,
    edge: NonZeroUsize,
) -> Result<(Facts, Grid, Grid), Refusal> {
    let (facts, sinks) = fed(file, max_pixels, GridSize::Edge(edge), GridWithNative::new)?;
    let (grid, native) = sinks.finish(facts.orientation)?;
    Ok((facts, grid, native))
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
    encode_pixels(source.stored, crops.finish()?, quality, max_bytes)
}

fn encode_pixels(
    stored: Stored,
    frames: Vec<crop::Pixels>,
    quality: u8,
    max_bytes: usize,
) -> Result<EncodedCrops, Refusal> {
    let mut replies = Vec::new();
    let mut jpegs = Vec::new();
    for pixels in frames {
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
        stored,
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

fn encoded_reply(
    result: Result<EncodedCrops, Refusal>,
) -> Result<(Vec<u8>, Vec<u8>), serde_json::Error> {
    Ok(match result {
        Ok(encoded) => (
            serde_json::to_vec(&Reply::Encoded {
                width: encoded.stored.width,
                height: encoded.stored.height,
                crops: &encoded.crops,
            })?,
            encoded.jpegs,
        ),
        Err(refusal) => (refused(&refusal)?, Vec::new()),
    })
}

fn reply(file: &[u8], request: &Request) -> Result<Vec<u8>, serde_json::Error> {
    let (head, body) = match request {
        Request::Colour(request) => match request.measure(file) {
            Ok(values) => (serde_json::to_vec(&Reply::Colour(values))?, Vec::new()),
            Err(refusal) => (refused(&refusal)?, Vec::new()),
        },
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
        Request::MeasureWithNative { max_pixels, edge } => {
            match measure_with_native(file, *max_pixels, *edge) {
                Ok((facts, grid, native)) => (
                    serde_json::to_vec(&Reply::MeasuredWithNative {
                        width: facts.width,
                        height: facts.height,
                        profile: &facts.profile,
                        grid_width: grid.width,
                        grid_height: grid.height,
                    })?,
                    [grid.rgba, native.rgba].concat(),
                ),
                Err(refusal) => (refused(&refusal)?, Vec::new()),
            }
        }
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
        Request::Compose(sheet) => encoded_reply(sheet.compose(file).and_then(|frame| {
            let stored = Stored {
                width: frame.width,
                height: frame.height,
            };
            encode_pixels(stored, vec![frame], sheet.quality, sheet.max_bytes)
        }))?,
        Request::Encode {
            max_pixels,
            crops,
            edge,
            quality,
            max_bytes,
        } => encoded_reply(encode(
            file,
            *max_pixels,
            crops.as_deref(),
            *edge,
            *quality,
            *max_bytes,
        ))?,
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
    mod png;

    use super::*;

    const PROGRESSIVE: &[u8] = include_bytes!("../fixtures/progressive.jpg");

    #[test]
    fn measures_colourfulness_and_log_average_lightness() -> Result<(), serde_json::Error> {
        let request = serde_json::from_str(
            r#"{"colour":{"width":2,"boxes":[{"x":0,"y":0,"width":2,"height":1}],"log_offset":0.0001,
                 "mode":{"grid":{"min":20,"max":90,"chroma":10,"min_fraction":0.01}}}}"#,
        )?;
        for (rgba, colourfulness, lightness) in [
            (
                [255, 0, 0, 255, 0, 0, 255, 255],
                272.618_693_881,
                41.831_494_973,
            ),
            ([0, 0, 0, 255, 8, 4, 2, 255], 3.676_955_262, 0.262_817_637),
        ] {
            let result: serde_json::Value = serde_json::from_slice(&reply(&rgba, &request)?)?;
            for (field, expected) in [
                ("colourfulness", colourfulness),
                ("log_average_lightness", lightness),
            ] {
                let actual = result
                    .pointer(&format!("/colour/0/{field}"))
                    .and_then(serde_json::Value::as_f64);
                assert!(
                    actual.is_some_and(|value| (expected - value).abs() <= 1e-6),
                    "{rgba:?}: expected {field} {expected}, received {result}"
                );
            }
        }
        Ok(())
    }

    #[test]
    fn log_average_rounds_uniform_lightness_once_for_the_whole_grid()
    -> Result<(), serde_json::Error> {
        let request = serde_json::from_str(
            r#"{"colour":{"width":512,"boxes":[{"x":0,"y":0,"width":512,"height":512}],"log_offset":0.0001,
                 "mode":{"native":{"near_clip":250,"crushed":3,"chroma":50,"percentile_steps":10}}}}"#,
        )?;
        for (pixel, expected) in [
            ([235, 241, 241, 255], 94.705_781),
            ([32, 63, 64, 255], 24.424_426),
        ] {
            let result: serde_json::Value =
                serde_json::from_slice(&reply(&pixel.repeat(512 * 512), &request)?)?;
            assert_eq!(
                Some(expected),
                result
                    .pointer("/colour/0/log_average_lightness")
                    .and_then(serde_json::Value::as_f64),
                "{pixel:?}"
            );
        }
        Ok(())
    }

    #[test]
    fn measures_only_the_selected_pixels_for_cast_and_native_clipping()
    -> Result<(), serde_json::Error> {
        let rgba = [
            100, 121, 130, 255, 100, 121, 130, 255, 255, 72, 28, 255, 0, 3, 240, 255, 0, 0, 0, 255,
            100, 121, 130, 255, 255, 0, 0, 255, 255, 255, 255, 255, 0, 0, 0, 255, 3, 3, 3, 255,
            250, 249, 249, 255, 4, 3, 3, 255,
        ];
        let read = |mode: serde_json::Value| -> Result<serde_json::Value, serde_json::Error> {
            let request = serde_json::from_value(serde_json::json!({
                "colour": {
                    "width": 4, "boxes": [
                        {"x":1,"y":1,"width":3,"height":2},
                        {"x":0,"y":0,"width":4,"height":1}
                    ],
                    "log_offset": 0.0001,
                    "mode": mode
                }
            }))?;
            serde_json::from_slice(&reply(&rgba, &request)?)
        };
        let grid =
            read(serde_json::json!({"grid":{"min":20,"max":90,"chroma":10,"min_fraction":0.01}}))?;
        assert_eq!(
            Some(&serde_json::json!({"a":-5.512_698,"b":-7.458_453,"pixels":0.166_667})),
            grid.pointer("/colour/0/cast")
        );
        assert_eq!(
            Some(&serde_json::json!({"a":-5.512_698,"b":-7.458_453,"pixels":0.5})),
            grid.pointer("/colour/1/cast")
        );
        let native = read(
            serde_json::json!({"native":{"near_clip":250,"crushed":3,"chroma":50,"percentile_steps":10}}),
        )?;
        for (key, expected) in [
            ("0/near_clip_any_channel", 0.5),
            ("0/full_clip_all_channels", 0.166_667),
            ("0/crushed", 0.166_667),
            ("0/gamut_clip", 0.166_667),
            ("0/lightness_percentiles/p1", 0.8),
            ("0/lightness_percentiles/p50", 49.5),
            ("0/lightness_percentiles/p99", 100.0),
            ("1/near_clip_any_channel", 0.25),
            ("1/gamut_clip", 0.5),
        ] {
            assert_eq!(
                Some(expected),
                native
                    .pointer(&format!("/colour/{key}"))
                    .and_then(serde_json::Value::as_f64),
                "{key}: {native}"
            );
        }
        Ok(())
    }

    #[test]
    fn refuses_empty_colour_regions() -> Result<(), serde_json::Error> {
        for (width, height, reason) in [
            (0, 1, "The crop 0×1 at 0,0 lies outside the 1×1 image."),
            (1, 0, "The crop 1×0 at 0,0 lies outside the 1×1 image."),
        ] {
            let request = serde_json::from_value(serde_json::json!({
                "colour": {
                    "width":1, "boxes":[{"x":0,"y":0,"width":width,"height":height}], "log_offset":0.0001,
                    "mode":{"native":{"near_clip":250,"crushed":3,"chroma":50,"percentile_steps":10}}
                }
            }))?;
            let result: serde_json::Value =
                serde_json::from_slice(&reply(&[0, 0, 0, 255], &request)?)?;
            assert_eq!(
                Some(reason),
                result
                    .pointer("/unmeasurable/reason")
                    .and_then(serde_json::Value::as_str),
                "{width}×{height}: {result}"
            );
        }
        Ok(())
    }

    const ROTATED: &[u8] = include_bytes!("../fixtures/rotated-6.jpg");

    fn textured_jpeg(width: u16, height: u16) -> Result<Vec<u8>, jpeg_encoder::EncodingError> {
        let rgb: Vec<u8> = (0..height)
            .flat_map(|y| (0..width).map(move |x| (x * 7 + y * 3) % 256))
            .flat_map(|level| [u8::try_from(level).unwrap_or_default(); 3])
            .collect();
        let mut jpeg = Vec::new();
        jpeg_encoder::Encoder::new(&mut jpeg, 95).encode(
            &rgb,
            width,
            height,
            jpeg_encoder::ColorType::Rgb,
        )?;
        Ok(jpeg)
    }

    fn edge(pixels: usize) -> NonZeroUsize {
        NonZeroUsize::MIN.saturating_add(pixels - 1)
    }

    fn grid_of(file: &[u8], size: GridSize) -> Result<(Facts, Grid), String> {
        measure(file, u64::MAX, size).map_err(|refusal| format!("{refusal:?}"))
    }

    #[test]
    fn measures_a_source_smaller_than_the_edge_at_its_own_size()
    -> Result<(), Box<dyn std::error::Error>> {
        let jpeg = textured_jpeg(400, 300)?;
        let (_, grid) = grid_of(&jpeg, GridSize::Edge(edge(512)))?;
        let cells = Cells {
            width: edge(400),
            height: edge(300),
        };
        let (_, pixels) = grid_of(&jpeg, GridSize::Cells(cells))?;
        assert_eq!((400, 300), (grid.width, grid.height));
        assert!(
            pixels.rgba == grid.rgba,
            "the grid is not the decoded pixels"
        );
        Ok(())
    }

    #[test]
    fn one_decode_gives_the_measure_grid_and_the_upright_pixels_of_two_requests()
    -> Result<(), Box<dyn std::error::Error>> {
        for (name, file) in [
            ("turned upright, larger than the edge", ROTATED.to_vec()),
            ("smaller than the edge", textured_jpeg(400, 300)?),
        ] {
            let (facts, grid) = grid_of(&file, GridSize::Edge(edge(512)))?;
            let cells = Cells {
                width: edge(facts.width),
                height: edge(facts.height),
            };
            let (_, native) = grid_of(&file, GridSize::Cells(cells))?;
            let request = serde_json::from_value(serde_json::json!({
                "measure_with_native": {"max_pixels": u64::MAX, "edge": 512}
            }))?;
            let bytes = reply(&file, &request)?;
            let mut parts = bytes.splitn(2, |byte| *byte == b'\n');
            let (head, body) = (
                parts.next().ok_or("no reply line")?,
                parts.next().ok_or("no reply body")?,
            );
            assert_eq!(
                serde_json::json!({"measured_with_native": {
                    "width": facts.width, "height": facts.height, "profile": facts.profile,
                    "grid_width": grid.width, "grid_height": grid.height
                }}),
                serde_json::from_slice::<serde_json::Value>(head)?,
                "{name}"
            );
            assert!(
                body == [grid.rgba, native.rgba].concat(),
                "{name}: the pixels differ from the two requests'"
            );
        }
        Ok(())
    }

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

    #[test]
    fn sums_the_two_png_pixels_at_the_cap_in_display_order() -> Result<(), Refusal> {
        let png = [
            137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 2, 0, 0, 0, 1,
            8, 2, 0, 0, 0, 123, 64, 232, 221, 0, 0, 0, 15, 73, 68, 65, 84, 120, 156, 99, 224, 22,
            83, 212, 49, 119, 2, 0, 2, 111, 0, 232, 244, 27, 197, 63, 0, 0, 0, 0, 73, 69, 78, 68,
            174, 66, 96, 130,
        ];
        let cells = Cells {
            width: NonZeroUsize::MIN.saturating_add(1),
            height: NonZeroUsize::MIN,
        };
        let (facts, sums) = sums(&png, 2, cells)?;
        assert_eq!((2, 1), (facts.width, facts.height));
        assert_eq!((2, 1, 2), (sums.width, sums.height, sums.area));
        assert_eq!([22, 44, 66, 88, 110, 132], sums.totals.as_slice());
        assert!(matches!(
            source::open(&png, 1),
            Err(Refusal::TooManyPixels {
                width: 2,
                height: 1
            })
        ));
        Ok(())
    }
}
