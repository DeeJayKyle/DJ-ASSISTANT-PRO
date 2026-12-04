# Multi-source matching

How DJ Assistant turns this computer's analysis and the online sources into one
suggested value per field. Code: `crates/dj-core/src/combine.rs` (the rules),
`consensus.rs` (asking the sources), `analyse.rs` (the Analyse run).
Tests: `crates/dj-core/src/combine.rs` (unit) and `crates/dj-core/tests/combine.rs`.

## 1. Analyse offline, then check online

The Analyse run measures BPM, key and energy on this computer (no network), and at
the same time asks every online source the DJ switched on: Deezer and Apple Music,
Spotify, MusicBrainz, GetSongBPM, Discogs and YouTube Music. Fast sources are asked
first; slower ones only while a field is still undecided.

| Source | Fields it votes on |
|---|---|
| This computer | BPM, key |
| Deezer | genre, year, album, label, BPM |
| Apple Music | genre, year, album |
| Spotify | genre, year, album, BPM, key |
| GetSongBPM | BPM, key |
| MusicBrainz, Discogs | genre, year, album, label |
| YouTube Music | year, album, label |

## 2. One outcome per field

Values are compared loosely: "Deep House" = "deep-house", "2019-05-03" = "2019",
127.96 BPM = 128 BPM, "Am" = "A minor" = "8A". Each field gets one outcome, saved in
`field_outcomes` with its confidence and the sources behind every value.

| Outcome | When | What happens |
|---|---|---|
| Agreed | all sources agree, or a clear majority (at least two, more than half) | one suggestion; confidence 85% for two sources, 95% for three, 97% for four or more, lowered by the share that disagreed |
| Single | only one source answered | fills an empty field (60%); never replaces a value |
| Disagree | a tie, no clear majority, or this computer measured a different BPM or key than the online majority | nothing is suggested; listed under Changes → Disagree |
| Local only | only this computer had an answer (offline, or nothing found online) | kept as the estimate; no suggestion until a source confirms it |

## 3. Review first

Every suggestion waits under Changes → Waiting with its confidence, sources and the
dissenting values. Approving, rejecting and exact undo work as for every other
suggestion. "Apply agreed results automatically" (Analyse page, off by default)
applies only undisputed agreed results at or above the auto-fix confidence, marked
"automatic" and undoable. Disagreements are never applied automatically.

On Changes → Disagree the DJ picks one of the values (shown with its sources),
types their own, or keeps what the track has. A pick is applied as "by you" and can
be undone under Applied.

## 4. Offline

Before asking anything, the run checks that the internet can be reached (one short
request to Deezer or MusicBrainz). Without a connection:

- this computer's BPM and key are saved as "local only" results;
- the tracks go into `online_queue` and are **not** marked as checked, so nothing
  is skipped for 90 days;
- if the connection drops mid-run, three tracks in a row with only network errors
  switch the rest of the run to queueing instead of waiting on time-outs.

The queue runs again when the connection is back: the desktop app tries every two
minutes while anything is queued, the interface tries when Windows reports the
network is back, and the Analyse page has a "Check now" button.

## Limits

- The connection check and the services themselves have not been tried against
  the live services yet (see PARITY row 21).
- OneTagger and the external taggers are not part of this yet.
- The Python worker is not involved: the matching is plain comparison and runs in
  the Rust core.
