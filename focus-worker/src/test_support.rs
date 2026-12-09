use std::error::Error;
use std::fs;
use std::io::{Cursor, ErrorKind};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use rawler::dng::writer::DngWriter;
use rawler::dng::{DNG_VERSION_V1_4, DngCompression};
use rawler::formats::tiff::SRational;
use rawler::imgop::xyz::Illuminant;

pub(crate) type Outcome<T = ()> = Result<T, Box<dyn Error>>;

#[derive(Debug)]
pub(crate) struct ScratchFolder {
    path: PathBuf,
}

static MADE: AtomicU64 = AtomicU64::new(0);

impl ScratchFolder {
    pub(crate) fn new() -> Outcome<Self> {
        Self::made_in(&std::env::temp_dir(), &MADE)
    }

    fn made_in(root: &Path, serials: &AtomicU64) -> Outcome<Self> {
        loop {
            let path = root.join(Self::name(serials.fetch_add(1, Ordering::Relaxed)));
            match fs::create_dir(&path) {
                Ok(()) => return Ok(Self { path }),
                Err(error) if error.kind() == ErrorKind::AlreadyExists => {}
                Err(error) => return Err(error.into()),
            }
        }
    }

    fn name(serial: u64) -> String {
        format!("focus-worker-test-{}-{serial}", std::process::id())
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
    use std::collections::HashSet;
    use std::sync::Barrier;
    use std::thread;

    use std::fs;
    use std::sync::atomic::AtomicU64;

    use super::{Outcome, ScratchFolder};

    #[test]
    fn scratch_folders_pass_over_a_left_name_and_leave_it() -> Outcome {
        let root = ScratchFolder::new()?;
        let left: Vec<_> = (0..16)
            .map(|serial| root.path().join(ScratchFolder::name(serial)))
            .collect();
        for path in &left {
            fs::create_dir(path)?;
        }
        let made = ScratchFolder::made_in(root.path(), &AtomicU64::new(0))?;
        let made_path = made.path().to_path_buf();
        assert!(
            !left.contains(&made_path),
            "{} was taken over",
            made_path.display()
        );
        drop(made);
        assert!(
            !made_path.exists(),
            "{} was not removed",
            made_path.display()
        );
        assert!(
            left.iter().all(|path| path.is_dir()),
            "a left folder was removed"
        );
        Ok(())
    }

    #[test]
    fn scratch_folders_made_at_once_get_their_own_paths() -> Outcome {
        const MAKERS: usize = 64;
        let start = Barrier::new(MAKERS);
        let folders: Vec<Result<ScratchFolder, String>> = thread::scope(|scope| {
            let makers: Vec<_> = (0..MAKERS)
                .map(|_| {
                    scope.spawn(|| {
                        start.wait();
                        ScratchFolder::new().map_err(|error| error.to_string())
                    })
                })
                .collect();
            makers
                .into_iter()
                .map(|maker| {
                    maker
                        .join()
                        .unwrap_or_else(|_| Err("a maker panicked".to_owned()))
                })
                .collect()
        });
        let made = folders.into_iter().collect::<Result<Vec<_>, _>>()?;
        let paths: HashSet<_> = made.iter().map(ScratchFolder::path).collect();
        assert_eq!(MAKERS, paths.len());
        Ok(())
    }
}
