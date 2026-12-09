use image_orientation::Orientation as Geometry;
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
    pub(crate) fn geometry(self) -> Geometry {
        match self {
            Self::Normal => Geometry::Normal,
            Self::MirroredHorizontally => Geometry::MirroredHorizontally,
            Self::Rotated180 => Geometry::Rotated180,
            Self::MirroredVertically => Geometry::MirroredVertically,
            Self::Transposed => Geometry::Transposed,
            Self::RotatedRight => Geometry::RotatedRight,
            Self::Transversed => Geometry::Transversed,
            Self::RotatedLeft => Geometry::RotatedLeft,
        }
    }

    pub(crate) fn apply<T: Copy>(self, stored: Grid<T>) -> Result<Grid<T>, Degenerate> {
        let geometry = self.geometry();
        if geometry == Geometry::Normal {
            return Ok(stored);
        }
        let size = stored.size();
        let stored_size = (size.0.get(), size.1.get());
        let (shown_width, shown_height) = geometry.displayed_size(size);
        let cells = (0..shown_height.get())
            .flat_map(|y| (0..shown_width.get()).map(move |x| (x, y)))
            .map(|position| {
                geometry
                    .stored_position(position, stored_size)
                    .and_then(|(x, y)| stored.at(x, y))
                    .ok_or(Degenerate::OutOfRange)
            })
            .collect::<Result<Vec<T>, _>>()?;
        Grid::new(shown_width, shown_height, cells)
    }
}
