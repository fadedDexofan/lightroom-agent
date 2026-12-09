#[derive(Debug)]
pub(crate) enum Refusal {
    TooManyPixels { width: usize, height: usize },
    OutOfMemory,
    Unmeasurable(String),
}

impl Refusal {
    pub(crate) fn because(reason: impl Into<String>) -> Self {
        Self::Unmeasurable(reason.into())
    }
}
