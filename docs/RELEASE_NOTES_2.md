DJ Assistant 3.2.0

**New tag sources**
- Google Search, YouTube Music and YouTube are asked at the same time. The first with a genre and a year tags the song.
- Whatever YouTube can't fix, Google does: a second, thorough search for every tag that is still missing.
- They replace Deezer, iTunes, MusicBrainz, Discogs, Last.fm and GetSongBPM, whose saved API keys are deleted. Tags you already have stay.
- Turn the new sources on from the checklist on Home. Google Search needs your Gemini API key.
- **In Automatic mode, genre and year are replaced, including ones you typed.** Artist and title change only on sure matches. Undo everything under Changes, or choose *Review first* on the Analyse page.
- BPM and key now come only from Serato and your file tags. Values you already have stay.

**File tools**
- Import music, Clean up source folder, Remove duplicates, Batch rename, Genre folders, and Convert FLAC to MP3.
- Each shows a preview with a tick per file, asks before it starts, and can be undone under *History & trash*.
- Serato's crates and library follow files that move. Close Serato DJ first; a backup is made every time.
- Removed files go to a trash folder on the same drive. Only you empty it.

**New look**
- Charcoal or light, blue accent, and the theme can follow Windows. Your own accent stays if you chose one.
- Home has the tools, a setup checklist and your overview. The bottom bar shows running work with Cancel, and an activity log.
- Drop a folder on the window to import it.

Try the file tools on a copy of your music first.

DJ Assistant 2.7.0

**Analyse is much faster on big libraries**
- Only tracks that still miss a genre, year, album or label are looked up online. Every finished track is remembered, so a stopped run picks up where it left off and the next run only does new music. A track no catalogue knew is tried again after 90 days.
- Many tracks are looked up at the same time. Each online service still gets no more requests than it allows.
- The fast services (Deezer, Spotify) are asked first. The slow ones (MusicBrainz, Discogs, YouTube Music, Apple Music) are only asked while a field is still undecided, for example when two sources disagree. Two sources agreeing with none against is enough.
- Songs from the same album share one lookup. The answers are kept, so a song from that album added later is filled in straight away. "Every track (check all again)" always asks again.
- Energy and BPM/key from the audio now run on every CPU core (up to 6), at the same time as the online lookups instead of before them.
- Serato's BPM and key come from its database. Files are only opened for tracks that still have no BPM or key.
- Tags are written into your files as soon as the online part is done; energy follows when the audio part finishes. Only newly measured tracks get their Grouping rewritten.
- The majority rules, writing into your original files and Undo under Changes are unchanged.

DJ Assistant 2.6.0

**A Serato crate and metadata organiser**
- Three hubs: **Serato Crates** (Crates, Templates, Smart crates), **Metadata & Analysis** (Tracks, Analyse, Changes, Health, Sources) and **Backups & Settings**. Home is a clean graphite bento overview.
- Pages unrelated to crates and metadata are gone, and every action now lives in one place.
- New app icon.

**Serato crates, safely**
- Create, rename, move, sort, merge and delete Serato crates and `%%` sub-crates.
- Nothing is written while Serato DJ Pro or Lite is running.
- Before every change, a dated ZIP of Serato's Subcrates and database V2 is saved. Backups & Settings → Serato backups restores one.

**Metadata**
- Analyse uses Serato's BPM and key first, then this computer's detector, plus energy and every online analyser. Discogs is new (needs a free token).
- The majority answer is written into the files (now with label and Grouping, e.g. "E7 · Uplifting") and into Serato's library, so Serato shows it without a rescan. Every change can be undone.

**Crate templates**
- Auto-organise the library into nested Serato crates such as Genre → Decade → Energy, filtered by AND / OR rules, each crate sorted harmonically (Camelot key, then BPM).
- New Event field for tracks.

**Automatic updates**
- New versions download in the background, are signature-checked, and install when you close the app (or Restart and update in Settings → Updates).

DJ Assistant 2.5.0

**A cleaner app, built around analysis and crates**
- The Studio (Stems, Remix, DJ Decks, Synth Lab, Drum Lab) and Set Studio are gone, and with them the 180 MB Pro Stems AI download. Saved sets still work in Gig Mode and Gig Pack.
- Four hubs instead of 19 pages: **Library** (Tracks, Map, Sources & scans), **Analysis** (Analyse, Suggestions, Taggers, Health, Duplicates, Upgrades), **Crates** (Virtual crates, Discovery) and **Prep & Gigs** (Quick Prep, Organise Files, Gig Mode, Gig Pack).
- The app opens on **Home**, a colourful bento overview. Every tile, number and line is a link; right-click a tile for its links.
- Each hub has its own colour. Hover a hub, tab or link to see what it does and its shortcut. Every tab shows "See also" links.
- New keys: Ctrl+0 Home, Ctrl+1…4 the hubs, Ctrl+Tab / Ctrl+Shift+Tab (or the mouse wheel over the tabs) switch tabs. F1 lists them all.
- New app icon.

**The Analysis Crew** (Analysis → Analyse)
- One button runs every analyser as a team: **Scout** finds what needs doing, **Listener** analyses the audio, **Detective** reads file and folder names, **Librarian** asks the online services you switched on, **Taggers** run OneTagger and beets, **Judge** cross-checks them all, **Clerk** files the results.
- Where agents agree, confidence goes up; where a tag disagrees with the audio, it goes down, and the reason is written into the suggestion.
- Each agent shows live progress, says what it did or why it skipped, and can be switched off. Auto-prep after a scan is the same crew.

**Picard, OneTagger, Mp3tag and beets** (Analysis → Taggers, or Library → *Tag with tools…*)
- Each tool works on its own copies of the tracks, never on your music. OneTagger and beets run by themselves; Picard and Mp3tag open on their copies and you press *Collect* when you've saved.
- What they find is merged into Suggestions: values several tools agree on score higher, disagreements are spelled out.
- Install the tools yourself; the page finds them or you set their path. The tools go online themselves, not DJ Assistant.

**More precise**
- **Keys:** a new detector reads the right key far more often: 84–87 % exact on our test set, up from 64 %. Your library is re-analysed once.
- **Tempo:** the genre settles half or double time, so drum & bass reads 174 and hip hop 87. Tracks are re-timed when a genre arrives later.
- **File names:** "8A - 128 - Artist - Title" (Mixed In Key style), vinyl sides, "(Official Video)", "[HQ]" and web addresses are understood; the key and BPM in a name become suggestions checked against the audio.
- **Duplicates:** audio fingerprints confirm "possible duplicates", and same-named tracks with different audio are no longer grouped.
- "ft." and "feat.", "Hip-Hop" and "Hip Hop", "Defected Records" and "Defected" now count as the same answer.

**Write your changes into the music files** (off by default)
- Settings → Changes to music files → *Write my changes into the music files*. Then edits, approved suggestions, the crew's fixes and Undo also change the file's title, artist, album, genre, year, BPM and key, so Serato and rekordbox see them.
- Written in the background, each file after a verified backup, with the audio and Serato's cues and beatgrids checked byte for byte. Every write can be rolled back. Undo puts back what the file said before.
- MP3 and FLAC: all of those fields. M4A: all but BPM and key. Other formats keep their values in DJ Assistant.

**Please note:** test writing to files on copies of a few tracks first. The installer is signed for automatic updates but not code-signed, so Windows SmartScreen may show an "unknown publisher" warning.

---

DJ Assistant 2.4.0

**Suggestions wait for you**
- Auto-prep still analyses new music and finds fixes after every scan, but by default it no longer changes anything by itself. Every suggestion waits in Suggestions.
- Approve or reject one at a time, or tick several (or "Select ≥ 85%") and approve or reject them together. Filter by field and source.
- **Undo really undoes.** Accepted changes now remember the value they replaced and who accepted them ("by you" or "automatic"), so Undo puts the exact previous value back. It won't overwrite anything you've changed since. Settings → Library → *Undo automatic changes…* does all automatic ones at once.
- Prefer the old way? Settings → Library → Metadata suggestions: *Fill empty fields* (never replaces a value you have) or *Apply confident fixes* (the behaviour before 2.4).
- Accepting a suggestion still changes DJ Assistant's catalogue only, never the file.

**Organise Files mode** (off by default)
- Its own switch, separate from tag writing. Libraries that already allowed file changes keep it.
- Work on tracks sent from the Library (*Organise…*), a crate, or every track: edit tags in the files, rename, move into folders, rename a folder, replace a track with a better file, remove exact duplicates (choose which copy to keep) and remove bad files.
- **Every change is listed in a preview with a tick.** Only ticked items run, after a second confirmation. Name conflicts are blocked, and files that changed since the preview are skipped.
- **Serato notes for each track:** the preview reads, never writes, Serato's library list, crates and the cues, loops and beatgrid stored in each file, and says what each change would break in Serato.
- Moves are checked by hash. Removed and replaced files go to the restorable Removed files area, and emptying it shows the full list first. History undoes one change or a whole batch.
- Deleting songs "with their files" now shows the same preview before anything moves.

**Upgrades** (Prepare → Upgrades)
- Lossy tracks below your low-bitrate warning (still configurable; lossless and unknown are never listed).
- Better copies you already own, *Compare with a file…* for a new purchase, and store search links (links only; nothing is sent until you open one).
- **Compare by ear:** format, bitrate, sample rate, bit depth, length, loudness, peak and clipping side by side, with two players at matched loudness. Bitrate is treated as a clue, not proof of quality.
- *Replace…* goes through Organise Files' preview. The old file is kept, and the replacement can be undone.

**Fits more screens**
- The assistant stays open by default. Drag its edge, or focus it and use the arrow keys, to resize it (remembered). Ctrl+Shift+J expands it, and Ctrl+J hides it. On narrow windows it floats over the page instead of squeezing it.
- Every page is now checked at 900×600, 1024×640, 1280×720 and 1366×768 as well as larger sizes, with very long names.
- The status bar says when tag writing or Organise mode is on.

**Also**
- Discovery says what Last.fm and MusicBrainz receive, next to the buttons that use them.
- Fixed: Organise Files' history showed "null" instead of file paths.
- Fixed: Duplicate Review pointed to a "Replace duplicates" button that didn't exist; it's in Organise Files now.

**Please note:** the installer is signed for automatic updates but not code-signed, so Windows SmartScreen may show an "unknown publisher" warning. Test Organise Files on copies of your music first.

---

DJ Assistant 2.3.0

**Remove songs**
- **From the library only:** the files are untouched, and scans skip them from then on. Settings → Removed songs brings them back.
- **With their files:** only when changes to music files are allowed in Settings. The files move to the restorable Removed files area; nothing is deleted until you empty it.

**Drag and drop onto the window**
- Drop a folder and it becomes a library folder.
- Drop files or ZIPs and they're copied (and verified) into your Inbox, then scanned, analysed and fixed by Auto-prep. They also go into the Inbox crate.

**Faster with the keyboard and mouse**
- **Library:** Up/Down, Shift+Up/Down, Page Up/Down, Home/End, Ctrl+A, Ctrl+I, Esc, Enter, Delete and Ctrl+F. Right-click for a menu, and double-click to open details. The selection bar has Select all, Invert and Delete.
- **Getting around:**
  - Back and forward with Alt+Left/Right, the mouse side buttons or the title-bar arrows.
  - Ctrl+K to go to any page, Ctrl+1–9 for pages, Ctrl+, for Settings.
  - F1 lists every key and mouse action.

**A tidier interface**
- Cards in a row now line up at the same height, and a single card is no longer left alone on the last row (Quick Prep's four paths sit 2 × 2).
- DJ Decks, the waveforms and the Library Map draw their labels in the app's font.
- **Stems:** a clearer song list, and a helpful message before you pick a song.
- **Set Studio:** field labels are no longer cut off, and every dropdown uses the same text.

**Studio speed:** tempo and beat analysis is about 40% faster, and pitch shifting about 25% faster. Results are identical.

**Please note:** the installer is signed for automatic updates, but not code-signed, so Windows SmartScreen may show an "unknown publisher" warning.

---

DJ Assistant 2.2.1

**Faster, especially with big libraries.**

- **Set Studio plans in about a second.** A two-hour running order from a 50,000-track library used to take over 40 seconds; it now takes about one. The plan itself is the same.
- **Next up answers at once.** In Gig Mode, the suggestions are worked out once per played track and reused, so the panel no longer recalculates every time the screen redraws or Follow Serato checks in.
- **Faster matching.** Tracklists, playlist files, rekordbox XML and Serato history are matched against your library several times faster, and repeat matches are instant until the library changes.
- **Faster search and Library Map.** Searching plain-English titles and artists is quicker everywhere, and the Library Map draws a large library faster.

Everything from 2.2.0 is included: Follow Serato, Set Studio rules, rekordbox XML and Serato history import, the Library Map and playlist files with a shopping list.

**Please note:** the installer is signed for automatic updates, but not code-signed, so Windows SmartScreen may show an "unknown publisher" warning.
