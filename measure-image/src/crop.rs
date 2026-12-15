use serde::Deserialize;

use crate::grid::{Accumulator, sized_to_edge};
use crate::refusal::Refusal;
use crate::source::{RowBlock, Rows, Stored};
use image_orientation::Orientation;

#[derive(Debug, Clone, Copy, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct PixelBox {
    pub(crate) x: usize,
    pub(crate) y: usize,
    pub(crate) width: usize,
    pub(crate) height: usize,
}

impl PixelBox {
    pub(crate) fn check(self, width: usize, height: usize) -> Result<(), Refusal> {
        if self.width > 0
            && self.height > 0
            && self
                .x
                .checked_add(self.width)
                .is_some_and(|right| right <= width)
            && self
                .y
                .checked_add(self.height)
                .is_some_and(|bottom| bottom <= height)
        {
            Ok(())
        } else {
            Err(Refusal::because(format!(
                "The crop {}×{} at {},{} lies outside the {}×{} image.",
                self.width, self.height, self.x, self.y, width, height
            )))
        }
    }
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
    crops: Vec<Crop>,
}

impl Crop {
    fn new(area: PixelBox, stored: Stored, edge: Option<usize>) -> Result<Self, Refusal> {
        area.check(stored.width, stored.height)?;
        let size = (area.width, area.height);
        let cells = match edge {
            Some(edge) => sized_to_edge(size, area.width.max(area.height), edge)
                .ok_or_else(|| Refusal::because("The crop is too large to scale."))?,
            None => size,
        };
        let target = if cells == size {
            Target::Copied(vec![0; area.width * area.height * 3])
        } else {
            Target::Averaged(Accumulator::new(size, cells)?)
        };
        Ok(Self { area, target })
    }

    fn add_rows(&mut self, block: RowBlock<'_>) -> Result<(), Refusal> {
        let first_row = block.first_row();
        let start = first_row.max(self.area.y);
        let end = (first_row + block.rows().len()).min(self.area.y + self.area.height);
        if start >= end {
            return Ok(());
        }
        let (left, crop_bytes) = (self.area.x * 3, self.area.width * 3);
        let picked = block
            .rows()
            .skip(start - first_row)
            .take(end - start)
            .map(|row| row.iter().skip(left).take(crop_bytes));
        match &mut self.target {
            Target::Copied(pixels) => {
                for (target, row) in pixels
                    .chunks_exact_mut(crop_bytes)
                    .skip(start - self.area.y)
                    .zip(picked)
                {
                    for (level, &source) in target.iter_mut().zip(row) {
                        *level = source;
                    }
                }
                Ok(())
            }
            Target::Averaged(grid) => {
                let rows: Vec<u8> = picked.flatten().copied().collect();
                let frame = Stored {
                    width: self.area.width,
                    height: self.area.height,
                };
                grid.add_rows(RowBlock::new(frame, start - self.area.y, &rows)?)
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
                let grid = grid.finish(Orientation::Normal)?;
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
        Ok(Self { crops })
    }

    pub(crate) fn finish(self) -> Result<Vec<Pixels>, Refusal> {
        self.crops.into_iter().map(Crop::finish).collect()
    }
}

impl Rows for Crops {
    fn add_rows(&mut self, block: RowBlock<'_>) -> Result<(), Refusal> {
        for crop in &mut self.crops {
            crop.add_rows(block)?;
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
        Ok((source.stored, grid.finish(Orientation::Normal)?.rgba))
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
        for (name, file) in [
            ("restart-rows-420.jpg", STRIPPED),
            ("no-restart.jpg", WHOLE),
        ] {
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
                    "{name}: the crop {area:?} differs from the whole decode"
                );
            }
        }
        Ok(())
    }

    #[test]
    fn scales_a_crop_by_its_own_long_edge() -> Result<(), Refusal> {
        let area = PixelBox {
            x: 0,
            y: 0,
            width: 544,
            height: 408,
        };
        let sizes = |edge| -> Result<Vec<_>, Refusal> {
            Ok(cropped(STRIPPED, &[area], Some(edge))?
                .iter()
                .map(|p| (p.width, p.height, p.layout))
                .collect())
        };
        assert_eq!(sizes(272)?, [(272, 204, Layout::Rgba)]);
        assert_eq!(sizes(544)?, [(544, 408, Layout::Rgb)]);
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

    #[test]
    fn averages_a_crop_across_strips_relative_to_its_origin() -> Result<(), Refusal> {
        let stored = Stored {
            width: 6,
            height: 4,
        };
        let area = PixelBox {
            x: 1,
            y: 1,
            width: 4,
            height: 3,
        };
        let mut crops = Crops::new(stored, Some(&[area]), Some(2))?;
        let rgb: Vec<_> = [
            [0; 6],
            [0, 10, 20, 30, 40, 0],
            [0, 40, 50, 60, 70, 0],
            [0, 70, 80, 90, 100, 0],
        ]
        .into_iter()
        .flatten()
        .flat_map(|n| [n, n + 1, n + 2])
        .collect();
        for (i, strip) in rgb.as_chunks::<36>().0.iter().enumerate() {
            crops.add_rows(RowBlock::new(stored, i * 2, strip)?)?;
        }
        let pixels = crops.finish()?;
        let [crop] = pixels.as_slice() else {
            return Err(Refusal::because("expected one crop"));
        };
        assert_eq!((2, 2, Layout::Rgba), (crop.width, crop.height, crop.layout));
        assert_eq!(
            [
                25, 26, 27, 255, 45, 46, 47, 255, 65, 66, 67, 255, 85, 86, 87, 255
            ],
            crop.data.as_slice()
        );
        Ok(())
    }
}
