"""Worker operations. Every op opens files read-only and returns plain JSON data."""

from __future__ import annotations

import hashlib
import math
import os
import shutil
import subprocess
import sys
import time
import wave

try:  # NumPy is bundled with the worker; without it only 'tags' works.
    import numpy as np
except Exception:  # pragma: no cover - exercised only on broken installs
    np = None

try:
    import mutagen
except Exception:  # pragma: no cover
    mutagen = None

SPECTRUM_VERSION = 1
TAGS_VERSION = 1
MAX_SECONDS = 600
DECODE_TIMEOUT = 120


class WorkerError(Exception):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code
        self.message = message


def ffmpeg_path() -> str | None:
    env = os.environ.get("DJ_FFMPEG")
    if env and os.path.isfile(env):
        return env
    exe = "ffmpeg.exe" if os.name == "nt" else "ffmpeg"
    here = os.path.dirname(os.path.abspath(sys.executable if getattr(sys, "frozen", False) else __file__))
    for cand in (os.path.join(here, exe), os.path.join(here, "ffmpeg", exe)):
        if os.path.isfile(cand):
            return cand
    return shutil.which("ffmpeg")


def capabilities() -> dict:
    ops = ["hello", "tags"]
    if np is not None:
        ops.append("spectrum")
    if os.environ.get("DJWORKER_TEST") == "1":
        ops += ["sleep", "crash", "garbage"]
    return {
        "ops": ops,
        "ffmpeg": ffmpeg_path() is not None,
        "numpy": getattr(np, "__version__", None),
        "mutagen": getattr(mutagen, "version_string", None),
        "python": sys.version.split()[0],
        "versions": {"spectrum": SPECTRUM_VERSION, "tags": TAGS_VERSION},
    }


def _path(args: dict) -> str:
    p = args.get("path")
    if not isinstance(p, str) or not p:
        raise WorkerError("bad_args", "path is required")
    if not os.path.isabs(p):
        raise WorkerError("bad_args", "path must be absolute")
    if not os.path.isfile(p):
        raise WorkerError("not_found", "file not found (drive offline?)")
    return p


# ---------------------------------------------------------------- decoding

def _decode_wav(path: str, max_seconds: float):
    try:
        with wave.open(path, "rb") as w:
            sr, ch, width, n = w.getframerate(), w.getnchannels(), w.getsampwidth(), w.getnframes()
            take = min(n, int(sr * max_seconds))
            if n > take * 2:
                w.setpos((n - take) // 2)
            raw = w.readframes(take)
    except (wave.Error, EOFError) as e:
        raise WorkerError("decode_failed", f"not a PCM WAV file: {e}")
    if width == 1:
        x = (np.frombuffer(raw, dtype=np.uint8).astype(np.float32) - 128.0) / 128.0
    elif width == 2:
        x = np.frombuffer(raw, dtype="<i2").astype(np.float32) / 32768.0
    elif width == 3:
        b = np.frombuffer(raw, dtype=np.uint8).reshape(-1, 3)
        v = (b[:, 0].astype(np.int32) | (b[:, 1].astype(np.int32) << 8) | (b[:, 2].astype(np.int32) << 16))
        v = np.where(v & 0x800000, v - 0x1000000, v)
        x = v.astype(np.float32) / 8388608.0
    elif width == 4:
        x = np.frombuffer(raw, dtype="<i4").astype(np.float32) / 2147483648.0
    else:
        raise WorkerError("decode_failed", f"unsupported sample width {width}")
    if ch > 1:
        x = x[: len(x) // ch * ch].reshape(-1, ch).mean(axis=1)
    return x, sr, "wave"


def _decode_ffmpeg(path: str, max_seconds: float, ff: str):
    sr = 44100
    cmd = [ff, "-nostdin", "-hide_banner", "-v", "error", "-i", path,
           "-t", str(max_seconds), "-vn", "-ac", "1", "-ar", str(sr), "-f", "f32le", "-"]
    try:
        p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           timeout=DECODE_TIMEOUT, stdin=subprocess.DEVNULL,
                           creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    except subprocess.TimeoutExpired:
        raise WorkerError("timeout", "decoding took too long")
    if p.returncode != 0 or not p.stdout:
        msg = p.stderr.decode("utf-8", "replace").strip().splitlines()
        raise WorkerError("decode_failed", (msg[-1] if msg else "ffmpeg could not decode the file")[:300])
    x = np.frombuffer(p.stdout[: len(p.stdout) // 4 * 4], dtype="<f4")
    return x, sr, "ffmpeg"


def decode(path: str, max_seconds: float):
    ff = ffmpeg_path()
    if ff:
        return _decode_ffmpeg(path, max_seconds, ff)
    if path.lower().endswith(".wav"):
        return _decode_wav(path, max_seconds)
    raise WorkerError("no_decoder", "FFmpeg is not available, so only WAV files can be read")


# ---------------------------------------------------------------- spectrum

def op_spectrum(args: dict) -> dict:
    """Average spectrum and the frequency where content stops (a *clue* about
    lossy encoding or upsampling, never proof)."""
    if np is None:
        raise WorkerError("unavailable", "NumPy is not available in this worker")
    path = _path(args)
    max_s = args.get("max_seconds", 120)
    if not isinstance(max_s, (int, float)) or not (1 <= max_s <= MAX_SECONDS):
        raise WorkerError("bad_args", f"max_seconds must be 1..{MAX_SECONDS}")
    x, sr, decoder = decode(path, float(max_s))
    n = 4096
    if len(x) < n * 4:
        raise WorkerError("too_short", "not enough audio to measure")
    frames = len(x) // n
    step = max(1, frames // 400)
    idx = np.arange(0, frames, step)[:400]
    win = np.hanning(n).astype(np.float32)
    blocks = np.stack([x[i * n:(i + 1) * n] for i in idx]) * win
    power = (np.abs(np.fft.rfft(blocks, axis=1)) ** 2).mean(axis=0)
    freqs = np.fft.rfftfreq(n, 1.0 / sr)
    db = 10.0 * np.log10(power + 1e-20)
    band = (freqs >= 1000) & (freqs <= 4000)
    ref = float(np.median(db[band]))
    if ref < -110:
        raise WorkerError("silent", "the audio is silent")
    k = max(1, int(round(150.0 / (sr / n))))  # ~150 Hz smoothing
    smooth = np.convolve(db, np.ones(k) / k, mode="same")
    nyq = sr / 2.0
    usable = freqs <= nyq - 200
    floor = float(np.percentile(smooth[usable], 3))
    # A flat spectrum has no quiet region, so its 'floor' is not a floor.
    thresh = max(min(floor + 15.0, ref - 30.0), ref - 80.0)
    above = np.where((smooth > thresh) & usable & (freqs > 1000))[0]
    cutoff = float(freqs[above[-1]]) if len(above) else 0.0
    # Steepness of the edge: level 1 kHz below vs 1 kHz above the cutoff.
    lo = smooth[(freqs > cutoff - 1500) & (freqs < cutoff - 500)]
    hi = smooth[(freqs > cutoff + 500) & (freqs < cutoff + 1500)]
    cliff = float(lo.mean() - hi.mean()) if len(lo) and len(hi) else 0.0
    # 24 bands for a small chart in the app.
    edges = np.linspace(0, nyq, 25)
    bands = []
    for a, b in zip(edges[:-1], edges[1:]):
        m = (freqs >= a) & (freqs < b)
        bands.append(round(float(db[m].mean() - ref), 1) if m.any() else None)
    conf = max(0.0, min(1.0, cliff / 40.0)) if cutoff < nyq - 1500 else 0.6
    out = {
        "cutoff_hz": round(cutoff, 1),
        "sample_rate": int(sr),
        "nyquist_hz": nyq,
        "cliff_db": round(cliff, 1),
        "confidence": round(conf, 2),
        "ref_db": round(ref, 1),
        "floor_db": round(floor, 1),
        "bands_db": bands,
        "seconds": round(len(idx) * n / sr, 1),
        "decoder": decoder,
    }
    for v in out.values():
        if isinstance(v, float) and not math.isfinite(v):
            raise WorkerError("internal", "non-finite measurement")
    return out


# ---------------------------------------------------------------- tags

def _digest(value) -> str:
    data = getattr(value, "data", None)
    if isinstance(data, (bytes, bytearray)):
        raw = bytes(data)
    elif isinstance(value, (bytes, bytearray)):
        raw = bytes(value)
    else:
        raw = repr(value).encode("utf-8", "replace")
    return hashlib.sha256(raw).hexdigest()[:16]


def op_tags(args: dict) -> dict:
    """Independent tag inventory (Mutagen): every tag key with a short digest of its
    value, so the host can check that a write left unrelated tags untouched."""
    if mutagen is None:
        raise WorkerError("unavailable", "Mutagen is not available in this worker")
    path = _path(args)
    try:
        f = mutagen.File(path)
    except Exception as e:
        raise WorkerError("read_failed", f"{type(e).__name__}: {e}"[:300])
    if f is None:
        raise WorkerError("unsupported", "Mutagen does not recognise this file")
    keys = {}
    if f.tags is not None:
        items = f.tags.items() if hasattr(f.tags, "items") else []
        for k, v in items:
            keys[str(k)[:200]] = _digest(v)
    info = getattr(f, "info", None)
    return {
        "format": type(f).__name__,
        "length": round(float(getattr(info, "length", 0) or 0), 3),
        "bitrate": int(getattr(info, "bitrate", 0) or 0),
        "sample_rate": int(getattr(info, "sample_rate", 0) or 0),
        "keys": keys,
        "serato": sorted(k for k in keys if "serato" in k.lower()),
    }


# ---------------------------------------------------------------- test-only ops

def op_sleep(args: dict) -> dict:
    s = float(args.get("seconds", 1))
    time.sleep(min(s, 60))
    return {"slept": s}


def op_crash(args: dict) -> dict:
    os._exit(int(args.get("code", 3)))


def op_garbage(args: dict) -> dict:
    sys.stdout.write("this is not json\n")
    sys.stdout.flush()
    return {"after": "garbage"}


OPS = {"spectrum": op_spectrum, "tags": op_tags}
if os.environ.get("DJWORKER_TEST") == "1":
    OPS.update({"sleep": op_sleep, "crash": op_crash, "garbage": op_garbage})
