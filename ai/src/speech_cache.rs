// SPDX-License-Identifier: GPL-3.0-or-later

use std::{
    fs,
    path::{Path, PathBuf},
    time::SystemTime,
};

use rten::{Model, ModelOptions};

/// The helper can keep one parsed HuBERT model across adjacent requests.
/// Never keep PCM, logits, a thread pool, or an open mapping to the source.
#[derive(Default)]
pub struct Cache(Option<(Identity, Model)>);

#[derive(PartialEq, Debug)]
struct Identity {
    path: PathBuf,
    size: u64,
    modified: Option<SystemTime>,
    #[cfg(unix)]
    inode: u64,
}

impl Identity {
    fn reusable(&self) -> bool {
        // Covers Japanese HuBERT v4 INT8 (~122 MB) while excluding MMS 300M (~356 MB).
        self.modified.is_some() && self.size <= 160 * 1024 * 1024
    }

    fn read(path: &Path) -> Result<Self, String> {
        let meta = fs::metadata(path).map_err(|error| format!("model: {error}"))?;
        Ok(Self {
            path: path.to_owned(),
            size: meta.len(),
            modified: meta.modified().ok(),
            #[cfg(unix)]
            inode: std::os::unix::fs::MetadataExt::ino(&meta),
        })
    }
}

impl Cache {
    pub fn can_retain(&self) -> bool {
        self.0.as_ref().is_some_and(|(key, _)| key.reusable())
    }

    pub fn model(&mut self, path: &Path) -> Result<&Model, String> {
        let key = Identity::read(path)?;
        if !key.reusable() || self.0.as_ref().is_none_or(|(old, _)| old != &key) {
            self.0 = None; // release old weights before allocating new ones
            // Load from bytes: no mapping or external model data files,
            // even if a downloaded file has since been replaced.
            let bytes = fs::read(path).map_err(|error| format!("model: {error}"))?;
            let model = ModelOptions::with_all_ops()
                .load(bytes)
                .map_err(|error| format!("model: {error}"))?;
            self.0 = Some((key, model));
        }
        self.0
            .as_ref()
            .map(|(_, model)| model)
            .ok_or_else(|| "model: not loaded".to_owned())
    }
}

// glibc may keep most of a finished batch's pages in its arenas until
// the helper exits. Only ask for them back once, never between adjacent
// jobs. This runs in the isolated helper, not the player or audio thread.
#[cfg(all(target_os = "linux", target_env = "gnu"))]
impl Drop for Cache {
    fn drop(&mut self) {
        if self.can_retain() {
            self.0 = None;
            // SAFETY: no pointers are passed. glibc releases free pages only.
            unsafe {
                libc::malloc_trim(0);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn changes_and_unverifiable_weights_disallow_reuse() {
        let original = || Identity {
            path: "test.onnx".into(),
            size: 121_989_701,
            modified: Some(SystemTime::UNIX_EPOCH),
            #[cfg(unix)]
            inode: 4,
        };
        assert!(original().reusable());
        assert_eq!(original(), original());
        let mut key = original();
        key.path = "other".into();
        assert_ne!(key, original());
        let mut key = original();
        key.size += 1;
        assert_ne!(key, original());
        key.size = 200_000_000;
        assert!(!key.reusable());
        let mut key = original();
        key.modified = None;
        assert_ne!(key, original());
        assert!(!key.reusable());
        #[cfg(unix)]
        {
            let mut key = original();
            key.inode += 1;
            assert_ne!(key, original());
        }
        let mut cache = Cache::default();
        assert!(cache.model(Path::new("")).is_err());
        assert!(!cache.can_retain());
    }
}
