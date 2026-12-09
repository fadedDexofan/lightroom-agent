use num_traits::ToPrimitive;

use crate::refusal::Refusal;
use crate::source::{RowBlock, Rows};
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
    let scale = f64::from(u32::try_from(edge).ok()?) / f64::from(u32::try_from(long_edge).ok()?);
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
