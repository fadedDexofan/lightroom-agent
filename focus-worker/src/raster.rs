use std::fmt;
use std::num::NonZeroU32;

use fast_image_resize::images::{Image, ImageRef};
use fast_image_resize::{FilterType, PixelType, ResizeAlg, ResizeOptions, Resizer};

use crate::grid::{Degenerate, Grid};

#[derive(Debug)]
pub(crate) enum ResizeError {
    Resize(fast_image_resize::ResizeError),
    Buffer(fast_image_resize::ImageBufferError),
    Degenerate(Degenerate),
}

impl fmt::Display for ResizeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Resize(cause) => write!(f, "the image cannot be resized: {cause}"),
            Self::Buffer(cause) => write!(f, "the image buffer cannot be resized: {cause}"),
            Self::Degenerate(cause) => write!(f, "the resized image is unusable: {cause}"),
        }
    }
}

impl std::error::Error for ResizeError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Resize(cause) => Some(cause),
            Self::Buffer(cause) => Some(cause),
            Self::Degenerate(cause) => Some(cause),
        }
    }
}

pub(crate) fn lanczos3(
    image: &Grid<[u8; 3]>,
    width: NonZeroU32,
    height: NonZeroU32,
) -> Result<Grid<[u8; 3]>, ResizeError> {
    let source = ImageRef::new(
        image.width(),
        image.height(),
        image.cells().as_flattened(),
        PixelType::U8x3,
    )
    .map_err(ResizeError::Buffer)?;
    let mut target = Image::new(width.get(), height.get(), PixelType::U8x3);
    Resizer::new()
        .resize(
            &source,
            &mut target,
            &ResizeOptions::new().resize_alg(ResizeAlg::Convolution(FilterType::Lanczos3)),
        )
        .map_err(ResizeError::Resize)?;
    let (pixels, _) = target.buffer().as_chunks::<3>();
    Grid::new(width, height, pixels.to_vec()).map_err(ResizeError::Degenerate)
}
