use std::fmt;
use std::path::Path;

use ort::session::Session;
use ort::session::builder::AutoDevicePolicy;
use ort::value::TensorRef;

use crate::letterbox::Letterbox;

const INPUT: &str = "images";
const OUTPUT: &str = "output0";
const BOX_ROWS: usize = 4;
const KEYPOINT_COUNT: usize = 6;
const KEYPOINT_ROWS: usize = 3 * KEYPOINT_COUNT;
const DETECTION_ROWS: usize = BOX_ROWS + 1;
const POSE_ROWS: usize = DETECTION_ROWS + KEYPOINT_ROWS;

#[derive(Debug)]
pub(crate) enum InferenceError {
    Runtime(ort::Error),
    MissingOutput,
    UnexpectedShape(Vec<i64>),
}

impl fmt::Display for InferenceError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Runtime(cause) => write!(f, "ONNX Runtime failed: {cause}"),
            Self::MissingOutput => write!(f, "the model has no output named {OUTPUT}"),
            Self::UnexpectedShape(shape) => {
                write!(f, "the model answered with the unexpected shape {shape:?}")
            }
        }
    }
}

impl std::error::Error for InferenceError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Runtime(cause) => Some(cause),
            Self::MissingOutput | Self::UnexpectedShape(_) => None,
        }
    }
}

impl From<ort::Error> for InferenceError {
    fn from(cause: ort::Error) -> Self {
        Self::Runtime(cause)
    }
}

pub(crate) trait Network {
    fn predict(&mut self, input: &Letterbox) -> Result<Prediction, InferenceError>;
}

#[derive(Debug)]
pub(crate) struct OnnxNetwork {
    session: Session,
}

impl OnnxNetwork {
    pub(crate) fn load(
        environment: &ort::environment::Environment,
        path: &Path,
    ) -> Result<Self, ort::Error> {
        Ok(Self {
            session: Session::builder(environment)?
                .with_auto_device(AutoDevicePolicy::PreferCPU)?
                .commit_from_file(path)?,
        })
    }
}

impl Network for OnnxNetwork {
    fn predict(&mut self, input: &Letterbox) -> Result<Prediction, InferenceError> {
        let tensor = TensorRef::from_array_view((input.shape(), input.tensor()))?;
        let outputs = self.session.run(ort::inputs![INPUT => tensor])?;
        let (shape, values) = outputs
            .get(OUTPUT)
            .ok_or(InferenceError::MissingOutput)?
            .try_extract_tensor::<f32>()?;
        Prediction::new(shape, values.to_vec())
    }
}

#[derive(Debug, Clone, PartialEq)]
pub(crate) struct Prediction {
    shape: Vec<i64>,
    rows: usize,
    candidates: usize,
    values: Vec<f32>,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) struct Candidate {
    pub(crate) confidence: f32,
    pub(crate) center: (f32, f32),
    pub(crate) size: (f32, f32),
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) struct Keypoint {
    pub(crate) x: f32,
    pub(crate) y: f32,
    pub(crate) confidence: f32,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) struct Pose {
    pub(crate) confidence: f32,
    pub(crate) keypoints: [Keypoint; KEYPOINT_COUNT],
}

impl Prediction {
    pub(crate) fn new(shape: &[i64], values: Vec<f32>) -> Result<Self, InferenceError> {
        let unexpected = || InferenceError::UnexpectedShape(shape.to_vec());
        let [1, rows, candidates] = *shape else {
            return Err(unexpected());
        };
        let rows = usize::try_from(rows).map_err(|_| unexpected())?;
        let candidates = usize::try_from(candidates).map_err(|_| unexpected())?;
        if rows.checked_mul(candidates) == Some(values.len()) && candidates > 0 {
            Ok(Self {
                shape: shape.to_vec(),
                rows,
                candidates,
                values,
            })
        } else {
            Err(unexpected())
        }
    }

    fn unexpected(&self) -> InferenceError {
        InferenceError::UnexpectedShape(self.shape.clone())
    }

    fn column(&self, candidate: usize) -> Vec<f32> {
        self.values
            .iter()
            .skip(candidate)
            .step_by(self.candidates)
            .copied()
            .collect()
    }

    fn strongest_column(&self, rows: usize) -> Result<Vec<f32>, InferenceError> {
        if self.rows != rows {
            return Err(self.unexpected());
        }
        let strongest = self
            .values
            .iter()
            .skip(BOX_ROWS * self.candidates)
            .take(self.candidates)
            .enumerate()
            .max_by(|(_, a), (_, b)| a.total_cmp(b))
            .map(|(index, _)| index)
            .ok_or_else(|| self.unexpected())?;
        Ok(self.column(strongest))
    }

    pub(crate) fn strongest_detection<const EYES: usize>(
        &self,
    ) -> Result<(Candidate, [[f32; 2]; EYES]), InferenceError> {
        let column = self.strongest_column(DETECTION_ROWS + 2 * EYES)?;
        let [cx, cy, w, h, confidence, ref points @ ..] = *column else {
            return Err(self.unexpected());
        };
        let (pairs, _) = points.as_chunks::<2>();
        let eyes = pairs.try_into().map_err(|_| self.unexpected())?;
        Ok((
            Candidate {
                confidence,
                center: (cx, cy),
                size: (w, h),
            },
            eyes,
        ))
    }

    pub(crate) fn strongest_pose(&self) -> Result<Pose, InferenceError> {
        let column = self.strongest_column(POSE_ROWS)?;
        let [_, _, _, _, confidence, ref points @ ..] = *column else {
            return Err(self.unexpected());
        };
        let (triples, _) = points.as_chunks::<3>();
        let keypoints = triples
            .iter()
            .map(|&[x, y, confidence]| Keypoint { x, y, confidence })
            .collect::<Vec<_>>()
            .try_into()
            .map_err(|_| self.unexpected())?;
        Ok(Pose {
            confidence,
            keypoints,
        })
    }
}
