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

    pub(super) fn made_in(root: &Path, serials: &AtomicU64) -> Outcome<Self> {
        loop {
            let path = root.join(Self::name(serials.fetch_add(1, Ordering::Relaxed)));
            match fs::create_dir(&path) {
                Ok(()) => return Ok(Self { path }),
                Err(error) if error.kind() == ErrorKind::AlreadyExists => {}
                Err(error) => return Err(error.into()),
            }
        }
    }

    pub(super) fn name(serial: u64) -> String {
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

pub(super) fn dng(bright: u16, extra_matrix: Option<Vec<SRational>>) -> Outcome<Vec<u8>> {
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
