use std::num::NonZeroUsize;

use jpeg_encoder::{ColorType, Encoder};
use miniz_oxide::deflate::compress_to_vec_zlib;
use serde_json::{Value, json};

use crate::{GridSize, Refusal, Remedy, measure};

const SIGNATURE: &[u8] = b"\x89PNG\r\n\x1a\n";
const ADOBE_CONVERSION: &str =
    "Adobe RGB (1998) to sRGB by the standard primaries and curves; out-of-gamut values clipped";

fn chunk(kind: [u8; 4], data: &[u8]) -> Vec<u8> {
    let mut bytes = u32::try_from(data.len())
        .unwrap_or_default()
        .to_be_bytes()
        .to_vec();
    let mut crc = u32::MAX;
    for &byte in kind.iter().chain(data) {
        bytes.push(byte);
        crc ^= u32::from(byte);
        for _ in 0..8 {
            crc = if crc & 1 == 0 {
                crc >> 1
            } else {
                (crc >> 1) ^ 0xedb8_8320
            };
        }
    }
    bytes.extend((!crc).to_be_bytes());
    bytes
}

fn png(width: u8, height: u8, format: [u8; 5], chunks: &[Vec<u8>]) -> Vec<u8> {
    let mut header = vec![0, 0, 0, width, 0, 0, 0, height];
    header.extend(format);
    [
        SIGNATURE.to_vec(),
        chunk(*b"IHDR", &header),
        chunks.concat(),
        chunk(*b"IEND", &[]),
    ]
    .concat()
}

fn idat(rows: &[u8]) -> Vec<u8> {
    chunk(*b"IDAT", &compress_to_vec_zlib(rows, 1))
}

fn iccp(profile: &[u8]) -> Vec<u8> {
    let mut data = b"Embedded\0\0".to_vec();
    data.extend(compress_to_vec_zlib(profile, 1));
    chunk(*b"iCCP", &data)
}

fn decoded(file: &[u8], edge: usize) -> Result<(Value, Vec<[u8; 3]>), Refusal> {
    let (facts, grid) = measure(
        file,
        256,
        GridSize::Edge(NonZeroUsize::MIN.saturating_add(edge - 1)),
    )?;
    assert_eq!((facts.width, facts.height), (grid.width, grid.height));
    let pixels = grid
        .rgba
        .as_chunks::<4>()
        .0
        .iter()
        .map(|&[r, g, b, a]| {
            assert_eq!(255, a);
            [r, g, b]
        })
        .collect();
    Ok((json!(facts.profile), pixels))
}

#[track_caller]
fn refuses(file: &[u8], message: &str) {
    let result = decoded(file, 1);
    assert!(
        matches!(&result, Err(Refusal::Unmeasurable {reason, remedy: None}) if reason.contains(message)),
        "expected {message:?}, got {result:?}"
    );
}

#[test]
fn reads_grey_rgb_and_alpha_at_both_depths_and_indexed_colour() -> Result<(), Refusal> {
    let grey = [[4; 3], [249; 3]];
    let rgb = [[0, 1, 127], [128, 254, 255]];
    for (depth, colour, rows, expected) in [
        (8, 0, &[0, 4, 249][..], grey),
        (8, 4, &[0, 4, 0, 249, 47], grey),
        (16, 0, &[0, 3, 232, 250, 0], grey),
        (16, 4, &[0, 3, 232, 0, 0, 250, 0, 1, 2], grey),
        (8, 2, &[1, 0, 1, 127, 128, 253, 128], rgb),
        (8, 6, &[0, 0, 1, 127, 23, 128, 254, 255, 0], rgb),
        (
            16,
            2,
            &[0, 0, 128, 0, 129, 127, 255, 128, 0, 254, 255, 255, 220],
            rgb,
        ),
        (
            16,
            6,
            &[
                0, 0, 128, 0, 129, 127, 255, 3, 4, 128, 0, 254, 255, 255, 220, 0, 0,
            ],
            rgb,
        ),
    ] {
        let file = png(2, 1, [depth, colour, 0, 0, 0], &[idat(rows)]);
        assert_eq!(
            expected.as_slice(),
            decoded(&file, 2)?.1,
            "{depth} bits, type {colour}"
        );
    }
    let palette = chunk(*b"PLTE", &[11, 23, 35, 67, 79, 81, 43, 55, 97]);
    let file = png(3, 1, [8, 3, 0, 0, 0], &[palette, idat(&[0, 2, 0, 1])]);
    assert_eq!(
        [[43, 55, 97], [11, 23, 35], [67, 79, 81]],
        decoded(&file, 3)?.1.as_slice()
    );
    Ok(())
}

#[test]
fn reconstructs_all_filters_including_both_paeth_diagonal_ties() -> Result<(), Refusal> {
    let rows = [
        [0, 11, 9, 7, 5, 3, 1],
        [1, 250, 16, 10, 10, 10, 10],
        [2, 26, 10, 0, 246, 236, 226],
        [3, 0, 252, 250, 251, 252, 250],
        [4, 254, 4, 16, 239, 0, 1],
    ];
    let file = png(6, 5, [8, 0, 0, 0, 0], &[idat(rows.as_flattened())]);
    let expected = [
        [11, 9, 7, 5, 3, 1],
        [250, 10, 20, 30, 40, 50],
        [20, 20, 20, 20, 20, 20],
        [10, 11, 9, 9, 10, 9],
        [8, 12, 25, 8, 9, 10],
    ];
    assert_eq!(
        expected
            .as_flattened()
            .iter()
            .map(|&v| [v; 3])
            .collect::<Vec<_>>(),
        decoded(&file, 6)?.1
    );
    Ok(())
}

#[test]
fn accepts_a_later_idat_containing_only_the_end_block_and_checksum() -> Result<(), Refusal> {
    let start = chunk(
        *b"IDAT",
        &[120, 156, 98, 224, 20, 145, 3, 0, 0, 0, 255, 255],
    );
    let end = chunk(*b"IDAT", &[3, 0, 0, 101, 0, 60]);
    let file = png(1, 1, [8, 2, 0, 0, 0], &[chunk(*b"sRGB", &[0]), start, end]);
    let (report, pixels) = decoded(&file, 1)?;
    assert_eq!([[9, 20, 30]], pixels.as_slice());
    assert_eq!(
        json!({"name":"sRGB", "space":"sRGB", "assumed":false, "conversion":null}),
        report
    );
    Ok(())
}

#[test]
fn refuses_invalid_headers_missing_chunks_and_incomplete_palette_entries() {
    for (width, height, format, message) in [
        (0, 1, [8, 2, 0, 0, 0], "no pixels"),
        (1, 0, [8, 2, 0, 0, 0], "no pixels"),
        (1, 1, [8, 2, 1, 0, 0], "colour type 2"),
        (1, 1, [8, 2, 0, 1, 0], "colour type 2"),
        (1, 1, [8, 2, 0, 0, 1], "interlaced"),
        (1, 1, [8, 5, 0, 0, 0], "colour type 5"),
        (1, 1, [16, 3, 0, 0, 0], "colour type 3 at 16 bits"),
        (1, 1, [4, 0, 0, 0, 0], "colour type 0 at 4 bits"),
        (1, 1, [8, 3, 0, 0, 0], "no palette"),
    ] {
        refuses(&png(width, height, format, &[]), message);
    }
    let file = png(
        1,
        1,
        [8, 3, 0, 0, 0],
        &[chunk(*b"PLTE", &[1, 2, 3, 4, 5]), idat(&[0, 1])],
    );
    refuses(&file, "outside its palette");
    refuses(
        &[SIGNATURE, &chunk(*b"IHDR", &[0; 12])].concat(),
        "header is cut short",
    );
    refuses(&[SIGNATURE, &chunk(*b"IEND", &[])].concat(), "no header");
    let mut broken = png(1, 1, [8, 0, 0, 0, 0], &[idat(&[0, 28])]);
    broken.pop();
    broken.push(0);
    refuses(&broken, "IEND fails its CRC");
    broken.truncate(broken.len() - 12);
    refuses(&broken, "before its IEND");
}

#[test]
fn excess_pixels_take_priority_over_a_damaged_stream_across_idat_boundaries() {
    for (fault, block, tail) in [
        ("invalid block", 0, &[7][..]),
        ("bad checksum", 1, &[0, 25, 0, 12]),
        ("early end", 1, &[0, 25, 0]),
    ] {
        let mut stream = vec![120, 1, block, 5, 0, 250, 255, 0, 1, 2, 3];
        let last_pixel_byte = stream.len();
        stream.push(4);
        stream.extend(tail);
        for cut in [stream.len(), last_pixel_byte, stream.len() - 1] {
            let (before, after) = stream.split_at(cut);
            let mut chunks = vec![chunk(*b"IDAT", before)];
            if !after.is_empty() {
                chunks.push(chunk(*b"IDAT", after));
            }
            let file = png(1, 1, [8, 2, 0, 0, 0], &chunks);
            let result = decoded(&file, 1);
            assert!(
                matches!(&result, Err(Refusal::Unmeasurable { reason, remedy: None })
                    if reason == "The PNG image data is larger than its header's 1×1 pixels allow."),
                "{fault}, cut at {cut}: {result:?}"
            );
        }
    }
}

#[test]
fn distinguishes_oversize_short_damaged_and_unfilterable_rows() {
    for (data, message) in [
        (idat(&[0, 1, 2, 3, 4]), "larger than its header"),
        (idat(&[0, 1, 2]), "image data is cut short"),
        (idat(&[5, 1, 2, 3]), "row 0 has an unknown filter type 5"),
        (
            chunk(*b"IDAT", &[120, 156, 98, 224]),
            "unexpected end of file",
        ),
        (
            chunk(*b"IDAT", &[120, 156, 99, 224, 20, 145, 3, 0, 0, 101, 0, 61]),
            "incorrect data check",
        ),
        (chunk(*b"IDAT", &[0, 0]), "invalid compressed data"),
        (chunk(*b"iCCP", b"Probe\0\x01"), "profile cannot be read"),
    ] {
        refuses(&png(1, 1, [8, 2, 0, 0, 0], &[data]), message);
    }
}

#[test]
fn recognises_the_published_lab_profile_by_digest_and_rejects_a_changed_payload()
-> Result<(), Refusal> {
    let mut profile =
        include_bytes!("../../../server/tests/fixtures/icc/sRGB_v4_ICC_preference.icc").to_vec();
    let image = |bytes: &[u8]| {
        png(
            1,
            1,
            [8, 2, 0, 0, 0],
            &[iccp(bytes), idat(&[0, 11, 22, 33])],
        )
    };
    let (report, pixels) = decoded(&image(&profile), 1)?;
    assert_eq!(
        json!({"name":"sRGB v4 ICC preference perceptual intent beta", "space":"sRGB", "assumed":false, "conversion":null}),
        report
    );
    assert_eq!([[11, 22, 33]], pixels.as_slice());
    if let Some(byte) = profile.get_mut(30_000) {
        *byte ^= 0xff;
    }
    let result = decoded(&image(&profile), 1);
    assert!(
        matches!(&result, Err(Refusal::Unmeasurable {reason, remedy: Some(Remedy::Srgb)}) if reason.contains("sRGB v4 ICC preference perceptual intent beta")),
        "{result:?}"
    );
    Ok(())
}

#[test]
fn limits_the_inflated_profile_to_sixteen_mib() {
    let mut profile = vec![0; 16_777_216];
    let file = |bytes: &[u8]| png(1, 1, [8, 2, 0, 0, 0], &[iccp(bytes)]);
    let result = decoded(&file(&profile), 1);
    assert!(
        matches!(&result, Err(Refusal::Unmeasurable {reason, remedy: Some(Remedy::Srgb)}) if reason.contains("unnamed ICC")),
        "{result:?}"
    );
    profile.push(0);
    refuses(&file(&profile), "inflates past 16 MiB");
}

#[test]
fn converts_sixteen_bit_icc_samples_to_the_little_cms_reference_pixels() -> Result<(), Refusal> {
    for (file, name, space, conversion, expected) in [
        (
            include_bytes!("../../fixtures/srgb16.png").as_slice(),
            "sRGB built-in",
            "sRGB",
            None,
            [
                [56, 127, 62],
                [255, 0, 31],
                [39, 233, 48],
                [5, 7, 12],
                [136, 198, 160],
                [78, 19, 29],
                [4, 9, 4],
                [218, 130, 117],
            ],
        ),
        (
            include_bytes!("../../fixtures/display-p3-16.png").as_slice(),
            "RGB built-in",
            "Display P3",
            Some(
                "Display P3 to sRGB by the standard primaries and curves; out-of-gamut values clipped",
            ),
            [
                [0, 129, 53],
                [255, 0, 0],
                [0, 238, 0],
                [4, 7, 12],
                [116, 201, 157],
                [85, 12, 28],
                [3, 9, 4],
                [232, 125, 112],
            ],
        ),
        (
            include_bytes!("../../fixtures/adobe-rgb-16.png").as_slice(),
            "RGB built-in",
            "Adobe RGB (1998)",
            Some(ADOBE_CONVERSION),
            [
                [0, 128, 55],
                [255, 0, 26],
                [0, 234, 0],
                [0, 1, 4],
                [98, 200, 160],
                [90, 11, 23],
                [0, 2, 0],
                [243, 131, 117],
            ],
        ),
    ] {
        let (report, pixels) = decoded(file, 8)?;
        assert_eq!(
            json!({"name":name, "space":space, "assumed":false, "conversion":conversion}),
            report
        );
        assert_eq!(expected.as_slice(), pixels, "{space}");
    }
    Ok(())
}

#[test]
fn camera_exif_rotates_png_but_only_sets_colour_for_jpeg() -> Result<(), String> {
    let tiff = b"MM\0\x2a\0\0\0\x08\0\x02\
        \x01\x12\0\x03\0\0\0\x01\0\x03\0\0\
        \x87\x69\0\x04\0\0\0\x01\0\0\0\x26\0\0\0\0\0\x02\
        \xa0\x01\0\x03\0\0\0\x01\xff\xff\0\0\
        \xa0\x05\0\x04\0\0\0\x01\0\0\0\x44\0\0\0\0\0\x01\
        \0\x01\0\x02\0\0\0\x04R03\0\0\0\0\0";
    let png = png(
        2,
        1,
        [8, 0, 0, 0, 0],
        &[chunk(*b"eXIf", tiff), idat(&[0, 32, 64])],
    );
    let (report, pixels) = decoded(&png, 2).map_err(|err| format!("{err:?}"))?;
    assert_eq!(
        json!({"name":null, "space":"sRGB", "assumed":true, "conversion":null}),
        report
    );
    assert_eq!([[64; 3], [32; 3]], pixels.as_slice());
    let mut jpeg = Vec::new();
    let mut encoder = Encoder::new(&mut jpeg, 100);
    encoder
        .add_exif_metadata(tiff)
        .map_err(|err| err.to_string())?;
    encoder
        .encode(&[32], 1, 1, ColorType::Luma)
        .map_err(|err| err.to_string())?;
    let (report, pixels) = decoded(&jpeg, 1).map_err(|err| format!("{err:?}"))?;
    assert_eq!(
        json!({"name":"Adobe RGB (1998) by EXIF (ColorSpace uncalibrated, InteropIndex R03)", "space":"Adobe RGB (1998)", "assumed":false, "conversion":ADOBE_CONVERSION}),
        report
    );
    assert_eq!([[26; 3]], pixels.as_slice());
    Ok(())
}
