use std::fmt;
use std::num::NonZeroU32;

use image_orientation::Orientation as Geometry;
use num_traits::ToPrimitive;
use serde::Serialize;

use crate::decode::{Frame, RegistrationError};
use crate::grid::{Degenerate, Region, extent, rounded_half_even, truncated};
use crate::letterbox::Letterbox;
use crate::metric::blur_on_edges_half;
use crate::network::{InferenceError, Network};
use crate::raster::{ResizeError, lanczos3};

#[cfg(test)]
mod tests;

const DETECTION_EDGE: f64 = 1600.0;
const MIN_BIRD_CONFIDENCE: f32 = 0.15;
const MIN_FACE_CONFIDENCE: f32 = 0.6;
const MIN_POSE_CONFIDENCE: f32 = 0.1;
const MIN_EYE_CONFIDENCE: f32 = 0.3;
const EYE_KEYPOINTS: [usize; 2] = [1, 2];
const CROP_MARGIN: f64 = 0.15;
const MIN_WINDOW_RADIUS: i64 = 48;
const WINDOW_RADIUS_SHARE: f64 = 0.08;

#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) enum Assessment {
    Eye {
        subject: Subject,
        blur_on_edges: f64,
        eye: Eye,
        stored: Result<StoredSubject, RegistrationError>,
    },
    Whole {
        subject: Subject,
        blur_on_edges: f64,
        stored: Result<StoredBox, RegistrationError>,
    },
    NoSubject,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Subject {
    Bird,
    Person,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub(crate) struct Eye {
    pub(crate) x: i64,
    pub(crate) y: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
pub(crate) struct StoredSubject {
    #[serde(flatten)]
    pub(crate) region: StoredBox,
    pub(crate) eye: (f64, f64),
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
pub(crate) struct StoredBox {
    pub(crate) frame_size: (u32, u32),
    pub(crate) bounds: [f64; 4],
}

struct DetectionResize {
    width: NonZeroU32,
    height: NonZeroU32,
    scale: f64,
}

impl DetectionResize {
    fn for_frame(width: f64, height: f64) -> Result<Self, Degenerate> {
        let scale = DETECTION_EDGE / width.max(height);
        Ok(Self {
            width: extent(rounded_half_even(width * scale)?)?,
            height: extent(rounded_half_even(height * scale)?)?,
            scale,
        })
    }
}

#[derive(Debug)]
pub(crate) enum AssessError {
    Inference(InferenceError),
    Resize(ResizeError),
    Degenerate(Degenerate),
}

impl fmt::Display for AssessError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Inference(cause) => cause.fmt(f),
            Self::Resize(cause) => cause.fmt(f),
            Self::Degenerate(cause) => cause.fmt(f),
        }
    }
}

impl std::error::Error for AssessError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Inference(cause) => Some(cause),
            Self::Resize(cause) => Some(cause),
            Self::Degenerate(cause) => Some(cause),
        }
    }
}

impl From<InferenceError> for AssessError {
    fn from(cause: InferenceError) -> Self {
        Self::Inference(cause)
    }
}

impl From<ResizeError> for AssessError {
    fn from(cause: ResizeError) -> Self {
        Self::Resize(cause)
    }
}

impl From<Degenerate> for AssessError {
    fn from(cause: Degenerate) -> Self {
        Self::Degenerate(cause)
    }
}

pub(crate) fn assess(
    frame: &Frame,
    detector: &mut impl Network,
    keypoints: &mut impl Network,
    faces: &mut impl Network,
) -> Result<Assessment, AssessError> {
    let rgb = frame.rgb();
    let (width, height) = (f64::from(rgb.width()), f64::from(rgb.height()));
    let resize = DetectionResize::for_frame(width, height)?;
    let small = lanczos3(rgb, resize.width, resize.height)?;
    let detection_input = Letterbox::of(&small)?;
    let (bird, []) = detector
        .predict(&detection_input)?
        .strongest_detection::<0>()?;
    let (detection, face_eyes) = if bird.confidence >= MIN_BIRD_CONFIDENCE {
        (bird, None)
    } else {
        let (face, eyes) = faces
            .predict(&detection_input)?
            .strongest_detection::<2>()?;
        if face.confidence < MIN_FACE_CONFIDENCE {
            return Ok(Assessment::NoSubject);
        }
        (face, Some(eyes))
    };
    let (cx, cy) = (f64::from(detection.center.0), f64::from(detection.center.1));
    let (half_w, half_h) = (
        f64::from(detection.size.0) / 2.0,
        f64::from(detection.size.1) / 2.0,
    );
    let (small_w, small_h) = (f64::from(small.width()), f64::from(small.height()));
    let corners = [(cx - half_w, cy - half_h), (cx + half_w, cy + half_h)];
    let [(left, top), (right, bottom)] =
        corners.map(|(x, y)| detection_input.content_fraction(x, y));
    let bounds = [left, top, right, bottom];
    let stored = frame.projection.map(|orientation| {
        let geometry = orientation.geometry();
        (
            geometry,
            StoredBox {
                frame_size: geometry.stored_size((rgb.width(), rgb.height())),
                bounds: geometry.stored_rectangle(bounds, (1.0, 1.0)),
            },
        )
    });
    let [(x0, y0), (x1, y1)] = corners.map(|(x, y)| {
        let (x, y) = detection_input.to_source(x, y);
        (
            x.clamp(0.0, small_w) / resize.scale,
            y.clamp(0.0, small_h) / resize.scale,
        )
    });
    let box_side = (x1.round_ties_even() - x0.round_ties_even())
        .max(y1.round_ties_even() - y0.round_ties_even());
    let (subject, eyes, span) = match face_eyes {
        Some(points) => (
            Subject::Person,
            face_landmarks(points, &detection_input, (width, height), bounds)?,
            2.0 * box_side,
        ),
        None => (
            Subject::Bird,
            [bird_eye(frame, [x0, y0, x1, y1], keypoints)?, None],
            box_side,
        ),
    };
    let luma = frame.luma();
    let Some((eye, blur_on_edges)) = sharpest_eye(frame, eyes, span)? else {
        let region = Region::clamped(
            luma,
            rounded_half_even(x0)?,
            rounded_half_even(y0)?,
            rounded_half_even(x1)?,
            rounded_half_even(y1)?,
        )?;
        return Ok(Assessment::Whole {
            subject,
            blur_on_edges: blur_on_edges_half(&luma.crop(region)?)?,
            stored: stored.map(|(_, region)| region),
        });
    };
    let index = eye.pixel_index()?;
    Ok(Assessment::Eye {
        subject,
        blur_on_edges,
        eye,
        stored: stored.map(|(geometry, region)| {
            let size = (
                f64::from(region.frame_size.0),
                f64::from(region.frame_size.1),
            );
            let (x, y) = geometry.stored_pixel_center(index, size);
            StoredSubject {
                region,
                eye: (x / size.0, y / size.1),
            }
        }),
    })
}

fn sharpest_eye(
    frame: &Frame,
    eyes: [Option<Eye>; 2],
    span: f64,
) -> Result<Option<(Eye, f64)>, Degenerate> {
    let radius = MIN_WINDOW_RADIUS.max(truncated(WINDOW_RADIUS_SHARE * span)?);
    let luma = frame.luma();
    eyes.into_iter().flatten().try_fold(None, |best, eye| {
        let window = Region::clamped(
            luma,
            eye.x - radius,
            eye.y - radius,
            eye.x + radius,
            eye.y + radius,
        )?;
        let score = blur_on_edges_half(&luma.crop(window)?)?;
        Ok(match best {
            Some((_, previous)) if previous <= score => best,
            _ => Some((eye, score)),
        })
    })
}

impl Eye {
    fn pixel_index(self) -> Result<(f64, f64), Degenerate> {
        Ok((
            self.x.to_f64().ok_or(Degenerate::OutOfRange)?,
            self.y.to_f64().ok_or(Degenerate::OutOfRange)?,
        ))
    }
}

fn face_landmarks(
    points: [[f32; 2]; 2],
    input: &Letterbox,
    (width, height): (f64, f64),
    [left, top, right, bottom]: [f64; 4],
) -> Result<[Option<Eye>; 2], Degenerate> {
    let inside = |x, y| (left..right).contains(&x) && (top..bottom).contains(&y);
    let [first, second] = points.map(|[x, y]| {
        let (x, y) = input.unclipped_content_fraction(f64::from(x), f64::from(y));
        if !inside(x, y) {
            return Ok::<_, Degenerate>(None);
        }
        let eye = Eye {
            x: rounded_half_even(x * width)?,
            y: rounded_half_even(y * height)?,
        };
        let (px, py) = Geometry::Normal.stored_pixel_center(eye.pixel_index()?, (width, height));
        Ok(inside(px / width, py / height).then_some(eye))
    });
    Ok([first?, second?])
}

fn bird_eye(
    frame: &Frame,
    [x0, y0, x1, y1]: [f64; 4],
    keypoints: &mut impl Network,
) -> Result<Option<Eye>, AssessError> {
    let rgb = frame.rgb();
    let (width, height) = (f64::from(rgb.width()), f64::from(rgb.height()));
    let margin = CROP_MARGIN * (x1 - x0).max(y1 - y0);
    let (crop_x, crop_y) = (
        (x0 - margin).max(0.0).trunc(),
        (y0 - margin).max(0.0).trunc(),
    );
    let crop = rgb.crop(Region::clamped(
        rgb,
        truncated(crop_x)?,
        truncated(crop_y)?,
        truncated((x1 + margin).min(width))?,
        truncated((y1 + margin).min(height))?,
    )?)?;
    let pose_input = Letterbox::of(&crop)?;
    let pose = keypoints.predict(&pose_input)?.strongest_pose()?;
    let eye = (pose.confidence >= MIN_POSE_CONFIDENCE)
        .then(|| {
            EYE_KEYPOINTS
                .iter()
                .filter_map(|&i| pose.keypoints.get(i))
                .filter(|keypoint| keypoint.confidence >= MIN_EYE_CONFIDENCE)
                .max_by(|a, b| a.confidence.total_cmp(&b.confidence))
        })
        .flatten();
    let Some(eye) = eye else {
        return Ok(None);
    };
    let (eye_x, eye_y) = pose_input.to_source(f64::from(eye.x), f64::from(eye.y));
    let eye = Eye {
        x: rounded_half_even(eye_x + crop_x)?,
        y: rounded_half_even(eye_y + crop_y)?,
    };
    Ok(Some(eye))
}
