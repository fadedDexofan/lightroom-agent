use num_traits::ToPrimitive;

use crate::exif::Orientation;
use crate::refusal::Refusal;
use crate::source::Rows;

#[derive(Debug)]
struct Spans {
    first: Vec<usize>,
    offset: Vec<usize>,
    weight: Vec<u64>,
}

impl Spans {
    fn new(size: usize, cells: usize) -> Option<Self> {
        let (size64, cells64) = (u64::try_from(size).ok()?, u64::try_from(cells).ok()?);
        let mut first = Vec::with_capacity(cells);
        let mut offset = Vec::with_capacity(cells + 1);
        let mut weight = Vec::new();
        for cell in 0..cells64 {
            let (low, high) = (cell * size64, (cell + 1) * size64);
            let start = low / cells64;
            first.push(usize::try_from(start).ok()?);
            offset.push(weight.len());
            for source in start..high.div_ceil(cells64) {
                weight.push(((source + 1) * cells64).min(high) - (source * cells64).max(low));
            }
        }
        offset.push(weight.len());
        Some(Self {
            first,
            offset,
            weight,
        })
    }

    fn of(&self, cell: usize) -> Option<(usize, &[u64])> {
        let range = *self.offset.get(cell)?..*self.offset.get(cell + 1)?;
        Some((*self.first.get(cell)?, self.weight.get(range)?))
    }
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
    source_width: usize,
    source_height: usize,
    cells: (usize, usize),
    columns: Spans,
    rows: Spans,
    totals: Vec<u64>,
}

fn fault(what: &str) -> Refusal {
    Refusal::because(format!("The decoder lost its place: {what}."))
}

impl Accumulator {
    pub(crate) fn new(source: (usize, usize), cells: (usize, usize)) -> Result<Self, Refusal> {
        let (source_width, source_height) = source;
        let columns =
            Spans::new(source_width, cells.0).ok_or_else(|| fault("the grid columns overflow"))?;
        let rows =
            Spans::new(source_height, cells.1).ok_or_else(|| fault("the grid rows overflow"))?;
        Ok(Self {
            source_width,
            source_height,
            cells,
            columns,
            rows,
            totals: vec![0; cells.0 * cells.1 * 3],
        })
    }

    fn upright_size(&self, orientation: Orientation) -> (usize, usize) {
        let (stored_width, stored_height) = self.cells;
        if orientation.swaps_sides() {
            (stored_height, stored_width)
        } else {
            (stored_width, stored_height)
        }
    }

    fn stored_totals(
        &self,
        orientation: Orientation,
        upright: (usize, usize),
    ) -> Result<&[u64], Refusal> {
        let (x, y) = orientation
            .stored_of(upright, self.cells)
            .ok_or_else(|| fault("an upright cell"))?;
        let at = (y * self.cells.0 + x) * 3;
        self.totals
            .get(at..at + 3)
            .ok_or_else(|| fault("a stored cell"))
    }

    fn area(&self) -> Result<u64, Refusal> {
        u64::try_from(self.source_width * self.source_height)
            .map_err(|_| fault("the image area overflows"))
    }

    pub(crate) fn sums(self, orientation: Orientation) -> Result<CellSums, Refusal> {
        let (width, height) = self.upright_size(orientation);
        let mut totals = Vec::with_capacity(width * height * 3);
        for index in 0..width * height {
            totals.extend_from_slice(
                self.stored_totals(orientation, (index % width, index / width))?,
            );
        }
        Ok(CellSums {
            width,
            height,
            area: self.area()?,
            totals,
        })
    }

    pub(crate) fn finish(self, orientation: Orientation) -> Result<Grid, Refusal> {
        let area = self.area()?;
        let (width, height) = self.upright_size(orientation);
        let mut rgba = vec![255u8; width * height * 4];
        for (index, pixel) in rgba.as_chunks_mut::<4>().0.iter_mut().enumerate() {
            let totals = self.stored_totals(orientation, (index % width, index / width))?;
            for (level, &total) in pixel.iter_mut().zip(totals) {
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
    fn add_rows(&mut self, first_row: usize, rgb: &[u8]) -> Result<(), Refusal> {
        let row_bytes = self.source_width * 3;
        if row_bytes == 0 || !rgb.len().is_multiple_of(row_bytes) {
            return Err(fault("a strip is not whole rows"));
        }
        let end = first_row + rgb.len() / row_bytes;
        if end > self.source_height {
            return Err(fault("a strip ends below the image"));
        }
        let mut sums = vec![0u64; self.cells.0 * 3];
        for y in 0..self.cells.1 {
            let (first, row_weights) = self.rows.of(y).ok_or_else(|| fault("a grid row"))?;
            if first >= end || first + row_weights.len() <= first_row {
                continue;
            }
            let target = self
                .totals
                .get_mut(y * self.cells.0 * 3..(y + 1) * self.cells.0 * 3)
                .ok_or_else(|| fault("the grid totals"))?;
            for (source_row, &wy) in (first..)
                .zip(row_weights)
                .filter(|(source_row, _)| (first_row..end).contains(source_row))
            {
                let local = source_row - first_row;
                let row = rgb
                    .get(local * row_bytes..(local + 1) * row_bytes)
                    .ok_or_else(|| fault("a source row"))?;
                column_sums(row, &self.columns, &mut sums)?;
                for (total, sum) in target.iter_mut().zip(&sums) {
                    *total += sum * wy;
                }
            }
        }
        Ok(())
    }
}

fn column_sums(row: &[u8], columns: &Spans, sums: &mut [u64]) -> Result<(), Refusal> {
    for (x, sum) in sums.as_chunks_mut::<3>().0.iter_mut().enumerate() {
        let (first, weights) = columns.of(x).ok_or_else(|| fault("a grid column"))?;
        let pixels = row
            .get(first * 3..(first + weights.len()) * 3)
            .ok_or_else(|| fault("a source column"))?;
        let mut acc = [0u64; 3];
        for (pixel, &wx) in pixels.as_chunks::<3>().0.iter().zip(weights) {
            for (a, &level) in acc.iter_mut().zip(pixel) {
                *a += u64::from(level) * wx;
            }
        }
        sum.copy_from_slice(&acc);
    }
    Ok(())
}
