const STRIPS: usize = 16;

#[derive(Debug)]
pub(crate) struct Frame {
    pub(crate) width: usize,
    pub(crate) height: usize,
    pub(crate) components: u8,
    pub(crate) mcu_width: usize,
    pub(crate) mcu_height: usize,
    pub(crate) sof_at: usize,
}

#[derive(Debug)]
pub(crate) struct Scan {
    pub(crate) header: Vec<u8>,
    pub(crate) frame: Frame,
    pub(crate) restart: usize,
    pub(crate) entropy: usize,
}

fn intervals(file: &[u8], start: usize) -> Option<Vec<&[u8]>> {
    let mut found = Vec::new();
    let mut begin = start;
    for (marker_at, pair) in file.array_windows::<2>().enumerate().skip(start) {
        let [0xff, marker] = pair else { continue };
        match marker {
            0x00 | 0xff => {}
            0xd0..=0xd7 => {
                found.push(file.get(begin..marker_at)?);
                begin = marker_at + 2;
            }
            0xd9 => {
                found.push(file.get(begin..marker_at)?);
                return Some(found);
            }
            _ => return None,
        }
    }
    None
}

#[derive(Debug)]
pub(crate) struct Strip {
    pub(crate) row: usize,
    pub(crate) height: usize,
    pub(crate) above: usize,
    pub(crate) decoded_height: usize,
    pub(crate) jpeg: Vec<u8>,
}

pub(crate) fn split(file: &[u8], scan: &Scan) -> Option<Vec<Strip>> {
    let Scan {
        header,
        frame,
        restart,
        entropy,
    } = scan;
    let (restart, entropy) = (*restart, *entropy);
    let per_row = frame.width.div_ceil(frame.mcu_width);
    let rows = frame.height.div_ceil(frame.mcu_height);
    let expected = (per_row * rows).div_ceil(restart);
    let mut found = intervals(file, entropy)?;
    if found.len() == expected + 1 && found.last().is_some_and(|last| last.is_empty()) {
        found.pop();
    }
    if found.len() != expected {
        return None;
    }
    let (intervals_per_unit, rows_per_unit) = if restart.is_multiple_of(per_row) {
        (1, restart / per_row)
    } else if per_row.is_multiple_of(restart) {
        (per_row / restart, 1)
    } else {
        return None;
    };
    let units = expected.div_ceil(intervals_per_unit);
    let count = STRIPS.clamp(1, units);
    let unit_height = rows_per_unit * frame.mcu_height;
    (0..count)
        .map(|s| {
            let (u0, u1) = (s * units / count, (s + 1) * units / count);
            let (from, to) = (u0.saturating_sub(1), (u1 + 1).min(units));
            let first = from * intervals_per_unit;
            let last = (to * intervals_per_unit).min(expected);
            let bottom = |unit: usize| (unit * unit_height).min(frame.height);
            let decoded_height = bottom(to) - from * unit_height;
            let mut jpeg = header.clone();
            jpeg.get_mut(frame.sof_at + 5..frame.sof_at + 7)?
                .copy_from_slice(&u16::try_from(decoded_height).ok()?.to_be_bytes());
            for (k, data) in found.get(first..last)?.iter().enumerate() {
                if k > 0 {
                    jpeg.extend_from_slice(&[0xff, 0xd0 + u8::try_from((k - 1) % 8).ok()?]);
                }
                jpeg.extend_from_slice(data);
            }
            jpeg.extend_from_slice(&[0xff, 0xd9]);
            Some(Strip {
                row: u0 * unit_height,
                height: bottom(u1) - u0 * unit_height,
                above: (u0 - from) * unit_height,
                decoded_height,
                jpeg,
            })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keeps_stuffed_and_fill_bytes_and_splits_only_on_restart_markers() {
        assert_eq!(
            Some(vec![b"\xff\0a".as_slice()]),
            intervals(b"\xff\0a\xff\xd9", 0)
        );
        assert_eq!(
            Some(vec![b"\xff".as_slice()]),
            intervals(b"\xff\xff\xd9", 0)
        );
        assert_eq!(
            Some(vec![b"".as_slice(), b"b"]),
            intervals(b"\xff\xd0b\xff\xd9", 0)
        );
        assert_eq!(None, intervals(b"\xff\xda", 0));
        assert_eq!(None, intervals(b"a\xff", 0));
    }
}
