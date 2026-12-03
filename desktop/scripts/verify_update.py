"""Verify a release's latest.json signature with the updater public key in
tauri.conf.json (the key DJ Assistant 1.x and 2.x also trust), so a release
can't go out signed with the wrong key.

  python verify_update.py latest.json <setup.exe> src-tauri/tauri.conf.json
"""
import base64
import hashlib
import json
import sys

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey


def lines(b64text: str) -> list[str]:
    return base64.b64decode(b64text).decode().strip().splitlines()


def main() -> None:
    manifest, exe, conf = sys.argv[1:4]
    m = json.load(open(manifest))
    entry = m["platforms"]["windows-x86_64"]
    pk_line = lines(json.load(open(conf))["plugins"]["updater"]["pubkey"])[1]
    pk = base64.b64decode(pk_line)
    assert pk[:2] == b"Ed", "not an Ed25519 minisign public key"
    key_id, key = pk[2:10], Ed25519PublicKey.from_public_bytes(pk[10:42])
    sig_lines = lines(entry["signature"])
    raw = base64.b64decode(sig_lines[1])
    alg, sig_id, sig = raw[:2], raw[2:10], raw[10:74]
    assert sig_id == key_id, "signed with a different key than the one the app trusts"
    data = open(exe, "rb").read()
    msg = hashlib.blake2b(data, digest_size=64).digest() if alg == b"ED" else data
    key.verify(sig, msg)  # raises if invalid
    trusted = sig_lines[2].removeprefix("trusted comment: ").encode()
    key.verify(base64.b64decode(sig_lines[3]), sig + trusted)
    assert entry["url"].endswith("/" + exe.replace("\\", "/").split("/")[-1]), "url does not name this installer"
    print(f"signature ok for {m['version']} (key {key_id[::-1].hex().upper()})")


if __name__ == "__main__":
    main()
