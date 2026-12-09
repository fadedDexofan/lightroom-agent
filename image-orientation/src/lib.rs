use num_traits::{CheckedSub, One};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Orientation {
    Normal,
    MirroredHorizontally,
    Rotated180,
    MirroredVertically,
    Transposed,
    RotatedRight,
    Transversed,
    RotatedLeft,
}

impl Orientation {
    pub const ALL: [Self; 8] = [
        Self::Normal,
        Self::MirroredHorizontally,
        Self::Rotated180,
        Self::MirroredVertically,
        Self::Transposed,
        Self::RotatedRight,
        Self::Transversed,
        Self::RotatedLeft,
    ];

    #[must_use]
    pub fn swaps_sides(self) -> bool {
        match self {
            Self::Normal
            | Self::MirroredHorizontally
            | Self::Rotated180
            | Self::MirroredVertically => false,
            Self::Transposed | Self::RotatedRight | Self::Transversed | Self::RotatedLeft => true,
        }
    }

    #[must_use]
    pub fn displayed_size<T>(self, stored: (T, T)) -> (T, T) {
        self.other_frame(stored)
    }

    #[must_use]
    pub fn stored_size<T>(self, displayed: (T, T)) -> (T, T) {
        self.other_frame(displayed)
    }

    fn other_frame<T>(self, (width, height): (T, T)) -> (T, T) {
        if self.swaps_sides() {
            (height, width)
        } else {
            (width, height)
        }
    }

    #[must_use]
    pub fn stored_position<T: Copy + CheckedSub + One>(
        self,
        (x, y): (T, T),
        (stored_width, stored_height): (T, T),
    ) -> Option<(T, T)> {
        let last_x = stored_width.checked_sub(&T::one())?;
        let last_y = stored_height.checked_sub(&T::one())?;
        Some(match self {
            Self::Normal => (x, y),
            Self::MirroredHorizontally => (last_x.checked_sub(&x)?, y),
            Self::Rotated180 => (last_x.checked_sub(&x)?, last_y.checked_sub(&y)?),
            Self::MirroredVertically => (x, last_y.checked_sub(&y)?),
            Self::Transposed => (y, x),
            Self::RotatedRight => (y, last_y.checked_sub(&x)?),
            Self::Transversed => (last_x.checked_sub(&y)?, last_y.checked_sub(&x)?),
            Self::RotatedLeft => (last_x.checked_sub(&y)?, x),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn displayed(orientation: Orientation, stored: &[u8], size: (usize, usize)) -> Option<Vec<u8>> {
        let (width, height) = orientation.displayed_size(size);
        (0..height)
            .flat_map(|y| (0..width).map(move |x| (x, y)))
            .map(|position| {
                let (x, y) = orientation.stored_position(position, size)?;
                stored.get(y * size.0 + x).copied()
            })
            .collect()
    }

    #[test]
    fn shows_a_stored_frame_in_each_orientation() {
        let stored = [1, 2, 3, 4, 5, 6];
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
        for (orientation, size, cells) in expected {
            assert_eq!(orientation.displayed_size((3, 2)), size, "{orientation:?}");
            assert_eq!(orientation.stored_size(size), (3, 2), "{orientation:?}");
            assert_eq!(
                displayed(orientation, &stored, (3, 2)),
                Some(cells.to_vec()),
                "{orientation:?}"
            );
        }
    }

    #[test]
    fn finds_no_position_in_an_empty_frame_or_past_its_edge() {
        for orientation in Orientation::ALL {
            assert_eq!(
                orientation.stored_position((0u32, 0), (0, 4)),
                None,
                "{orientation:?}"
            );
        }
        assert_eq!(
            Orientation::Rotated180.stored_position((3u32, 0), (3, 2)),
            None
        );
        assert_eq!(
            Orientation::RotatedRight.stored_position((0u32, 2), (3, 2)),
            Some((2, 1))
        );
    }
}
