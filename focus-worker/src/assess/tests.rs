use std::collections::BTreeMap;
use std::error::Error;
use std::fs;
use std::num::NonZeroU32;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::LazyLock;

use image_orientation::Orientation as Geometry;
use rawler::decoders::RawDecodeParams;
use rawler::rawsource::RawSource;
use serde::Deserialize;

use super::{Assessment, DetectionResize, Eye, StoredBox, StoredSubject, Subject, assess};
use crate::decode::{DecodeError, Frame, decode};
use crate::grid::{Degenerate, Grid};
use crate::letterbox::Letterbox;
use crate::metric::blur_on_edges_half;
use crate::network::{Candidate, InferenceError, Network, OnnxNetwork, Prediction};
use crate::orientation::Orientation;
use crate::protocol::Reply;
use crate::raster::ResizeError;
use crate::test_support::{Outcome, ScratchFolder, linear, linear_dng};

const MANIFEST_VARIABLE: &str = "LIGHTROOM_AGENT_FOCUS_MANIFEST";
const MODELS_VARIABLE: &str = "LIGHTROOM_AGENT_FOCUS_MODELS";
const DETECTOR_FILE: &str = "bird_detect_v1_dyn.onnx";
const KEYPOINTS_FILE: &str = "eye_pose_v0_dyn.onnx";
const PAD: f32 = 114.0 / 255.0;

struct Canned(Prediction);

impl Network for Canned {
    fn predict(&mut self, _input: &Letterbox) -> Result<Prediction, InferenceError> {
        Ok(self.0.clone())
    }
}

fn detector_answering(confidence: f32) -> Outcome<Canned> {
    Ok(Canned(Prediction::new(
        &[1, 5, 1],
        vec![320.0, 200.0, 64.0, 40.0, confidence],
    )?))
}

fn keypoints_answering(confidence: f32, left_eye: f32, right_eye: f32) -> Outcome<Canned> {
    let eye_at = [320.0, 240.0];
    let elsewhere = [10.0, 10.0];
    let keypoints = [
        (elsewhere, 0.9),
        (eye_at, left_eye),
        (eye_at, right_eye),
        (elsewhere, 0.9),
        (elsewhere, 0.9),
        (elsewhere, 0.9),
    ];
    let values = [320.0, 240.0, 100.0, 100.0, confidence]
        .into_iter()
        .chain(keypoints.into_iter().flat_map(|([x, y], c)| [x, y, c]))
        .collect();
    Ok(Canned(Prediction::new(&[1, 23, 1], values)?))
}

fn face_answering(confidence: f32, eyes: [f32; 4]) -> Outcome<Canned> {
    let mut values = vec![320.0, 200.0, 64.0, 40.0, confidence];
    values.extend(eyes);
    Ok(Canned(Prediction::new(&[1, 9, 1], values)?))
}

fn size(n: u32) -> Outcome<NonZeroU32> {
    NonZeroU32::new(n).ok_or_else(|| "a test image needs a size".into())
}

fn texture(width: u32, height: u32) -> Outcome<Grid<[f32; 3]>> {
    Ok(
        checker(width, height, (10, 10), &[])?
            .map(|value| [if value > 0.5 { 1.0 } else { 0.0 }; 3]),
    )
}

fn textured_frame() -> Outcome<Frame> {
    let linear = texture(3200, 2000)?;
    Ok(Frame::developed(&linear, Orientation::Normal)?)
}

fn checker(width: u32, height: u32, cell: (u32, u32), spots: &[(u32, u32)]) -> Outcome<Grid<f32>> {
    let cells = (0..height)
        .flat_map(|y| (0..width).map(move |x| (x, y)))
        .map(|(x, y)| {
            if spots.contains(&(x, y)) {
                0.98
            } else if (x / cell.0 + y / cell.1) % 2 == 1 {
                0.3 + 0.4
            } else {
                0.3
            }
        })
        .collect();
    Ok(Grid::new(size(width)?, size(height)?, cells)?)
}

#[test]
fn the_file_white_level_preserves_the_scene_across_bit_depths() -> Outcome {
    let folder = ScratchFolder::new()?;
    let path = folder.path().join("levels.raw");
    for (white, quarter, half) in [
        ([4000_u16; 3], 1000, 2000),
        ([4095; 3], 1024, 2048),
        ([16383; 3], 4096, 8192),
        ([65535; 3], 16384, 32768),
        ([2047, 4095, 3071], 1024, 2048),
    ] {
        let pixels = std::array::from_fn(|i| if i < 12 { quarter } else { half });
        fs::write(
            &path,
            linear(
                pixels,
                |ifd| ifd.add_tag(rawler::tags::DngTag::WhiteLevel, white),
                None,
            )?,
        )?;
        let frame = decode(&path, Orientation::Normal)?;
        assert_eq!(Some([125; 3]), frame.rgb().at(0, 0), "{white:?}");
        assert_eq!(Some([180; 3]), frame.rgb().at(0, 3), "{white:?}");
        let mean = frame.luma().cells().iter().sum::<f32>() / 24.0;
        assert!((mean - 0.598).abs() < 0.001, "{white:?}: {mean}");
    }
    Ok(())
}

#[test]
fn decodes_synthetic_raws_as_libraw_develops_them() -> Outcome {
    let folder = ScratchFolder::new()?;
    let raw = folder.path().join("synthetic.dng");
    let malformed = folder.path().join("malformed.CR3");
    fs::write(&raw, linear_dng(15000)?)?;
    fs::write(&malformed, b"not a raw file")?;

    let upright = decode(&raw, Orientation::Normal)?;
    assert_eq!((6, 4), (upright.rgb().width(), upright.rgb().height()));
    assert_eq!(
        Some([255, 255, 255]),
        upright.rgb().at(0, 0),
        "the data maximum is LibRaw's white point"
    );

    let turned = decode(&raw, Orientation::RotatedRight)?;
    assert_eq!((4, 6), (turned.rgb().width(), turned.rgb().height()));
    assert_eq!(
        Some([255, 255, 255]),
        turned.rgb().at(3, 0),
        "turned right, the top left corner is top right"
    );
    assert_eq!(upright.luma().at(0, 0), turned.luma().at(3, 0));

    fs::write(&raw, linear_dng(10000)?)?;
    let dim = decode(&raw, Orientation::Normal)?;
    assert_eq!(
        (Some([199, 199, 199]), Some([54, 54, 54])),
        (dim.rgb().at(0, 0), dim.rgb().at(1, 0)),
        "below 0.75 of 16383 the nominal white point holds, through LibRaw's BT.709 curve"
    );
    assert_eq!(Some([57, 57, 57]), upright.rgb().at(1, 0));
    let red = Frame::developed(
        &Grid::new(size(1)?, size(1)?, vec![[1.0, 0.0, 0.0]])?,
        Orientation::Normal,
    )?;
    assert_eq!(
        Some(0.2126),
        red.luma().at(0, 0),
        "luminance weighs red by BT.709"
    );

    std::assert_matches!(
        decode(&malformed, Orientation::Normal),
        Err(DecodeError::Undecodable(_))
    );
    let Err(missing @ DecodeError::Unreadable(_)) =
        decode(&folder.path().join("absent.CR3"), Orientation::Normal)
    else {
        return Err("expected an unreadable file".into());
    };
    assert!(
        missing
            .source()
            .is_some_and(<dyn Error>::is::<std::io::Error>)
    );
    assert!(missing.to_string().starts_with("the file cannot be read: "));
    let dark = Frame::developed(
        &Grid::new(size(1)?, size(1)?, vec![[0.015_625; 3]])?,
        Orientation::Normal,
    )?;
    assert_eq!(Some([17; 3]), dark.rgb().at(0, 0));
    Ok(())
}

#[test]
fn orients_frames_by_the_catalog_code() -> Outcome {
    for (code, geometry) in [
        ("AB", Geometry::Normal),
        ("BA", Geometry::MirroredHorizontally),
        ("CD", Geometry::Rotated180),
        ("DC", Geometry::MirroredVertically),
        ("CB", Geometry::Transposed),
        ("BC", Geometry::RotatedRight),
        ("AD", Geometry::Transversed),
        ("DA", Geometry::RotatedLeft),
    ] {
        let orientation: Orientation = serde_json::from_str(&format!("\"{code}\""))?;
        assert_eq!(geometry, orientation.geometry(), "{code}");
    }
    let stored = Grid::new(size(3)?, size(2)?, vec![1, 2, 3, 4, 5, 6])?;
    let shown = Orientation::RotatedRight.apply(stored)?;
    assert_eq!(
        (2, vec![4, 1, 5, 2, 6, 3]),
        (shown.width(), shown.cells().to_vec())
    );
    Ok(())
}

#[test]
fn grid_coordinates_stop_at_each_row_boundary() -> Outcome {
    let grid = Grid::new(size(3)?, size(2)?, vec![1, 2, 3, 4, 5, 6])?;
    assert_eq!(Some(3), grid.at(2, 0));
    assert_eq!(None, grid.at(3, 0));
    assert_eq!(Some(4), grid.at(0, 1));
    assert_eq!(None, grid.at(0, 2));
    Ok(())
}

#[test]
fn grid_errors_describe_the_invalid_image() -> Outcome {
    let mismatch = Grid::new(size(3)?, size(2)?, vec![1, 2])
        .err()
        .ok_or("a short grid was accepted")?;
    assert_eq!(
        "an image holds 2 pixels where 6 were expected",
        mismatch.to_string()
    );
    assert_eq!(
        "a computed coordinate or size is outside its range",
        Degenerate::OutOfRange.to_string()
    );
    assert_eq!(
        "a region to measure is empty",
        Degenerate::Empty.to_string()
    );
    Ok(())
}

#[test]
fn detection_resize_fits_the_long_edge_before_allocation() -> Outcome {
    for (width, height, expected) in [
        (6960.0, 4640.0, (1600, 1067)),
        (4640.0, 6960.0, (1067, 1600)),
    ] {
        let size = DetectionResize::for_frame(width, height)?;
        assert_eq!(expected, (size.width.get(), size.height.get()));
    }
    Ok(())
}

#[test]
fn letterboxes_frames_for_the_network() -> Outcome {
    let red = Grid::new(size(1600)?, size(1067)?, vec![[255, 0, 0]; 1600 * 1067])?;
    let landscape = Letterbox::of(&red)?;
    assert_eq!([1, 3, 448, 640], landscape.shape());
    let value = |channel: usize, x: usize, y: usize| {
        landscape
            .tensor()
            .get((channel * 448 + y) * 640 + x)
            .copied()
    };
    assert_eq!(Some(PAD), value(0, 0, 9), "ten grey rows on top");
    assert_eq!(
        Some(1.0),
        value(0, 0, 10),
        "the red channel feeds the first plane"
    );
    assert_eq!(Some(0.0), value(1, 0, 10));
    assert_eq!(Some(0.0), value(2, 0, 10));
    assert_eq!(Some(1.0), value(0, 639, 436));
    assert_eq!(Some(PAD), value(0, 639, 437), "eleven grey rows below");
    assert_eq!((0.0, 0.0), landscape.to_source(0.0, 10.0));
    assert_eq!((1600.0, 1067.5), landscape.to_source(640.0, 437.0));
    assert_eq!(
        ((0.0, 0.0), (1.0, 1.0)),
        (
            landscape.content_fraction(-1.0, 0.0),
            landscape.content_fraction(641.0, 448.0)
        )
    );

    let portrait = Letterbox::of(&Grid::new(
        size(900)?,
        size(1500)?,
        vec![[0, 0, 0]; 900 * 1500],
    )?)?;
    assert_eq!([1, 3, 640, 384], portrait.shape());
    Ok(())
}

#[test]
fn portrait_samples_blend_neighbours_between_unequal_grey_borders() -> Outcome {
    let gradient = Grid::new(
        size(2)?,
        size(3)?,
        vec![
            [0, 0, 240],
            [200, 0, 200],
            [0, 100, 160],
            [200, 100, 120],
            [0, 200, 80],
            [200, 200, 40],
        ],
    )?;
    let portrait = Letterbox::of(&gradient)?;
    assert_eq!([1, 3, 640, 448], portrait.shape());
    for (x, y, rgb) in [
        (9, 0, [114_u8, 114, 114]),
        (10, 0, [0, 0, 240]),
        (223, 159, [100, 25, 200]),
        (223, 479, [100, 175, 80]),
        (436, 639, [200, 200, 40]),
        (437, 639, [114, 114, 114]),
    ] {
        for (channel, byte) in rgb.into_iter().enumerate() {
            assert_eq!(
                Some(f32::from(byte) / 255.0),
                portrait
                    .tensor()
                    .get((channel * 640 + y) * 448 + x)
                    .copied(),
                "channel {channel} at ({x}, {y})"
            );
        }
    }
    assert_eq!((2.001_562_5, 3.0), portrait.to_source(437.0, 640.0));
    assert_eq!((1.0, 1.0), portrait.content_fraction(437.0, 640.0));
    assert_eq!((0.5, 0.5), portrait.content_fraction(223.5, 320.0));
    Ok(())
}

#[test]
fn detection_follows_the_confidence_row_even_for_a_smaller_box() -> Outcome {
    let prediction = Prediction::new(
        &[1, 5, 2],
        vec![400.0, 120.0, 300.0, 80.0, 90.0, 60.0, 70.0, 40.0, 0.2, 0.9],
    )?;
    assert_eq!(
        Candidate {
            center: (120.0, 80.0),
            size: (60.0, 40.0),
            confidence: 0.9,
        },
        prediction.strongest_detection::<0>()?.0
    );
    Ok(())
}

#[test]
fn inference_errors_identify_the_output_or_runtime_failure() -> Outcome {
    let shape = Prediction::new(&[1, 5, 2], vec![0.0; 5])
        .err()
        .ok_or("a truncated prediction was accepted")?;
    assert_eq!(
        "the model answered with the unexpected shape [1, 5, 2]",
        shape.to_string()
    );
    assert!(shape.source().is_none());
    let missing = InferenceError::MissingOutput;
    assert_eq!("the model has no output named output0", missing.to_string());
    assert!(missing.source().is_none());
    let runtime = InferenceError::from(ort::Error::new("invalid input"));
    assert_eq!("ONNX Runtime failed: invalid input", runtime.to_string());
    let cause = runtime.source().ok_or("missing ONNX Runtime cause")?;
    assert!(cause.is::<ort::Error>());
    assert_eq!("invalid input", cause.to_string());
    Ok(())
}

#[test]
fn resize_errors_preserve_the_failing_stage_and_cause() {
    for (error, stage, cause) in [
        (
            ResizeError::Buffer(fast_image_resize::ImageBufferError::InvalidBufferSize),
            "the image buffer cannot be resized",
            "Size of buffer is smaller than required",
        ),
        (
            ResizeError::Resize(fast_image_resize::ResizeError::PixelTypesAreDifferent),
            "the image cannot be resized",
            "Pixel type of source image does not match to destination image",
        ),
        (
            ResizeError::Degenerate(Degenerate::Empty),
            "the resized image is unusable",
            "a region to measure is empty",
        ),
    ] {
        assert_eq!(format!("{stage}: {cause}"), error.to_string());
        assert_eq!(
            Some(cause.to_owned()),
            error.source().map(ToString::to_string),
            "{stage}"
        );
    }
}

#[test]
fn scores_blur_on_edges_of_synthetic_checkers() -> Outcome {
    for (case, expected, window) in [
        (
            "fine checker with highlights",
            0.211_386_695_504_188_54,
            checker(101, 90, (7, 5), &[(20, 20), (21, 20), (60, 40)])?,
        ),
        (
            "coarse checker",
            0.443_886_637_687_683_1,
            checker(108, 61, (25, 19), &[])?,
        ),
    ] {
        let actual = blur_on_edges_half(&window)?;
        assert!(
            (expected - actual).abs() < 1e-5,
            "{case}: expected {expected}, got {actual}"
        );
    }
    Ok(())
}

fn load_model(path: &Path) -> Outcome<OnnxNetwork> {
    static ENVIRONMENT: LazyLock<ort::Result<ort::environment::Environment>> =
        LazyLock::new(|| ort::init().build());
    let environment = ENVIRONMENT.as_ref().map_err(ToString::to_string)?;
    Ok(OnnxNetwork::load(environment, path)?)
}

#[test]
fn onnx_runtime_feeds_the_assessment() -> Outcome {
    let fixtures = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures");
    let mut detector = load_model(&fixtures.join("constant-detector.onnx"))?;
    let mut keypoints = load_model(&fixtures.join("constant-keypoints.onnx"))?;
    let measured = assess(
        &textured_frame()?,
        &mut detector,
        &mut keypoints,
        &mut detector_answering(0.9)?,
    )?;
    let Assessment::Eye { blur_on_edges, .. } = measured else {
        return Err(format!("expected a measured eye, got {measured:?}").into());
    };
    assert!(
        (blur_on_edges - 0.203_363_6).abs() < 1e-5,
        "{blur_on_edges}"
    );
    assert_eq!(
        Assessment::Eye {
            subject: Subject::Bird,
            blur_on_edges,
            eye: Eye { x: 1600, y: 960 },
            stored: StoredSubject {
                region: StoredBox {
                    frame_size: (3200, 2000),
                    bounds: [0.45, 0.43, 0.55, 0.53]
                },
                eye: (0.500_156_25, 0.480_25),
            },
        },
        measured
    );
    assert_eq!(
        serde_json::json!({
            "kind": "assessed", "subject":"bird","reading":"eye","blur_on_edges": blur_on_edges, "eye": {"x": 1600, "y": 960},
            "stored": {"frame_size": [3200, 2000], "bounds": [0.45, 0.43, 0.55, 0.53], "eye": [0.500_156_25, 0.48025]}
        }),
        serde_json::to_value(Reply::from(measured))?
    );
    Ok(())
}

#[test]
fn a_bird_at_the_threshold_without_an_eye_keeps_its_unpadded_stored_box() -> Outcome {
    let linear = texture(320, 200)?;
    let frame = Frame::developed(&linear, Orientation::RotatedRight)?;
    let mut detector = Canned(Prediction::new(
        &[1, 5, 2],
        vec![
            90.0, 208.0, 90.0, 160.0, 20.0, 80.0, 20.0, 128.0, 0.14, 0.15,
        ],
    )?);
    let result = assess(
        &frame,
        &mut detector,
        &mut keypoints_answering(0.8, 0.2, 0.1)?,
        &mut detector_answering(0.9)?,
    )?;
    let Assessment::Whole { blur_on_edges, .. } = result else {
        return Err(format!("unexpected reading: {result:?}").into());
    };
    assert!((blur_on_edges - 0.399_007).abs() < 1e-5, "{blur_on_edges}");
    assert_eq!(
        serde_json::json!({
            "kind": "assessed", "subject": "bird", "reading": "subject", "blur_on_edges": blur_on_edges,
            "stored": {"frame_size": [320, 200], "bounds": [0.15, 0.4, 0.35, 0.6]}
        }),
        serde_json::to_value(Reply::from(result))?
    );
    Ok(())
}

#[test]
fn the_longer_span_sets_the_pose_margin_and_the_scoring_window() -> Outcome {
    let linear =
        checker(1920, 1280, (7, 11), &[])?.map(|value| [if value > 0.5 { 1.0 } else { 0.0 }; 3]);
    let frame = Frame::developed(&linear, Orientation::Normal)?;
    for (width, height, expected) in [
        (120.0, 225.0, Eye { x: 1114, y: 532 }),
        (225.0, 120.0, Eye { x: 960, y: 686 }),
    ] {
        let mut detector = Canned(Prediction::new(
            &[1, 5, 1],
            vec![320.0, 224.0, width, height, 0.9],
        )?);
        let Assessment::Eye {
            eye, blur_on_edges, ..
        } = assess(
            &frame,
            &mut detector,
            &mut keypoints_answering(0.8, 0.9, 0.5)?,
            &mut detector_answering(0.9)?,
        )?
        else {
            return Err(format!("expected a measured eye for {width} × {height}").into());
        };
        assert_eq!(expected, eye, "{width} × {height}");
        assert!(
            (blur_on_edges - 0.205_992_524_768).abs() < 1e-6,
            "{width} × {height}: {blur_on_edges}"
        );
    }
    Ok(())
}

#[test]
fn a_model_with_the_wrong_output_reports_its_shape_and_cause() -> Outcome {
    let mut detector = detector_answering(0.9)?;
    let mut pose = detector_answering(0.9)?;
    let Err(error) = assess(
        &textured_frame()?,
        &mut detector,
        &mut pose,
        &mut detector_answering(0.9)?,
    ) else {
        return Err("expected a pose inference failure".into());
    };
    assert!(
        error
            .source()
            .is_some_and(<dyn Error>::is::<InferenceError>)
    );
    assert_eq!(
        "the model answered with the unexpected shape [1, 5, 1]",
        error.to_string()
    );
    Ok(())
}

#[test]
fn a_rounded_short_side_maps_to_the_frame_edge_without_moving_the_scoring_crop() -> Outcome {
    let linear = texture(1920, 1280)?;
    for (orientation, detection, expected_eye, expected_bounds) in [
        (
            Orientation::Normal,
            [320.0, 417.0, 64.0, 40.0, 0.9],
            Eye { x: 960, y: 1225 },
            [0.45, 0.906_323_185_012, 0.55, 1.0],
        ),
        (
            Orientation::RotatedRight,
            [417.0, 320.0, 40.0, 64.0, 0.9],
            Eye { x: 1256, y: 928 },
            [0.45, 0.0, 0.55, 0.093_676_814_988],
        ),
    ] {
        let frame = Frame::developed(&linear, orientation)?;
        let mut detector = Canned(Prediction::new(&[1, 5, 1], detection.to_vec())?);
        let Assessment::Eye {
            eye,
            stored: subject,
            ..
        } = assess(
            &frame,
            &mut detector,
            &mut keypoints_answering(0.8, 0.9, 0.5)?,
            &mut detector_answering(0.9)?,
        )?
        else {
            return Err("expected a stored subject".into());
        };
        assert_eq!(expected_eye, eye, "{orientation:?}");
        assert!(
            expected_bounds
                .into_iter()
                .zip(subject.region.bounds)
                .all(|(expected, edge)| (edge - expected).abs() < 1e-12),
            "{orientation:?}: expected {expected_bounds:?}, got {:?}",
            subject.region.bounds
        );
    }
    Ok(())
}

#[test]
fn a_bird_eye_at_the_confidence_threshold_is_measured() -> Outcome {
    let measured = assess(
        &textured_frame()?,
        &mut detector_answering(0.9)?,
        &mut keypoints_answering(0.8, 0.3_f32, 0.1)?,
        &mut detector_answering(0.9)?,
    )?;
    std::assert_matches!(
        measured,
        Assessment::Eye {
            subject: Subject::Bird,
            eye: Eye { x: 1600, y: 960 },
            ..
        }
    );
    Ok(())
}

#[test]
fn a_bird_without_a_usable_eye_is_scored_over_its_box() -> Outcome {
    let frame = textured_frame()?;
    for (case, mut keypoints) in [
        (
            "the stronger eye is one f32 below 0.3",
            keypoints_answering(0.8, f32::from_bits(0x3e99_9999), 0.1)?,
        ),
        (
            "the pose stays below 0.1",
            keypoints_answering(0.09, 0.9, 0.9)?,
        ),
    ] {
        let measured = assess(
            &frame,
            &mut detector_answering(0.9)?,
            &mut keypoints,
            &mut detector_answering(0.9)?,
        )?;
        let Assessment::Whole { blur_on_edges, .. } = measured else {
            return Err(format!("unexpected reading: {measured:?}").into());
        };
        assert!((blur_on_edges - 0.147_106).abs() < 1e-5, "{blur_on_edges}");
        assert_eq!(
            serde_json::json!({
                "kind": "assessed", "subject":"bird", "reading":"subject", "blur_on_edges": blur_on_edges,
                "stored":{"frame_size":[3200,2000],"bounds":[0.45,0.43,0.55,0.53]}
            }),
            serde_json::to_value(Reply::from(measured))?,
            "{case}"
        );
    }
    Ok(())
}

fn face_with_boundary(boundary: u32, eyes: [f32; 4]) -> Outcome<Reply> {
    let pixels = (0..3200 * 2000)
        .map(|i| [if i % 3200 < boundary { 0.0 } else { 1.0 }; 3])
        .collect();
    let frame = Frame::developed(
        &Grid::new(size(3200)?, size(2000)?, pixels)?,
        Orientation::Normal,
    )?;
    Ok(assess(
        &frame,
        &mut detector_answering(0.1)?,
        &mut detector_answering(0.9)?,
        &mut face_answering(0.9, eyes)?,
    )
    .map_or_else(Reply::from, Reply::from))
}

#[test]
fn a_flat_eye_does_not_displace_a_measurable_sibling() -> Outcome {
    for eyes in [[300., 200., 340., 200.], [340., 200., 300., 200.]] {
        let reply = face_with_boundary(1700, eyes)?;
        std::assert_matches!(
            reply,
            Reply::Assessed {
                reading: crate::protocol::Reading::Eye {
                    eye: Eye { x: 1700, y: 960 },
                    ..
                },
                ..
            }
        );
    }
    Ok(())
}

#[test]
fn flat_eyes_fall_back_to_a_textured_box() -> Outcome {
    let reply = face_with_boundary(1600, [300., 200., 340., 200.])?;
    std::assert_matches!(reply, Reply::Assessed {
        reading: crate::protocol::Reading::Subject { .. }, blur_on_edges, ..
    } if blur_on_edges > 0.0);
    Ok(())
}

#[test]
fn a_flat_box_after_flat_eyes_is_unmeasurable() -> Outcome {
    let reply = face_with_boundary(0, [300., 200., 340., 200.])?;
    assert_eq!(
        serde_json::json!({"kind":"failed","error":"unmeasurable","message":"the window has no edges"}),
        serde_json::to_value(reply)?
    );
    Ok(())
}

#[test]
fn the_sharper_usable_face_eye_sets_the_window_or_the_whole_face_is_measured() -> Outcome {
    let pixels = (0..1000)
        .flat_map(|y| {
            (0..1600).map(move |x| {
                let (w, h) = if x < 800 { (25, 19) } else { (7, 11) };
                [if (x / w + y / h) % 2 == 0 { 0.0 } else { 1.0 }; 3]
            })
        })
        .collect();
    let frame = Frame::developed(
        &Grid::new(size(1600)?, size(1000)?, pixels)?,
        Orientation::Normal,
    )?;
    for (case, points, expected, blur) in [
        (
            "sharper second",
            [220.0, 188.0, 420.0, 188.0],
            Some(Eye { x: 1050, y: 450 }),
            0.210_747_316_48,
        ),
        (
            "sharper first",
            [420.0, 188.0, 220.0, 188.0],
            Some(Eye { x: 1050, y: 450 }),
            0.210_747_316_48,
        ),
        (
            "one eye outside",
            [220.0, 188.0, 480.0, 188.0],
            Some(Eye { x: 550, y: 450 }),
            0.435_354_143_38,
        ),
        (
            "neither inside",
            [150.0, 188.0, 420.0, 310.0],
            None,
            0.437_482_416_63,
        ),
    ] {
        let mut values = vec![320.0, 208.0, 320.0, 200.0, 0.6];
        values.extend(points);
        let measured = assess(
            &frame,
            &mut detector_answering(0.149)?,
            &mut detector_answering(0.9)?,
            &mut Canned(Prediction::new(&[1, 9, 1], values)?),
        )?;
        let (actual, score, region) = match measured {
            Assessment::Eye {
                subject: Subject::Person,
                eye,
                blur_on_edges,
                stored,
            } => (Some(eye), blur_on_edges, stored.region),
            Assessment::Whole {
                subject: Subject::Person,
                blur_on_edges,
                stored: region,
            } => (None, blur_on_edges, region),
            _ => return Err(format!("{case}: expected a face, got {measured:?}").into()),
        };
        assert_eq!(expected, actual, "{case}");
        assert_eq!([0.25, 0.25, 0.75, 0.75], region.bounds, "{case}");
        assert!(
            (score - blur).abs() < 1e-5,
            "{case}: expected {blur}, got {score}"
        );
    }
    Ok(())
}

#[test]
fn face_landmarks_and_pixel_centres_must_both_fit_the_sampled_box() -> Outcome {
    let linear = texture(960, 640)?;
    let frame = Frame::developed(&linear, Orientation::Normal)?;
    for (case, cx, point, expected) in [
        (
            "left of the frame before rounding",
            15.0,
            [-0.1, 200.0],
            None,
        ),
        (
            "left of face before rounding",
            320.375,
            [288.49, 200.0],
            None,
        ),
        ("above face before rounding", 320.375, [320.0, 179.99], None),
        (
            "pixel centre beyond right edge",
            320.375,
            [352.24, 200.0],
            None,
        ),
        (
            "sampled last row inside face",
            320.375,
            [320.0, 219.8],
            Some(Eye { x: 480, y: 314 }),
        ),
    ] {
        let [x, y] = point;
        let mut faces = Canned(Prediction::new(
            &[1, 9, 1],
            vec![cx, 200.0, 63.75, 40.0, 0.9, x, y, 360.0, 200.0],
        )?);
        let measured = assess(
            &frame,
            &mut detector_answering(0.1)?,
            &mut detector_answering(0.9)?,
            &mut faces,
        )?;
        let actual = match measured {
            Assessment::Eye {
                subject: Subject::Person,
                eye,
                ..
            } => Some(eye),
            Assessment::Whole {
                subject: Subject::Person,
                ..
            } => None,
            _ => return Err(format!("{case}: expected a face, got {measured:?}").into()),
        };
        assert_eq!(expected, actual, "{case}: {measured:?}");
    }
    Ok(())
}

#[test]
fn tied_face_eyes_keep_the_first_inside_the_box() -> Outcome {
    let measured = assess(
        &textured_frame()?,
        &mut detector_answering(0.149)?,
        &mut detector_answering(0.9)?,
        &mut face_answering(0.6, [310.0, 200.0, 330.0, 200.0])?,
    )?;
    let Assessment::Eye { blur_on_edges, .. } = measured else {
        return Err(format!("unexpected reading: {measured:?}").into());
    };
    assert!((blur_on_edges - 0.182_57).abs() < 1e-5, "{blur_on_edges}");
    assert_eq!(
        serde_json::json!({
            "kind":"assessed","subject":"person","reading":"eye","eye":{"x":1550,"y":960},"blur_on_edges": blur_on_edges,
            "stored":{"frame_size":[3200,2000],"bounds":[0.45,0.43,0.55,0.53],"eye":[0.484_531_25,0.48025]}
        }),
        serde_json::to_value(Reply::from(measured))?
    );
    Ok(())
}

#[test]
fn no_detection_is_not_assessed() -> Outcome {
    let measured = assess(
        &textured_frame()?,
        &mut detector_answering(0.149)?,
        &mut keypoints_answering(0.8, 0.9, 0.9)?,
        &mut face_answering(0.599, [310., 200., 330., 200.])?,
    )?;
    assert_eq!(
        serde_json::json!({"kind":"not_assessed","reason":"no_subject"}),
        serde_json::to_value(Reply::from(measured))?
    );
    Ok(())
}

#[test]
#[ignore = "requires the converted focus models"]
fn the_portrait_has_an_eye_inside_the_detected_face() -> Outcome {
    let (mut detector, mut keypoints, mut faces) = models()?;
    let portrait = image::open("../tests/e2e/live/fixtures/portrait_cc0.jpg")?
        .thumbnail(800, 1000)
        .into_rgb32f();
    let linear = |channel: f32| {
        if channel < 0.081 {
            channel / 4.5
        } else {
            ((channel + 0.099) / 1.099).powf(1.0 / 0.45)
        }
    };
    let pixels = Grid::new(
        size(portrait.width())?,
        size(portrait.height())?,
        portrait.pixels().map(|pixel| pixel.0.map(linear)).collect(),
    )?;
    let frame = Frame::developed(&pixels, Orientation::Normal)?;
    assert!(
        frame
            .rgb()
            .cells()
            .iter()
            .zip(portrait.pixels())
            .all(|(rgb, pixel)| {
                rgb.iter().zip(pixel.0).all(|(&channel, original)| {
                    (f32::from(channel) - original * 255.0).abs() <= 1.0
                })
            }),
        "the developed portrait must reproduce the JPEG levels within one code value"
    );
    let measured = assess(&frame, &mut detector, &mut keypoints, &mut faces)?;
    let Assessment::Eye {
        subject: Subject::Person,
        blur_on_edges,
        stored,
        ..
    } = measured
    else {
        return Err(format!("expected a measured person eye, got {measured:?}").into());
    };
    let [left, top, right, bottom] = stored.region.bounds;
    let (x, y) = stored.eye;
    assert!(
        (left..right).contains(&x) && (top..bottom).contains(&y),
        "{measured:?}"
    );
    assert!(
        (0.0..1.0).contains(&blur_on_edges) && blur_on_edges > 0.0,
        "{measured:?}"
    );
    Ok(())
}

#[derive(Debug, Deserialize)]
struct Manifest {
    frames: Vec<Reference>,
}

#[derive(Debug, Deserialize)]
struct Reference {
    path: PathBuf,
    sha256: String,
    exif_orientation: u16,
    catalog_orientation: Option<Orientation>,
    frame_size: [u32; 2],
    bird_box: Option<[f64; 4]>,
    eye_found: bool,
    eye: Option<[i64; 2]>,
    blur_on_edges_half: Option<f64>,
}

fn required_path(variable: &str) -> Outcome<PathBuf> {
    std::env::var_os(variable)
        .map(PathBuf::from)
        .ok_or_else(|| format!("set {variable} to run this test").into())
}

fn manifest() -> Outcome<Vec<Reference>> {
    let manifest: Manifest = serde_json::from_slice(&fs::read(required_path(MANIFEST_VARIABLE)?)?)?;
    Ok(manifest.frames)
}

fn models() -> Outcome<(OnnxNetwork, OnnxNetwork, OnnxNetwork)> {
    let folder = required_path(MODELS_VARIABLE)?;
    Ok((
        load_model(&folder.join(DETECTOR_FILE))?,
        load_model(&folder.join(KEYPOINTS_FILE))?,
        load_model(&folder.join("yunet_2023mar_dyn.onnx"))?,
    ))
}

fn sha256(path: &Path) -> Outcome<String> {
    let output = Command::new("shasum")
        .args(["-a", "256"])
        .arg(path)
        .output()?;
    String::from_utf8(output.stdout)?
        .split_whitespace()
        .next()
        .map(str::to_owned)
        .ok_or_else(|| format!("shasum gave no digest for {}", path.display()).into())
}

impl Reference {
    fn orientation(&self) -> Outcome<Orientation> {
        match (self.catalog_orientation, self.exif_orientation) {
            (Some(recorded), _) => Ok(recorded),
            (None, 1) => Ok(Orientation::Normal),
            (None, 3) => Ok(Orientation::Rotated180),
            (None, 6) => Ok(Orientation::RotatedRight),
            (None, 8) => Ok(Orientation::RotatedLeft),
            (None, other) => {
                Err(format!("no reference frame carries the EXIF orientation {other}").into())
            }
        }
    }

    fn is_portrait_cr3_with_catalog_orientation(&self) -> bool {
        let [width, height] = self.frame_size;
        self.catalog_orientation.is_some()
            && height > width
            && self
                .path
                .extension()
                .is_some_and(|extension| extension.eq_ignore_ascii_case("cr3"))
    }
}

fn worker_reading(
    reference: &Reference,
    detector: &mut OnnxNetwork,
    keypoints: &mut OnnxNetwork,
    faces: &mut OnnxNetwork,
) -> Outcome<([u32; 2], Assessment)> {
    assert_eq!(
        reference.sha256,
        sha256(&reference.path)?,
        "{} changed",
        reference.path.display()
    );
    let frame = decode(&reference.path, reference.orientation()?)?;
    let assessment = assess(&frame, detector, keypoints, faces)?;
    Ok(([frame.rgb().width(), frame.rgb().height()], assessment))
}

fn camera_of(path: &Path) -> Outcome<(String, String)> {
    let raw = rawler::decode(&RawSource::new(path)?, &RawDecodeParams::default())?;
    Ok((raw.clean_make, raw.clean_model))
}

#[test]
#[ignore = "reads the photographer's labelled raws in place and the models"]
fn scores_match_the_reference_outputs() -> Outcome {
    let (mut detector, mut keypoints, mut faces) = models()?;
    let frames = manifest()?;
    assert!(!frames.is_empty(), "the manifest lists no frames");
    let mut mismatches = Vec::new();
    let mut readings = BTreeMap::new();
    for reference in &frames {
        let (frame_size, assessment) =
            worker_reading(reference, &mut detector, &mut keypoints, &mut faces)?;
        readings.insert(&reference.path, Reply::from(assessment));
        let score_matches = |score: f64| {
            reference
                .blur_on_edges_half
                .is_some_and(|expected| (score - expected).abs() <= 0.001)
        };
        let agrees = frame_size == reference.frame_size
            && match (assessment, reference.eye) {
                (
                    Assessment::Eye {
                        subject: Subject::Bird,
                        blur_on_edges,
                        eye,
                        ..
                    },
                    Some([x, y]),
                ) => {
                    reference.eye_found
                        && (eye.x - x).pow(2) + (eye.y - y).pow(2) <= 1
                        && score_matches(blur_on_edges)
                }
                (
                    Assessment::Whole {
                        subject: Subject::Bird,
                        blur_on_edges,
                        ..
                    },
                    None,
                ) => {
                    !reference.eye_found
                        && reference.bird_box.is_some()
                        && score_matches(blur_on_edges)
                }
                (Assessment::NoSubject, None) => {
                    !reference.eye_found
                        && reference.bird_box.is_none()
                        && reference.blur_on_edges_half.is_none()
                }
                _ => false,
            };
        if !agrees {
            mismatches.push(format!(
                "{}: worker {frame_size:?} {assessment:?}, reference {:?} eye {:?} score {:?}",
                reference.path.display(),
                reference.frame_size,
                reference.eye,
                reference.blur_on_edges_half
            ));
        }
    }
    assert!(
        mismatches.is_empty(),
        "{} of {} frames differ:\n{}",
        mismatches.len(),
        frames.len(),
        mismatches.join("\n")
    );
    let mut rotated_r7 = false;
    for reference in frames
        .iter()
        .filter(|r| r.is_portrait_cr3_with_catalog_orientation())
    {
        rotated_r7 |= camera_of(&reference.path)? == ("Canon".to_owned(), "EOS R7".to_owned());
    }
    assert!(
        rotated_r7,
        "the reference manifest holds no portrait R7 CR3 with its catalog orientation"
    );
    if let Some(path) = std::env::var_os("LIGHTROOM_AGENT_FOCUS_READINGS") {
        serde_json::to_writer(fs::File::create_new(path)?, &readings)?;
    }
    Ok(())
}
