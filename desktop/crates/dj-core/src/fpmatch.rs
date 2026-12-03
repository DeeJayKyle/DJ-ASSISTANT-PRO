//! Audio comparison from the Chromaprint fingerprints that local analysis
//! already stores (first two minutes of each file).
//!
//! Two fingerprints are compared sub-fingerprint by sub-fingerprint (32 bits
//! each, about 8 per second) at every alignment within a few seconds, and the
//! best alignment's share of matching bits is the similarity. Re-encodes of
//! the same recording score about 0.9 or higher; different recordings sit
//! near 0.5 (random bits). This is evidence for a person to weigh, never
//! proof on its own.
use crate::analysis_store::blob_to_fp;
use crate::error::Result;
use rusqlite::{params, Connection, OptionalExtension};

/// At or above this, two files are very likely the same recording.
pub const SAME_RECORDING: f64 = 0.88;
/// Maximum alignment shift tried, in sub-fingerprints (about 6 seconds).
const MAX_SHIFT: i64 = 48;
/// Minimum overlap, in sub-fingerprints (about 10 seconds), for a score.
const MIN_OVERLAP: usize = 80;

/// Best-alignment bit similarity in 0..=1, or None when either print is too
/// short to compare.
pub fn similarity(a: &[u32], b: &[u32]) -> Option<f64> {
    if a.len() < MIN_OVERLAP || b.len() < MIN_OVERLAP {
        return None;
    }
    let mut best: Option<f64> = None;
    for shift in -MAX_SHIFT..=MAX_SHIFT {
        let (sa, sb) = if shift >= 0 {
            (shift as usize, 0usize)
        } else {
            (0usize, (-shift) as usize)
        };
        if sa >= a.len() || sb >= b.len() {
            continue;
        }
        let n = (a.len() - sa).min(b.len() - sb);
        if n < MIN_OVERLAP {
            continue;
        }
        let mut diff: u64 = 0;
        for i in 0..n {
            diff += (a[sa + i] ^ b[sb + i]).count_ones() as u64;
        }
        let s = 1.0 - diff as f64 / (n as f64 * 32.0);
        if best.map(|b| s > b).unwrap_or(true) {
            best = Some(s);
        }
    }
    best
}

/// The stored fingerprint of a track, if it was analysed.
pub fn load(conn: &Connection, track_id: i64) -> Result<Option<Vec<u32>>> {
    let b: Option<Option<Vec<u8>>> = conn
        .query_row(
            "SELECT fingerprint FROM analysis WHERE track_id=?1 AND status='ok'",
            params![track_id],
            |r| r.get(0),
        )
        .optional()?;
    Ok(b.flatten()
        .map(|b| blob_to_fp(&b))
        .filter(|v| !v.is_empty()))
}

/// Similarity of two catalogue tracks, when both have fingerprints.
pub fn compare_tracks(conn: &Connection, a: i64, b: i64) -> Result<Option<f64>> {
    let (Some(fa), Some(fb)) = (load(conn, a)?, load(conn, b)?) else {
        return Ok(None);
    };
    Ok(similarity(&fa, &fb))
}

/// Plain-language reading of a similarity score.
pub fn describe(s: f64) -> &'static str {
    if s >= 0.95 {
        "audio is practically identical"
    } else if s >= SAME_RECORDING {
        "audio very likely the same recording"
    } else if s >= 0.75 {
        "audio partly similar (could be a different edit or master)"
    } else {
        "audio is different"
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn noise(seed: u32, n: usize) -> Vec<u32> {
        let mut x = seed.wrapping_mul(2654435761).max(1);
        (0..n)
            .map(|_| {
                x ^= x << 13;
                x ^= x >> 17;
                x ^= x << 5;
                x
            })
            .collect()
    }

    #[test]
    fn same_print_scores_one_and_survives_a_shift() {
        let a = noise(7, 900);
        assert_eq!(similarity(&a, &a), Some(1.0));
        let shifted: Vec<u32> = a[20..].to_vec();
        assert!(similarity(&a, &shifted).unwrap() > 0.99);
    }

    #[test]
    fn a_few_flipped_bits_still_match_and_noise_does_not() {
        let a = noise(7, 900);
        let b: Vec<u32> = a.iter().map(|v| v ^ 0x0000_0101).collect();
        let s = similarity(&a, &b).unwrap();
        assert!(s > SAME_RECORDING, "{s}");
        let c = noise(99, 900);
        let s2 = similarity(&a, &c).unwrap();
        assert!(s2 < 0.6, "{s2}");
    }

    #[test]
    fn too_short_is_unknown() {
        assert_eq!(similarity(&noise(1, 10), &noise(1, 10)), None);
    }
}
