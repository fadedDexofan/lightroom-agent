use serde::Serialize;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Remedy {
    Srgb,
    SrgbJpegOrPng,
    EightBit,
}

#[derive(Debug)]
pub(crate) enum Refusal {
    TooManyPixels {
        width: usize,
        height: usize,
    },
    OutOfMemory,
    Unmeasurable {
        reason: String,
        remedy: Option<Remedy>,
    },
}

impl Refusal {
    pub(crate) fn because(reason: impl Into<String>) -> Self {
        Self::Unmeasurable {
            reason: reason.into(),
            remedy: None,
        }
    }

    pub(crate) fn remedied(reason: impl Into<String>, remedy: Remedy) -> Self {
        Self::Unmeasurable {
            reason: reason.into(),
            remedy: Some(remedy),
        }
    }
}
