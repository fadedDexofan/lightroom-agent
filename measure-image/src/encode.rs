use jpeg_encoder::{ColorType, Encoder, SamplingFactor};

use crate::crop::{Layout, Pixels};
use crate::refusal::Refusal;

const LAST_QUALITY: u8 = 30;
const QUALITY_STEP: u8 = 5;

#[derive(Debug)]
pub(crate) enum Encoded {
    Fitted { quality: u8, jpeg: Vec<u8> },
    TooLarge { quality: u8, bytes: usize },
}

fn side(value: usize) -> Result<u16, Refusal> {
    u16::try_from(value).map_err(|_| {
        Refusal::because(format!(
            "A JPEG side holds at most {} pixels; this crop has {value}.",
            u16::MAX
        ))
    })
}

fn encoded_at(pixels: &Pixels, quality: u8) -> Result<Vec<u8>, Refusal> {
    let mut jpeg = Vec::new();
    let mut encoder = Encoder::new(&mut jpeg, quality);
    encoder.set_sampling_factor(SamplingFactor::F_1_1);
    encoder.set_optimized_huffman_tables(true);
    let layout = match pixels.layout {
        Layout::Rgb => ColorType::Rgb,
        Layout::Rgba => ColorType::Rgba,
    };
    encoder
        .encode(
            &pixels.data,
            side(pixels.width)?,
            side(pixels.height)?,
            layout,
        )
        .map_err(|error| Refusal::because(format!("The JPEG could not be encoded: {error}.")))?;
    Ok(jpeg)
}

pub(crate) fn encode_within(
    pixels: &Pixels,
    first_quality: u8,
    max_bytes: Option<usize>,
) -> Result<Encoded, Refusal> {
    if !(1..=100).contains(&first_quality) {
        return Err(Refusal::because(format!(
            "A JPEG quality runs from 1 to 100; {first_quality} was asked."
        )));
    }
    let mut quality = first_quality;
    loop {
        let jpeg = encoded_at(pixels, quality)?;
        if max_bytes.is_none_or(|limit| jpeg.len() <= limit) {
            return Ok(Encoded::Fitted { quality, jpeg });
        }
        match quality.checked_sub(QUALITY_STEP) {
            Some(lower) if lower >= LAST_QUALITY => quality = lower,
            _ => {
                return Ok(Encoded::TooLarge {
                    quality,
                    bytes: jpeg.len(),
                });
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn noise(width: usize, height: usize) -> Pixels {
        let mut state = 0x2545_f491_u32;
        let data = (0..width * height * 3)
            .map(|_| {
                state ^= state << 13;
                state ^= state >> 17;
                state ^= state << 5;
                state.to_le_bytes()[0]
            })
            .collect();
        Pixels {
            width,
            height,
            layout: Layout::Rgb,
            data,
        }
    }

    fn quality_of(encoded: &Encoded) -> (u8, bool) {
        match encoded {
            Encoded::Fitted { quality, .. } => (*quality, true),
            Encoded::TooLarge { quality, .. } => (*quality, false),
        }
    }

    #[test]
    fn steps_down_from_quality_95_only_as_far_as_the_limit_needs() -> Result<(), Refusal> {
        let pixels = noise(64, 64);
        let at = |quality| encoded_at(&pixels, quality).map(|jpeg| jpeg.len());
        assert_eq!(quality_of(&encode_within(&pixels, 95, None)?), (95, true));
        assert_eq!(
            quality_of(&encode_within(&pixels, 95, Some(at(95)?))?),
            (95, true)
        );
        assert_eq!(
            quality_of(&encode_within(&pixels, 95, Some(at(95)? - 1))?),
            (90, true)
        );
        assert_eq!(
            quality_of(&encode_within(&pixels, 95, Some(at(70)?))?),
            (70, true)
        );
        assert_eq!(
            quality_of(&encode_within(&pixels, 95, Some(at(30)? - 1))?),
            (30, false)
        );
        Ok(())
    }
}
