"""Worker tests: protocol handling, failure modes and the spectrum clue on synthetic audio."""

import json
import os
import shutil
import subprocess
import sys
import wave

import numpy as np
import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)


def run_worker(lines, env_extra=None, no_ffmpeg=False):
    env = dict(os.environ, PYTHONPATH=ROOT, DJWORKER_TEST="1")
    if no_ffmpeg:
        env["PATH"] = ""
        env.pop("DJ_FFMPEG", None)
    env.update(env_extra or {})
    p = subprocess.run([sys.executable, "-m", "djworker"], input="\n".join(lines) + "\n",
                       capture_output=True, text=True, env=env, timeout=120)
    return [json.loads(l) for l in p.stdout.splitlines() if l.strip()], p


def write_noise(path, sr=44100, seconds=4.0, cutoff=None, seed=1):
    rng = np.random.default_rng(seed)
    x = rng.standard_normal(int(sr * seconds)).astype(np.float64)
    if cutoff:
        X = np.fft.rfft(x)
        f = np.fft.rfftfreq(len(x), 1 / sr)
        X[f > cutoff] = 0
        x = np.fft.irfft(X, len(x))
    x = x / np.max(np.abs(x)) * 0.5
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(sr)
        w.writeframes((x * 32767).astype("<i2").tobytes())


def req(i, op, **args):
    return json.dumps({"v": 1, "id": str(i), "op": op, "args": args})


def test_hello_reports_protocol_and_ops():
    out, _ = run_worker([req(1, "hello")])
    assert out[0]["ok"] and out[0]["id"] == "1"
    r = out[0]["result"]
    assert r["protocol"] == 1 and "spectrum" in r["ops"] and "tags" in r["ops"]


def test_malformed_and_unknown_requests_get_errors_not_crashes():
    out, p = run_worker(["{not json", json.dumps([1, 2]), json.dumps({"v": 9, "id": "a", "op": "hello"}),
                         req(2, "rm_rf"), json.dumps({"v": 1, "id": "3", "op": "tags", "args": []}), req(4, "hello")])
    codes = [o.get("error", {}).get("code") for o in out]
    assert codes[:5] == ["bad_json", "bad_request", "bad_version", "unknown_op", "bad_args"]
    assert out[5]["ok"], "worker still answers after bad input"
    assert p.returncode == 0


def test_paths_must_be_absolute_and_exist(tmp_path):
    out, _ = run_worker([req(1, "spectrum", path="relative.wav"),
                         req(2, "spectrum", path=str(tmp_path / "missing.wav")),
                         req(3, "tags", path="")])
    assert [o["error"]["code"] for o in out] == ["bad_args", "not_found", "bad_args"]


def test_too_long_line_is_refused(tmp_path):
    out, _ = run_worker(["x" * (1 << 20 + 1), req(2, "hello")])
    assert out[0]["error"]["code"] == "too_long"
    assert out[1]["ok"]


@pytest.mark.parametrize("no_ffmpeg", [True, False])
def test_spectrum_tells_band_limited_from_full_band(tmp_path, no_ffmpeg):
    full, cut = tmp_path / "full.wav", tmp_path / "cut16k.wav"
    write_noise(full)
    write_noise(cut, cutoff=16000)
    out, _ = run_worker([req(1, "spectrum", path=str(full), max_seconds=30),
                         req(2, "spectrum", path=str(cut), max_seconds=30)], no_ffmpeg=no_ffmpeg)
    a, b = out[0]["result"], out[1]["result"]
    assert a["cutoff_hz"] > 20500, a
    assert 15000 < b["cutoff_hz"] < 16800, b
    assert b["cliff_db"] > 20 and b["confidence"] > 0.5
    assert len(a["bands_db"]) == 24
    # Without FFmpeg (DJ_FFMPEG or PATH) the worker falls back to Python's WAV reader.
    have = os.path.isfile(os.environ.get("DJ_FFMPEG", "")) or shutil.which("ffmpeg") is not None
    assert a["decoder"] == ("ffmpeg" if have and not no_ffmpeg else "wave")


def test_spectrum_errors_on_silence_and_short_files(tmp_path):
    silent, short = tmp_path / "s.wav", tmp_path / "short.wav"
    with wave.open(str(silent), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(44100)
        w.writeframes(b"\0\0" * 44100 * 2)
    write_noise(short, seconds=0.1)
    out, _ = run_worker([req(1, "spectrum", path=str(silent)), req(2, "spectrum", path=str(short))], no_ffmpeg=True)
    assert [o["error"]["code"] for o in out] == ["silent", "too_short"]


def test_spectrum_rejects_corrupt_file(tmp_path):
    bad = tmp_path / "bad.wav"
    bad.write_bytes(b"RIFF\x00\x00\x00\x00WAVEjunkjunk")
    out, _ = run_worker([req(1, "spectrum", path=str(bad))], no_ffmpeg=True)
    assert out[0]["error"]["code"] == "decode_failed"


def test_tags_inventory_never_changes_the_file(tmp_path):
    f = tmp_path / "t.wav"
    write_noise(f, seconds=0.5)
    before = f.read_bytes()
    mtime = f.stat().st_mtime_ns
    out, _ = run_worker([req(1, "tags", path=str(f))])
    assert out[0]["ok"], out
    assert out[0]["result"]["format"] == "WAVE"
    assert f.read_bytes() == before and f.stat().st_mtime_ns == mtime


def test_test_ops_are_off_in_production():
    env = dict(os.environ, PYTHONPATH=ROOT)
    env.pop("DJWORKER_TEST", None)
    p = subprocess.run([sys.executable, "-m", "djworker"], input=req(1, "crash") + "\n" + req(2, "hello") + "\n",
                       capture_output=True, text=True, env=env, timeout=30)
    out = [json.loads(l) for l in p.stdout.splitlines()]
    assert out[0]["error"]["code"] == "unknown_op"
    assert "crash" not in out[1]["result"]["ops"]
