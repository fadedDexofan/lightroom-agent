use std::error::Error;
use std::fs;
use std::num::NonZeroU32;
use std::path::{Path, PathBuf};
use std::process::Command;

use image_orientation::Orientation as Geometry;
use rawler::decoders::RawDecodeParams;
use rawler::rawsource::RawSource;
use serde::Deserialize;

use super::{Assessment, DetectionResize, Eye, StoredBox, StoredSubject, Unassessed, assess};
use crate::decode::{DecodeError, Frame, decode};
use crate::grid::{Degenerate, Grid};
use crate::letterbox::Letterbox;
use crate::metric::blur_on_edges_half;
use crate::network::{Candidate, InferenceError, Network, OnnxNetwork, Prediction};
use crate::orientation::Orientation;
use crate::protocol::Reply;
use crate::raster::ResizeError;
use crate::test_support::{Outcome, ScratchFolder, linear_dng};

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

fn size(n: u32) -> Outcome<NonZeroU32> {
    NonZeroU32::new(n).ok_or_else(|| "a test image needs a size".into())
}

fn grey_frame() -> Outcome<Frame> {
    let linear = Grid::new(size(3200)?, size(2000)?, vec![[0.4_f32; 3]; 3200 * 2000])?;
    Ok(Frame::developed(&linear, Orientation::Normal, Ok(()))?)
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
        Ok(()),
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
        Ok(()),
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
        prediction.strongest_detection()?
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

#[test]
fn onnx_runtime_feeds_the_assessment() -> Outcome {
    let fixtures = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures");
    let environment = ort::init().build()?;
    let mut detector = OnnxNetwork::load(&environment, &fixtures.join("constant-detector.onnx"))?;
    let mut keypoints = OnnxNetwork::load(&environment, &fixtures.join("constant-keypoints.onnx"))?;
    let measured = assess(&grey_frame()?, &mut detector, &mut keypoints)?;
    assert_eq!(
        Assessment::Assessed {
            blur_on_edges: 0.0,
            eye: Eye { x: 1600, y: 960 },
            stored: Ok(StoredSubject {
                region: StoredBox {
                    frame_size: (3200, 2000),
                    bounds: [0.45, 0.43, 0.55, 0.53]
                },
                eye: (0.500_156_25, 0.480_25),
            }),
        },
        measured
    );
    assert_eq!(
        serde_json::json!({
            "kind": "assessed", "blur_on_edges": 0.0, "eye": {"x": 1600, "y": 960},
            "stored": {"frame_size": [3200, 2000], "bounds": [0.45, 0.43, 0.55, 0.53], "eye": [0.500_156_25, 0.48025]}
        }),
        serde_json::to_value(Reply::from(measured))?
    );
    Ok(())
}

#[test]
fn a_bird_at_the_threshold_without_an_eye_keeps_its_unpadded_stored_box() -> Outcome {
    let linear = Grid::new(size(320)?, size(200)?, vec![[0.4; 3]; 320 * 200])?;
    let frame = Frame::developed(&linear, Orientation::RotatedRight, Ok(()))?;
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
    )?;
    assert_eq!(
        serde_json::json!({
            "kind": "not_assessed", "reason": "no_confident_eye",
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
    let frame = Frame::developed(&linear, Orientation::Normal, Ok(()))?;
    for (width, height, expected) in [
        (120.0, 225.0, Eye { x: 1114, y: 532 }),
        (225.0, 120.0, Eye { x: 960, y: 686 }),
    ] {
        let mut detector = Canned(Prediction::new(
            &[1, 5, 1],
            vec![320.0, 224.0, width, height, 0.9],
        )?);
        let Assessment::Assessed {
            eye, blur_on_edges, ..
        } = assess(
            &frame,
            &mut detector,
            &mut keypoints_answering(0.8, 0.9, 0.5)?,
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
    let Err(error) = assess(&grey_frame()?, &mut detector, &mut pose) else {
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
    let linear = Grid::new(size(1920)?, size(1280)?, vec![[0.4_f32; 3]; 1920 * 1280])?;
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
        let frame = Frame::developed(&linear, orientation, Ok(()))?;
        let mut detector = Canned(Prediction::new(&[1, 5, 1], detection.to_vec())?);
        let Assessment::Assessed {
            eye,
            stored: Ok(subject),
            ..
        } = assess(
            &frame,
            &mut detector,
            &mut keypoints_answering(0.8, 0.9, 0.5)?,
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
fn an_unregistered_camera_keeps_the_score_without_a_stored_box() -> Outcome {
    let folder = ScratchFolder::new()?;
    let raw = folder.path().join("synthetic.dng");
    fs::write(&raw, linear_dng(15000)?)?;
    let frame = decode(&raw, Orientation::Normal)?;
    let Assessment::Assessed { stored, .. } = assess(
        &frame,
        &mut detector_answering(0.9)?,
        &mut keypoints_answering(0.8, 0.9, 0.5)?,
    )?
    else {
        return Err("expected a measured eye".into());
    };
    assert_eq!(
        Some(serde_json::json!("unregistered_crop")),
        stored.err().map(serde_json::to_value).transpose()?
    );
    Ok(())
}

#[test]
fn no_eye_is_not_assessed() -> Outcome {
    let frame = grey_frame()?;
    let no_eye = Unassessed::NoConfidentEye(Ok(StoredBox {
        frame_size: (3200, 2000),
        bounds: [0.45, 0.43, 0.55, 0.53],
    }));
    for (case, mut detector, mut keypoints, expected) in [
        (
            "no box reaches 0.15",
            detector_answering(0.149)?,
            keypoints_answering(0.8, 0.9, 0.9)?,
            Unassessed::NoBird,
        ),
        (
            "neither eye exceeds 0.3",
            detector_answering(0.9)?,
            keypoints_answering(0.8, 0.299, 0.25)?,
            no_eye,
        ),
        (
            "the pose stays below 0.1",
            detector_answering(0.9)?,
            keypoints_answering(0.09, 0.9, 0.9)?,
            no_eye,
        ),
    ] {
        assert_eq!(
            Assessment::NotAssessed(expected),
            assess(&frame, &mut detector, &mut keypoints)?,
            "{case}"
        );
    }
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

fn models() -> Outcome<(OnnxNetwork, OnnxNetwork)> {
    let folder = required_path(MODELS_VARIABLE)?;
    let environment = ort::init().build()?;
    Ok((
        OnnxNetwork::load(&environment, &folder.join(DETECTOR_FILE))?,
        OnnxNetwork::load(&environment, &folder.join(KEYPOINTS_FILE))?,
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
) -> Outcome<([u32; 2], Assessment)> {
    assert_eq!(
        reference.sha256,
        sha256(&reference.path)?,
        "{} changed",
        reference.path.display()
    );
    let frame = decode(&reference.path, reference.orientation()?)?;
    let assessment = assess(&frame, detector, keypoints)?;
    Ok(([frame.rgb().width(), frame.rgb().height()], assessment))
}

fn camera_of(path: &Path) -> Outcome<(String, String)> {
    let raw = rawler::decode(&RawSource::new(path)?, &RawDecodeParams::default())?;
    Ok((raw.clean_make, raw.clean_model))
}

#[test]
#[ignore = "reads the photographer's labelled raws in place and the models"]
fn scores_match_the_reference_outputs() -> Outcome {
    let (mut detector, mut keypoints) = models()?;
    let frames = manifest()?;
    assert!(!frames.is_empty(), "the manifest lists no frames");
    let mut mismatches = Vec::new();
    for reference in &frames {
        let (frame_size, assessment) = worker_reading(reference, &mut detector, &mut keypoints)?;
        let agrees = frame_size == reference.frame_size
            && match (assessment, reference.eye, reference.blur_on_edges_half) {
                (
                    Assessment::Assessed {
                        blur_on_edges, eye, ..
                    },
                    Some([x, y]),
                    Some(score),
                ) => {
                    reference.eye_found
                        && (eye.x - x).pow(2) + (eye.y - y).pow(2) <= 1
                        && (blur_on_edges - score).abs() <= 0.001
                }
                (Assessment::NotAssessed(_), None, None) => !reference.eye_found,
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
    Ok(())
}
