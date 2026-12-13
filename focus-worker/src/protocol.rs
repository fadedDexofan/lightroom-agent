use std::io::{self, BufRead, Write};
use std::path::PathBuf;

use serde::{Deserialize, Serialize};

use crate::assess::{AssessError, Assessment, Unassessed, assess};
use crate::decode::{DecodeError, decode};
use crate::network::Network;
use crate::orientation::Orientation;

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Request {
    path: PathBuf,
    orientation: Orientation,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub(crate) struct EyePosition {
    x: i64,
    y: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Reason {
    NoBird,
    NoConfidentEye,
    Undecodable,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Failure {
    BadRequest,
    Unreadable,
    Inference,
    Unmeasurable,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub(crate) enum Reply {
    Assessed {
        blur_on_edges: f64,
        eye: EyePosition,
    },
    NotAssessed {
        reason: Reason,
        #[serde(skip_serializing_if = "Option::is_none")]
        detail: Option<String>,
    },
    Failed {
        error: Failure,
        message: String,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub(crate) enum Startup {
    Ready {
        version: &'static str,
    },
    StartupFailed {
        version: &'static str,
        message: String,
    },
}

impl From<Assessment> for Reply {
    fn from(assessment: Assessment) -> Self {
        match assessment {
            Assessment::Assessed {
                blur_on_edges, eye, ..
            } => Self::Assessed {
                blur_on_edges,
                eye: EyePosition { x: eye.x, y: eye.y },
            },
            Assessment::NotAssessed(Unassessed::NoBird) => Self::NotAssessed {
                reason: Reason::NoBird,
                detail: None,
            },
            Assessment::NotAssessed(Unassessed::NoConfidentEye) => Self::NotAssessed {
                reason: Reason::NoConfidentEye,
                detail: None,
            },
        }
    }
}

impl From<DecodeError> for Reply {
    fn from(error: DecodeError) -> Self {
        match error {
            DecodeError::Unreadable(_) => Self::Failed {
                error: Failure::Unreadable,
                message: error.to_string(),
            },
            DecodeError::Undecodable(_)
            | DecodeError::DevelopPanicked(_)
            | DecodeError::NotThreeColour
            | DecodeError::Degenerate(_) => Self::NotAssessed {
                reason: Reason::Undecodable,
                detail: Some(error.to_string()),
            },
        }
    }
}

impl From<AssessError> for Reply {
    fn from(error: AssessError) -> Self {
        let kind = match error {
            AssessError::Inference(_) => Failure::Inference,
            AssessError::Resize(_) | AssessError::Degenerate(_) => Failure::Unmeasurable,
        };
        Self::Failed {
            error: kind,
            message: error.to_string(),
        }
    }
}

fn answer(line: &str, detector: &mut impl Network, keypoints: &mut impl Network) -> Reply {
    match serde_json::from_str::<Request>(line) {
        Err(error) => Reply::Failed {
            error: Failure::BadRequest,
            message: error.to_string(),
        },
        Ok(request) => match decode(&request.path, request.orientation) {
            Err(error) => error.into(),
            Ok(frame) => assess(&frame, detector, keypoints).map_or_else(Reply::from, Reply::from),
        },
    }
}

pub(crate) fn send(out: &mut impl Write, message: &impl Serialize) -> io::Result<()> {
    serde_json::to_writer(&mut *out, message)?;
    out.write_all(b"\n")?;
    out.flush()
}

pub(crate) fn serve(
    input: impl BufRead,
    out: &mut impl Write,
    detector: &mut impl Network,
    keypoints: &mut impl Network,
) -> io::Result<()> {
    for line in input.lines() {
        send(out, &answer(&line?, detector, keypoints))?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::error::Error;

    use serde_json::{Value, json};

    use std::fs;

    use super::{Reply, answer, serve};
    use crate::assess::{Assessment, Eye, Unassessed};
    use crate::decode::DecodeError;
    use crate::letterbox::Letterbox;
    use crate::network::{InferenceError, Network, Prediction};
    use crate::test_support::{Outcome, ScratchFolder, dng_that_panics_rawler};

    struct Unreached;

    impl Network for Unreached {
        fn predict(&mut self, _input: &Letterbox) -> Result<Prediction, InferenceError> {
            Err(InferenceError::MissingOutput)
        }
    }

    fn reply_to(line: &str) -> Result<Value, Box<dyn Error>> {
        Ok(serde_json::to_value(answer(
            line,
            &mut Unreached,
            &mut Unreached,
        ))?)
    }

    #[test]
    fn requests_that_reach_no_model_are_answered() -> Result<(), Box<dyn Error>> {
        assert_eq!(
            Some(&json!("bad_request")),
            reply_to("garbage")?.get("error")
        );
        assert_eq!(
            Some(&json!("bad_request")),
            reply_to(r#"{"path":"/x.CR3","orientation":"up"}"#)?.get("error")
        );
        let missing = reply_to(r#"{"path":"/nonexistent/x.CR3","orientation":"AB"}"#)?;
        assert_eq!(Some(&json!("failed")), missing.get("kind"));
        assert_eq!(Some(&json!("unreadable")), missing.get("error"));
        Ok(())
    }

    #[test]
    fn outcomes_serialize_as_the_stdio_contract() -> Result<(), Box<dyn Error>> {
        let reply = |reply: Reply| serde_json::to_value(reply);
        assert_eq!(
            json!({"kind": "assessed", "blur_on_edges": 0.25, "eye": {"x": 3, "y": 4}}),
            reply(
                Assessment::Assessed {
                    blur_on_edges: 0.25,
                    eye: Eye { x: 3, y: 4 },
                    stored: Err(crate::decode::RegistrationError::UnregisteredCrop),
                }
                .into()
            )?
        );
        assert_eq!(
            json!({"kind": "not_assessed", "reason": "no_bird"}),
            reply(Assessment::NotAssessed(Unassessed::NoBird).into())?
        );
        assert_eq!(
            json!({"kind": "not_assessed", "reason": "no_confident_eye"}),
            reply(Assessment::NotAssessed(Unassessed::NoConfidentEye).into())?
        );
        let undecodable = reply(DecodeError::NotThreeColour.into())?;
        assert_eq!(Some(&json!("undecodable")), undecodable.get("reason"));
        assert!(undecodable.get("detail").is_some_and(Value::is_string));
        Ok(())
    }

    #[test]
    fn a_panicking_decode_still_answers_the_next_request() -> Outcome {
        let folder = ScratchFolder::new()?;
        let raw = folder.path().join("panics.dng");
        fs::write(&raw, dng_that_panics_rawler()?)?;
        let request =
            |path: &std::path::Path| json!({"path": path, "orientation": "AB"}).to_string();
        let input = format!(
            "{}\n{}\n",
            request(&raw),
            request(&folder.path().join("absent.CR3"))
        );
        let mut output = Vec::new();
        serve(
            input.as_bytes(),
            &mut output,
            &mut Unreached,
            &mut Unreached,
        )?;
        let replies = String::from_utf8(output)?
            .lines()
            .map(serde_json::from_str::<Value>)
            .collect::<Result<Vec<_>, _>>()?;
        let [panicked, next] = replies.as_slice() else {
            return Err(format!("expected one reply per request, got {replies:?}").into());
        };
        assert_eq!(
            [Some(&json!("not_assessed")), Some(&json!("undecodable"))],
            [panicked.get("kind"), panicked.get("reason")]
        );
        assert_eq!(Some(&json!("unreadable")), next.get("error"));
        Ok(())
    }
}
