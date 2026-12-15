use std::num::NonZeroU32;

use num_traits::ToPrimitive;
use rayon::prelude::*;

use crate::grid::{Degenerate, Grid, extent, index, rounded_half_even, truncated};

const GAUSSIAN_TRUNCATE: f64 = 4.0;
const DENOISE_SIGMA: f64 = 0.7;
const HALF_SCALE_SIGMA: f64 = 1.0;
const BLUR_FILTER_SIZE: u16 = 9;
const MEDIAN_SIZE: u16 = 9;
const HIGHLIGHT_PERCENTILE: f64 = 0.97;
const HIGHLIGHT_ABOVE_MEDIAN: f32 = 0.08;
const HIGHLIGHT_DILATIONS: usize = 3;
const STRONGEST_EDGES_QUANTILE: f64 = 0.8;
const RATIO_EPSILON: f64 = 1e-12;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Axis {
    Down,
    Across,
}

fn narrowed(value: f64) -> Result<f32, Degenerate> {
    value.to_f32().ok_or(Degenerate::OutOfRange)
}

fn reflected(position: i64, length: usize) -> Result<usize, Degenerate> {
    let length = i64::try_from(length).map_err(|_| Degenerate::OutOfRange)?;
    let period = 2 * length;
    let folded = position.rem_euclid(period);
    index(if folded < length {
        folded
    } else {
        period - 1 - folded
    })
}

fn extended(line: &[f32], radius: usize) -> Result<Vec<f64>, Degenerate> {
    let radius = i64::try_from(radius).map_err(|_| Degenerate::OutOfRange)?;
    let length = i64::try_from(line.len()).map_err(|_| Degenerate::OutOfRange)?;
    (-radius..length + radius)
        .map(|position| {
            line.get(reflected(position, line.len())?)
                .copied()
                .map(f64::from)
                .ok_or(Degenerate::OutOfRange)
        })
        .collect()
}

fn lines(image: &Grid<f32>, axis: Axis) -> Vec<Vec<f32>> {
    match axis {
        Axis::Across => image.rows().map(<[f32]>::to_vec).collect(),
        Axis::Down => (0..image.width() as usize)
            .map(|x| {
                image
                    .cells()
                    .iter()
                    .skip(x)
                    .step_by(image.width() as usize)
                    .copied()
                    .collect()
            })
            .collect(),
    }
}

fn from_lines(image: &Grid<f32>, axis: Axis, lines: &[Vec<f32>]) -> Result<Grid<f32>, Degenerate> {
    let cells = match axis {
        Axis::Across => lines.concat(),
        Axis::Down => (0..image.height() as usize)
            .flat_map(|y| lines.iter().map(move |line| line.get(y).copied()))
            .collect::<Option<Vec<f32>>>()
            .ok_or(Degenerate::OutOfRange)?,
    };
    image.reshaped(cells)
}

fn filter_lines(
    image: &Grid<f32>,
    axis: Axis,
    filter: impl Fn(&[f32]) -> Result<Vec<f32>, Degenerate>,
) -> Result<Grid<f32>, Degenerate> {
    let filtered = lines(image, axis)
        .iter()
        .map(|line| filter(line))
        .collect::<Result<Vec<_>, _>>()?;
    from_lines(image, axis, &filtered)
}

fn gaussian(image: &Grid<f32>, sigma: f64) -> Result<Grid<f32>, Degenerate> {
    let radius = i32::try_from(truncated(GAUSSIAN_TRUNCATE * sigma + 0.5)?)
        .map_err(|_| Degenerate::OutOfRange)?;
    let raw: Vec<f64> = (-radius..=radius)
        .map(|x| (-0.5 / (sigma * sigma) * f64::from(x * x)).exp())
        .collect();
    let total: f64 = raw.iter().sum();
    let reach = usize::try_from(radius).map_err(|_| Degenerate::OutOfRange)?;
    let center_weight = 1.0 / total;
    let side_weights: Vec<f64> = raw
        .iter()
        .skip(reach + 1)
        .map(|weight| weight / total)
        .collect();
    let correlate = |line: &[f32]| -> Result<Vec<f32>, Degenerate> {
        extended(line, reach)?
            .windows(2 * reach + 1)
            .map(|window| {
                let (before, rest) = window.split_at(reach);
                let (center, after) = rest.split_first().ok_or(Degenerate::Empty)?;
                narrowed(
                    before
                        .iter()
                        .rev()
                        .zip(after)
                        .zip(&side_weights)
                        .fold(center * center_weight, |sum, ((left, right), weight)| {
                            sum + (left + right) * weight
                        }),
                )
            })
            .collect()
    };
    filter_lines(
        &filter_lines(image, Axis::Down, correlate)?,
        Axis::Across,
        correlate,
    )
}

fn uniform(image: &Grid<f32>, axis: Axis) -> Result<Grid<f32>, Degenerate> {
    let size = f64::from(BLUR_FILTER_SIZE);
    let filter = usize::from(BLUR_FILTER_SIZE);
    filter_lines(image, axis, |line| {
        let padded = extended(line, filter / 2)?;
        let first = padded.iter().take(filter).sum::<f64>() / size;
        std::iter::once(Ok(first))
            .chain(
                padded
                    .iter()
                    .skip(filter)
                    .zip(&padded)
                    .take(line.len().saturating_sub(1))
                    .scan(first, |running, (entering, leaving)| {
                        *running += (entering - leaving) / size;
                        Some(Ok(*running))
                    }),
            )
            .map(|value| value.and_then(narrowed))
            .collect()
    })
}

fn half_size(length: u32) -> Result<NonZeroU32, Degenerate> {
    extent(rounded_half_even(f64::from(length) * 0.5)?)
}

struct Sample {
    near: u32,
    far: u32,
    weight: f64,
}

fn samples(input: u32, output: NonZeroU32) -> Result<Vec<Sample>, Degenerate> {
    let last = input - 1;
    let step = if output.get() > 1 {
        f64::from(last) / f64::from(output.get() - 1)
    } else {
        1.0
    };
    (0..output.get())
        .map(|o| {
            let coordinate = f64::from(o) * step;
            let floor = coordinate.floor();
            let start = u32::try_from(truncated(floor)?).map_err(|_| Degenerate::OutOfRange)?;
            Ok(Sample {
                near: start.min(last),
                far: start.saturating_add(1).min(last),
                weight: coordinate - floor,
            })
        })
        .collect()
}

fn zoom_half(image: &Grid<f32>) -> Result<Grid<f32>, Degenerate> {
    let (width, height) = (half_size(image.width())?, half_size(image.height())?);
    let columns = samples(image.width(), width)?;
    let rows = samples(image.height(), height)?;
    let value = |x: u32, y: u32| image.at(x, y).map(f64::from).ok_or(Degenerate::OutOfRange);
    let cells = rows
        .iter()
        .flat_map(|row| columns.iter().map(move |column| (row, column)))
        .map(|(row, column)| {
            let (wy, wx) = (row.weight, column.weight);
            narrowed(
                (1.0 - wy) * (1.0 - wx) * value(column.near, row.near)?
                    + (1.0 - wy) * wx * value(column.far, row.near)?
                    + wy * (1.0 - wx) * value(column.near, row.far)?
                    + wy * wx * value(column.far, row.far)?,
            )
        })
        .collect::<Result<Vec<f32>, _>>()?;
    Grid::new(width, height, cells)
}

fn quantile(values: &[f32], q: f64) -> Result<f32, Degenerate> {
    let last = values.len().checked_sub(1).ok_or(Degenerate::Empty)?;
    let position = f64::from(u32::try_from(last).map_err(|_| Degenerate::OutOfRange)?) * q;
    let below = position.floor();
    let lower = index(truncated(below)?)?;
    let mut partition = values.to_vec();
    let (_, a, above) = partition.select_nth_unstable_by(lower, f32::total_cmp);
    let b = above.iter().min_by(|a, b| a.total_cmp(b)).unwrap_or(a);
    let (a, b) = (f64::from(*a), f64::from(*b));
    let gamma = position - below;
    let difference = b - a;
    narrowed(if gamma >= 0.5 {
        b - difference * (1.0 - gamma)
    } else {
        a + difference * gamma
    })
}

fn median(image: &Grid<f32>) -> Result<Grid<f32>, Degenerate> {
    let reach = i64::from(MEDIAN_SIZE / 2);
    let neighbours = |length: u32| -> Result<Vec<Vec<u32>>, Degenerate> {
        (0..i64::from(length))
            .map(|center| {
                (center - reach..=center + reach)
                    .map(|position| {
                        u32::try_from(reflected(position, length as usize)?)
                            .map_err(|_| Degenerate::OutOfRange)
                    })
                    .collect()
            })
            .collect()
    };
    let (across, down) = (neighbours(image.width())?, neighbours(image.height())?);
    let width = image.width() as usize;
    let mut cells = vec![0.0; image.cells().len()];
    cells
        .par_chunks_exact_mut(width)
        .zip(&down)
        .try_for_each_init(
            || [0.0; MEDIAN_SIZE as usize * MEDIAN_SIZE as usize],
            |block, (output, ys)| {
                for (pixel, xs) in output.iter_mut().zip(&across) {
                    for (row, &y) in block.chunks_exact_mut(xs.len()).zip(ys) {
                        for (value, &x) in row.iter_mut().zip(xs) {
                            *value = image.at(x, y).ok_or(Degenerate::OutOfRange)?;
                        }
                    }
                    let middle = block.len() / 2;
                    *pixel = *block.select_nth_unstable_by(middle, f32::total_cmp).1;
                }
                Ok::<_, Degenerate>(())
            },
        )?;
    image.reshaped(cells)
}

fn dilated(mask: &Grid<bool>) -> Result<Grid<bool>, Degenerate> {
    let set = |x: Option<u32>, y: Option<u32>| match (x, y) {
        (Some(x), Some(y)) => mask.at(x, y).is_some_and(|hot| hot),
        _ => false,
    };
    let cells = (0..mask.height())
        .flat_map(|y| (0..mask.width()).map(move |x| (x, y)))
        .map(|(x, y)| {
            set(Some(x), Some(y))
                || set(x.checked_sub(1), Some(y))
                || set(x.checked_add(1), Some(y))
                || set(Some(x), y.checked_sub(1))
                || set(Some(x), y.checked_add(1))
        })
        .collect();
    mask.reshaped(cells)
}

fn without_highlights(window: &Grid<f32>) -> Result<Grid<f32>, Degenerate> {
    let local = median(window)?;
    let bright = quantile(window.cells(), HIGHLIGHT_PERCENTILE)?;
    let hot = window
        .zip(&local)?
        .map(|(value, median)| value > bright && value - median > HIGHLIGHT_ABOVE_MEDIAN);
    let hot = (0..HIGHLIGHT_DILATIONS).try_fold(hot, |mask, _| dilated(&mask))?;
    Ok(window
        .zip(&local)?
        .zip(&hot)?
        .map(|((value, median), hot)| if hot { median } else { value }))
}

fn edge_ratio(denoised: &Grid<f32>, axis: Axis) -> Result<Option<f64>, Degenerate> {
    let blurred = uniform(denoised, axis)?;
    let steps = |image: &Grid<f32>| -> Vec<f32> {
        lines(image, axis)
            .iter()
            .flat_map(|line| {
                line.array_windows()
                    .map(|[a, b]| (b - a).abs())
                    .collect::<Vec<_>>()
            })
            .collect()
    };
    let (sharp_steps, blurred_steps) = (steps(denoised), steps(&blurred));
    if blurred_steps.is_empty() {
        return Ok(None);
    }
    let threshold = quantile(&blurred_steps, STRONGEST_EDGES_QUANTILE)?;
    let (sharp, lost) = sharp_steps
        .iter()
        .zip(&blurred_steps)
        .filter(|&(_, &blurred)| blurred >= threshold)
        .fold((0.0_f64, 0.0_f64), |(sharp, lost), (&d_f, &d_b)| {
            (
                sharp + f64::from(d_f),
                lost + f64::from((d_f - d_b).max(0.0)),
            )
        });
    Ok((sharp > 0.0).then(|| (sharp - lost) / (sharp + RATIO_EPSILON)))
}

fn blur_on_edges(image: &Grid<f32>) -> Result<f64, Degenerate> {
    let denoised = gaussian(image, DENOISE_SIGMA)?;
    [
        edge_ratio(&denoised, Axis::Down)?,
        edge_ratio(&denoised, Axis::Across)?,
    ]
    .into_iter()
    .flatten()
    .reduce(f64::max)
    .ok_or(Degenerate::NoEdges)
}

pub(crate) fn blur_on_edges_half(window: &Grid<f32>) -> Result<f64, Degenerate> {
    blur_on_edges(&zoom_half(&gaussian(
        &without_highlights(window)?,
        HALF_SCALE_SIGMA,
    )?)?)
}

#[cfg(test)]
mod tests {
    use super::{Grid, blur_on_edges_half, extent};
    use crate::test_support::Outcome;

    #[test]
    #[ignore = "time a frame-filling window on the release host with --release"]
    fn a_large_window_fits_the_scoring_budget() -> Outcome {
        let mut state = 1_u32;
        let window = Grid::new(
            extent(6000)?,
            extent(4000)?,
            Vec::from_fn(24_000_000, |_| {
                state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
                f32::from(state.to_be_bytes()[0]) / 255.0
            }),
        )?;
        let start = std::time::Instant::now();
        let score = blur_on_edges_half(&window)?;
        let elapsed = start.elapsed().as_secs_f64();
        assert!(score > 0.0 && score <= 1.0, "{score}");
        assert!(elapsed < 5.0, "6000 × 4000 took {elapsed} s");
        Ok(())
    }

    #[test]
    fn a_vertical_boundary_scores_the_axis_with_edges() -> Outcome {
        for height in [64_u16, 2] {
            let window = Grid::new(
                extent(64)?,
                extent(i64::from(height))?,
                (0..64 * height)
                    .map(|i| if i % 64 < 32 { 0.0 } else { 1.0 })
                    .collect(),
            )?;
            let blur = blur_on_edges_half(&window)?;
            assert!((blur - 0.423_853).abs() < 1e-5, "height {height}: {blur}");
        }
        Ok(())
    }
}
