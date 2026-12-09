use crate::bytes::be_u16;

const STRIPS: usize = 16;

#[derive(Debug)]
struct Frame {
    width: usize,
    height: usize,
    components: u8,
    mcu_width: usize,
    mcu_height: usize,
    sof_at: usize,
}

#[derive(Debug)]
struct Scan {
    header: Vec<u8>,
    frame: Frame,
    restart: usize,
    entropy: usize,
}

fn frame_of(body: &[u8], sof_at: usize) -> Option<Frame> {
    let (&precision, &components) = (body.first()?, body.get(5)?);
    if precision != 8 {
        return None;
    }
    let sampling = (0..usize::from(components))
        .map(|i| {
            body.get(7 + i * 3)
                .map(|&s| (usize::from(s >> 4), usize::from(s & 15)))
        })
        .collect::<Option<Vec<_>>>()?;
    let (h, v) = if components == 1 {
        (1, 1)
    } else {
        sampling
            .iter()
            .fold((1, 1), |(h, v), &(sh, sv)| (h.max(sh), v.max(sv)))
    };
    let (height, width) = (usize::from(be_u16(body, 1)?), usize::from(be_u16(body, 3)?));
    if width == 0 || height == 0 {
        return None;
    }
    Some(Frame {
        height,
        width,
        components,
        mcu_width: 8 * h,
        mcu_height: 8 * v,
        sof_at,
    })
}

fn scan_of(file: &[u8]) -> Option<Scan> {
    let mut header = vec![0xff, 0xd8];
    let mut frame = None;
    let mut restart = 0;
    let mut at = 2;
    loop {
        if file.get(at) != Some(&0xff) {
            return None;
        }
        let marker = *file.get(at + 1)?;
        if marker == 0xff {
            at += 1;
            continue;
        }
        let length = usize::from(be_u16(file, at + 2)?);
        let segment = file.get(at..at + 2 + length)?;
        let body = segment.get(4..)?;
        match marker {
            0xc0 | 0xc1 => {
                frame = Some(frame_of(body, header.len())?);
                header.extend_from_slice(segment);
            }
            0xc2 | 0xc3 | 0xc5..=0xc7 | 0xc9..=0xcb | 0xcd..=0xcf => return None,
            0xdd => {
                restart = usize::from(be_u16(body, 0)?);
                header.extend_from_slice(segment);
            }
            0xda => {
                let frame = frame?;
                if restart == 0 || *body.first()? != frame.components {
                    return None;
                }
                header.extend_from_slice(segment);
                return Some(Scan {
                    header,
                    frame,
                    restart,
                    entropy: at + 2 + length,
                });
            }
            0xe0..=0xed | 0xef => {}
            _ => header.extend_from_slice(segment),
        }
        at += 2 + length;
    }
}

fn intervals(file: &[u8], start: usize) -> Option<Vec<&[u8]>> {
    let mut found = Vec::new();
    let mut begin = start;
    let mut at = start;
    loop {
        let marker_at = at + file.get(at..)?.iter().position(|&b| b == 0xff)?;
        match *file.get(marker_at + 1)? {
            0x00 => at = marker_at + 2,
            0xff => at = marker_at + 1,
            0xd0..=0xd7 => {
                found.push(file.get(begin..marker_at)?);
                begin = marker_at + 2;
                at = begin;
            }
            0xd9 => {
                found.push(file.get(begin..marker_at)?);
                return Some(found);
            }
            _ => return None,
        }
    }
}

#[derive(Debug)]
pub(crate) struct Strip {
    pub(crate) row: usize,
    pub(crate) height: usize,
    pub(crate) above: usize,
    pub(crate) decoded_height: usize,
    pub(crate) jpeg: Vec<u8>,
}

pub(crate) fn split(file: &[u8]) -> Option<Vec<Strip>> {
    let Scan {
        header,
        frame,
        restart,
        entropy,
    } = scan_of(file)?;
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
