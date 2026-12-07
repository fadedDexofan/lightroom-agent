use std::fs;
use std::num::NonZeroU32;
use std::path::{Path, PathBuf};
use std::process::Command;

use rawler::decoders::RawDecodeParams;
use rawler::rawsource::RawSource;
use serde::Deserialize;

use super::{Assessment, Eye, Unassessed, assess};
use crate::decode::{DecodeError, Frame, decode};
use crate::grid::Grid;
use crate::letterbox::Letterbox;
use crate::metric::blur_on_edges_half;
use crate::network::{InferenceError, Network, OnnxNetwork, Prediction};
use crate::orientation::Orientation;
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

fn check_decoding() -> Outcome {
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
    std::assert_matches!(
        decode(&folder.path().join("absent.CR3"), Orientation::Normal),
        Err(DecodeError::Unreadable(_))
    );
    Ok(())
}

fn check_orientations() -> Outcome {
    let stored = Grid::new(size(3)?, size(2)?, vec![1, 2, 3, 4, 5, 6])?;
    for (orientation, expected) in [
        (Orientation::Normal, (3, vec![1, 2, 3, 4, 5, 6])),
        (
            Orientation::MirroredHorizontally,
            (3, vec![3, 2, 1, 6, 5, 4]),
        ),
        (Orientation::Rotated180, (3, vec![6, 5, 4, 3, 2, 1])),
        (Orientation::MirroredVertically, (3, vec![4, 5, 6, 1, 2, 3])),
        (Orientation::Transposed, (2, vec![1, 4, 2, 5, 3, 6])),
        (Orientation::RotatedRight, (2, vec![4, 1, 5, 2, 6, 3])),
        (Orientation::Transversed, (2, vec![6, 3, 5, 2, 4, 1])),
        (Orientation::RotatedLeft, (2, vec![3, 6, 2, 5, 1, 4])),
    ] {
        let shown = orientation.apply(stored.clone())?;
        assert_eq!(
            expected,
            (shown.width(), shown.cells().to_vec()),
            "{orientation:?}"
        );
    }
    Ok(())
}

fn check_letterbox() -> Outcome {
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

    let portrait = Letterbox::of(&Grid::new(
        size(900)?,
        size(1500)?,
        vec![[0, 0, 0]; 900 * 1500],
    )?)?;
    assert_eq!([1, 3, 640, 384], portrait.shape());
    Ok(())
}

fn check_metric() -> Outcome {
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

fn check_eye_mapping() -> Outcome {
    let assessment = assess(
        &grey_frame()?,
        &mut detector_answering(0.9)?,
        &mut keypoints_answering(0.8, 0.9, 0.5)?,
    )?;
    assert_eq!(
        Assessment::Assessed {
            blur_on_edges: 0.0,
            eye: Eye { x: 1600, y: 960 }
        },
        assessment
    );
    Ok(())
}

#[test]
fn synthetic_pipeline_checks() -> Outcome {
    check_decoding()?;
    check_orientations()?;
    check_letterbox()?;
    check_metric()?;
    check_eye_mapping()
}

#[test]
fn onnx_runtime_feeds_the_assessment() -> Outcome {
    let fixtures = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures");
    let environment = ort::init().build()?;
    let mut detector = OnnxNetwork::load(&environment, &fixtures.join("constant-detector.onnx"))?;
    let mut keypoints = OnnxNetwork::load(&environment, &fixtures.join("constant-keypoints.onnx"))?;
    assert_eq!(
        Assessment::Assessed {
            blur_on_edges: 0.0,
            eye: Eye { x: 1600, y: 960 }
        },
        assess(&grey_frame()?, &mut detector, &mut keypoints)?
    );
    Ok(())
}

#[test]
fn no_eye_is_not_assessed() -> Outcome {
    let frame = grey_frame()?;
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
            Unassessed::NoConfidentEye,
        ),
        (
            "the pose stays below 0.1",
            detector_answering(0.9)?,
            keypoints_answering(0.09, 0.9, 0.9)?,
            Unassessed::NoConfidentEye,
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
                (Assessment::Assessed { blur_on_edges, eye }, Some([x, y]), Some(score)) => {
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
    Ok(())
}

fn camera_of(path: &Path) -> Outcome<(String, String)> {
    let raw = rawler::decode(&RawSource::new(path)?, &RawDecodeParams::default())?;
    Ok((raw.clean_make, raw.clean_model))
}

#[test]
#[ignore = "reads a vertical R7 CR3 in place and the models"]
fn vertical_r7_cr3_is_rotated() -> Outcome {
    let (mut detector, mut keypoints) = models()?;
    let mut checked = 0;
    for reference in manifest()? {
        if !reference.is_portrait_cr3_with_catalog_orientation()
            || camera_of(&reference.path)? != ("Canon".to_owned(), "EOS R7".to_owned())
        {
            continue;
        }
        let (frame_size, assessment) = worker_reading(&reference, &mut detector, &mut keypoints)?;
        assert_eq!(
            reference.frame_size,
            frame_size,
            "{}",
            reference.path.display()
        );
        assert_eq!(
            reference.eye_found,
            matches!(assessment, Assessment::Assessed { .. }),
            "{}",
            reference.path.display()
        );
        checked += 1;
    }
    assert_ne!(
        0, checked,
        "the reference manifest holds no portrait R7 CR3 with its catalog orientation"
    );
    Ok(())
}
