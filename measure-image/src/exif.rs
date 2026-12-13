use std::collections::HashMap;

use image_orientation::Orientation;

use crate::bytes::{Order, offset, slice, u16_at, u32_at};

const ORIENTATION: u16 = 0x0112;
const EXIF_IFD: u16 = 0x8769;
const COLOR_SPACE: u16 = 0xa001;
const INTEROP_IFD: u16 = 0xa005;
const INTEROP_INDEX: u16 = 0x0001;
const UNCALIBRATED: u16 = 0xffff;

fn orientation_of(value: u16) -> Orientation {
    match value {
        2 => Orientation::MirroredHorizontally,
        3 => Orientation::Rotated180,
        4 => Orientation::MirroredVertically,
        5 => Orientation::Transposed,
        6 => Orientation::RotatedRight,
        7 => Orientation::Transversed,
        8 => Orientation::RotatedLeft,
        _ => Orientation::Normal,
    }
}

#[derive(Debug, Clone, Copy)]
pub(crate) struct ExifFacts {
    pub(crate) orientation: Orientation,
    pub(crate) adobe_rgb: bool,
}

struct Tiff<'a> {
    bytes: &'a [u8],
    order: Order,
}

impl Tiff<'_> {
    fn u16_at(&self, at: usize) -> Option<u16> {
        u16_at(self.bytes, at, self.order)
    }

    fn u32_at(&self, at: usize) -> Option<u32> {
        u32_at(self.bytes, at, self.order)
    }

    fn value_u16(&self, entry: usize) -> Option<u16> {
        self.u16_at(entry.checked_add(8)?)
    }

    fn entries(&self, ifd: Option<usize>) -> HashMap<u16, usize> {
        let Some((ifd, count)) = ifd
            .filter(|&ifd| ifd >= 8)
            .and_then(|ifd| Some((ifd, self.u16_at(ifd)?)))
        else {
            return HashMap::new();
        };
        let entry_at = |index: usize| {
            index
                .checked_mul(12)?
                .checked_add(2)?
                .checked_add(ifd)
                .filter(|&entry| slice(self.bytes, entry, 12).is_some())
        };
        (0..usize::from(count))
            .map_while(entry_at)
            .filter_map(|entry| self.u16_at(entry).map(|tag| (tag, entry)))
            .collect()
    }

    fn ifd_at(&self, entry: Option<&usize>) -> Option<usize> {
        entry
            .and_then(|&entry| self.u32_at(entry.checked_add(8)?))
            .and_then(offset)
    }
}

pub(crate) fn read_exif(tiff: Option<&[u8]>) -> ExifFacts {
    let none = ExifFacts {
        orientation: Orientation::Normal,
        adobe_rgb: false,
    };
    let Some(bytes) = tiff.filter(|bytes| bytes.len() >= 8) else {
        return none;
    };
    let order = match bytes.get(0..2) {
        Some(b"II") => Order::Little,
        Some(b"MM") => Order::Big,
        _ => return none,
    };
    let tiff = Tiff { bytes, order };
    let ifd0 = tiff.entries(tiff.u32_at(4).and_then(offset));
    let orientation = ifd0
        .get(&ORIENTATION)
        .and_then(|&entry| tiff.value_u16(entry))
        .map_or(Orientation::Normal, orientation_of);
    let exif = tiff.entries(tiff.ifd_at(ifd0.get(&EXIF_IFD)));
    let interop = tiff.entries(tiff.ifd_at(exif.get(&INTEROP_IFD)));
    let uncalibrated = exif
        .get(&COLOR_SPACE)
        .and_then(|&entry| tiff.value_u16(entry))
        .is_some_and(|value| value == UNCALIBRATED);
    let r03 = interop
        .get(&INTEROP_INDEX)
        .and_then(|&entry| slice(bytes, entry.checked_add(8)?, 3))
        .is_some_and(|index| index == b"R03");
    ExifFacts {
        orientation,
        adobe_rgb: uncalibrated && r03,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tiff(ifd0: u32, entries: &[(u16, u16, u32, u32)]) -> Vec<u8> {
        let mut bytes = b"MM\0\x2a".to_vec();
        bytes.extend(ifd0.to_be_bytes());
        append_ifd(&mut bytes, entries);
        bytes
    }

    fn append_ifd(bytes: &mut Vec<u8>, entries: &[(u16, u16, u32, u32)]) {
        bytes.extend(
            u16::try_from(entries.len())
                .unwrap_or_default()
                .to_be_bytes(),
        );
        for &(tag, kind, count, value) in entries {
            bytes.extend(tag.to_be_bytes());
            bytes.extend(kind.to_be_bytes());
            bytes.extend(count.to_be_bytes());
            bytes.extend(value.to_be_bytes());
        }
        bytes.extend([0; 4]);
    }

    #[test]
    fn ignores_an_ifd_offset_at_the_end_of_the_address_space() {
        let facts = read_exif(Some(&tiff(u32::MAX, &[])));
        assert_eq!(
            (facts.orientation, facts.adobe_rgb),
            (Orientation::Normal, false)
        );
    }

    #[test]
    fn keeps_the_orientation_beside_an_exif_pointer_past_the_address_space() {
        let entries = [(ORIENTATION, 3, 1, 6 << 16), (EXIF_IFD, 4, 1, u32::MAX)];
        let facts = read_exif(Some(&tiff(8, &entries)));
        assert_eq!(
            (facts.orientation, facts.adobe_rgb),
            (Orientation::RotatedRight, false)
        );
    }

    #[test]
    fn adobe_rgb_requires_both_uncalibrated_colour_and_r03_in_the_interop_ifd() {
        for (space, index, adobe) in [
            (0xffff, b"R03\0", true),
            (1, b"R03\0", false),
            (0xffff, b"R98\0", false),
        ] {
            let mut bytes = tiff(8, &[(0x8769, 4, 1, 26)]);
            append_ifd(
                &mut bytes,
                &[(0xa001, 3, 1, space << 16), (0xa005, 4, 1, 56)],
            );
            append_ifd(&mut bytes, &[(1, 2, 4, u32::from_be_bytes(*index))]);
            assert_eq!(
                adobe,
                read_exif(Some(&bytes)).adobe_rgb,
                "{space}, {index:?}"
            );
        }
    }
}
