#!/usr/bin/env python3
"""Make a synthetic, tagged music library for tests, screenshots and benchmarks.

    python scripts/synth_library.py OUT_DIR [--tracks N] [--seed S]

Each file is a short generated tone (FFmpeg) copied and re-tagged with Mutagen,
so N can be large. Never point this at a real music folder: it only writes
inside OUT_DIR, which must be empty or not exist.
"""
import argparse, os, random, shutil, subprocess, sys, tempfile

GENRES = ["House", "Afrobeats", "Amapiano", "Hip-Hop", "R&B", "Disco", "Techno", "Dancehall", "Pop", "Drum & Bass", "Soul", "Funk"]
WORDS = ["Night", "Sunrise", "Velvet", "Lagos", "Neon", "Midnight", "Golden", "Ocean", "Fever", "Echo", "Groove", "Rhythm", "Blue", "Fire", "Dream", "Motion", "Café", "Déjà", "Ünïty", "Soleil"]


def tone(ext, dest, seconds=2):
    args = ["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", f"sine=frequency=440:duration={seconds}", "-ac", "2"]
    args += {"mp3": ["-b:a", "128k"], "flac": [], "m4a": ["-c:a", "aac", "-b:a", "192k"], "ogg": ["-c:a", "libvorbis"], "opus": ["-c:a", "libopus"], "wav": []}[ext]
    subprocess.run(args + [dest], check=True)


def tag(path, ext, t):
    import mutagen
    from mutagen.easyid3 import EasyID3
    if ext == "mp3":
        EasyID3.RegisterTXXXKey("initialkey_txxx", "INITIALKEY")
        try:
            a = EasyID3(path)
        except Exception:
            f = mutagen.File(path, easy=True); f.add_tags(); f.save(); a = EasyID3(path)
        for k, v in t.items():
            a[k] = v
        a.save()
    else:
        f = mutagen.File(path, easy=True)
        if f.tags is None:
            f.add_tags()
        for k, v in t.items():
            try:
                f[k] = v
            except Exception:
                pass
        f.save()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("out")
    ap.add_argument("--tracks", type=int, default=60)
    ap.add_argument("--seed", type=int, default=7)
    a = ap.parse_args()
    if os.path.exists(a.out) and os.listdir(a.out):
        sys.exit("OUT_DIR must be empty or new")
    rnd = random.Random(a.seed)
    tmp = tempfile.mkdtemp()
    exts = ["mp3"] * 6 + ["flac", "m4a", "ogg", "opus"]
    tpl = {}
    for e in set(exts):
        tpl[e] = os.path.join(tmp, f"t.{e}")
        tone(e, tpl[e])
    for i in range(a.tracks):
        g = rnd.choice(GENRES)
        artist = f"{rnd.choice(WORDS)} {rnd.choice(['Collective', 'Sound', 'DJ', 'Kofi', 'Ama', 'System'])}"
        title = f"{rnd.choice(WORDS)} {rnd.choice(WORDS)}"
        e = rnd.choice(exts)
        year = rnd.randint(1975, 2025)
        d = os.path.join(a.out, g, artist)
        os.makedirs(d, exist_ok=True)
        p = os.path.join(d, f"{artist} - {title} {i:05d}.{e}")
        shutil.copyfile(tpl[e], p)
        t = {"artist": artist, "title": title, "genre": g, "date": str(year), "album": f"{title} EP"}
        if rnd.random() < 0.8:
            t["bpm"] = str(rnd.choice([100, 105, 112, 118, 120, 122, 124, 126, 128, 140, 170, 174]))
        tag(p, e, t)
    shutil.rmtree(tmp)
    print(f"wrote {a.tracks} files to {a.out}")


if __name__ == "__main__":
    main()
