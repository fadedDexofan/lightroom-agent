use std::num::{NonZeroU16, NonZeroUsize};

use num_traits::ToPrimitive;
use serde::{Deserialize, Serialize};

use crate::crop::PixelBox;
use crate::profile::{D65, Space, applied, srgb_decode, to_xyz, xyz_of};
use crate::refusal::Refusal;

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Request {
    width: NonZeroUsize,
    boxes: Vec<PixelBox>,
    log_offset: f64,
    mode: Mode,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "snake_case", deny_unknown_fields)]
enum Mode {
    Grid {
        min: f64,
        max: f64,
        chroma: f64,
        min_fraction: f64,
    },
    Native {
        near_clip: u8,
        crushed: u8,
        chroma: f64,
        percentile_steps: NonZeroU16,
    },
}

impl Mode {
    fn histogram(&self) -> Vec<u32> {
        match self {
            Self::Grid { .. } => Vec::new(),
            Self::Native {
                percentile_steps, ..
            } => vec![0; 100 * usize::from(percentile_steps.get()) + 1],
        }
    }
}

fn percentile(histogram: &[u32], steps: NonZeroU16, percent: f64, count: f64) -> f64 {
    let mut total = 0;
    let mut bin = 0.0;
    for &n in histogram {
        total += n;
        if f64::from(total) * 100.0 >= percent * count {
            break;
        }
        bin += 1.0;
    }
    bin / f64::from(steps.get())
}

#[derive(Debug, Serialize)]
pub(crate) struct Measures {
    colourfulness: f64,
    log_average_lightness: f64,
    #[serde(flatten)]
    detail: Detail,
}

#[derive(Debug, Serialize)]
#[serde(untagged)]
enum Detail {
    Grid {
        cast: Cast,
    },
    Native {
        near_clip_any_channel: f64,
        full_clip_all_channels: f64,
        crushed: f64,
        gamut_clip: f64,
        lightness_percentiles: Percentiles,
    },
}

#[derive(Debug, Serialize)]
struct Cast {
    a: Option<f64>,
    b: Option<f64>,
    pixels: f64,
}

#[derive(Debug, Serialize)]
struct Percentiles {
    p1: f64,
    p50: f64,
    p99: f64,
}

fn rounded(value: f64) -> f64 {
    (value * 1e6 + 0.5).floor() / 1e6
}

fn lab_curve(value: f64) -> f64 {
    const DELTA: f64 = 6.0 / 29.0;
    if value > DELTA.powi(3) {
        value.cbrt()
    } else {
        value / (3.0 * DELTA.powi(2)) + 4.0 / 29.0
    }
}

fn l_star(fy: f64) -> f64 {
    116.0 * fy - 16.0
}

#[derive(Debug)]
struct Colour {
    offset: f64,
    rg: f64,
    yb: f64,
    squares: f64,
    logs: f64,
    log_error: f64,
}

impl Colour {
    const fn new(offset: f64) -> Self {
        Self {
            offset,
            rg: 0.0,
            yb: 0.0,
            squares: 0.0,
            logs: 0.0,
            log_error: 0.0,
        }
    }

    fn add(&mut self, [red, green, blue]: [u8; 3], luminance: f64) {
        let rg = f64::from(red) - f64::from(green);
        let yb = f64::from(red).midpoint(f64::from(green)) - f64::from(blue);
        self.rg += rg;
        self.yb += yb;
        self.squares += rg * rg + yb * yb;
        let log = (luminance + self.offset).ln() - self.log_error;
        let sum = self.logs + log;
        self.log_error = (sum - self.logs) - log;
        self.logs = sum;
    }

    fn finish(self, count: f64, detail: Detail) -> Measures {
        let means_squared = (self.rg / count).powi(2) + (self.yb / count).powi(2);
        let spread = (self.squares / count - means_squared).sqrt();
        let log_average_y = (self.logs / count).exp() - self.offset;
        Measures {
            colourfulness: rounded(spread + 0.3 * means_squared.sqrt()),
            log_average_lightness: rounded(l_star(lab_curve(log_average_y))),
            detail,
        }
    }
}

impl Request {
    pub(crate) fn measure(&self, rgba: &[u8]) -> Result<Vec<Measures>, Refusal> {
        let mut linear = [0.0; 256];
        for (value, level) in linear.iter_mut().zip(0..=u8::MAX) {
            *value = srgb_decode(f64::from(level) / 255.0);
        }
        let pixels = rgba.as_chunks::<4>().0;
        self.boxes
            .iter()
            .map(|area| {
                let rows = pixels.chunks_exact(self.width.get());
                area.check(self.width.get(), rows.len())?;
                let selected = rows
                    .skip(area.y)
                    .take(area.height)
                    .flat_map(|row| row.iter().skip(area.x).take(area.width));
                let count = u32::try_from(area.width * area.height)
                    .map_err(|_| Refusal::because("The region is too large."))?;
                self.region(selected, &linear, f64::from(count))
            })
            .collect()
    }

    fn region<'a>(
        &self,
        pixels: impl Iterator<Item = &'a [u8; 4]>,
        linear: &[f64; 256],
        count: f64,
    ) -> Result<Measures, Refusal> {
        let srgb_to_xyz = to_xyz(Space::Srgb);
        let [white_x, _, white_z] = xyz_of(D65);
        let mut colour = Colour::new(self.log_offset);
        let (mut neutral, mut a_sum, mut b_sum) = (0.0, 0.0, 0.0);
        let (mut near, mut full, mut dark, mut gamut) = (0.0, 0.0, 0.0, 0.0);
        let mut histogram = self.mode.histogram();
        for &[red, green, blue, _] in pixels {
            let rgb = [red, green, blue];
            let [Some(&linear_red), Some(&linear_green), Some(&linear_blue)] =
                rgb.map(|level| linear.get(usize::from(level)))
            else {
                return Err(Refusal::because("The sRGB transfer table is incomplete."));
            };
            let [x, luminance, z] = applied(&srgb_to_xyz, &[linear_red, linear_green, linear_blue]);
            colour.add(rgb, luminance);
            let fy = lab_curve(luminance);
            let lightness = l_star(fy);
            let opponents = || {
                let fx = lab_curve(x / white_x);
                let fz = lab_curve(z / white_z);
                (500.0 * (fx - fy), 200.0 * (fy - fz))
            };
            match self.mode {
                Mode::Grid {
                    min, max, chroma, ..
                } => {
                    if (min..=max).contains(&lightness) {
                        let (a, b) = opponents();
                        if a.hypot(b) < chroma {
                            neutral += 1.0;
                            a_sum += a;
                            b_sum += b;
                        }
                    }
                }
                Mode::Native {
                    near_clip,
                    crushed,
                    chroma,
                    percentile_steps,
                } => {
                    let low = red.min(green).min(blue);
                    let high = red.max(green).max(blue);
                    near += f64::from(u8::from(high >= near_clip));
                    full += f64::from(u8::from(low == 255));
                    dark += f64::from(u8::from(high <= crushed));
                    if high == 255 || low == 0 {
                        let (a, b) = opponents();
                        gamut += f64::from(u8::from(a.hypot(b) > chroma));
                    }
                    let bin = (lightness * f64::from(percentile_steps.get()))
                        .round()
                        .to_usize()
                        .and_then(|i| histogram.get_mut(i))
                        .ok_or_else(|| Refusal::because("The pixel lightness is outside 0–100."))?;
                    *bin += 1;
                }
            }
        }
        let fraction = |n: f64| rounded(n / count);
        let detail = match self.mode {
            Mode::Grid { min_fraction, .. } => {
                let pixels = fraction(neutral);
                let mean = |sum: f64| (pixels >= min_fraction).then(|| rounded(sum / neutral));
                Detail::Grid {
                    cast: Cast {
                        a: mean(a_sum),
                        b: mean(b_sum),
                        pixels,
                    },
                }
            }
            Mode::Native {
                percentile_steps, ..
            } => {
                let percentile =
                    |percent: f64| percentile(&histogram, percentile_steps, percent, count);
                Detail::Native {
                    near_clip_any_channel: fraction(near),
                    full_clip_all_channels: fraction(full),
                    crushed: fraction(dark),
                    gamut_clip: fraction(gamut),
                    lightness_percentiles: Percentiles {
                        p1: percentile(1.0),
                        p50: percentile(50.0),
                        p99: percentile(99.0),
                    },
                }
            }
        };
        Ok(colour.finish(count, detail))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_neutral_white_and_a_neutral_grey_have_no_cast() -> Result<(), Box<dyn std::error::Error>> {
        let request: Request = serde_json::from_value(serde_json::json!({
            "width": 2,
            "boxes": [{"x":0,"y":0,"width":1,"height":1}, {"x":1,"y":0,"width":1,"height":1}],
            "log_offset": 0.0001,
            "mode": {"grid": {"min":0, "max":101, "chroma":10, "min_fraction":0}}
        }))?;
        let measures = request
            .measure(&[255, 255, 255, 255, 128, 128, 128, 255])
            .map_err(|refusal| format!("{refusal:?}"))?;
        let casts = serde_json::to_value(&measures)?;
        for (pixel, name) in ["white", "grey"].into_iter().enumerate() {
            for opponent in ["a", "b"] {
                assert_eq!(
                    Some(0.0),
                    casts
                        .pointer(&format!("/{pixel}/cast/{opponent}"))
                        .and_then(serde_json::Value::as_f64),
                    "{name} {opponent}*: {casts}"
                );
            }
        }
        Ok(())
    }

    #[test]
    fn the_request_names_the_offset_of_the_log_average() -> Result<(), Box<dyn std::error::Error>> {
        for (offset, lightness) in [(0.0001, 8.908_278), (0.01, 36.080_146)] {
            let request: Request = serde_json::from_value(serde_json::json!({
                "width": 2,
                "boxes": [{"x":0,"y":0,"width":2,"height":1}],
                "log_offset": offset,
                "mode": {"grid": {"min":20, "max":90, "chroma":10, "min_fraction":0.01}}
            }))?;
            let measures = request
                .measure(&[0, 0, 0, 255, 255, 255, 255, 255])
                .map_err(|refusal| format!("{refusal:?}"))?;
            assert_eq!(
                Some(lightness),
                serde_json::to_value(&measures)?
                    .pointer("/0/log_average_lightness")
                    .and_then(serde_json::Value::as_f64),
                "offset {offset}"
            );
        }
        Ok(())
    }

    #[test]
    fn the_request_names_the_steps_of_the_lightness_percentiles()
    -> Result<(), Box<dyn std::error::Error>> {
        for (steps, median) in [(1, 54.0), (10, 53.6)] {
            let request: Request = serde_json::from_value(serde_json::json!({
                "width": 1,
                "boxes": [{"x":0,"y":0,"width":1,"height":1}],
                "log_offset": 0.0001,
                "mode": {"native": {"near_clip":250, "crushed":3, "chroma":50, "percentile_steps": steps}}
            }))?;
            let measures = request
                .measure(&[128, 128, 128, 255])
                .map_err(|refusal| format!("{refusal:?}"))?;
            assert_eq!(
                Some(median),
                serde_json::to_value(&measures)?
                    .pointer("/0/lightness_percentiles/p50")
                    .and_then(serde_json::Value::as_f64),
                "steps {steps}"
            );
        }
        Ok(())
    }
}
