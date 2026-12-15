use std::io::{self, BufRead, Write};
use std::path::PathBuf;

use serde::{Deserialize, Serialize};

use crate::assess::{AssessError, Assessment, Eye, StoredBox, StoredSubject, Subject, assess};
use crate::decode::{DecodeError, decode};
use crate::network::Network;
use crate::orientation::Orientation;

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Request {
    path: PathBuf,
    orientation: Orientation,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(tag = "reason", rename_all = "snake_case")]
pub(crate) enum Reason {
    NoSubject,
    Undecodable { detail: String },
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
#[serde(tag = "reading", rename_all = "snake_case")]
pub(crate) enum Reading {
    Eye { eye: Eye, stored: StoredSubject },
    Subject { stored: StoredBox },
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub(crate) enum Reply {
    Assessed {
        subject: Subject,
        blur_on_edges: f64,
        #[serde(flatten)]
        reading: Reading,
    },
    NotAssessed {
        #[serde(flatten)]
        reason: Reason,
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
            Assessment::Eye {
                subject,
                blur_on_edges,
                eye,
                stored,
            } => Self::Assessed {
                subject,
                blur_on_edges,
                reading: Reading::Eye { eye, stored },
            },
            Assessment::Whole {
                subject,
                blur_on_edges,
                stored,
            } => Self::Assessed {
                subject,
                blur_on_edges,
                reading: Reading::Subject { stored },
            },
            Assessment::NoSubject => Self::NotAssessed {
                reason: Reason::NoSubject,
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
            | DecodeError::RawlerPanicked(_)
            | DecodeError::NotThreeColour
            | DecodeError::Degenerate(_) => Self::NotAssessed {
                reason: Reason::Undecodable {
                    detail: error.to_string(),
                },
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

fn answer(
    line: &str,
    detector: &mut impl Network,
    keypoints: &mut impl Network,
    faces: &mut impl Network,
) -> Reply {
    match serde_json::from_str::<Request>(line) {
        Err(error) => Reply::Failed {
            error: Failure::BadRequest,
            message: error.to_string(),
        },
        Ok(request) => match decode(&request.path, request.orientation) {
            Err(error) => error.into(),
            Ok(frame) => {
                assess(&frame, detector, keypoints, faces).map_or_else(Reply::from, Reply::from)
            }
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
    faces: &mut impl Network,
) -> io::Result<()> {
    for line in input.lines() {
        send(out, &answer(&line?, detector, keypoints, faces))?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::error::Error;

    use rawler::formats::tiff::SRational;
    use rawler::tags::DngTag;
    use serde_json::{Value, json};

    use std::fs;

    use super::{Reply, answer, serve};
    use crate::assess::Assessment;
    use crate::decode::DecodeError;
    use crate::letterbox::Letterbox;
    use crate::network::{InferenceError, Network, Prediction};
    use crate::test_support::{Outcome, ScratchFolder, linear};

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
            json!({"kind":"not_assessed","reason":"no_subject"}),
            reply(Assessment::NoSubject.into())?
        );
        let undecodable = reply(DecodeError::NotThreeColour.into())?;
        assert_eq!(Some(&json!("undecodable")), undecodable.get("reason"));
        assert!(undecodable.get("detail").is_some_and(Value::is_string));
        Ok(())
    }

    #[test]
    fn rawler_panics_during_decode_and_development_leave_the_worker_ready() -> Outcome {
        let folder = ScratchFolder::new()?;
        let decode = folder.path().join("invalid-black-level.dng");
        let develop = folder.path().join("invalid-matrix.dng");
        let bad_levels = linear(
            [1000; 24],
            |ifd| {
                ifd.add_tag(DngTag::BlackLevelRepeatDim, [1_u16, 1]);
                ifd.add_tag(DngTag::BlackLevel, 0_u16);
            },
            None,
        )?;
        fs::write(&decode, bad_levels)?;
        let bad_matrix = linear([1000; 24], |_| {}, Some(vec![SRational::new(1, 1); 12]))?;
        fs::write(&develop, bad_matrix)?;
        let request =
            |path: &std::path::Path| json!({"path": path, "orientation": "AB"}).to_string();
        let input = format!(
            "{}\n{}\n{}\n",
            request(&decode),
            request(&develop),
            request(&folder.path().join("absent.CR3"))
        );
        let mut output = Vec::new();
        serve(
            input.as_bytes(),
            &mut output,
            &mut Unreached,
            &mut Unreached,
            &mut Unreached,
        )?;
        let replies = String::from_utf8(output)?
            .lines()
            .map(serde_json::from_str::<Value>)
            .collect::<Result<Vec<_>, _>>()?;
        let [decode_failure, develop_failure, next] = replies.as_slice() else {
            return Err(format!("expected one reply per request, got {replies:?}").into());
        };
        for reply in [decode_failure, develop_failure] {
            assert_eq!(
                [Some(&json!("not_assessed")), Some(&json!("undecodable"))],
                [reply.get("kind"), reply.get("reason")]
            );
            let detail = reply
                .get("detail")
                .and_then(Value::as_str)
                .ok_or("missing detail")?;
            assert!(
                detail.starts_with("rawler failed while processing the raw: "),
                "{detail}"
            );
        }
        assert_eq!(Some(&json!("unreadable")), next.get("error"));
        Ok(())
    }
}
