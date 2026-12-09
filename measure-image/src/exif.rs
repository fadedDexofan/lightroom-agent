use std::collections::HashMap;

use crate::bytes::offset;

const ORIENTATION: u16 = 0x0112;
const EXIF_IFD: u16 = 0x8769;
const COLOR_SPACE: u16 = 0xa001;
const INTEROP_IFD: u16 = 0xa005;
const INTEROP_INDEX: u16 = 0x0001;
const UNCALIBRATED: u16 = 0xffff;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Orientation {
    Upright,
    MirroredAcross,
    Turned180,
    MirroredUpDown,
    Transposed,
    Turned90,
    Transversed,
    Turned270,
}

impl Orientation {
    fn of(value: u16) -> Option<Self> {
        Some(match value {
            1 => Self::Upright,
            2 => Self::MirroredAcross,
            3 => Self::Turned180,
            4 => Self::MirroredUpDown,
            5 => Self::Transposed,
            6 => Self::Turned90,
            7 => Self::Transversed,
            8 => Self::Turned270,
            _ => return None,
        })
    }

    pub(crate) fn swaps_sides(self) -> bool {
        match self {
            Self::Upright | Self::MirroredAcross | Self::Turned180 | Self::MirroredUpDown => false,
            Self::Transposed | Self::Turned90 | Self::Transversed | Self::Turned270 => true,
        }
    }

    pub(crate) fn stored_of(
        self,
        (x, y): (usize, usize),
        (stored_width, stored_height): (usize, usize),
    ) -> Option<(usize, usize)> {
        let last_x = stored_width.checked_sub(1)?;
        let last_y = stored_height.checked_sub(1)?;
        Some(match self {
            Self::Upright => (x, y),
            Self::MirroredAcross => (last_x.checked_sub(x)?, y),
            Self::Turned180 => (last_x.checked_sub(x)?, last_y.checked_sub(y)?),
            Self::MirroredUpDown => (x, last_y.checked_sub(y)?),
            Self::Transposed => (y, x),
            Self::Turned90 => (y, last_y.checked_sub(x)?),
            Self::Transversed => (last_x.checked_sub(y)?, last_y.checked_sub(x)?),
            Self::Turned270 => (last_x.checked_sub(y)?, x),
        })
    }
}

#[derive(Debug, Clone, Copy)]
pub(crate) struct ExifFacts {
    pub(crate) orientation: Orientation,
    pub(crate) adobe_rgb: bool,
}

struct Tiff<'a> {
    bytes: &'a [u8],
    little: bool,
}

impl Tiff<'_> {
    fn u16_at(&self, at: usize) -> Option<u16> {
        let pair: [u8; 2] = self.bytes.get(at..at + 2)?.try_into().ok()?;
        Some(if self.little {
            u16::from_le_bytes(pair)
        } else {
            u16::from_be_bytes(pair)
        })
    }

    fn u32_at(&self, at: usize) -> Option<u32> {
        let quad: [u8; 4] = self.bytes.get(at..at + 4)?.try_into().ok()?;
        Some(if self.little {
            u32::from_le_bytes(quad)
        } else {
            u32::from_be_bytes(quad)
        })
    }

    fn entries(&self, ifd: Option<usize>) -> HashMap<u16, usize> {
        let Some(ifd) = ifd.filter(|&ifd| ifd >= 8 && ifd + 2 <= self.bytes.len()) else {
            return HashMap::new();
        };
        let count = self.u16_at(ifd).unwrap_or(0);
        (0..usize::from(count))
            .map(|index| ifd + 2 + index * 12)
            .take_while(|entry| entry + 12 <= self.bytes.len())
            .filter_map(|entry| self.u16_at(entry).map(|tag| (tag, entry)))
            .collect()
    }

    fn ifd_at(&self, entry: Option<&usize>) -> Option<usize> {
        entry
            .and_then(|&entry| self.u32_at(entry + 8))
            .and_then(offset)
    }
}

pub(crate) fn read_exif(tiff: Option<&[u8]>) -> ExifFacts {
    let none = ExifFacts {
        orientation: Orientation::Upright,
        adobe_rgb: false,
    };
    let Some(bytes) = tiff.filter(|bytes| bytes.len() >= 8) else {
        return none;
    };
    let little = match bytes.get(0..2) {
        Some(b"II") => true,
        Some(b"MM") => false,
        _ => return none,
    };
    let tiff = Tiff { bytes, little };
    let ifd0 = tiff.entries(tiff.u32_at(4).and_then(offset));
    let orientation = ifd0
        .get(&ORIENTATION)
        .and_then(|&entry| tiff.u16_at(entry + 8))
        .and_then(Orientation::of)
        .unwrap_or(Orientation::Upright);
    let exif = tiff.entries(tiff.ifd_at(ifd0.get(&EXIF_IFD)));
    let interop = tiff.entries(tiff.ifd_at(exif.get(&INTEROP_IFD)));
    let uncalibrated = exif
        .get(&COLOR_SPACE)
        .and_then(|&entry| tiff.u16_at(entry + 8))
        .is_some_and(|value| value == UNCALIBRATED);
    let r03 = interop
        .get(&INTEROP_INDEX)
        .and_then(|&entry| bytes.get(entry + 8..entry + 11))
        .is_some_and(|index| index == b"R03");
    ExifFacts {
        orientation,
        adobe_rgb: uncalibrated && r03,
    }
}
