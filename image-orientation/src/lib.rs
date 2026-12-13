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
        let (x, y) = self.to_stored(
            (Some(x), Some(y)),
            |x| last_x.checked_sub(&x?),
            |y| last_y.checked_sub(&y?),
        );
        Some((x?, y?))
    }

    fn to_stored<T>(
        self,
        (x, y): (T, T),
        flip_x: impl FnOnce(T) -> T,
        flip_y: impl FnOnce(T) -> T,
    ) -> (T, T) {
        match self {
            Self::Normal => (x, y),
            Self::MirroredHorizontally => (flip_x(x), y),
            Self::Rotated180 => (flip_x(x), flip_y(y)),
            Self::MirroredVertically => (x, flip_y(y)),
            Self::Transposed => (y, x),
            Self::RotatedRight => (y, flip_y(x)),
            Self::Transversed => (flip_x(y), flip_y(x)),
            Self::RotatedLeft => (flip_x(y), x),
        }
    }

    fn stored_edge(self, point: (f64, f64), (width, height): (f64, f64)) -> (f64, f64) {
        self.to_stored(point, |x| width - x, |y| height - y)
    }

    #[must_use]
    pub fn stored_pixel_center(self, (x, y): (f64, f64), size: (f64, f64)) -> (f64, f64) {
        self.stored_edge((x + 0.5, y + 0.5), size)
    }

    #[must_use]
    pub fn stored_rectangle(
        self,
        [left, top, right, bottom]: [f64; 4],
        size: (f64, f64),
    ) -> [f64; 4] {
        let (x0, y0) = self.stored_edge((left, top), size);
        let (x1, y1) = self.stored_edge((right, bottom), size);
        [x0.min(x1), y0.min(y1), x0.max(x1), y0.max(y1)]
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn maps_pixel_centers_and_continuous_edges_in_both_directions() {
        use Orientation::{
            MirroredHorizontally, MirroredVertically, Normal, Rotated180, RotatedLeft,
            RotatedRight, Transposed, Transversed,
        };
        let size = (6960.0, 4640.0);
        let pixel = (123.0, 456.0);
        let rect = [100.25, 200.5, 300.75, 600.0];
        for (orientation, inverse, center, bounds) in [
            (
                Normal,
                Normal,
                (123.5, 456.5),
                [100.25, 200.5, 300.75, 600.0],
            ),
            (
                MirroredHorizontally,
                MirroredHorizontally,
                (6836.5, 456.5),
                [6659.25, 200.5, 6859.75, 600.0],
            ),
            (
                Rotated180,
                Rotated180,
                (6836.5, 4183.5),
                [6659.25, 4040.0, 6859.75, 4439.5],
            ),
            (
                MirroredVertically,
                MirroredVertically,
                (123.5, 4183.5),
                [100.25, 4040.0, 300.75, 4439.5],
            ),
            (
                Transposed,
                Transposed,
                (456.5, 123.5),
                [200.5, 100.25, 600.0, 300.75],
            ),
            (
                RotatedRight,
                RotatedLeft,
                (456.5, 4516.5),
                [200.5, 4339.25, 600.0, 4539.75],
            ),
            (
                Transversed,
                Transversed,
                (6503.5, 4516.5),
                [6360.0, 4339.25, 6759.5, 4539.75],
            ),
            (
                RotatedLeft,
                RotatedRight,
                (6503.5, 123.5),
                [6360.0, 100.25, 6759.5, 300.75],
            ),
        ] {
            let shown = orientation.displayed_size(size);
            let point = orientation.stored_pixel_center(pixel, size);
            let edges = orientation.stored_rectangle(rect, size);
            assert_eq!((center, bounds), (point, edges), "{orientation:?}");
            let back = inverse.stored_pixel_center((point.0 - 0.5, point.1 - 0.5), shown);
            assert_eq!(
                ((123.5, 456.5), rect),
                (back, inverse.stored_rectangle(edges, shown)),
                "{orientation:?}"
            );
        }
    }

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
