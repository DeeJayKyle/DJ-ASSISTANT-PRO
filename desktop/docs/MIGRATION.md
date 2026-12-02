# Moving from DJ Assistant 2.x

The rebuild installs as a **separate app** ("DJ Assistant Next", data folder
`%APPDATA%\com.deejaykyle.djassistant.next`). DJ Assistant 2.x and its data in
`%APPDATA%\com.deejaykyle.djassistant` keep working and are never changed.

## Steps (Import from 2.x page)

1. **Find** – lists the 2.x catalogues (`catalogue.sqlite3` and
   `accounts\<id>\catalogue.sqlite3`, with names from `accounts.json`). You can
   choose another folder.
2. **Dry run** – copies the catalogue (and its `-wal`/`-shm` files) into the new
   app's data folder, hashing the source before and after the copy. If 2.x
   changed it during the copy, the step stops and asks you to close 2.x. The
   *copy* is integrity-checked and counted; the report lists every table's row
   count, settings that change for safety, settings that aren't carried over,
   and queued 2.x file/Serato updates that won't be applied.
3. **Approve** – nothing is imported until you press "Approve and import". The
   source is staged again and must have the same hash as the dry run.
4. **Verify** – the staged copy becomes a **new account**, is upgraded with the
   normal migrations, and every table's row count is compared with the dry run.
   The result says "verified" or lists each difference.

## What is carried over

Track ids, paths, music folders, file metadata, your edits (ratings, notes,
colours, moods, events, genres/BPM/keys you set), tags, crates (manual and
smart, rules, nesting), suggestions and decisions, analysis results (method and
version kept), duplicate decisions, play history, saved sets, change/rename
history and appearance settings. 2.x uses the same schema as this app up to
version 9, so data is copied, not converted.

## What changes on purpose

| 2.x | After import | Why |
|---|---|---|
| `sync_to_files` (write tags while analysing; **on by default in 2.7**) | not used | All file changes need a preview and approval here |
| `allow_file_changes` on | off | File changes start off |
| Online services (`svc_*`) on | off | Opt-in again; each says what it sends |
| AI provider | off | Opt-in again |
| API keys (Credential Manager, 2.x names) | not copied | Re-enter them in Settings |
| Queued file / Serato `database V2` updates | kept, not applied | The rebuild never writes Serato's database |

## Repeat safety and rollback

- Importing the same unchanged catalogue twice is refused unless you choose
  "Make a second copy anyway" (`migrations.json` records source hashes).
- **Rollback**: remove the imported account in Settings → Accounts. Your 2.x data
  was never opened for writing; the verified staged copy stays in
  `migration\<time>\` in the new data folder until you delete it.

## Tested

`migrate2x::tests` (Linux, and Windows CI): a schema-9 catalogue built with the
real migrations, left mid-WAL like a running app, with Unicode paths, user edits,
an `event` value, a crate, 2.7-only settings and a queued file update. Checks:
dry run imports nothing; changed source refused; import verified; ids, paths,
ratings, events, crates and theme preserved; file changes forced off; the
source's hash is identical afterwards; repeat import refused; rollback works and
re-import then succeeds; newer or foreign databases are refused.
Not yet tested against a real 2.7 user catalogue (by design, no real data was
used).
