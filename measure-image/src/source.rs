use crate::exif::{ExifFacts, read_exif};
use crate::profile::{ColourSource, ProfileReport, Space, ToSrgb, read_profile};
use crate::refusal::Refusal;
use crate::{jpeg, png};

pub(crate) trait Rows {
    fn add_rows(&mut self, block: RowBlock<'_>) -> Result<(), Refusal>;
}

#[derive(Debug, Clone, Copy)]
pub(crate) struct Stored {
    pub(crate) width: usize,
    pub(crate) height: usize,
}

#[derive(Debug, Clone, Copy)]
pub(crate) struct RowBlock<'a> {
    first_row: usize,
    row_bytes: usize,
    rgb: &'a [u8],
}

impl<'a> RowBlock<'a> {
    pub(crate) fn new(frame: Stored, first_row: usize, rgb: &'a [u8]) -> Result<Self, Refusal> {
        let row_bytes = frame.width * 3;
        if row_bytes == 0 || !rgb.len().is_multiple_of(row_bytes) {
            return Err(Refusal::because(
                "The decoder lost its place: a strip is not whole rows.",
            ));
        }
        if first_row + rgb.len() / row_bytes > frame.height {
            return Err(Refusal::because(
                "The decoder lost its place: a strip ends below the image.",
            ));
        }
        Ok(Self {
            first_row,
            row_bytes,
            rgb,
        })
    }

    pub(crate) fn first_row(self) -> usize {
        self.first_row
    }

    pub(crate) fn rows(self) -> std::slice::ChunksExact<'a, u8> {
        self.rgb.chunks_exact(self.row_bytes)
    }
}

impl Stored {
    pub(crate) fn admitted(self, max_pixels: u64) -> Result<Self, Refusal> {
        let pixels = u64::try_from(self.width)
            .ok()
            .zip(u64::try_from(self.height).ok())
            .and_then(|(width, height)| width.checked_mul(height));
        match pixels {
            Some(pixels) if pixels <= max_pixels => Ok(self),
            _ => Err(Refusal::TooManyPixels {
                width: self.width,
                height: self.height,
            }),
        }
    }
}

#[derive(Debug)]
enum Image<'a> {
    Jpeg {
        file: &'a [u8],
        headers: jpeg::Headers<'a>,
    },
    Png(png::Png<'a>),
}

#[derive(Debug)]
pub(crate) struct Source<'a> {
    pub(crate) stored: Stored,
    pub(crate) exif: ExifFacts,
    pub(crate) profile: ProfileReport,
    to_srgb: ToSrgb,
    image: Image<'a>,
}

fn converter(space: Space, max_level: u16) -> Result<ToSrgb, Refusal> {
    ToSrgb::new(space, max_level)
        .ok_or_else(|| Refusal::because("The image's colours could not be converted to sRGB."))
}

fn open_jpeg(file: &[u8], max_pixels: u64) -> Result<Source<'_>, Refusal> {
    let headers = jpeg::headers(file)?;
    let stored = Stored {
        width: headers.width,
        height: headers.height,
    }
    .admitted(max_pixels)?;
    let exif = read_exif(headers.exif);
    let reading = read_profile(&ColourSource {
        icc: headers.icc.as_deref(),
        srgb_chunk: false,
        exif_adobe_rgb: exif.adobe_rgb,
    })?;
    Ok(Source {
        stored,
        exif,
        profile: reading.report,
        to_srgb: converter(reading.space, 255)?,
        image: Image::Jpeg { file, headers },
    })
}

fn open_png(file: &[u8], max_pixels: u64) -> Result<Source<'_>, Refusal> {
    let png = png::read(file)?;
    let stored = Stored {
        width: png.width,
        height: png.height,
    }
    .admitted(max_pixels)?;
    let reading = read_profile(&ColourSource {
        icc: png.icc.as_deref(),
        srgb_chunk: png.srgb_chunk,
        exif_adobe_rgb: false,
    })?;
    let exif = read_exif(png.exif);
    let to_srgb = converter(reading.space, png::max_level(&png))?;
    Ok(Source {
        stored,
        exif,
        profile: reading.report,
        to_srgb,
        image: Image::Png(png),
    })
}

pub(crate) fn open(file: &[u8], max_pixels: u64) -> Result<Source<'_>, Refusal> {
    if file.starts_with(&png::SIGNATURE) {
        open_png(file, max_pixels)
    } else if file.starts_with(&[0xff, 0xd8]) {
        open_jpeg(file, max_pixels)
    } else {
        Err(Refusal::because(
            "The decoder was given neither a JPEG nor a PNG.",
        ))
    }
}

impl Source<'_> {
    pub(crate) fn feed(&self, rows: &mut impl Rows) -> Result<(), Refusal> {
        match &self.image {
            Image::Jpeg { file, headers } => {
                jpeg::feed(file, headers, self.stored, rows, &self.to_srgb)
            }
            Image::Png(png) => png::feed(png, self.stored, rows, &self.to_srgb),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_strip_must_end_on_a_row_boundary_inside_the_frame() -> Result<(), Refusal> {
        let stored = Stored {
            width: 2,
            height: 3,
        };
        let block = RowBlock::new(stored, 1, &[1; 12])?;
        assert_eq!((1, 2), (block.first_row(), block.rows().len()));
        for (bytes, expected) in [
            (13, "The decoder lost its place: a strip is not whole rows."),
            (
                18,
                "The decoder lost its place: a strip ends below the image.",
            ),
        ] {
            let result = RowBlock::new(stored, 1, &vec![1; bytes]).map(|_| ());
            assert!(
                matches!(&result, Err(Refusal::Unmeasurable { reason, remedy: None }) if reason == expected),
                "{bytes}: {result:?}"
            );
        }
        Ok(())
    }
}
