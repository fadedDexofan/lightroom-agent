#[path = "../tests/common/mod.rs"]
mod common;

use rawler::formats::tiff::SRational;

pub(crate) use common::{Outcome, ScratchFolder, dng, linear, linear_dng};

pub(crate) fn dng_that_panics_rawler() -> Outcome<Vec<u8>> {
    linear([1000; 24], |_| {}, Some(vec![SRational::new(1, 1); 12]))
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
