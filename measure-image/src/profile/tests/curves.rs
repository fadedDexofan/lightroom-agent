use super::{PROBE_REFUSAL, ProfileTag, desc, profile, refusal};
use crate::profile::{ColourSource, Space, Tag, curve_of, read_profile, srgb_decode, srgb_encode};
use crate::refusal::Refusal;

fn sampled(entries: &[u16]) -> Vec<u8> {
    let mut body = b"curv\0\0\0\0".to_vec();
    body.extend(
        u32::try_from(entries.len())
            .unwrap_or_default()
            .to_be_bytes(),
    );
    body.extend(entries.iter().flat_map(|v| v.to_be_bytes()));
    body
}

fn parametric(kind: u16, parameters: &[i32]) -> Vec<u8> {
    let mut body = b"para\0\0\0\0".to_vec();
    body.extend(kind.to_be_bytes());
    body.extend([0; 2]);
    body.extend(parameters.iter().flat_map(|v| v.to_be_bytes()));
    body
}

#[test]
fn decodes_identity_gamma_and_interpolated_samples_including_the_last_entry() {
    for (entries, expected) in [
        (&[][..], [0.25, 0.75, 1.0]),
        (&[512], [0.0625, 0.5625, 1.0]),
        (&[0, 13_107, 65_535], [0.1, 0.6, 1.0]),
    ] {
        let body = sampled(entries);
        let curve = curve_of(Some(&Tag {
            kind: b"curv",
            body: &body,
        }));
        for (x, want) in [0.25, 0.75, 1.0].into_iter().zip(expected) {
            let actual = curve.as_ref().and_then(|curve| curve.eval(x));
            assert!(
                actual.is_some_and(|v| (v - want).abs() < 1e-12),
                "{entries:?} at {x}: expected {want}, got {actual:?}"
            );
        }
    }
}

#[test]
fn evaluates_signed_parametric_curves_at_and_around_their_breakpoints() {
    for (kind, params, expected) in [
        (0, &[131_072][..], [0.015_625, 0.0625, 0.140_625]),
        (1, &[131_072, 131_072, -32_768], [0.0, 0.0, 0.0625]),
        (1, &[131_072, 131_072, 32_768], [0.5625, 1.0, 1.5625]),
        (
            2,
            &[131_072, 131_072, -32_768, 8192],
            [0.125, 0.125, 0.1875],
        ),
        (
            2,
            &[131_072, 131_072, 32_768, 8192],
            [0.6875, 1.125, 1.6875],
        ),
        (3, &[32_768, 131_072, -32_768, 8192, 8192], [0.0, 0.0, 0.5]),
        (
            3,
            &[131_072, 131_072, -16_384, 8192, 16_384],
            [0.015_625, 0.0625, 0.25],
        ),
        (
            4,
            &[131_072, 131_072, -16_384, 8192, 16_384, 4096, 2048],
            [0.046_875, 0.125, 0.3125],
        ),
    ] {
        let mut body = parametric(kind, params);
        let curve = curve_of(Some(&Tag {
            kind: b"para",
            body: &body,
        }));
        for (x, want) in [0.125, 0.25, 0.375].into_iter().zip(expected) {
            assert_eq!(
                Some(want),
                curve.as_ref().and_then(|curve| curve.eval(x)),
                "type {kind}, {params:?} at {x}"
            );
        }
        body.pop();
        assert!(
            curve_of(Some(&Tag {
                kind: b"para",
                body: &body
            }))
            .is_none(),
            "short type {kind}"
        );
    }
}

#[test]
fn follows_each_srgb_branch_at_the_transfer_thresholds() {
    for (encoded, linear) in [
        (0.04, 0.003_095_975_232),
        (0.04045, 0.003_130_804_954),
        (0.041, 0.003_174_278_709),
    ] {
        let actual = srgb_decode(encoded);
        assert!(
            (actual - linear).abs() < 1e-12,
            "{encoded}: expected {linear}, got {actual}"
        );
    }
    for (linear, encoded) in [
        (0.0031, 0.040_052),
        (0.003_130_8, 0.040_449_936),
        (0.0032, 0.041_323_358_627),
    ] {
        let actual = srgb_encode(linear);
        assert!(
            (actual - encoded).abs() < 1e-12,
            "{linear}: expected {encoded}, got {actual}"
        );
    }
}

fn rgb_tags(colorants: [[i32; 3]; 3], curve: &[u8]) -> Vec<ProfileTag> {
    let [red, green, blue] = colorants.map(|xyz| {
        let mut body = b"XYZ \0\0\0\0".to_vec();
        body.extend(xyz.into_iter().flat_map(i32::to_be_bytes));
        body
    });
    vec![
        (b"desc", None, desc(" Probe ")),
        (b"rXYZ", None, red),
        (b"gXYZ", None, green),
        (b"bXYZ", None, blue),
        (b"rTRC", None, curve.to_vec()),
        (b"gTRC", None, curve.to_vec()),
        (b"bTRC", None, curve.to_vec()),
    ]
}

const ADOBE: [[i32; 3]; 3] = [
    [39960, 20389, 1276],
    [13453, 41004, 3989],
    [9777, 4143, 48795],
];

#[test]
fn only_a_complete_tag_header_can_replace_an_earlier_icc_entry() -> Result<(), Refusal> {
    for (signature, kind, replacement) in [
        (b"rTRC", b"curv", None),
        (b"rXYZ", b"XYZ ", None),
        (b"desc", b"desc", Some("Adobe RGB (1998)")),
    ] {
        for (size, name) in [(4, Some("Probe")), (7, Some("Probe")), (8, replacement)] {
            let mut tags = rgb_tags(ADOBE, &sampled(&[563]));
            let mut body = kind.to_vec();
            body.resize(size, 0);
            tags.push((signature, None, body));
            let icc = profile(&tags);
            let case = format!("{}, {size} bytes", String::from_utf8_lossy(signature));
            if let Some(expected) = name {
                let reading = read_profile(&ColourSource {
                    icc: Some(&icc),
                    srgb_chunk: false,
                    exif_adobe_rgb: false,
                })?;
                assert_eq!(Space::AdobeRgb, reading.space, "{case}");
                assert_eq!(Some(expected), reading.report.name.as_deref(), "{case}");
            } else {
                assert_eq!(PROBE_REFUSAL, refusal(&icc), "{case}");
            }
        }
    }
    Ok(())
}

#[test]
fn requires_rgb_xyz_colorants_and_matching_curves_even_with_the_same_description()
-> Result<(), Refusal> {
    let rgb = |colorants, curve: &[u8]| profile(&rgb_tags(colorants, curve));
    let srgb = [
        [28576, 14581, 912],
        [25239, 46983, 6361],
        [9375, 3972, 46787],
    ];
    let table = sampled(&[
        0, 338, 940, 1923, 3334, 5215, 7603, 10530, 14027, 18122, 22840, 28206, 34243, 40975,
        48420, 56601, 65535,
    ]);
    let mut truncated = table.clone();
    truncated.splice(8..12, 18_u32.to_be_bytes());
    let padded = [table.as_slice(), &[0, 0]].concat();
    let mut gamma = sampled(&[563]);
    gamma.extend([0; 2]);
    let mut power = parametric(0, &[144_128]);
    power.extend([0; 4]);
    let mut replaced = rgb_tags(ADOBE, &gamma);
    replaced.insert(0, (b"rTRC", None, b"curv\0\0\0\0".to_vec()));
    for (icc, expected) in [
        (rgb(srgb, &table), Space::Srgb),
        (rgb(srgb, &padded), Space::Srgb),
        (profile(&replaced), Space::AdobeRgb),
        (rgb(ADOBE, &gamma), Space::AdobeRgb),
        (rgb(ADOBE, &power), Space::AdobeRgb),
    ] {
        let reading = read_profile(&ColourSource {
            icc: Some(&icc),
            srgb_chunk: false,
            exif_adobe_rgb: false,
        })?;
        assert_eq!(expected, reading.space);
        assert_eq!(
            Some("Probe"),
            serde_json::json!(reading.report)
                .get("name")
                .and_then(serde_json::Value::as_str)
        );
    }
    let mut wrong_space = rgb(srgb, &table);
    if let Some(space) = wrong_space.get_mut(16..20) {
        space.copy_from_slice(b"CMYK");
    }
    let mut wrong_kind = rgb(srgb, &table);
    if let Some(kind) = wrong_kind
        .as_chunks_mut::<4>()
        .0
        .iter_mut()
        .skip(33)
        .find(|v| **v == *b"XYZ ")
    {
        kind.copy_from_slice(b"data");
    }
    for (name, icc) in [
        ("input space", wrong_space),
        ("colorant type", wrong_kind),
        ("18 declared samples, 17 present", rgb(srgb, &truncated)),
        ("identity", rgb(srgb, &sampled(&[]))),
        ("gamma", rgb(srgb, &gamma)),
        ("primaries", rgb(ADOBE, &table)),
    ] {
        assert_eq!(PROBE_REFUSAL, refusal(&icc), "{name}");
    }
    Ok(())
}
