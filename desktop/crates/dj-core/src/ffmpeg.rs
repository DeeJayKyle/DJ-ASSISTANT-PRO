//! Where FFmpeg is. The installer bundles an LGPL build next to the app; the
//! app registers it at start-up. Otherwise `DJ_FFMPEG` or the PATH is used.
//! FFmpeg is only ever run to *read* audio.
use std::path::{Path, PathBuf};
use std::sync::RwLock;

static BUNDLED: RwLock<Option<PathBuf>> = RwLock::new(None);

/// Register the bundled FFmpeg (ignored if the file isn't there).
pub fn set_bundled(p: &Path) {
    if p.is_file() {
        if let Ok(mut g) = BUNDLED.write() {
            *g = Some(p.to_path_buf());
        }
    }
}

pub fn path() -> Option<PathBuf> {
    if let Some(p) = BUNDLED.read().ok().and_then(|g| g.clone()) {
        return Some(p);
    }
    if let Some(p) = std::env::var_os("DJ_FFMPEG").map(PathBuf::from) {
        if p.is_file() {
            return Some(p);
        }
    }
    let exe = if cfg!(windows) {
        "ffmpeg.exe"
    } else {
        "ffmpeg"
    };
    std::env::var_os("PATH").and_then(|paths| {
        std::env::split_paths(&paths)
            .map(|d| d.join(exe))
            .find(|p| p.is_file())
    })
}
