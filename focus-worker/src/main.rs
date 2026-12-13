mod assess;
mod decode;
mod grid;
mod letterbox;
mod metric;
mod network;
mod orientation;
mod protocol;
mod raster;
#[cfg(test)]
mod test_support;

use std::ffi::OsString;
use std::io::{self, Write};
use std::path::Path;
use std::process::ExitCode;

use network::OnnxNetwork;
use protocol::{Startup, send, serve};

const VERSION: &str = env!("CARGO_PKG_VERSION");

fn load(arguments: &[OsString]) -> Result<(OnnxNetwork, OnnxNetwork, OnnxNetwork), String> {
    let [detector, keypoints, faces] = arguments else {
        return Err("usage: focus-worker <detector.onnx> <keypoints.onnx> <faces.onnx>".to_owned());
    };
    let environment = ort::init()
        .build()
        .map_err(|error| format!("ONNX Runtime cannot start: {error}"))?;
    let open = |path: &OsString| {
        OnnxNetwork::load(&environment, Path::new(path)).map_err(|error| {
            format!(
                "the model {} cannot be loaded: {error}",
                Path::new(path).display()
            )
        })
    };
    Ok((open(detector)?, open(keypoints)?, open(faces)?))
}

fn run(out: &mut impl Write, arguments: &[OsString]) -> io::Result<bool> {
    let (mut detector, mut keypoints, mut faces) = match load(arguments) {
        Ok(models) => models,
        Err(message) => {
            send(
                out,
                &Startup::StartupFailed {
                    version: VERSION,
                    message,
                },
            )?;
            return Ok(false);
        }
    };
    send(out, &Startup::Ready { version: VERSION })?;
    serve(
        io::stdin().lock(),
        out,
        &mut detector,
        &mut keypoints,
        &mut faces,
    )?;
    Ok(true)
}

fn main() -> ExitCode {
    let arguments: Vec<OsString> = std::env::args_os().skip(1).collect();
    match run(&mut io::stdout().lock(), &arguments) {
        Ok(true) => ExitCode::SUCCESS,
        Ok(false) | Err(_) => ExitCode::FAILURE,
    }
}
