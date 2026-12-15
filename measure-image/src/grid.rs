use std::num::NonZeroUsize;

use num_traits::ToPrimitive;
use serde::Deserialize;

use crate::Cells;
use crate::crop::{Layout, Pixels};
use crate::refusal::Refusal;
use crate::source::{RowBlock, Rows, Stored};
use image_orientation::Orientation;

#[derive(Debug)]
struct Span {
    first: usize,
    weights: Vec<u64>,
}

fn spans(size: usize, cells: usize) -> Option<Vec<Span>> {
    let (size64, cells64) = (u64::try_from(size).ok()?, u64::try_from(cells).ok()?);
    (0..cells64)
        .map(|cell| {
            let (low, high) = (cell * size64, (cell + 1) * size64);
            let start = low / cells64;
            Some(Span {
                first: usize::try_from(start).ok()?,
                weights: (start..high.div_ceil(cells64))
                    .map(|source| ((source + 1) * cells64).min(high) - (source * cells64).max(low))
                    .collect(),
            })
        })
        .collect()
}

pub(crate) fn sized_to_edge(
    (width, height): (usize, usize),
    long_edge: usize,
    edge: usize,
) -> Option<(usize, usize)> {
    let scale = f64::from(u32::try_from(edge.min(long_edge)).ok()?)
        / f64::from(u32::try_from(long_edge).ok()?);
    let side = |v: usize| {
        (f64::from(u32::try_from(v).ok()?) * scale + 0.5)
            .floor()
            .to_usize()
            .map(|side| side.max(1))
    };
    Some((side(width)?, side(height)?))
}

#[derive(Debug)]
pub(crate) struct Grid {
    pub(crate) width: usize,
    pub(crate) height: usize,
    pub(crate) rgba: Vec<u8>,
}

#[derive(Debug)]
pub(crate) struct CellSums {
    pub(crate) width: usize,
    pub(crate) height: usize,
    pub(crate) area: u64,
    pub(crate) totals: Vec<u64>,
}

#[derive(Debug)]
pub(crate) struct Accumulator {
    cells: (usize, usize),
    area: u64,
    columns: Vec<Span>,
    rows: Vec<Span>,
    totals: Vec<u64>,
}

#[derive(Debug)]
pub(crate) struct Exact {
    stored: Stored,
    rgb: Vec<u8>,
}

#[derive(Debug)]
pub(crate) enum Sampler {
    Exact(Exact),
    Averaged(Accumulator),
}

fn fault(what: &str) -> Refusal {
    Refusal::because(format!("The decoder lost its place: {what}."))
}

impl Accumulator {
    pub(crate) fn new(source: (usize, usize), cells: (usize, usize)) -> Result<Self, Refusal> {
        let (source_width, source_height) = source;
        let columns =
            spans(source_width, cells.0).ok_or_else(|| fault("the grid columns overflow"))?;
        let rows = spans(source_height, cells.1).ok_or_else(|| fault("the grid rows overflow"))?;
        let area = u64::try_from(source_width)
            .ok()
            .zip(u64::try_from(source_height).ok())
            .and_then(|(width, height)| width.checked_mul(height))
            .ok_or_else(|| fault("the image area overflows"))?;
        Ok(Self {
            cells,
            area,
            columns,
            rows,
            totals: vec![0; cells.0 * cells.1 * 3],
        })
    }

    fn upright_cells(
        &self,
        orientation: Orientation,
    ) -> (usize, usize, impl Iterator<Item = Result<&[u64], Refusal>>) {
        let (width, height) = orientation.displayed_size(self.cells);
        let cells = (0..width * height).map(move |index| {
            let (x, y) = orientation
                .stored_position((index % width, index / width), self.cells)
                .ok_or_else(|| fault("an upright cell"))?;
            let at = (y * self.cells.0 + x) * 3;
            self.totals
                .get(at..at + 3)
                .ok_or_else(|| fault("a stored cell"))
        });
        (width, height, cells)
    }

    pub(crate) fn sums(&self, orientation: Orientation) -> Result<CellSums, Refusal> {
        let (width, height, cells) = self.upright_cells(orientation);
        let mut totals = Vec::with_capacity(width * height * 3);
        for cell in cells {
            totals.extend_from_slice(cell?);
        }
        Ok(CellSums {
            width,
            height,
            area: self.area,
            totals,
        })
    }

    pub(crate) fn finish(self, orientation: Orientation) -> Result<Grid, Refusal> {
        let area = self.area;
        let (width, height, cells) = self.upright_cells(orientation);
        let mut rgba = vec![255u8; width * height * 4];
        for (pixel, cell) in rgba.as_chunks_mut::<4>().0.iter_mut().zip(cells) {
            for (level, &total) in pixel.iter_mut().zip(cell?) {
                *level = u8::try_from((2 * total + area) / (2 * area))
                    .map_err(|_| fault("a cell average passes 255"))?;
            }
        }
        Ok(Grid {
            width,
            height,
            rgba,
        })
    }
}

impl Rows for Accumulator {
    fn add_rows(&mut self, block: RowBlock<'_>) -> Result<(), Refusal> {
        let mut sums = vec![0u64; self.cells.0 * 3];
        for (span, target) in self
            .rows
            .iter()
            .zip(self.totals.chunks_exact_mut(self.cells.0 * 3))
        {
            let skip = span.first.saturating_sub(block.first_row());
            let drop = block.first_row().saturating_sub(span.first);
            for (row, &wy) in block.rows().skip(skip).zip(span.weights.iter().skip(drop)) {
                column_sums(row, &self.columns, &mut sums);
                for (total, sum) in target.iter_mut().zip(&sums) {
                    *total += sum * wy;
                }
            }
        }
        Ok(())
    }
}

fn column_sums(row: &[u8], columns: &[Span], sums: &mut [u64]) {
    let pixels = row.as_chunks::<3>().0;
    for (sum, span) in sums.as_chunks_mut::<3>().0.iter_mut().zip(columns) {
        let mut acc = [0u64; 3];
        for (pixel, &wx) in pixels.iter().skip(span.first).zip(&span.weights) {
            for (a, &level) in acc.iter_mut().zip(pixel) {
                *a += u64::from(level) * wx;
            }
        }
        *sum = acc;
    }
}

impl Exact {
    fn new(stored: Stored) -> Result<Self, Refusal> {
        let bytes = stored
            .width
            .checked_mul(stored.height)
            .and_then(|pixels| pixels.checked_mul(3))
            .ok_or_else(|| fault("the image area overflows"))?;
        Ok(Self {
            stored,
            rgb: vec![0; bytes],
        })
    }

    fn finish(self, orientation: Orientation) -> Result<Grid, Refusal> {
        let stored = (self.stored.width, self.stored.height);
        let (width, height) = orientation.displayed_size(stored);
        let mut rgba = vec![255u8; width * height * 4];
        for (index, pixel) in rgba.as_chunks_mut::<4>().0.iter_mut().enumerate() {
            let (x, y) = orientation
                .stored_position((index % width, index / width), stored)
                .ok_or_else(|| fault("an upright pixel"))?;
            let at = (y * self.stored.width + x) * 3;
            let levels = self
                .rgb
                .get(at..at + 3)
                .ok_or_else(|| fault("a stored pixel"))?;
            for (level, &stored_level) in pixel.iter_mut().zip(levels) {
                *level = stored_level;
            }
        }
        Ok(Grid {
            width,
            height,
            rgba,
        })
    }
}

impl Rows for Exact {
    fn add_rows(&mut self, block: RowBlock<'_>) -> Result<(), Refusal> {
        for (target, row) in self
            .rgb
            .chunks_exact_mut(self.stored.width * 3)
            .skip(block.first_row())
            .zip(block.rows())
        {
            for (level, &decoded) in target.iter_mut().zip(row) {
                *level = decoded;
            }
        }
        Ok(())
    }
}

impl Sampler {
    pub(crate) fn new(source: (usize, usize), cells: (usize, usize)) -> Result<Self, Refusal> {
        if source == cells {
            let (width, height) = source;
            Exact::new(Stored { width, height }).map(Self::Exact)
        } else {
            Accumulator::new(source, cells).map(Self::Averaged)
        }
    }

    pub(crate) fn finish(self, orientation: Orientation) -> Result<Grid, Refusal> {
        match self {
            Self::Exact(exact) => exact.finish(orientation),
            Self::Averaged(accumulator) => accumulator.finish(orientation),
        }
    }
}

impl Rows for Sampler {
    fn add_rows(&mut self, block: RowBlock<'_>) -> Result<(), Refusal> {
        match self {
            Self::Exact(exact) => exact.add_rows(block),
            Self::Averaged(accumulator) => accumulator.add_rows(block),
        }
    }
}

#[derive(Debug)]
pub(crate) struct GridWithNative {
    grid: Sampler,
    native: Exact,
}

impl GridWithNative {
    pub(crate) fn new(source: (usize, usize), cells: (usize, usize)) -> Result<Self, Refusal> {
        let (width, height) = source;
        Ok(Self {
            grid: Sampler::new(source, cells)?,
            native: Exact::new(Stored { width, height })?,
        })
    }

    pub(crate) fn finish(self, orientation: Orientation) -> Result<(Grid, Grid), Refusal> {
        let native = self.native.finish(orientation)?;
        Ok((self.grid.finish(orientation)?, native))
    }
}

impl Rows for GridWithNative {
    fn add_rows(&mut self, block: RowBlock<'_>) -> Result<(), Refusal> {
        self.grid.add_rows(block)?;
        self.native.add_rows(block)
    }
}

const DIGITS: [[u8; 5]; 10] = [
    [7, 5, 5, 5, 7],
    [2, 6, 2, 2, 7],
    [7, 1, 7, 4, 7],
    [7, 1, 7, 1, 7],
    [5, 5, 7, 1, 1],
    [7, 4, 7, 1, 7],
    [7, 4, 7, 5, 7],
    [7, 1, 2, 2, 2],
    [7, 5, 7, 5, 7],
    [7, 5, 7, 1, 7],
];

fn number(
    rows: &mut [u8],
    stride: usize,
    x: usize,
    side: usize,
    index: usize,
) -> Result<(), Refusal> {
    let scale = (side / 63).clamp(1, 5);
    let label = index.to_string();
    let width = (4 * label.len() + 1) * scale;
    for (y, row) in rows.chunks_exact_mut(stride).take(7 * scale).enumerate() {
        let badge = row
            .get_mut(x..x + width * 4)
            .ok_or_else(|| fault("the cell number"))?;
        badge.fill(0);
        let Some(line) = (y / scale).checked_sub(1) else {
            continue;
        };
        for (i, digit) in label.bytes().enumerate() {
            let bitmap = DIGITS
                .get(usize::from(digit - b'0'))
                .ok_or_else(|| fault("a digit"))?;
            let Some(bits) = bitmap.get(line) else {
                continue;
            };
            for (bit, block) in badge
                .chunks_exact_mut(4 * scale)
                .skip(1 + 4 * i)
                .take(3)
                .enumerate()
            {
                if bits & (4 >> bit) != 0 {
                    block.fill(255);
                }
            }
        }
    }
    Ok(())
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Sheet {
    max_pixels: u64,
    columns: NonZeroUsize,
    side: NonZeroUsize,
    cells: Vec<Option<Cells>>,
    pub(crate) quality: u8,
    pub(crate) max_bytes: usize,
}

impl Sheet {
    pub(crate) fn compose(&self, mut input: &[u8]) -> Result<Pixels, Refusal> {
        let columns = self.columns.get();
        let side = self.side.get();
        let invalid = || Refusal::because("Invalid sheet dimensions.");
        let pitch = side.checked_add(1).ok_or_else(invalid)?;
        let extent = |count: usize| {
            count
                .checked_mul(pitch)
                .and_then(|n| n.checked_sub(1))
                .ok_or_else(invalid)
        };
        let rgba_capacity = (isize::MAX / 4).to_u64().ok_or_else(invalid)?;
        let Stored { width, height } = Stored {
            width: extent(columns)?,
            height: extent(self.cells.len().div_ceil(columns))?,
        }
        .admitted(self.max_pixels.min(rgba_capacity))?;
        let stride = width * 4;
        let mut data = vec![0; stride * height];
        for (y, row) in data.chunks_exact_mut(stride).enumerate() {
            if y % pitch == side {
                row.fill(128);
            } else {
                for pixel in row
                    .as_chunks_mut::<4>()
                    .0
                    .iter_mut()
                    .skip(side)
                    .step_by(pitch)
                {
                    pixel.fill(128);
                }
            }
        }
        for (i, cell) in self.cells.iter().enumerate() {
            let x = i % columns * pitch * 4;
            let y = i / columns * pitch;
            let rows = data
                .get_mut(y * stride..)
                .ok_or_else(|| fault("a sheet row"))?;
            if let Some(cell) = cell {
                let (w, h) = (cell.width.get(), cell.height.get());
                let left = x + side.checked_sub(w).ok_or_else(invalid)? / 2 * 4;
                let top = side.checked_sub(h).ok_or_else(invalid)? / 2;
                for row in rows.chunks_exact_mut(stride).skip(top).take(h) {
                    let (line, rest) = input
                        .split_at_checked(w * 4)
                        .ok_or_else(|| fault("a sheet input row"))?;
                    row.get_mut(left..left + w * 4)
                        .ok_or_else(|| fault("a sheet cell"))?
                        .copy_from_slice(line);
                    input = rest;
                }
            }
            number(rows, stride, x, side, i + 1)?;
        }
        if !input.is_empty() {
            return Err(fault("extra sheet input"));
        }
        Ok(Pixels {
            width,
            height,
            layout: Layout::Rgba,
            data,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn compose_refuses_a_canvas_larger_than_the_allocation_or_request_limit()
    -> Result<(), serde_json::Error> {
        let oversized = if usize::BITS == 32 {
            24_000
        } else {
            1_600_000_000
        };
        for (side, max_pixels) in [(63, 3968), (oversized, u64::MAX)] {
            let request = serde_json::from_value(serde_json::json!({
                "compose": {"max_pixels":max_pixels,"columns":1,"side":side,"cells":[null],"quality":95,"max_bytes":1}
            }))?;
            let result: serde_json::Value = serde_json::from_slice(&crate::reply(&[], &request)?)?;
            assert_eq!(
                serde_json::json!({"too_many_pixels":{"width":side,"height":side}}),
                result
            );
        }
        Ok(())
    }

    #[test]
    fn compose_refuses_an_extra_pixel_sent_for_a_blank_cell() -> Result<(), serde_json::Error> {
        let request = serde_json::from_value(serde_json::json!({
            "compose": {"max_pixels":16129,"columns":2,"side":63,
                "cells":[{"width":1,"height":1},null,{"width":1,"height":1}],"quality":95,"max_bytes":1}
        }))?;
        let result: serde_json::Value =
            serde_json::from_slice(&crate::reply(&[255; 12], &request)?)?;
        assert_eq!(
            Some("The decoder lost its place: extra sheet input."),
            result
                .pointer("/unmeasurable/reason")
                .and_then(serde_json::Value::as_str)
        );
        Ok(())
    }

    #[test]
    fn compose_refuses_an_empty_sheet_or_a_frame_larger_than_its_cell()
    -> Result<(), serde_json::Error> {
        for cells in [
            serde_json::json!([]),
            serde_json::json!([{"width":64,"height":32}]),
            serde_json::json!([{"width":32,"height":64}]),
        ] {
            let request = serde_json::from_value(serde_json::json!({
                "compose": {"max_pixels":3969,"columns":1,"side":63,"cells":cells,"quality":95,"max_bytes":10000}
            }))?;
            let result: serde_json::Value = serde_json::from_slice(&crate::reply(&[], &request)?)?;
            assert_eq!(
                Some("Invalid sheet dimensions."),
                result
                    .pointer("/unmeasurable/reason")
                    .and_then(serde_json::Value::as_str)
            );
        }
        Ok(())
    }

    #[test]
    fn compose_draws_the_tenth_number_at_double_scale_on_the_photo()
    -> Result<(), Box<dyn std::error::Error>> {
        let sheet: Sheet = serde_json::from_value(serde_json::json!({
            "max_pixels":192_660,"columns":4,"side":126,"quality":95,"max_bytes":100_000,
            "cells":[null,null,null,null,null,null,null,null,null,{"width":126,"height":126}]
        }))?;
        let frame = sheet
            .compose(&[96, 96, 96, 255].repeat(126 * 126))
            .map_err(|err| format!("{err:?}"))?;
        assert_eq!((507, 380), (frame.width, frame.height));
        let rows = frame.data.chunks_exact(frame.width * 4).skip(254);
        let expected = [
            "..................-",
            "..................-",
            "....##....######..-",
            "....##....######..-",
            "..####....##..##..-",
            "..####....##..##..-",
            "....##....##..##..-",
            "....##....##..##..-",
            "....##....##..##..-",
            "....##....##..##..-",
            "..######..######..-",
            "..######..######..-",
            "..................-",
            "..................-",
            "-------------------",
        ];
        let actual: Vec<String> = rows
            .take(15)
            .map(|row| {
                row.as_chunks::<4>()
                    .0
                    .iter()
                    .skip(127)
                    .take(19)
                    .map(|[r, ..]| match r {
                        0 => '.',
                        255 => '#',
                        96 => '-',
                        _ => '?',
                    })
                    .collect()
            })
            .collect();
        assert_eq!(expected.as_slice(), actual.as_slice());
        Ok(())
    }

    #[test]
    fn compose_numbers_even_blank_cells_and_centres_the_frames()
    -> Result<(), Box<dyn std::error::Error>> {
        let cells = serde_json::json!([{"width":63,"height":31},null,{"width":31,"height":63}]);
        let input = [
            [170, 170, 170, 255].repeat(63 * 31),
            [90, 90, 90, 255].repeat(31 * 63),
        ]
        .concat();
        let compose = |limit| {
            let request = serde_json::from_value(serde_json::json!({
                "compose": {"max_pixels":16129,"columns":2,"side":63,"cells":cells,"quality":95,"max_bytes":limit}
            }))?;
            crate::reply(&input, &request)
        };
        let bytes = compose(100_000)?;
        let mut parts = bytes.splitn(2, |byte| *byte == b'\n');
        let header: serde_json::Value = serde_json::from_slice(parts.next().ok_or("no reply")?)?;
        assert_eq!(
            Some(95),
            header
                .pointer("/encoded/crops/0/fitted/quality")
                .and_then(serde_json::Value::as_u64)
        );
        let mut decoder = jpeg_decoder::Decoder::new(parts.next().ok_or("no JPEG")?);
        let pixels = decoder.decode()?;
        let info = decoder.info().ok_or("no frame")?;
        assert_eq!((127, 127), (info.width, info.height));
        for (x, y, level) in [
            (0, 30, 170),
            (62, 30, 170),
            (31, 15, 0),
            (31, 16, 170),
            (31, 46, 170),
            (31, 47, 0),
            (63, 30, 128),
            (32, 63, 128),
            (96, 32, 0),
            (15, 94, 0),
            (16, 94, 90),
            (46, 94, 90),
            (47, 94, 0),
            (32, 126, 90),
            (1, 1, 0),
            (2, 1, 255),
            (65, 1, 255),
            (65, 2, 0),
            (67, 2, 255),
            (65, 4, 255),
            (67, 4, 0),
            (3, 68, 255),
            (65, 65, 0),
            (96, 96, 0),
        ] {
            let actual = pixels.get((y * 127 + x) * 3).ok_or("no pixel")?;
            assert!(
                actual.abs_diff(level) <= 12,
                "at {x},{y} expected {level}, got {actual}"
            );
        }
        let limited: serde_json::Value = serde_json::from_slice(&compose(1)?)?;
        assert_eq!(
            Some(30),
            limited
                .pointer("/encoded/crops/0/too_large/quality")
                .and_then(serde_json::Value::as_u64)
        );
        Ok(())
    }

    fn pixel(n: u8) -> [u8; 3] {
        [n, n + 10, n + 20]
    }

    #[test]
    fn a_grid_of_the_upright_size_is_the_decoded_pixels_turned_upright() {
        let stored = Stored {
            width: 3,
            height: 2,
        };
        let rgb: Vec<u8> = (1..=6).flat_map(pixel).collect();
        let expected: [(Orientation, (usize, usize), [u8; 6]); 8] = [
            (Orientation::Normal, (3, 2), [1, 2, 3, 4, 5, 6]),
            (
                Orientation::MirroredHorizontally,
                (3, 2),
                [3, 2, 1, 6, 5, 4],
            ),
            (Orientation::Rotated180, (3, 2), [6, 5, 4, 3, 2, 1]),
            (Orientation::MirroredVertically, (3, 2), [4, 5, 6, 1, 2, 3]),
            (Orientation::Transposed, (2, 3), [1, 4, 2, 5, 3, 6]),
            (Orientation::RotatedRight, (2, 3), [4, 1, 5, 2, 6, 3]),
            (Orientation::Transversed, (2, 3), [6, 3, 5, 2, 4, 1]),
            (Orientation::RotatedLeft, (2, 3), [3, 6, 2, 5, 1, 4]),
        ];
        for (tag, (orientation, size, order)) in (1u8..=8).zip(expected) {
            let tiff = [
                b"MM\0\x2a\0\0\0\x08\0\x01\x01\x12\0\x03\0\0\0\x01\0".as_slice(),
                &[tag, 0, 0, 0, 0, 0, 0],
            ]
            .concat();
            let parsed = crate::exif::read_exif(Some(&tiff)).orientation;
            assert_eq!(orientation, parsed, "EXIF orientation {tag}");
            let grid = Sampler::new((3, 2), (3, 2))
                .and_then(|mut sampler| {
                    for (first_row, row) in rgb.as_chunks::<9>().0.iter().enumerate() {
                        sampler.add_rows(RowBlock::new(stored, first_row, row)?)?;
                    }
                    sampler.finish(parsed)
                })
                .map(|grid| (grid.width, grid.height, grid.rgba));
            let rgba: Vec<u8> = order
                .into_iter()
                .flat_map(|n| [pixel(n), [255; 3]].concat().into_iter().take(4))
                .collect();
            assert_eq!(
                Ok((size.0, size.1, rgba)),
                grid.map_err(|refusal| format!("{refusal:?}")),
                "{orientation:?}"
            );
        }
    }
}
