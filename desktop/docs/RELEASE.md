# Building, signing and releasing

**Nothing has been released.** The rebuild must not publish releases, replace
2.x, or ship an updater without the owner's explicit approval.

## Repeatable build (what CI does on `windows-2022`)

1. `cargo test -p dj-core -p dj-online`, `python -m pytest worker/tests`
2. Worker: `pyinstaller --onedir --name djworker --paths worker --distpath src-tauri/resources/worker worker/djworker_entry.py`,
   then a `hello` handshake against the packaged exe.
3. `npm ci && npx tauri build --bundles nsis` → `target/release/bundle/nsis/*.exe`
   (frontend built by `beforeBuildCommand`; the dev bridge is not compiled in).

Pinned: Rust 1.97.0 (`rust-toolchain.toml`), Node 22, Python 3.13, exact npm
versions in `package.json` + `package-lock.json`, exact Python versions in
`worker/requirements*.txt`, `Cargo.lock`.

## Signing (not done)

The installer is unsigned. To sign: obtain an Authenticode certificate (OV/EV or
Azure Trusted Signing), store it as CI secrets, set
`bundle.windows.certificateThumbprint`/`signCommand` in `tauri.conf.json`, and
also sign `djworker.exe` before bundling. Do not claim a build is signed until
`Get-AuthenticodeSignature` reports `Valid`.

## Updates (deliberately off)

No updater plugin or update endpoint is included, so this app cannot compete
with 2.x's update channel. Adding one needs: a separate signing key pair, a
separate `latest.json` URL, and the owner's approval.

## FFmpeg

Not bundled in previews. To bundle: use an **LGPL** build (not GPL), ship its
licence and source offer in `THIRD_PARTY_NOTICES`, and place `ffmpeg.exe` next
to `djworker.exe` (the worker looks there first, then `DJ_FFMPEG`, then `PATH`).
