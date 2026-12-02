//! The supervisor against the real Python worker (skipped when Python with
//! NumPy is not installed). Covers crashes, timeouts, garbage output,
//! cancellation and the give-up rule.
use dj_core::worker::{Worker, WorkerCommand, WorkerError};
use serde_json::json;
use std::sync::atomic::AtomicBool;
use std::time::Duration;

fn python() -> Option<String> {
    for p in ["python3", "python"] {
        let ok = std::process::Command::new(p)
            .args(["-c", "import numpy, mutagen"])
            .status()
            .map(|s| s.success())
            .unwrap_or(false);
        if ok {
            return Some(p.into());
        }
    }
    None
}

fn worker() -> Option<Worker> {
    let py = python()?;
    let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../worker");
    Some(Worker::new(Some(WorkerCommand {
        program: py,
        args: vec!["-m".into(), "djworker".into()],
        env: vec![
            ("PYTHONPATH".into(), dir.to_string_lossy().into()),
            ("DJWORKER_TEST".into(), "1".into()),
        ],
        cwd: None,
    })))
}

#[test]
fn handshake_errors_crashes_timeouts_and_recovery() {
    let Some(w) = worker() else {
        eprintln!("skipped: python with numpy+mutagen not found");
        return;
    };
    let t = Duration::from_secs(20);
    let s = w.status();
    assert_eq!(s["available"], true, "{s}");
    assert_eq!(s["hello"]["protocol"], 1);

    // A worker-side error is just an error for that request; no restart.
    let e = w.call("spectrum", json!({"path": "relative.wav"}), t, None).unwrap_err();
    assert!(matches!(e, WorkerError::Failed { ref code, .. } if code == "bad_args"), "{e:?}");
    assert_eq!(w.restarts.load(std::sync::atomic::Ordering::Relaxed), 0);

    // Timeout: killed and restarted on the next call.
    let e = w.call("sleep", json!({"seconds": 5}), Duration::from_millis(300), None).unwrap_err();
    assert_eq!(e, WorkerError::Timeout);
    assert!(w.call("hello", json!({}), t, None).is_ok(), "restarted after timeout");

    // Garbage on stdout is a protocol error, then recovery.
    let e = w.call("garbage", json!({}), t, None).unwrap_err();
    assert!(matches!(e, WorkerError::Protocol(_)), "{e:?}");
    assert!(w.call("hello", json!({}), t, None).is_ok());

    // Cancellation kills the request promptly.
    let cancel = AtomicBool::new(true);
    let started = std::time::Instant::now();
    let e = w.call("sleep", json!({"seconds": 10}), t, Some(&cancel)).unwrap_err();
    assert_eq!(e, WorkerError::Cancelled);
    assert!(started.elapsed() < Duration::from_secs(3));
}

#[test]
fn repeated_crashes_disable_the_worker_with_a_reason() {
    let Some(w) = worker() else { return };
    let t = Duration::from_secs(20);
    for _ in 0..3 {
        let e = w.call("crash", json!({"code": 7}), t, None).unwrap_err();
        assert!(matches!(e, WorkerError::Crashed(_) | WorkerError::Unavailable(_)), "{e:?}");
    }
    let e = w.call("hello", json!({}), t, None).unwrap_err();
    assert!(matches!(e, WorkerError::Unavailable(ref m) if m.contains("3 times")), "{e:?}");
    let s = w.status();
    assert_eq!(s["available"], false);
    assert!(s["reason"].as_str().unwrap().contains("restart the app"));
}
