// The catalogue schema, first copied from 1.x db.rs. New migrations are added here by hand.
// The catalogue schema is shared with DJ Assistant 1.x, so libraries carry over.

/// Migration N (1-based) brings the database to `PRAGMA user_version = N`.
const List<String> migrations = [
  r'''
CREATE TABLE library_roots (
    id INTEGER PRIMARY KEY,
    path TEXT NOT NULL,
    path_key TEXT NOT NULL UNIQUE,
    label TEXT,
    status TEXT NOT NULL DEFAULT 'unknown' CHECK (status IN ('online','offline','unknown')),
    added_at INTEGER NOT NULL,
    last_scan_at INTEGER,
    last_scan_status TEXT
);

CREATE TABLE scans (
    id INTEGER PRIMARY KEY,
    started_at INTEGER NOT NULL,
    finished_at INTEGER,
    status TEXT NOT NULL CHECK (status IN ('running','completed','cancelled','failed','interrupted')),
    files_seen INTEGER NOT NULL DEFAULT 0,
    tracks_added INTEGER NOT NULL DEFAULT 0,
    tracks_updated INTEGER NOT NULL DEFAULT 0,
    tracks_unchanged INTEGER NOT NULL DEFAULT 0,
    tracks_missing INTEGER NOT NULL DEFAULT 0,
    error_count INTEGER NOT NULL DEFAULT 0,
    message TEXT
);

CREATE TABLE scan_errors (
    id INTEGER PRIMARY KEY,
    scan_id INTEGER NOT NULL REFERENCES scans(id) ON DELETE CASCADE,
    root_id INTEGER REFERENCES library_roots(id) ON DELETE CASCADE,
    path TEXT NOT NULL,
    kind TEXT NOT NULL,
    message TEXT NOT NULL,
    at INTEGER NOT NULL
);
CREATE INDEX idx_scan_errors_scan ON scan_errors(scan_id);

CREATE TABLE tracks (
    id INTEGER PRIMARY KEY,
    uid TEXT NOT NULL UNIQUE,
    root_id INTEGER NOT NULL REFERENCES library_roots(id) ON DELETE CASCADE,
    path TEXT NOT NULL,
    path_key TEXT NOT NULL UNIQUE,
    rel_path TEXT NOT NULL,
    file_name TEXT NOT NULL,
    extension TEXT NOT NULL,
    file_size INTEGER NOT NULL,
    file_mtime INTEGER,
    read_status TEXT NOT NULL CHECK (read_status IN ('ok','error','unsupported')),
    read_error TEXT,
    presence TEXT NOT NULL DEFAULT 'present' CHECK (presence IN ('present','missing')),
    format TEXT,
    codec TEXT,
    lossless INTEGER,
    duration_ms INTEGER,
    bitrate_kbps INTEGER,
    sample_rate INTEGER,
    bit_depth INTEGER,
    channels INTEGER,
    title TEXT,
    artist TEXT,
    album TEXT,
    album_artist TEXT,
    genre TEXT,
    year INTEGER,
    date_text TEXT,
    original_year INTEGER,
    track_no INTEGER,
    disc_no INTEGER,
    composer TEXT,
    label TEXT,
    comment TEXT,
    isrc TEXT,
    bpm_tag REAL,
    key_tag TEXT,
    version_hint TEXT,
    clean_hint TEXT,
    work_key TEXT,
    search_text TEXT NOT NULL DEFAULT '',
    content_hash TEXT,
    hash_size INTEGER,
    hash_mtime INTEGER,
    first_seen_at INTEGER NOT NULL,
    last_seen_at INTEGER NOT NULL,
    last_scan_id INTEGER
);
CREATE INDEX idx_tracks_root ON tracks(root_id);
CREATE INDEX idx_tracks_size ON tracks(file_size);
CREATE INDEX idx_tracks_work ON tracks(work_key);
CREATE INDEX idx_tracks_artist ON tracks(artist);
CREATE INDEX idx_tracks_hash ON tracks(content_hash);

-- Values chosen by the DJ and stored only in this catalogue (never written to files).
CREATE TABLE track_user (
    track_id INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
    genre TEXT,
    year INTEGER CHECK (year IS NULL OR (year BETWEEN 1000 AND 9999)),
    bpm REAL CHECK (bpm IS NULL OR (bpm > 0 AND bpm < 1000)),
    musical_key TEXT,
    energy INTEGER CHECK (energy IS NULL OR (energy BETWEEN 1 AND 10)),
    rating INTEGER CHECK (rating IS NULL OR (rating BETWEEN 0 AND 5)),
    mood TEXT,
    color TEXT,
    notes TEXT,
    version_label TEXT,
    clean_explicit TEXT CHECK (clean_explicit IS NULL OR clean_explicit IN ('clean','explicit')),
    updated_at INTEGER NOT NULL
);

CREATE TABLE tags (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL,
    name_fold TEXT NOT NULL UNIQUE
);
CREATE TABLE track_tags (
    track_id INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    tag_id INTEGER NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
    PRIMARY KEY (track_id, tag_id)
);

CREATE TABLE crates (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN ('manual','smart')),
    color TEXT,
    category TEXT,
    parent_id INTEGER REFERENCES crates(id) ON DELETE SET NULL,
    sort_order INTEGER NOT NULL DEFAULT 0,
    rules_json TEXT,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
);
CREATE TABLE crate_tracks (
    crate_id INTEGER NOT NULL REFERENCES crates(id) ON DELETE CASCADE,
    track_id INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    mode TEXT NOT NULL DEFAULT 'include' CHECK (mode IN ('include','exclude')),
    position INTEGER NOT NULL DEFAULT 0,
    added_at INTEGER NOT NULL,
    PRIMARY KEY (crate_id, track_id)
);
CREATE INDEX idx_crate_tracks_track ON crate_tracks(track_id);

-- DJ decisions about duplicate candidates. Recording a decision never touches files.
CREATE TABLE duplicate_reviews (
    pair_key TEXT PRIMARY KEY,
    decision TEXT NOT NULL CHECK (decision IN ('not_duplicate','intentional_version','confirmed_duplicate')),
    decided_at INTEGER NOT NULL
);

CREATE TABLE settings (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
);
''',
  r'''
-- Local analysis estimates (never treated as facts; method + version kept).
CREATE TABLE analysis (
    track_id INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
    method TEXT NOT NULL,
    version INTEGER NOT NULL,
    analysed_at INTEGER NOT NULL,
    file_size INTEGER,
    file_mtime INTEGER,
    status TEXT NOT NULL CHECK (status IN ('ok','error')),
    error TEXT,
    bpm REAL, bpm_confidence REAL, bpm_alt REAL,
    musical_key TEXT, camelot TEXT, key_confidence REAL,
    energy INTEGER,
    loudness_lufs REAL, peak_dbfs REAL, clipped_runs INTEGER,
    silence_start_ms INTEGER, silence_end_ms INTEGER,
    intro_end_ms INTEGER, outro_start_ms INTEGER,
    tempo_stable INTEGER,
    cues_json TEXT, warnings_json TEXT,
    waveform BLOB,
    fingerprint BLOB,
    fingerprint_encoded TEXT,
    duration_ms INTEGER
);

-- Suggestions from local heuristics, analysis or online sources. Accepting one
-- writes to track_user only; music files are never changed by this.
CREATE TABLE suggestions (
    id INTEGER PRIMARY KEY,
    track_id INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    field TEXT NOT NULL,
    current_value TEXT,
    suggested_value TEXT NOT NULL,
    source TEXT NOT NULL,
    evidence TEXT,
    confidence REAL,
    status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','accepted','rejected')),
    created_at INTEGER NOT NULL,
    decided_at INTEGER,
    UNIQUE (track_id, field, suggested_value, source)
);
CREATE INDEX idx_suggestions_status ON suggestions(status);

-- Every change made to a file (opt-in tag writing) with its verified backup.
CREATE TABLE change_log (
    id INTEGER PRIMARY KEY,
    track_id INTEGER REFERENCES tracks(id) ON DELETE SET NULL,
    path TEXT NOT NULL,
    action TEXT NOT NULL CHECK (action IN ('tag_write','rollback')),
    changes_json TEXT NOT NULL,
    backup_path TEXT,
    before_hash TEXT,
    after_hash TEXT,
    status TEXT NOT NULL CHECK (status IN ('done','failed','rolled_back')),
    error TEXT,
    at INTEGER NOT NULL
);

CREATE TABLE set_plans (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL,
    params_json TEXT NOT NULL,
    slots_json TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
);

CREATE TABLE gigs (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL,
    set_plan_id INTEGER REFERENCES set_plans(id) ON DELETE SET NULL,
    started_at INTEGER NOT NULL,
    ended_at INTEGER
);
CREATE TABLE gig_events (
    id INTEGER PRIMARY KEY,
    gig_id INTEGER NOT NULL REFERENCES gigs(id) ON DELETE CASCADE,
    kind TEXT NOT NULL CHECK (kind IN ('played','request','note')),
    track_id INTEGER REFERENCES tracks(id) ON DELETE SET NULL,
    text TEXT,
    status TEXT,
    at INTEGER NOT NULL
);

CREATE TABLE play_history (
    id INTEGER PRIMARY KEY,
    source TEXT NOT NULL,
    session TEXT,
    track_id INTEGER REFERENCES tracks(id) ON DELETE SET NULL,
    artist TEXT,
    title TEXT,
    played_at INTEGER,
    imported_at INTEGER NOT NULL
);
CREATE INDEX idx_play_history_track ON play_history(track_id);

CREATE TABLE followed (
    id INTEGER PRIMARY KEY,
    kind TEXT NOT NULL CHECK (kind IN ('artist','label')),
    name TEXT NOT NULL,
    mbid TEXT,
    added_at INTEGER NOT NULL,
    UNIQUE (kind, name)
);

CREATE TABLE discovery (
    id INTEGER PRIMARY KEY,
    source TEXT NOT NULL,
    kind TEXT NOT NULL,
    artist TEXT,
    title TEXT,
    detail TEXT,
    reason TEXT,
    url TEXT,
    released TEXT,
    fetched_at INTEGER NOT NULL,
    owned_track_id INTEGER REFERENCES tracks(id) ON DELETE SET NULL,
    ownership TEXT NOT NULL DEFAULT 'missing' CHECK (ownership IN ('owned','possibly_owned','missing')),
    status TEXT NOT NULL DEFAULT 'new' CHECK (status IN ('new','wishlist','dismissed')),
    UNIQUE (source, kind, artist, title)
);

-- Explicit likes/dislikes the DJ gives to recommendations (inspectable, resettable).
CREATE TABLE pref_feedback (
    id INTEGER PRIMARY KEY,
    subject_kind TEXT NOT NULL,
    subject TEXT NOT NULL,
    value INTEGER NOT NULL CHECK (value IN (-1, 1)),
    at INTEGER NOT NULL,
    UNIQUE (subject_kind, subject)
);

-- Files noticed by the folder watcher, waiting for a scan.
CREATE TABLE watch_events (
    id INTEGER PRIMARY KEY,
    root_id INTEGER REFERENCES library_roots(id) ON DELETE CASCADE,
    path TEXT NOT NULL UNIQUE,
    kind TEXT NOT NULL,
    at INTEGER NOT NULL
);

-- Personal files module (opt-in, separate from music).
CREATE TABLE doc_roots (
    id INTEGER PRIMARY KEY,
    path TEXT NOT NULL,
    path_key TEXT NOT NULL UNIQUE,
    status TEXT NOT NULL DEFAULT 'unknown',
    added_at INTEGER NOT NULL,
    last_scan_at INTEGER
);
CREATE TABLE documents (
    id INTEGER PRIMARY KEY,
    root_id INTEGER NOT NULL REFERENCES doc_roots(id) ON DELETE CASCADE,
    path TEXT NOT NULL,
    path_key TEXT NOT NULL UNIQUE,
    name TEXT NOT NULL,
    folder TEXT NOT NULL,
    ext TEXT NOT NULL,
    size INTEGER NOT NULL,
    mtime INTEGER,
    content_status TEXT NOT NULL,
    content TEXT,
    search_text TEXT NOT NULL DEFAULT '',
    hash TEXT,
    presence TEXT NOT NULL DEFAULT 'present',
    last_seen_at INTEGER NOT NULL
);
CREATE INDEX idx_documents_size ON documents(size);

ALTER TABLE track_user ADD COLUMN title TEXT;
ALTER TABLE track_user ADD COLUMN artist TEXT;
ALTER TABLE track_user ADD COLUMN album TEXT;
ALTER TABLE track_user ADD COLUMN original_year INTEGER CHECK (original_year IS NULL OR (original_year BETWEEN 1000 AND 9999));
ALTER TABLE track_user ADD COLUMN record_label TEXT;
''',
  r'''
ALTER TABLE analysis ADD COLUMN energy_raw REAL;
''',
  r'''
ALTER TABLE tracks ADD COLUMN media_kind TEXT NOT NULL DEFAULT 'audio';
ALTER TABLE tracks ADD COLUMN video_codec TEXT;
ALTER TABLE tracks ADD COLUMN width INTEGER;
ALTER TABLE tracks ADD COLUMN height INTEGER;
ALTER TABLE tracks ADD COLUMN frame_rate REAL;
CREATE INDEX idx_tracks_media ON tracks(media_kind);
-- Re-read .mp4 files once so music videos are recognised as video.
UPDATE tracks SET file_mtime = NULL WHERE extension = 'mp4';
''',
  r'''
ALTER TABLE tracks ADD COLUMN removed_at INTEGER;
CREATE TABLE file_ops (
    id INTEGER PRIMARY KEY,
    batch TEXT NOT NULL,
    op TEXT NOT NULL CHECK (op IN ('rename','move','folder_rename','remove')),
    track_id INTEGER REFERENCES tracks(id) ON DELETE SET NULL,
    from_path TEXT NOT NULL,
    to_path TEXT NOT NULL,
    status TEXT NOT NULL CHECK (status IN ('done','undone','purged','failed')),
    error TEXT,
    at INTEGER NOT NULL
);
CREATE INDEX idx_file_ops_batch ON file_ops(batch);
''',
  r'''
CREATE TABLE catalog_checked (
    track_id INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
    checked_at INTEGER NOT NULL
);
''',
  r'''
ALTER TABLE analysis ADD COLUMN beatgrid_json TEXT;
''',
  r'''
CREATE TABLE inbox_imports (
    id INTEGER PRIMARY KEY,
    source_path TEXT NOT NULL,
    source_size INTEGER NOT NULL,
    source_mtime INTEGER NOT NULL,
    entry TEXT NOT NULL DEFAULT '',
    dest_path TEXT,
    status TEXT NOT NULL CHECK (status IN ('imported','skipped','error')),
    message TEXT,
    imported_at INTEGER NOT NULL,
    UNIQUE (source_path, source_size, source_mtime, entry)
);
''',
  // 2.6: the event a track suits (Wedding, Club, Lounge…), for rules
  r'''
ALTER TABLE track_user ADD COLUMN event TEXT;
''',
  // 3.0: the cloud analysis cache (keyed by the audio's SHA-256, so a
  // file seen again, renamed or re-tagged costs no API call) and the Gemini
  // Embedding vectors used for duplicates and "fits this crate".
  r'''
ALTER TABLE tracks ADD COLUMN audio_sha256 TEXT;
CREATE INDEX idx_tracks_audio_sha256 ON tracks(audio_sha256);
CREATE TABLE cloud_analysis_cache (
    audio_sha256 TEXT PRIMARY KEY,
    gemini_model TEXT NOT NULL,
    bpm REAL,
    half_or_double_bpm REAL,
    camelot_key TEXT,
    musical_key TEXT,
    energy INTEGER CHECK (energy IS NULL OR (energy BETWEEN 1 AND 10)),
    primary_genre TEXT,
    subgenre TEXT,
    mood_tags_json TEXT,
    intro_end_sec REAL,
    outro_start_sec REAL,
    cue_points_json TEXT,
    analyzed_at INTEGER NOT NULL
);
CREATE TABLE track_embeddings (
    track_id TEXT PRIMARY KEY,
    audio_sha256 TEXT NOT NULL,
    embedding_model TEXT NOT NULL,
    vector_blob BLOB NOT NULL,
    updated_at INTEGER NOT NULL
);
CREATE INDEX idx_track_embeddings_sha ON track_embeddings(audio_sha256);
''',
  // 3.1: the online answers by artist and title (re-runs, copies and
  // resumed runs ask no service again), and playlist links turned into crates.
  r'''
CREATE TABLE metadata_lookup_cache (
    lookup_key TEXT PRIMARY KEY,
    providers TEXT NOT NULL,
    candidates_json TEXT NOT NULL,
    fetched_at INTEGER NOT NULL
);
CREATE TABLE playlist_links (
    id INTEGER PRIMARY KEY,
    url TEXT NOT NULL UNIQUE,
    source TEXT NOT NULL,
    name TEXT,
    crate_id INTEGER,
    serato_crate TEXT,
    lines_json TEXT NOT NULL DEFAULT '[]',
    matched INTEGER NOT NULL DEFAULT 0,
    missing INTEGER NOT NULL DEFAULT 0,
    auto_refresh INTEGER NOT NULL DEFAULT 1,
    synced_at INTEGER,
    added_at INTEGER NOT NULL
);
''',
  // 3.1: which tracks were checked for cover art, so each file is read once,
  // and the fake-bitrate (transcode) check's findings.
  r'''
CREATE TABLE cover_art (
    track_id INTEGER PRIMARY KEY,
    status TEXT NOT NULL,
    detail TEXT,
    checked_at INTEGER NOT NULL
);
CREATE TABLE transcode_check (
    track_id INTEGER PRIMARY KEY,
    file_size INTEGER NOT NULL,
    verdict TEXT NOT NULL,
    confidence INTEGER,
    band_ratio_db REAL,
    cutoff_khz REAL,
    checked_at INTEGER NOT NULL
);
''',
  // 4.0: tracks checked by the services used until 3.1 have not been seen by
  // the new tag sources yet.
  r'''
DELETE FROM catalog_checked;
''',
  // 4.0: what the file tools did (each run is a batch of steps, undoable),
  // and the Serato links that must follow files that moved.
  r'''
CREATE TABLE tool_batches (
    id INTEGER PRIMARY KEY,
    tool TEXT NOT NULL,
    title TEXT NOT NULL,
    at INTEGER NOT NULL,
    undone_at INTEGER
);
CREATE TABLE tool_ops (
    id INTEGER PRIMARY KEY,
    batch_id INTEGER NOT NULL REFERENCES tool_batches(id) ON DELETE CASCADE,
    op TEXT NOT NULL CHECK (op IN ('copy','create','move','trash','tags')),
    track_id INTEGER REFERENCES tracks(id) ON DELETE SET NULL,
    from_path TEXT NOT NULL,
    to_path TEXT NOT NULL,
    status TEXT NOT NULL CHECK (status IN ('pending','done','failed','undone','purged')),
    error TEXT,
    detail_json TEXT,
    at INTEGER NOT NULL
);
CREATE INDEX idx_tool_ops_batch ON tool_ops(batch_id);
CREATE INDEX idx_tool_ops_status ON tool_ops(status);
CREATE TABLE serato_relinks (
    id INTEGER PRIMARY KEY,
    op_id INTEGER REFERENCES tool_ops(id) ON DELETE CASCADE,
    kind TEXT NOT NULL CHECK (kind IN ('move','replace','restore')),
    from_path TEXT NOT NULL,
    to_path TEXT NOT NULL,
    detail_json TEXT,
    done_at INTEGER
);
CREATE INDEX idx_serato_relinks_op ON serato_relinks(op_id);
''',
];
