use num_traits::ToPrimitive;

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

#[cfg(test)]
mod tests {
    use super::*;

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
