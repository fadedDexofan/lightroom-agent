mod common;

use std::fs;
use std::io::{self, BufRead, BufReader, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::mpsc::{Receiver, sync_channel};
use std::thread;
use std::time::Duration;

use serde_json::{Value, json};

use common::{Outcome, ScratchFolder, linear_dng};

const VERSION: &str = env!("CARGO_PKG_VERSION");

struct Worker {
    child: Child,
    lines: Receiver<io::Result<String>>,
}

impl Worker {
    fn start(models: &[PathBuf]) -> Outcome<Self> {
        let mut child = Command::new(env!("CARGO_BIN_EXE_focus-worker"))
            .args(models)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()?;
        let mut stdout = BufReader::new(child.stdout.take().ok_or("missing stdout")?);
        let (sender, lines) = sync_channel(0);
        thread::spawn(move || {
            loop {
                let mut line = String::new();
                let read = stdout.read_line(&mut line);
                let done = !matches!(read, Ok(1..));
                if sender.send(read.map(|_| line)).is_err() || done {
                    break;
                }
            }
        });
        Ok(Self { child, lines })
    }

    fn line(&self) -> Outcome<String> {
        Ok(self.lines.recv_timeout(Duration::from_secs(15))??)
    }

    fn message(&self) -> Outcome<Value> {
        let line = self.line()?;
        assert!(line.ends_with('\n'), "expected a JSON line, got {line:?}");
        Ok(serde_json::from_str(&line)?)
    }

    fn finish(mut self, code: i32) -> Outcome {
        drop(self.child.stdin.take());
        assert_eq!("", self.line()?, "expected EOF");
        assert_eq!(Some(code), self.child.wait()?.code());
        Ok(())
    }
}

impl Drop for Worker {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

#[test]
fn missing_model_arguments_report_startup_failure_and_exit_one() -> Outcome {
    let worker = Worker::start(&[])?;
    assert_eq!(
        json!({
            "kind": "startup_failed",
            "version": VERSION,
            "message": "usage: focus-worker <detector.onnx> <keypoints.onnx> <faces.onnx>"
        }),
        worker.message()?
    );
    worker.finish(1)
}

#[test]
fn fixture_models_assess_a_raw_before_stdin_closes() -> Outcome {
    let folder = ScratchFolder::new()?;
    let raw = folder.path().join("synthetic.dng");
    fs::write(&raw, linear_dng(15000)?)?;
    let fixtures = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures");
    let mut worker = Worker::start(&[
        fixtures.join("constant-detector.onnx"),
        fixtures.join("constant-keypoints.onnx"),
        fixtures.join("constant-faces.onnx"),
    ])?;
    assert_eq!(
        json!({"kind": "ready", "version": VERSION}),
        worker.message()?
    );
    let request = json!({"path": raw, "orientation": "AB"});
    writeln!(
        worker.child.stdin.as_mut().ok_or("missing stdin")?,
        "{request}"
    )?;
    let answer = worker.message()?;
    let blur = answer
        .get("blur_on_edges")
        .and_then(Value::as_f64)
        .ok_or("missing score")?;
    assert!(blur > 0.0 && blur <= 1.0, "{blur}");
    assert_eq!(
        json!({
            "kind": "assessed", "subject": "bird", "reading": "eye", "blur_on_edges": blur,
            "eye": {"x": 2, "y": 1},
            "stored": {
                "frame_size": [6, 4],
                "bounds": [0.45, 0.398_126_463_700_234_2, 0.55, 0.491_803_278_688_524_6],
                "eye": [0.416_666_666_666_666_7, 0.375]
            }
        }),
        answer
    );
    worker.finish(0)
}
