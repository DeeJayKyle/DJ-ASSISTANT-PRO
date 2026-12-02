//! Verified file copies, shared by backup, restore, library moves and new
//! music intake.
//!
//! A copy is written to a hidden temporary name next to the target (never
//! over an existing file), flushed to disk, read back and hashed, and only
//! renamed into place when its BLAKE3 hash matches the source's. Anything
//! that fails leaves no half-written file behind.
use crate::scanner::ScanControl;
use std::fs::{File, OpenOptions};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::Ordering;

#[derive(Debug, Clone)]
pub struct Copied {
    pub bytes: u64,
    pub hash: String,
}

/// BLAKE3 of a file's contents.
pub fn hash(path: &Path) -> std::io::Result<String> {
    let mut f = File::open(path)?;
    let mut h = blake3::Hasher::new();
    let mut buf = vec![0u8; 1 << 20];
    loop {
        let n = f.read(&mut buf)?;
        if n == 0 {
            break;
        }
        h.update(&buf[..n]);
    }
    Ok(h.finalize().to_hex().to_string())
}

fn temp_name(dst: &Path) -> PathBuf {
    let name = dst
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .unwrap_or_default();
    dst.with_file_name(format!(".{name}.djpart"))
}

/// Copy `src` to `dst`, which must not exist. Returns the size and hash.
/// With `ctl`, a cancel request stops the copy and removes the partial file.
pub fn copy_verified(src: &Path, dst: &Path, ctl: Option<&ScanControl>) -> std::io::Result<Copied> {
    if dst.exists() {
        return Err(std::io::Error::new(
            std::io::ErrorKind::AlreadyExists,
            format!("{} already exists; it was not overwritten", dst.display()),
        ));
    }
    if let Some(parent) = dst.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let tmp = temp_name(dst);
    let _ = std::fs::remove_file(&tmp);
    let res = (|| {
        let mut input = File::open(src)?;
        let mut out = OpenOptions::new().write(true).create_new(true).open(&tmp)?;
        let mut h = blake3::Hasher::new();
        let mut buf = vec![0u8; 1 << 20];
        let mut bytes = 0u64;
        loop {
            if ctl
                .map(|c| c.cancel.load(Ordering::Relaxed))
                .unwrap_or(false)
            {
                return Err(std::io::Error::new(
                    std::io::ErrorKind::Interrupted,
                    "cancelled",
                ));
            }
            let n = input.read(&mut buf)?;
            if n == 0 {
                break;
            }
            h.update(&buf[..n]);
            out.write_all(&buf[..n])?;
            bytes += n as u64;
        }
        out.sync_all()?;
        drop(out);
        let want = h.finalize().to_hex().to_string();
        let got = hash(&tmp)?;
        if got != want {
            return Err(std::io::Error::other(
                "the copy didn't match the original when read back",
            ));
        }
        if dst.exists() {
            return Err(std::io::Error::new(
                std::io::ErrorKind::AlreadyExists,
                format!(
                    "{} appeared during the copy; it was not overwritten",
                    dst.display()
                ),
            ));
        }
        std::fs::rename(&tmp, dst)?;
        // Keep the original's modified time so scans see the same file.
        if let Ok(m) = std::fs::metadata(src).and_then(|m| m.modified()) {
            let _ = File::options()
                .write(true)
                .open(dst)
                .and_then(|f| f.set_modified(m));
        }
        Ok(Copied { bytes, hash: want })
    })();
    if res.is_err() {
        let _ = std::fs::remove_file(&tmp);
    }
    res
}

/// Replace `dst` with a verified copy of `src`. The old `dst` must already be
/// safe elsewhere (the caller backs it up first). The new contents are fully
/// written and checked before the old file is swapped out.
pub fn replace_verified(src: &Path, dst: &Path) -> std::io::Result<Copied> {
    let staged = dst.with_file_name(format!(
        ".{}.djnew",
        dst.file_name()
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_default()
    ));
    let _ = std::fs::remove_file(&staged);
    let c = copy_verified(src, &staged, None)?;
    if dst.exists() {
        let old = dst.with_file_name(format!(
            ".{}.djold",
            dst.file_name()
                .map(|n| n.to_string_lossy().to_string())
                .unwrap_or_default()
        ));
        let _ = std::fs::remove_file(&old);
        std::fs::rename(dst, &old)?;
        if let Err(e) = std::fs::rename(&staged, dst) {
            let _ = std::fs::rename(&old, dst);
            let _ = std::fs::remove_file(&staged);
            return Err(e);
        }
        let _ = std::fs::remove_file(&old);
    } else {
        std::fs::rename(&staged, dst)?;
    }
    Ok(c)
}

/// Free space on the volume holding `path` (or its nearest existing parent).
pub fn free_space(path: &Path) -> Option<u64> {
    let mut p = Some(path);
    while let Some(x) = p {
        if x.exists() {
            return fs4::available_space(x).ok();
        }
        p = x.parent();
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn copies_verify_and_never_overwrite() {
        let d = tempfile::tempdir().unwrap();
        let a = d.path().join("a.bin");
        std::fs::write(&a, vec![7u8; 3_000_000]).unwrap();
        let b = d.path().join("sub/b.bin");
        let c = copy_verified(&a, &b, None).unwrap();
        assert_eq!(c.bytes, 3_000_000);
        assert_eq!(hash(&b).unwrap(), c.hash);
        assert!(copy_verified(&a, &b, None).is_err());
        assert!(!d.path().join("sub/.b.bin.djpart").exists());
        std::fs::write(&a, b"new").unwrap();
        replace_verified(&a, &b).unwrap();
        assert_eq!(std::fs::read(&b).unwrap(), b"new");
    }
}
