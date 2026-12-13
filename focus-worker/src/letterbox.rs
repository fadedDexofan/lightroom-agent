use num_traits::ToPrimitive;

use crate::grid::{Degenerate, Grid, index, rounded_half_even};

const NETWORK_EDGE: i32 = 640;
const STRIDE: i32 = 32;
const PAD_VALUE: f32 = 114.0 / 255.0;

#[derive(Debug, Clone, PartialEq)]
pub(crate) struct Letterbox {
    tensor: Vec<f32>,
    width: usize,
    height: usize,
    gain: f64,
    inner_width: f64,
    inner_height: f64,
    left: f64,
    top: f64,
}

struct Tap {
    near: u32,
    far: u32,
    weight: f64,
}

fn taps(output: i32, input: u32) -> Result<Vec<Tap>, Degenerate> {
    let scale = f64::from(input) / f64::from(output);
    let last = input - 1;
    (0..output)
        .map(|d| {
            let position = (f64::from(d) + 0.5) * scale - 0.5;
            let floor = position.floor();
            let start = floor.to_i64().ok_or(Degenerate::OutOfRange)?;
            Ok(if start < 0 {
                Tap {
                    near: 0,
                    far: 1.min(last),
                    weight: 0.0,
                }
            } else if start >= i64::from(last) {
                Tap {
                    near: last,
                    far: last,
                    weight: 0.0,
                }
            } else {
                let near = u32::try_from(start).map_err(|_| Degenerate::OutOfRange)?;
                Tap {
                    near,
                    far: near + 1,
                    weight: position - floor,
                }
            })
        })
        .collect()
}

impl Letterbox {
    pub(crate) fn of(image: &Grid<[u8; 3]>) -> Result<Self, Degenerate> {
        let edge = f64::from(NETWORK_EDGE);
        let (w, h) = (f64::from(image.width()), f64::from(image.height()));
        let gain = (edge / h).min(edge / w);
        let inner_w = rounded_half_even::<i32>(w * gain)?.max(1);
        let inner_h = rounded_half_even::<i32>(h * gain)?.max(1);
        let half_pad = |inner: i32| f64::from((NETWORK_EDGE - inner).rem_euclid(STRIDE)) / 2.0;
        let (pad_w, pad_h) = (half_pad(inner_w), half_pad(inner_h));
        let (left, right) = (
            rounded_half_even::<i32>(pad_w - 0.1)?,
            rounded_half_even::<i32>(pad_w + 0.1)?,
        );
        let (top, bottom) = (
            rounded_half_even::<i32>(pad_h - 0.1)?,
            rounded_half_even::<i32>(pad_h + 0.1)?,
        );
        let (columns, rows) = (
            taps(inner_w, image.width())?,
            taps(inner_h, image.height())?,
        );
        let width = index(i64::from(inner_w + left + right))?;
        let height = index(i64::from(inner_h + top + bottom))?;
        let (left_px, top_px) = (index(i64::from(left))?, index(i64::from(top))?);
        let sample = |x: usize, y: usize, channel: usize| -> Result<f32, Degenerate> {
            let inside_x = x.checked_sub(left_px).and_then(|x| columns.get(x));
            let inside_y = y.checked_sub(top_px).and_then(|y| rows.get(y));
            let (Some(column), Some(row)) = (inside_x, inside_y) else {
                return Ok(PAD_VALUE);
            };
            let value = |x: u32, y: u32| {
                image
                    .at(x, y)
                    .and_then(|pixel| pixel.get(channel).copied())
                    .map(f64::from)
                    .ok_or(Degenerate::OutOfRange)
            };
            let (fx, fy) = (column.weight, row.weight);
            let mixed = (value(column.near, row.near)? * (1.0 - fx)
                + value(column.far, row.near)? * fx)
                * (1.0 - fy)
                + (value(column.near, row.far)? * (1.0 - fx) + value(column.far, row.far)? * fx)
                    * fy;
            Ok(f32::from(mixed.round().to_u8().ok_or(Degenerate::OutOfRange)?) / 255.0)
        };
        let tensor = (0..3)
            .flat_map(|channel| {
                (0..height).flat_map(move |y| (0..width).map(move |x| (x, y, channel)))
            })
            .map(|(x, y, channel)| sample(x, y, channel))
            .collect::<Result<Vec<f32>, _>>()?;
        Ok(Self {
            tensor,
            width,
            height,
            gain,
            inner_width: f64::from(inner_w),
            inner_height: f64::from(inner_h),
            left: f64::from(left),
            top: f64::from(top),
        })
    }

    pub(crate) fn tensor(&self) -> &[f32] {
        &self.tensor
    }

    pub(crate) fn shape(&self) -> [usize; 4] {
        [1, 3, self.height, self.width]
    }

    fn content_offset(&self, x: f64, y: f64) -> (f64, f64) {
        (x - self.left, y - self.top)
    }

    pub(crate) fn to_source(&self, x: f64, y: f64) -> (f64, f64) {
        let (x, y) = self.content_offset(x, y);
        (x / self.gain, y / self.gain)
    }

    pub(crate) fn content_fraction(&self, x: f64, y: f64) -> (f64, f64) {
        let (x, y) = self.unclipped_content_fraction(x, y);
        (x.clamp(0.0, 1.0), y.clamp(0.0, 1.0))
    }

    pub(crate) fn unclipped_content_fraction(&self, x: f64, y: f64) -> (f64, f64) {
        let (x, y) = self.content_offset(x, y);
        (x / self.inner_width, y / self.inner_height)
    }
}
