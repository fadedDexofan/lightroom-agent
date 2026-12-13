#![cfg(not(target_family = "wasm"))]

use std::io::{self, Write};
use std::process::{Command, Output, Stdio};

use jpeg_encoder::{ColorType, Encoder};

fn invoke(request: &str, file: &[u8]) -> io::Result<Output> {
    let mut child = Command::new(env!("CARGO_BIN_EXE_measure-image"))
        .arg(request)
        .arg(file.len().to_string())
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
    child
        .stdin
        .take()
        .ok_or_else(|| io::Error::other("no stdin"))?
        .write_all(file)?;
    child.wait_with_output()
}

#[test]
fn measures_a_rotated_adobe_rgb_jpeg_at_the_pixel_cap() -> Result<(), Box<dyn std::error::Error>> {
    let mut jpeg = Vec::new();
    let mut encoder = Encoder::new(&mut jpeg, 100);
    let exif = b"Exif\0\0II\x2a\0\x08\0\0\0\
        \x02\0\x12\x01\x03\0\x01\0\0\0\x06\0\0\0\
        \x69\x87\x04\0\x01\0\0\0\x26\0\0\0\0\0\0\0\
        \x02\0\x01\xa0\x03\0\x01\0\0\0\xff\xff\0\0\
        \x05\xa0\x04\0\x01\0\0\0\x44\0\0\0\0\0\0\0\
        \x01\0\x01\0\x02\0\x04\0\0\0R03\0\0\0\0\0";
    encoder.add_app_segment(1, exif.to_vec())?;
    let levels: Vec<_> = [[0, 32, 64], [128, 192, 255]]
        .into_iter()
        .flat_map(|row| {
            row.into_iter()
                .flat_map(|n| [n; 8])
                .collect::<Vec<_>>()
                .repeat(8)
        })
        .collect();
    encoder.encode(&levels, 24, 16, ColorType::Luma)?;

    let out = invoke(
        r#"{"measure":{"max_pixels":384,"size":{"cells":{"width":2,"height":3}}}}"#,
        &jpeg,
    )?;
    assert_eq!(Some(0), out.status.code(), "{out:?}");
    assert!(out.stderr.is_empty(), "{out:?}");
    let header = concat!(
        r#"{"measured":{"width":16,"height":24,"profile":{"name":"Adobe RGB (1998) by EXIF (ColorSpace uncalibrated, InteropIndex R03)","#,
        r#""space":"Adobe RGB (1998)","assumed":false,"conversion":"Adobe RGB (1998) to sRGB by the standard primaries and curves; out-of-gamut values clipped"},"grid_width":2,"grid_height":3}}"#,
        "\n"
    );
    let rgba = [
        129, 129, 129, 255, 0, 0, 0, 255, 193, 193, 193, 255, 26, 26, 26, 255, 255, 255, 255, 255,
        62, 62, 62, 255,
    ];
    assert_eq!([header.as_bytes(), &rgba].concat(), out.stdout);
    let capped = invoke(r#"{"measure":{"max_pixels":383,"size":{"edge":3}}}"#, &jpeg)?;
    assert_eq!(Some(0), capped.status.code(), "{capped:?}");
    assert_eq!(
        b"{\"too_many_pixels\":{\"width\":24,\"height\":16}}\n",
        capped.stdout.as_slice()
    );
    Ok(())
}

#[test]
fn reports_decode_refusals_on_stdout() -> io::Result<()> {
    for (file, refusal) in [
        (
            b"not an image".as_slice(),
            r#"{"unmeasurable":{"reason":"The decoder was given neither a JPEG nor a PNG."}}"#,
        ),
        (
            include_bytes!("../fixtures/cmyk.jpg"),
            r#"{"unmeasurable":{"reason":"The JPEG holds CMYK colour, which the image codec does not read.","remedy":"srgb_jpeg_or_png"}}"#,
        ),
    ] {
        let out = invoke(r#"{"measure":{"max_pixels":4000,"size":{"edge":2}}}"#, file)?;
        assert_eq!(Some(0), out.status.code(), "{out:?}");
        assert!(out.stderr.is_empty(), "{out:?}");
        assert_eq!(format!("{refusal}\n").as_bytes(), out.stdout);
    }
    Ok(())
}

#[test]
fn malformed_requests_fail_without_a_reply() -> io::Result<()> {
    for (request, reason) in [
        ("{", "EOF"),
        (
            r#"{"measure":{"max_pixels":10,"size":{"edge":0}}}"#,
            "nonzero",
        ),
        (
            r#"{"measure":{"max_pixels":10,"size":{"edge":1},"extra":1}}"#,
            "unknown field",
        ),
    ] {
        let out = invoke(request, &[])?;
        assert_eq!(Some(1), out.status.code(), "{request}: {out:?}");
        assert!(out.stdout.is_empty(), "{request}: {out:?}");
        assert!(
            String::from_utf8_lossy(&out.stderr).contains(reason),
            "{request}: {out:?}"
        );
    }
    Ok(())
}
