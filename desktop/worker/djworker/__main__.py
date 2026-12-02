"""DJ Assistant analysis worker.

Protocol v1: one JSON object per line on stdin, one reply per line on stdout.
The worker only *reads* the files it is given. It has no database access and no
code path that writes, renames or deletes anything outside its own temporary
pipes. The Rust host validates every reply before using it.
"""

from __future__ import annotations

import json
import os
import sys
import traceback

from . import PROTOCOL, VERSION
from .ops import OPS, WorkerError, capabilities

MAX_LINE = 1 << 20  # 1 MiB, same cap as the host


def _reply(obj: dict) -> None:
    sys.stdout.write(json.dumps(obj, separators=(",", ":"), allow_nan=False) + "\n")
    sys.stdout.flush()


def handle(line: str) -> dict:
    try:
        msg = json.loads(line)
    except json.JSONDecodeError as e:
        return {"v": PROTOCOL, "id": None, "ok": False,
                "error": {"code": "bad_json", "message": str(e)}}
    if not isinstance(msg, dict):
        return {"v": PROTOCOL, "id": None, "ok": False,
                "error": {"code": "bad_request", "message": "request must be an object"}}
    rid = msg.get("id")
    if msg.get("v") != PROTOCOL:
        return {"v": PROTOCOL, "id": rid, "ok": False,
                "error": {"code": "bad_version",
                          "message": f"protocol {msg.get('v')!r} not supported (worker speaks {PROTOCOL})"}}
    op = msg.get("op")
    if op == "hello":
        return {"v": PROTOCOL, "id": rid, "ok": True,
                "result": {"protocol": PROTOCOL, "worker": VERSION, **capabilities()}}
    fn = OPS.get(op)
    if fn is None:
        return {"v": PROTOCOL, "id": rid, "ok": False,
                "error": {"code": "unknown_op", "message": f"unknown op {op!r}"}}
    args = msg.get("args") or {}
    if not isinstance(args, dict):
        return {"v": PROTOCOL, "id": rid, "ok": False,
                "error": {"code": "bad_args", "message": "args must be an object"}}
    try:
        result = fn(args)
        return {"v": PROTOCOL, "id": rid, "ok": True, "result": result}
    except WorkerError as e:
        return {"v": PROTOCOL, "id": rid, "ok": False,
                "error": {"code": e.code, "message": e.message}}
    except Exception as e:  # never crash on one bad file
        traceback.print_exc(file=sys.stderr)
        return {"v": PROTOCOL, "id": rid, "ok": False,
                "error": {"code": "internal", "message": f"{type(e).__name__}: {e}"}}


def main() -> int:
    # Line-buffered binary-safe stdin; refuse over-long lines without reading them whole.
    stdin = sys.stdin.buffer
    while True:
        raw = stdin.readline(MAX_LINE + 1)
        if not raw:
            return 0
        if len(raw) > MAX_LINE:
            # Drain the rest of the line, then report.
            while raw and not raw.endswith(b"\n"):
                raw = stdin.readline(MAX_LINE + 1)
            _reply({"v": PROTOCOL, "id": None, "ok": False,
                    "error": {"code": "too_long", "message": "request line too long"}})
            continue
        line = raw.decode("utf-8", errors="replace").strip()
        if not line:
            continue
        _reply(handle(line))


if __name__ == "__main__":
    os.environ.setdefault("PYTHONIOENCODING", "utf-8")
    sys.exit(main())
