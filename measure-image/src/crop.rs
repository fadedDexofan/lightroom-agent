use serde::Deserialize;

use crate::exif::Orientation;
use crate::grid::{Accumulator, sized_to_edge};
use crate::refusal::Refusal;
use crate::source::{Rows, Stored};

#[derive(Debug, Clone, Copy, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct PixelBox {
    x: usize,
    y: usize,
    width: usize,
    height: usize,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Layout {
    Rgb,
    Rgba,
}

#[derive(Debug)]
pub(crate) struct Pixels {
    pub(crate) width: usize,
    pub(crate) height: usize,
    pub(crate) layout: Layout,
    pub(crate) data: Vec<u8>,
}

#[derive(Debug)]
enum Target {
    Copied(Vec<u8>),
    Averaged(Accumulator),
}

#[derive(Debug)]
struct Crop {
    area: PixelBox,
    target: Target,
}

#[derive(Debug)]
pub(crate) struct Crops {
    source_width: usize,
    crops: Vec<Crop>,
}

impl Crop {
    fn new(area: PixelBox, stored: Stored, edge: Option<usize>) -> Result<Self, Refusal> {
        let inside = area.width > 0
            && area.height > 0
            && area
                .x
                .checked_add(area.width)
                .is_some_and(|right| right <= stored.width)
            && area
                .y
                .checked_add(area.height)
                .is_some_and(|bottom| bottom <= stored.height);
        if !inside {
            return Err(Refusal::because(format!(
                "The crop {}×{} at {},{} lies outside the {}×{} image.",
                area.width, area.height, area.x, area.y, stored.width, stored.height
            )));
        }
        let long_edge = stored.width.max(stored.height);
        let target = match edge.filter(|&edge| long_edge > edge) {
            Some(edge) => {
                let cells = sized_to_edge((area.width, area.height), long_edge, edge)
                    .ok_or_else(|| Refusal::because("The crop is too large to scale."))?;
                Target::Averaged(Accumulator::new((area.width, area.height), cells)?)
            }
            None => Target::Copied(vec![0; area.width * area.height * 3]),
        };
        Ok(Self { area, target })
    }

    fn add_rows(&mut self, first_row: usize, rgb: &[u8], row_bytes: usize) -> Result<(), Refusal> {
        let rows = rgb.len() / row_bytes;
        let start = first_row.max(self.area.y);
        let end = (first_row + rows).min(self.area.y + self.area.height);
        if start >= end {
            return Ok(());
        }
        let (left, crop_bytes) = (self.area.x * 3, self.area.width * 3);
        let lost = || Refusal::because("The decoder lost its place: a crop row.");
        let row_of = |row: usize| {
            let at = (row - first_row) * row_bytes + left;
            rgb.get(at..at + crop_bytes).ok_or_else(lost)
        };
        match &mut self.target {
            Target::Copied(pixels) => {
                for row in start..end {
                    let at = (row - self.area.y) * crop_bytes;
                    pixels
                        .get_mut(at..at + crop_bytes)
                        .ok_or_else(lost)?
                        .copy_from_slice(row_of(row)?);
                }
                Ok(())
            }
            Target::Averaged(grid) => {
                let mut rows = Vec::with_capacity((end - start) * crop_bytes);
                for row in start..end {
                    rows.extend_from_slice(row_of(row)?);
                }
                grid.add_rows(start - self.area.y, &rows)
            }
        }
    }

    fn finish(self) -> Result<Pixels, Refusal> {
        match self.target {
            Target::Copied(data) => Ok(Pixels {
                width: self.area.width,
                height: self.area.height,
                layout: Layout::Rgb,
                data,
            }),
            Target::Averaged(grid) => {
                let grid = grid.finish(Orientation::Upright)?;
                Ok(Pixels {
                    width: grid.width,
                    height: grid.height,
                    layout: Layout::Rgba,
                    data: grid.rgba,
                })
            }
        }
    }
}

impl Crops {
    pub(crate) fn new(
        stored: Stored,
        areas: Option<&[PixelBox]>,
        edge: Option<usize>,
    ) -> Result<Self, Refusal> {
        let whole = [PixelBox {
            x: 0,
            y: 0,
            width: stored.width,
            height: stored.height,
        }];
        let crops = areas
            .unwrap_or(&whole)
            .iter()
            .map(|&area| Crop::new(area, stored, edge))
            .collect::<Result<_, _>>()?;
        Ok(Self {
            source_width: stored.width,
            crops,
        })
    }

    pub(crate) fn finish(self) -> Result<Vec<Pixels>, Refusal> {
        self.crops.into_iter().map(Crop::finish).collect()
    }
}

impl Rows for Crops {
    fn add_rows(&mut self, first_row: usize, rgb: &[u8]) -> Result<(), Refusal> {
        let row_bytes = self.source_width * 3;
        if row_bytes == 0 || !rgb.len().is_multiple_of(row_bytes) {
            return Err(Refusal::because(
                "The decoder lost its place: a strip is not whole rows.",
            ));
        }
        for crop in &mut self.crops {
            crop.add_rows(first_row, rgb, row_bytes)?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::source;

    const STRIPPED: &[u8] = include_bytes!("../fixtures/restart-rows-420.jpg");
    const WHOLE: &[u8] = include_bytes!("../fixtures/no-restart.jpg");

    fn decoded(file: &[u8]) -> Result<(Stored, Vec<u8>), Refusal> {
        let source = source::open(file, u64::MAX)?;
        let size = (source.stored.width, source.stored.height);
        let mut grid = Accumulator::new(size, size)?;
        source.feed(&mut grid)?;
        Ok((source.stored, grid.finish(Orientation::Upright)?.rgba))
    }

    fn cropped(
        file: &[u8],
        areas: &[PixelBox],
        edge: Option<usize>,
    ) -> Result<Vec<Pixels>, Refusal> {
        let source = source::open(file, u64::MAX)?;
        let mut crops = Crops::new(source.stored, Some(areas), edge)?;
        source.feed(&mut crops)?;
        crops.finish()
    }

    #[test]
    fn cuts_each_crop_from_strips_and_whole_decodes_pixel_for_pixel() -> Result<(), Refusal> {
        let areas = [
            PixelBox {
                x: 0,
                y: 0,
                width: 1,
                height: 1,
            },
            PixelBox {
                x: 101,
                y: 47,
                width: 300,
                height: 211,
            },
            PixelBox {
                x: 1000,
                y: 700,
                width: 88,
                height: 116,
            },
        ];
        for file in [STRIPPED, WHOLE] {
            let (stored, rgba) = decoded(file)?;
            for (area, pixels) in areas.iter().zip(cropped(file, &areas, None)?) {
                let expected: Vec<u8> = (area.y..area.y + area.height)
                    .flat_map(|y| {
                        (area.x..area.x + area.width).map(move |x| (y * stored.width + x) * 4)
                    })
                    .flat_map(|at| rgba.get(at..at + 3).unwrap_or_default().to_vec())
                    .collect();
                assert_eq!(
                    (pixels.width, pixels.height, pixels.layout),
                    (area.width, area.height, Layout::Rgb)
                );
                assert!(
                    pixels.data == expected,
                    "a crop differs from the whole decode"
                );
            }
        }
        Ok(())
    }

    #[test]
    fn scales_a_crop_by_the_factor_that_brings_the_long_edge_to_the_edge() -> Result<(), Refusal> {
        let area = PixelBox {
            x: 0,
            y: 0,
            width: 544,
            height: 408,
        };
        let pixels = cropped(STRIPPED, &[area], Some(544))?;
        let sizes: Vec<_> = pixels
            .iter()
            .map(|p| (p.width, p.height, p.layout))
            .collect();
        assert_eq!(sizes, [(272, 204, Layout::Rgba)]);
        Ok(())
    }

    #[test]
    fn refuses_a_crop_outside_the_image() {
        let area = PixelBox {
            x: 1000,
            y: 0,
            width: 89,
            height: 1,
        };
        let refusal = cropped(STRIPPED, &[area], None).map(|_| ());
        assert!(
            matches!(&refusal, Err(Refusal::Unmeasurable { reason, .. }) if reason == "The crop 89×1 at 1000,0 lies outside the 1088×816 image."),
            "{refusal:?}"
        );
    }
}
