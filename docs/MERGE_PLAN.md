# Merge plan: CrateMate into DJ Assistant Pro

Status: **built in 3.2.0.** Decided 22 December 2026. This is the plan as approved; `ARCHITECTURE.md` describes the result.

DJ Assistant Pro stays the app. It is Flutter/Dart; CrateMate is Python with a React window, so approved features are rebuilt in Dart, not copied in. CrateMate stays a separate, maintained app and its repository is not changed by this plan.

## Decisions

### Tag sources

| Item | Decision |
|---|---|
| Google Search (AI), YouTube Music, YouTube videos | **Add** |
| Deezer, Apple iTunes, MusicBrainz, Discogs, Last.fm, GetSongBPM | **Remove** |
| Gemini Judge | **Replace** with the race: all sources asked at once, first with genre *and* year wins |
| Gemini listening (25-second clip) | **Keep** for energy, mood, cues and sound-alikes; **remove** its BPM and key |
| BPM and key | From Serato and file tags only |
| Existing artist/title | Changed automatically on sure matches only (at least 80%, close variant, no co-artist or mix name dropped) |
| Existing genre/year | **Replaced automatically, including values typed by hand.** Undo restores them |
| Album | Empty albums filled from YouTube Music |
| Record label | No online lookup. Saved labels stay; edited by hand |

### Features

| Item | Decision |
|---|---|
| Import music, Clean up source folder, Convert FLAC to MP3, Batch rename with AI | **Add** |
| Remove duplicates + trash, Sort into genre folders, Fixed DJ genre list, Tag source statistics | **Add** |
| Discovery and playlist links, Assistant, Crate templates | **Keep** |
| Google fixes what YouTube can't (added later) | **Add**: a second, thorough Google search for every tag still missing; tracks Google could not be asked about stay queued |
| Cover art, fake-bitrate check, duplicates by name, Undo | **Keep** the existing versions; covers now come from YouTube Music and YouTube art tracks |

### UI

| Item | Decision |
|---|---|
| Look | **Replace** with CrateMate's: charcoal, solid cards, blue accent, violet gradients |
| Navigation | **Keep the three hubs**; new tools become tabs in them |
| Home hero, tool cards and setup checklist | **Add** |
| Preview and confirm layout for every tool | **Add** |
| Activity log and progress bar with Cancel | **Add** |
| Drop a folder to import; theme can follow Windows | **Add** |

Tabs after the merge:

- **Serato Crates:** Crates, Templates, Smart crates
- **Metadata & Analysis:** Tracks, Analyse, Changes, Duplicates, Discovery, Health, Sources, Import, Clean up, Rename, Convert, Genre folders
- **Backups & Settings:** Settings, Serato backups, History & trash

## What is lost

- Record labels and most album lookups for new tracks.
- Last.fm "similar tracks" in Discovery. Sound-alikes from your own library still work.
- BPM and key for tracks Serato has not analysed. BPM and key templates skip those tracks until it has.
- Cross-checking. One wrong winner can now replace a correct genre or year, so Undo and Changes matter more.

## Build order

Each phase is finished and tested before the next starts.

### 1. Tag sources and the race
- New Dart clients for YouTube Music, YouTube and Google Search (Gemini with search grounding), using CrateMate's matching rules and its handling of untrusted uploads.
- Race with look-ahead for Google, on-disk cache, per-source switches, and statistics after each run.
- Fixed genre list with aliases. Genres outside the list are kept as found.
- Tests ported from CrateMate's `tests/test_cratemate.py`, using recorded responses.
- Main files: `lib/online/`, `lib/services/cloud/online_metadata_service.dart`, `cloud_crew.dart`.

### 2. Remove what was replaced
- Remove the six services, their switches and parsers, and the Judge. Delete their saved API keys.
- Drop BPM and key from the Gemini listening request. Values already saved in the library stay.
- Move cover lookup to the new sources; remove "similar tracks".
- Apply rules for artist, title, genre and year as decided. The *Review first* mode stays available in Analyse.
- Update `network_audit_test.dart`, the privacy text and the README.

### 3. File operations base
- One shared service for copy, move, rename, trash and a saved undo history. Trash is on the same drive and is emptied only by the user.
- Serato relinking: when a file moves or is renamed, update its path in Serato's crates and `database V2`, after a Serato backup and only while Serato is closed. `serato_library.dart` already writes both safely, but changing a track's path is new.

### 4. The tools
In this order: Import, Clean up source folder, Remove duplicates, Batch rename, Genre folders, Convert FLAC to MP3. Each has preview, confirm, result and undo.

### 5. UI
- CrateMate colours for dark and light in `lib/ui/theme.dart`, plus a *Follow Windows* theme option.
- New tabs, Home hero with tool cards and setup checklist, activity bar, folder drop to Import.
- Check at window sizes from 900×600 to 1920×1080. Twelve tabs in one hub will wrap to a second row on narrow windows.

### 6. Release
- Correct the README, which still describes Organise Files (no longer in the code) and says writing to files is off by default (the code has it on).
- Test on a copy of a real library with real Serato data before release.

## Defaults chosen here

Change any of these before phase 1:

- The three new sources start **switched off**, like every online service today. The setup checklist offers to turn them on.
- Existing users keep their saved apply mode; the automatic rules above are the default for everyone else.
- The first full-library race shows how many tracks and Google searches it involves before it starts.
- Mint and the other accents stay selectable; CrateMate blue becomes the default.

## Risks

| Risk | Handling |
|---|---|
| YouTube Music has no official API; YouTube can change or block it | Client kept in one file; failures switch the source off for that run and the others continue |
| Google Search grounding can cost money per search | Cached answers, count shown before large runs, stops at the quota |
| Automatic replacement of genre and year across a whole library | Every change listed in Changes and undoable, one by one or all at once |
| Renames and moves breaking Serato links | Relinking built and tested in phase 3, before any tool uses it |
| Serato cues stored inside a FLAC may not carry into the MP3 | Warning in the preview for tracks with cues; the FLAC stays restorable in the trash |

## Credit

CrateMate is MIT licensed. `THIRD_PARTY_LICENSES.md` already credits it and will list the newly ported parts.
