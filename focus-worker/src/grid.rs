use std::fmt;
use std::num::NonZeroU32;

use num_traits::ToPrimitive;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Degenerate {
    OutOfRange,
    Empty,
    CellCount { expected: usize, actual: usize },
}

impl fmt::Display for Degenerate {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::OutOfRange => write!(f, "a computed coordinate or size is outside its range"),
            Self::Empty => write!(f, "a region to measure is empty"),
            Self::CellCount { expected, actual } => {
                write!(
                    f,
                    "an image holds {actual} pixels where {expected} were expected"
                )
            }
        }
    }
}

impl std::error::Error for Degenerate {}

pub(crate) fn truncated(value: f64) -> Result<i64, Degenerate> {
    value.to_i64().ok_or(Degenerate::OutOfRange)
}

pub(crate) fn rounded_half_even(value: f64) -> Result<i64, Degenerate> {
    value
        .round_ties_even()
        .to_i64()
        .ok_or(Degenerate::OutOfRange)
}

pub(crate) fn index(value: i64) -> Result<usize, Degenerate> {
    usize::try_from(value).map_err(|_| Degenerate::OutOfRange)
}

pub(crate) fn extent(value: i64) -> Result<NonZeroU32, Degenerate> {
    u32::try_from(value)
        .ok()
        .and_then(NonZeroU32::new)
        .ok_or(Degenerate::Empty)
}

#[derive(Debug, Clone, PartialEq)]
pub(crate) struct Grid<T> {
    width: NonZeroU32,
    height: NonZeroU32,
    cells: Vec<T>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Region {
    x0: u32,
    y0: u32,
    width: NonZeroU32,
    height: NonZeroU32,
}

impl Region {
    pub(crate) fn clamped<T>(
        grid: &Grid<T>,
        x0: i64,
        y0: i64,
        x1: i64,
        y1: i64,
    ) -> Result<Self, Degenerate> {
        let clamp_x = |x: i64| x.clamp(0, i64::from(grid.width.get()));
        let clamp_y = |y: i64| y.clamp(0, i64::from(grid.height.get()));
        let (x0, x1, y0, y1) = (clamp_x(x0), clamp_x(x1), clamp_y(y0), clamp_y(y1));
        Ok(Self {
            x0: u32::try_from(x0).map_err(|_| Degenerate::OutOfRange)?,
            y0: u32::try_from(y0).map_err(|_| Degenerate::OutOfRange)?,
            width: extent(x1 - x0)?,
            height: extent(y1 - y0)?,
        })
    }
}

impl<T: Copy> Grid<T> {
    pub(crate) fn new(
        width: NonZeroU32,
        height: NonZeroU32,
        cells: Vec<T>,
    ) -> Result<Self, Degenerate> {
        let expected = width.get() as usize * height.get() as usize;
        if cells.len() == expected {
            Ok(Self {
                width,
                height,
                cells,
            })
        } else {
            Err(Degenerate::CellCount {
                expected,
                actual: cells.len(),
            })
        }
    }

    pub(crate) fn width(&self) -> u32 {
        self.width.get()
    }

    pub(crate) fn height(&self) -> u32 {
        self.height.get()
    }

    pub(crate) fn cells(&self) -> &[T] {
        &self.cells
    }

    pub(crate) fn at(&self, x: u32, y: u32) -> Option<T> {
        if x < self.width() && y < self.height() {
            self.cells
                .get(y as usize * self.width() as usize + x as usize)
                .copied()
        } else {
            None
        }
    }

    pub(crate) fn rows(&self) -> impl Iterator<Item = &[T]> {
        self.cells.chunks_exact(self.width() as usize)
    }

    pub(crate) fn crop(&self, region: Region) -> Result<Self, Degenerate> {
        let cells = self
            .rows()
            .skip(region.y0 as usize)
            .take(region.height.get() as usize)
            .flat_map(|row| {
                row.iter()
                    .skip(region.x0 as usize)
                    .take(region.width.get() as usize)
            })
            .copied()
            .collect();
        Self::new(region.width, region.height, cells)
    }

    pub(crate) fn map<U: Copy>(&self, f: impl Fn(T) -> U) -> Grid<U> {
        Grid {
            width: self.width,
            height: self.height,
            cells: self.cells.iter().copied().map(f).collect(),
        }
    }

    pub(crate) fn try_map<U: Copy, E>(&self, f: impl Fn(T) -> Result<U, E>) -> Result<Grid<U>, E> {
        Ok(Grid {
            width: self.width,
            height: self.height,
            cells: self
                .cells
                .iter()
                .copied()
                .map(f)
                .collect::<Result<_, _>>()?,
        })
    }

    pub(crate) fn reshaped<U: Copy>(&self, cells: Vec<U>) -> Result<Grid<U>, Degenerate> {
        Grid::new(self.width, self.height, cells)
    }

    pub(crate) fn zip<U: Copy>(&self, other: &Grid<U>) -> Result<Grid<(T, U)>, Degenerate> {
        if (self.width, self.height) == (other.width, other.height) {
            self.reshaped(
                self.cells
                    .iter()
                    .copied()
                    .zip(other.cells.iter().copied())
                    .collect(),
            )
        } else {
            Err(Degenerate::CellCount {
                expected: self.cells.len(),
                actual: other.cells.len(),
            })
        }
    }
}
