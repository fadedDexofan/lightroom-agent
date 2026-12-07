use std::num::NonZeroU32;

use serde::Deserialize;

use crate::grid::{Degenerate, Grid};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
pub(crate) enum Orientation {
    #[serde(rename = "AB")]
    Normal,
    #[serde(rename = "BA")]
    MirroredHorizontally,
    #[serde(rename = "CD")]
    Rotated180,
    #[serde(rename = "DC")]
    MirroredVertically,
    #[serde(rename = "CB")]
    Transposed,
    #[serde(rename = "BC")]
    RotatedRight,
    #[serde(rename = "AD")]
    Transversed,
    #[serde(rename = "DA")]
    RotatedLeft,
}

impl Orientation {
    pub(crate) fn apply<T: Copy>(self, stored: Grid<T>) -> Result<Grid<T>, Degenerate> {
        if self == Self::Normal {
            return Ok(stored);
        }
        let (w, h) = (stored.width(), stored.height());
        let swaps = matches!(
            self,
            Self::Transposed | Self::RotatedRight | Self::Transversed | Self::RotatedLeft
        );
        let (shown_w, shown_h) = if swaps { (h, w) } else { (w, h) };
        let source = |x: u32, y: u32| match self {
            Self::Normal => (x, y),
            Self::MirroredHorizontally => (w - 1 - x, y),
            Self::Rotated180 => (w - 1 - x, h - 1 - y),
            Self::MirroredVertically => (x, h - 1 - y),
            Self::Transposed => (y, x),
            Self::RotatedRight => (y, h - 1 - x),
            Self::Transversed => (w - 1 - y, h - 1 - x),
            Self::RotatedLeft => (w - 1 - y, x),
        };
        let cells = (0..shown_h)
            .flat_map(|y| (0..shown_w).map(move |x| (x, y)))
            .map(|(x, y)| {
                let (sx, sy) = source(x, y);
                stored.at(sx, sy).ok_or(Degenerate::OutOfRange)
            })
            .collect::<Result<Vec<T>, _>>()?;
        Grid::new(
            NonZeroU32::new(shown_w).ok_or(Degenerate::Empty)?,
            NonZeroU32::new(shown_h).ok_or(Degenerate::Empty)?,
            cells,
        )
    }
}
