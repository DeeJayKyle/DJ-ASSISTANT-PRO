//! Supervisor for the Python analysis worker (protocol v1, JSON lines over
//! stdin/stdout). See docs/ARCHITECTURE.md.
//!
//! The worker never touches the database or writes files; it reads the paths it
//! is given and returns measurements. Everything it sends back is validated here
//! before use. If the worker is missing or keeps failing, the rest of the app
//! keeps working and `status()` says which features are unavailable and why.
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Read, Write};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

pub const PROTOCOL: i64 = 1;
pub const MAX_LINE: usize = 1 << 20;
const CRASH_WINDOW: Duration = Duration::from_secs(60);
const MAX_CRASHES: usize = 3;

/// How to start the worker: program, arguments, extra environment.
#[derive(Clone, Debug, Default)]
pub struct WorkerCommand {
    pub program: String,
    pub args: Vec<String>,
    pub env: Vec<(String, String)>,
    pub cwd: Option<std::path::PathBuf>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum WorkerError {
    /// No worker configured or it could not be started.
    Unavailable(String),
    /// The worker answered with an error for this request.
    Failed { code: String, message: String },
    Timeout,
    Cancelled,
    /// The worker sent something that is not a valid protocol reply.
    Protocol(String),
    /// The worker process exited.
    Crashed(String),
}

impl std::fmt::Display for WorkerError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            WorkerError::Unavailable(m) => write!(f, "analysis worker unavailable: {m}"),
            WorkerError::Failed { code, message } => write!(f, "{message} ({code})"),
            WorkerError::Timeout => write!(f, "the analysis worker took too long and was restarted"),
            WorkerError::Cancelled => write!(f, "cancelled"),
            WorkerError::Protocol(m) => write!(f, "the analysis worker sent an invalid reply ({m}) and was restarted"),
            WorkerError::Crashed(m) => write!(f, "the analysis worker stopped unexpectedly ({m}) and will be restarted"),
        }
    }
}

struct Proc {
    child: Child,
    stdin: ChildStdin,
    lines: crossbeam_channel::Receiver<Result<String, String>>,
    hello: Value,
}

impl Drop for Proc {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

pub struct Worker {
    cmd: Mutex<Option<WorkerCommand>>,
    proc: Mutex<Option<Proc>>,
    crashes: Mutex<Vec<Instant>>,
    disabled: Mutex<Option<String>>,
    next_id: AtomicU64,
    pub requests: AtomicU64,
    pub restarts: AtomicU64,
}

impl Default for Worker {
    fn default() -> Self {
        Worker {
            cmd: Mutex::new(None),
            proc: Mutex::new(None),
            crashes: Mutex::new(Vec::new()),
            disabled: Mutex::new(None),
            next_id: AtomicU64::new(1),
            requests: AtomicU64::new(0),
            restarts: AtomicU64::new(0),
        }
    }
}

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// Reads lines with a hard length cap; a longer line is reported as an error.
fn reader_thread<R: Read + Send + 'static>(r: R, tx: crossbeam_channel::Sender<Result<String, String>>) {
    std::thread::spawn(move || {
        let mut br = BufReader::new(r);
        loop {
            let mut buf = Vec::new();
            let mut limited = (&mut br).take(MAX_LINE as u64 + 1);
            match limited.read_until(b'\n', &mut buf) {
                Ok(0) => {
                    let _ = tx.send(Err("worker closed its output".into()));
                    return;
                }
                Ok(_) => {
                    if buf.len() > MAX_LINE {
                        let _ = tx.send(Err("reply line too long".into()));
                        return;
                    }
                    let s = String::from_utf8_lossy(&buf).trim().to_string();
                    if tx.send(Ok(s)).is_err() {
                        return;
                    }
                }
                Err(e) => {
                    let _ = tx.send(Err(e.to_string()));
                    return;
                }
            }
        }
    });
}

impl Worker {
    pub fn new(cmd: Option<WorkerCommand>) -> Self {
        let w = Worker::default();
        *lock(&w.cmd) = cmd;
        w
    }

    pub fn configure(&self, cmd: Option<WorkerCommand>) {
        *lock(&self.cmd) = cmd;
        *lock(&self.proc) = None;
        *lock(&self.disabled) = None;
        lock(&self.crashes).clear();
    }

    fn spawn(&self) -> Result<Proc, WorkerError> {
        let cmd = lock(&self.cmd)
            .clone()
            .ok_or_else(|| WorkerError::Unavailable("not installed with this build".into()))?;
        let mut c = Command::new(&cmd.program);
        c.args(&cmd.args)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .env("PYTHONIOENCODING", "utf-8")
            .env("PYTHONDONTWRITEBYTECODE", "1");
        for (k, v) in &cmd.env {
            c.env(k, v);
        }
        if let Some(d) = &cmd.cwd {
            c.current_dir(d);
        }
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            c.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
        }
        let mut child = c
            .spawn()
            .map_err(|e| WorkerError::Unavailable(format!("could not start it: {e}")))?;
        let stdin = child.stdin.take().expect("piped stdin");
        let stdout = child.stdout.take().expect("piped stdout");
        let (tx, rx) = crossbeam_channel::unbounded();
        reader_thread(stdout, tx);
        let mut p = Proc { child, stdin, lines: rx, hello: Value::Null };
        let id = self.next_id.fetch_add(1, Ordering::Relaxed).to_string();
        let hello = Self::exchange(&mut p, &id, "hello", &json!({}), Duration::from_secs(20), None)?;
        if hello.get("protocol").and_then(Value::as_i64) != Some(PROTOCOL) {
            return Err(WorkerError::Unavailable(format!(
                "it speaks protocol {} but this app needs {PROTOCOL}",
                hello.get("protocol").cloned().unwrap_or(Value::Null)
            )));
        }
        p.hello = hello;
        Ok(p)
    }

    /// Sends one request and waits for the reply with the same id.
    fn exchange(
        p: &mut Proc,
        id: &str,
        op: &str,
        args: &Value,
        timeout: Duration,
        cancel: Option<&AtomicBool>,
    ) -> Result<Value, WorkerError> {
        let line = json!({"v": PROTOCOL, "id": id, "op": op, "args": args}).to_string();
        writeln!(p.stdin, "{line}")
            .and_then(|_| p.stdin.flush())
            .map_err(|e| WorkerError::Crashed(e.to_string()))?;
        let deadline = Instant::now() + timeout;
        loop {
            if cancel.map(|c| c.load(Ordering::Relaxed)).unwrap_or(false) {
                return Err(WorkerError::Cancelled);
            }
            let left = deadline.saturating_duration_since(Instant::now());
            if left.is_zero() {
                return Err(WorkerError::Timeout);
            }
            match p.lines.recv_timeout(left.min(Duration::from_millis(100))) {
                Err(crossbeam_channel::RecvTimeoutError::Timeout) => continue,
                Err(_) => return Err(WorkerError::Crashed("output closed".into())),
                Ok(Err(e)) => {
                    let code = p.child.try_wait().ok().flatten().and_then(|s| s.code());
                    return Err(match code {
                        Some(c) => WorkerError::Crashed(format!("exit code {c}")),
                        None if e.contains("too long") => WorkerError::Protocol(e),
                        None => WorkerError::Crashed(e),
                    });
                }
                Ok(Ok(l)) if l.is_empty() => continue,
                Ok(Ok(l)) => {
                    let v: Value = serde_json::from_str(&l)
                        .map_err(|_| WorkerError::Protocol("not JSON".into()))?;
                    if v.get("v").and_then(Value::as_i64) != Some(PROTOCOL) {
                        return Err(WorkerError::Protocol("wrong protocol version".into()));
                    }
                    if v.get("id").and_then(Value::as_str) != Some(id) {
                        return Err(WorkerError::Protocol("reply to a different request".into()));
                    }
                    return match v.get("ok").and_then(Value::as_bool) {
                        Some(true) => Ok(v.get("result").cloned().unwrap_or(Value::Null)),
                        Some(false) => {
                            let e = v.get("error").cloned().unwrap_or(Value::Null);
                            let s = |k: &str| {
                                e.get(k)
                                    .and_then(Value::as_str)
                                    .unwrap_or("unknown")
                                    .chars()
                                    .take(300)
                                    .collect::<String>()
                            };
                            Err(WorkerError::Failed { code: s("code"), message: s("message") })
                        }
                        None => Err(WorkerError::Protocol("missing 'ok'".into())),
                    };
                }
            }
        }
    }

    fn note_crash(&self, why: &str) {
        let mut c = lock(&self.crashes);
        let now = Instant::now();
        c.retain(|t| now.duration_since(*t) < CRASH_WINDOW);
        c.push(now);
        if c.len() >= MAX_CRASHES {
            *lock(&self.disabled) = Some(format!(
                "it failed {MAX_CRASHES} times in a minute (last: {why}); restart the app to try again"
            ));
        }
    }

    /// Run one operation. A timeout, crash, protocol error or cancellation kills
    /// the process; the next call starts a fresh one.
    pub fn call(
        &self,
        op: &str,
        args: Value,
        timeout: Duration,
        cancel: Option<&AtomicBool>,
    ) -> Result<Value, WorkerError> {
        if let Some(why) = lock(&self.disabled).clone() {
            return Err(WorkerError::Unavailable(why));
        }
        let mut guard = lock(&self.proc);
        if guard.is_none() {
            match self.spawn() {
                Ok(p) => *guard = Some(p),
                Err(e) => {
                    if !matches!(e, WorkerError::Unavailable(_)) {
                        self.note_crash(&e.to_string());
                    }
                    return Err(match e {
                        WorkerError::Unavailable(m) => WorkerError::Unavailable(m),
                        other => WorkerError::Unavailable(other.to_string()),
                    });
                }
            }
        }
        let id = self.next_id.fetch_add(1, Ordering::Relaxed).to_string();
        self.requests.fetch_add(1, Ordering::Relaxed);
        let p = guard.as_mut().expect("just set");
        let r = Self::exchange(p, &id, op, &args, timeout, cancel);
        match &r {
            Ok(_) | Err(WorkerError::Failed { .. }) => {}
            Err(e) => {
                *guard = None; // kill; restarted on next call
                self.restarts.fetch_add(1, Ordering::Relaxed);
                if !matches!(e, WorkerError::Cancelled) {
                    self.note_crash(&e.to_string());
                }
            }
        }
        r
    }

    /// Start the worker if needed and report what it can do.
    pub fn status(&self) -> Value {
        let configured = lock(&self.cmd).is_some();
        if let Some(why) = lock(&self.disabled).clone() {
            return json!({"available": false, "configured": configured, "reason": why, "features": features(&Value::Null)});
        }
        let mut guard = lock(&self.proc);
        if guard.is_none() {
            match self.spawn() {
                Ok(p) => *guard = Some(p),
                Err(e) => {
                    return json!({"available": false, "configured": configured, "reason": e.to_string(), "features": features(&Value::Null)})
                }
            }
        }
        let hello = guard.as_ref().map(|p| p.hello.clone()).unwrap_or(Value::Null);
        json!({"available": true, "configured": true, "hello": hello, "features": features(&hello),
               "requests": self.requests.load(Ordering::Relaxed), "restarts": self.restarts.load(Ordering::Relaxed)})
    }

    pub fn shutdown(&self) {
        *lock(&self.proc) = None;
    }
}

/// What the UI should say is available, from the worker's hello.
fn features(hello: &Value) -> Value {
    let ops: Vec<&str> = hello
        .get("ops")
        .and_then(Value::as_array)
        .map(|a| a.iter().filter_map(Value::as_str).collect())
        .unwrap_or_default();
    let ffmpeg = hello.get("ffmpeg").and_then(Value::as_bool).unwrap_or(false);
    json!([
        {"id": "spectrum", "name": "Frequency cut-off clue (Upgrades)", "available": ops.contains(&"spectrum"),
         "note": if ops.contains(&"spectrum") { if ffmpeg { "All formats FFmpeg can decode" } else { "WAV only: FFmpeg was not found" } } else { "Needs the analysis worker" }},
        {"id": "tags", "name": "Independent tag check after writing", "available": ops.contains(&"tags"),
         "note": if ops.contains(&"tags") { "Mutagen" } else { "Needs the analysis worker" }},
        {"id": "ogg_opus", "name": "Ogg Opus decoding", "available": ffmpeg,
         "note": if ffmpeg { "Through FFmpeg" } else { "Needs FFmpeg in the worker" }},
    ])
}

// ------------------------------------------------------------------ validation

fn finite(v: &Value, k: &str, lo: f64, hi: f64) -> Result<f64, String> {
    let x = v
        .get(k)
        .and_then(Value::as_f64)
        .ok_or_else(|| format!("'{k}' missing or not a number"))?;
    if !x.is_finite() || x < lo || x > hi {
        return Err(format!("'{k}' out of range: {x}"));
    }
    Ok(x)
}

/// Checks a `spectrum` result and adds the app's reading of it. Returns the
/// cleaned result to store, or why it was rejected.
pub fn validate_spectrum(v: &Value) -> Result<Value, String> {
    let sr = finite(v, "sample_rate", 4000.0, 768_000.0)?;
    let nyq = sr / 2.0;
    let cutoff = finite(v, "cutoff_hz", 0.0, nyq)?;
    let cliff = finite(v, "cliff_db", -200.0, 300.0)?;
    let conf = finite(v, "confidence", 0.0, 1.0)?;
    let seconds = finite(v, "seconds", 0.0, 3600.0)?;
    let bands: Vec<Option<f64>> = match v.get("bands_db").and_then(Value::as_array) {
        Some(a) if a.len() <= 64 => a
            .iter()
            .map(|x| x.as_f64().filter(|f| f.is_finite() && f.abs() < 400.0))
            .collect(),
        _ => return Err("'bands_db' missing or too long".into()),
    };
    let decoder = v.get("decoder").and_then(Value::as_str).unwrap_or("?");
    let decoder: String = decoder.chars().filter(|c| c.is_ascii_alphanumeric()).take(16).collect();
    let audible_top = nyq.min(22_050.0);
    let (reading, note) = if cutoff >= audible_top - 1_200.0 || cliff < 15.0 {
        ("full_band", "Content reaches the top of the audible range. That does not prove the file is lossless.")
    } else if cutoff < 16_500.0 {
        ("low_cutoff", "Content stops early with a sharp edge, which is typical of lower-bitrate lossy encoding. A clue, not proof: some masters are band-limited.")
    } else {
        ("cutoff", "Content stops below the top of the audible range with a sharp edge, as lossy encoders do. A clue, not proof.")
    };
    Ok(json!({
        "cutoff_hz": cutoff, "sample_rate": sr, "cliff_db": cliff, "confidence": conf,
        "seconds": seconds, "bands_db": bands, "decoder": decoder,
        "reading": reading, "note": note,
    }))
}

/// Checks a `tags` inventory result: keys and digests only.
pub fn validate_tags(v: &Value) -> Result<Value, String> {
    let keys = v
        .get("keys")
        .and_then(Value::as_object)
        .ok_or("'keys' missing")?;
    if keys.len() > 5000 {
        return Err("too many tags".into());
    }
    for (k, d) in keys {
        if k.len() > 200 || !d.as_str().map(|s| s.len() <= 64 && s.chars().all(|c| c.is_ascii_hexdigit())).unwrap_or(false) {
            return Err("bad tag entry".into());
        }
    }
    Ok(json!({"format": v.get("format").and_then(Value::as_str).unwrap_or("?").chars().take(40).collect::<String>(),
              "keys": keys, "serato": v.get("serato").cloned().unwrap_or(json!([]))}))
}

pub type Shared = Arc<Worker>;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn spectrum_validation_rejects_bad_values() {
        let ok = json!({"sample_rate": 44100, "cutoff_hz": 16000.0, "cliff_db": 60.0, "confidence": 0.9, "seconds": 30.0, "bands_db": [0.0, -3.0, null], "decoder": "ffmpeg"});
        let r = validate_spectrum(&ok).unwrap();
        assert_eq!(r["reading"], "low_cutoff");
        for (k, bad) in [("cutoff_hz", json!(99999.0)), ("confidence", json!(2.0)), ("sample_rate", json!("x")), ("bands_db", json!("nope"))] {
            let mut v = ok.clone();
            v[k] = bad;
            assert!(validate_spectrum(&v).is_err(), "{k} should be rejected");
        }
        let mut full = ok.clone();
        full["cutoff_hz"] = json!(21800.0);
        assert_eq!(validate_spectrum(&full).unwrap()["reading"], "full_band");
    }

    #[test]
    fn missing_worker_is_reported_not_fatal() {
        let w = Worker::new(None);
        let s = w.status();
        assert_eq!(s["available"], false);
        assert!(matches!(w.call("hello", json!({}), Duration::from_secs(1), None), Err(WorkerError::Unavailable(_))));
        let w = Worker::new(Some(WorkerCommand { program: "/definitely/not/here".into(), ..Default::default() }));
        assert!(matches!(w.call("spectrum", json!({}), Duration::from_secs(1), None), Err(WorkerError::Unavailable(_))));
    }
}
