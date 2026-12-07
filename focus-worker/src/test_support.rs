use std::error::Error;
use std::fs;
use std::io::Cursor;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use rawler::dng::writer::DngWriter;
use rawler::dng::{DNG_VERSION_V1_4, DngCompression};
use rawler::formats::tiff::SRational;
use rawler::imgop::xyz::Illuminant;

pub(crate) type Outcome<T = ()> = Result<T, Box<dyn Error>>;

#[derive(Debug)]
pub(crate) struct ScratchFolder {
    path: PathBuf,
}

impl ScratchFolder {
    pub(crate) fn new() -> Outcome<Self> {
        let nanos = SystemTime::now().duration_since(UNIX_EPOCH)?.as_nanos();
        let path =
            std::env::temp_dir().join(format!("focus-worker-test-{}-{nanos}", std::process::id()));
        fs::create_dir(&path)?;
        Ok(Self { path })
    }

    pub(crate) fn path(&self) -> &Path {
        &self.path
    }
}

impl Drop for ScratchFolder {
    fn drop(&mut self) {
        if let Err(error) = fs::remove_dir_all(&self.path) {
            eprintln!("could not remove {}: {error}", self.path.display());
        }
    }
}

fn dng(bright: u16, extra_matrix: Option<Vec<SRational>>) -> Outcome<Vec<u8>> {
    let (width, height) = (6, 4);
    let samples = Vec::from_fn(width * height * 3, |i| if i < 3 { bright } else { 1000 });
    let mut buffer = Cursor::new(Vec::new());
    let mut writer = DngWriter::new(&mut buffer, DNG_VERSION_V1_4)?;
    let mut frame = writer.subframe(0);
    frame.rgb_image_u16(&samples, width, height, DngCompression::Uncompressed, 1)?;
    frame.finalize()?;
    if let Some(matrix) = extra_matrix {
        writer.color_matrix(1, Illuminant::A, matrix);
    }
    writer.close()?;
    Ok(buffer.into_inner())
}

pub(crate) fn linear_dng(bright: u16) -> Outcome<Vec<u8>> {
    dng(bright, None)
}

pub(crate) fn dng_that_panics_rawler() -> Outcome<Vec<u8>> {
    dng(1000, Some(vec![SRational::new(1, 1); 12]))
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::panic;
    use std::path::PathBuf;

    use super::{Outcome, ScratchFolder};

    fn fill(folder: &ScratchFolder) -> Outcome<PathBuf> {
        fs::write(folder.path().join("left.dng"), b"bytes")?;
        Ok(folder.path().to_path_buf())
    }

    #[test]
    fn scratch_folders_are_removed_on_error_and_panic() -> Outcome {
        let mut seen = None;
        let failed: Outcome = (|| {
            let folder = ScratchFolder::new()?;
            seen = Some(fill(&folder)?);
            Err("the test failed".into())
        })();
        assert!(failed.is_err());
        let after_error = seen.ok_or("the folder was never made")?;
        assert!(
            !after_error.exists(),
            "{} remains after an error",
            after_error.display()
        );

        let made = panic::catch_unwind(|| -> Result<(), String> {
            let folder = ScratchFolder::new().map_err(|error| error.to_string())?;
            let path = fill(&folder).map_err(|error| error.to_string())?;
            panic::resume_unwind(Box::new(path))
        });
        let after_panic = made
            .err()
            .and_then(|payload| payload.downcast::<PathBuf>().ok())
            .ok_or("the closure did not panic with its folder")?;
        assert!(
            !after_panic.exists(),
            "{} remains after a panic",
            after_panic.display()
        );
        Ok(())
    }
}
