//! Multi-source matching end to end: this computer's analysis plus the online
//! sources become one outcome per field; disagreements are flagged; without a
//! connection the online check is queued and runs once reconnected.
mod common;
use common::*;
use dj_core::online::{AcoustidMatch, CatalogMatch, MbRecording, MemorySecrets, Online, ReleaseItem, Secrets, SimilarItem};
use dj_core::App;
use serde_json::{json, Value};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

/// No route to the internet at all (the quick check fails).
static NO_ROUTE: AtomicBool = AtomicBool::new(false);
/// The quick check passes but every request fails (a flaky connection).
static REQUESTS_FAIL: AtomicBool = AtomicBool::new(false);
static ASKED: AtomicUsize = AtomicUsize::new(0);
static LOCK: Mutex<()> = Mutex::new(());

struct FakeOnline;
impl FakeOnline {
    fn gate(&self) -> Result<(), String> {
        ASKED.fetch_add(1, Ordering::SeqCst);
        if NO_ROUTE.load(Ordering::SeqCst) || REQUESTS_FAIL.load(Ordering::SeqCst) {
            return Err("network error: dns lookup failed".into());
        }
        Ok(())
    }
}
fn hit(source: &str, artist: &str, title: &str) -> CatalogMatch {
    CatalogMatch { source: source.into(), title: title.into(), artist: artist.into(), ..Default::default() }
}
impl Online for FakeOnline {
    fn reachable(&self) -> bool {
        !NO_ROUTE.load(Ordering::SeqCst)
    }
    fn catalog_lookup(&self, artist: &str, title: &str) -> Result<Vec<CatalogMatch>, String> {
        self.gate()?;
        Ok(vec![CatalogMatch {
            album: Some("Coastline".into()),
            genres: vec!["Amapiano".into()],
            bpm: Some(122.0),
            release_date: Some("2014-03-04".into()),
            ..hit("Deezer", artist, title)
        }])
    }
    fn spotify_lookup(&self, _c: &str, artist: &str, title: &str) -> Result<Vec<CatalogMatch>, String> {
        self.gate()?;
        Ok(vec![CatalogMatch {
            album: Some("Coastline".into()),
            genres: vec!["Gqom".into()],
            release_date: Some("2014".into()),
            key: Some("Dm".into()),
            ..hit("Spotify", artist, title)
        }])
    }
    fn getsongbpm_lookup(&self, _k: &str, artist: &str, title: &str) -> Result<Vec<CatalogMatch>, String> {
        self.gate()?;
        Ok(vec![CatalogMatch { bpm: Some(122.0), key: Some("Dm".into()), ..hit("GetSongBPM", artist, title) }])
    }
    fn musicbrainz_recordings(&self, _a: &str, _t: &str) -> Result<Vec<MbRecording>, String> {
        Ok(vec![])
    }
    fn musicbrainz_artist_releases(&self, _a: &str) -> Result<Vec<ReleaseItem>, String> {
        Ok(vec![])
    }
    fn acoustid_lookup(&self, _k: &str, _d: u32, _f: &str) -> Result<Vec<AcoustidMatch>, String> {
        Ok(vec![])
    }
    fn lastfm_similar_artists(&self, _k: &str, _a: &str) -> Result<Vec<SimilarItem>, String> {
        Ok(vec![])
    }
    fn lastfm_similar_tracks(&self, _k: &str, _a: &str, _t: &str) -> Result<Vec<SimilarItem>, String> {
        Ok(vec![])
    }
}

struct Setup {
    _env: Env,
    app: App,
    db: std::path::PathBuf,
    id: i64,
}

/// One fixture track with no genre/album/BPM/key, analysed here at 122 BPM in 7A (D minor).
fn setup() -> Setup {
    let env = env();
    {
        let app = env.app();
        add_and_scan(&app, &env.music);
    }
    let secrets = MemorySecrets::default();
    secrets.set("spotify", "id:secret").unwrap();
    secrets.set("getsongbpm", "gsb").unwrap();
    let app = App::open_with(&env.db(), Arc::new(FakeOnline), Arc::new(secrets)).unwrap();
    for s in ["catalogs", "spotify", "getsongbpm"] {
        call(&app, "set_service", json!({"service": s, "enabled": true}));
    }
    let c = rusqlite::Connection::open(env.db()).unwrap();
    let id: i64 = c
        .query_row("SELECT id FROM tracks WHERE artist IS NOT NULL AND title IS NOT NULL AND presence='present' AND read_status='ok' ORDER BY id LIMIT 1", [], |r| r.get(0))
        .unwrap();
    c.execute("UPDATE tracks SET genre=NULL, album=NULL, bpm_tag=NULL, key_tag=NULL, year=NULL WHERE id=?1", [id]).unwrap();
    c.execute("DELETE FROM track_user WHERE track_id=?1", [id]).unwrap();
    c.execute(
        "INSERT OR REPLACE INTO analysis(track_id, method, version, analysed_at, status, bpm, camelot, musical_key) VALUES (?1,'test',1,0,'ok',121.97,'7A','Dm')",
        [id],
    )
    .unwrap();
    let db = env.db();
    Setup { _env: env, app, db, id }
}

fn q(db: &std::path::Path, sql: &str, id: i64) -> i64 {
    rusqlite::Connection::open(db).unwrap().query_row(sql, [id], |r| r.get(0)).unwrap()
}

fn run_online(s: &Setup) -> dj_core::consensus::ConsensusResult {
    let conn = Mutex::new(dj_core::db::open(&s.db).unwrap());
    let secrets = MemorySecrets::default();
    secrets.set("spotify", "id:secret").unwrap();
    secrets.set("getsongbpm", "gsb").unwrap();
    let ctl = dj_core::scanner::ScanControl::default();
    dj_core::consensus::analyse_online(&conn, &FakeOnline, &secrets, &[s.id], &Default::default(), false, &ctl, &|_, _| {}).unwrap()
}

fn wait_online(app: &App) -> Value {
    for _ in 0..600 {
        let st = call(app, "job_status", json!({"kind": "online"}));
        if st["state"] != "running" {
            return st;
        }
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
    panic!("online job did not finish");
}

fn pending(app: &App, id: i64) -> Vec<Value> {
    call(app, "suggestions", json!({"status": "pending", "track_id": id})).as_array().unwrap().clone()
}

#[test]
fn offline_keeps_local_results_queues_and_checks_on_reconnect() {
    let _l = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let s = setup();

    // offline: nothing asked, local BPM/key kept as results, track queued
    NO_ROUTE.store(true, Ordering::SeqCst);
    ASKED.store(0, Ordering::SeqCst);
    let r = run_online(&s);
    assert!(r.offline);
    assert_eq!(r.queued, 1);
    assert_eq!(ASKED.load(Ordering::SeqCst), 0, "no request is made without a connection");
    let outs = call(&s.app, "track_outcomes", json!({"id": s.id}));
    let bpm = outs.as_array().unwrap().iter().find(|o| o["field"] == "bpm").unwrap();
    assert_eq!(bpm["status"], "local_only");
    assert_eq!(bpm["value"], "122");
    assert!(pending(&s.app, s.id).is_empty(), "local-only results don't become suggestions");
    assert_eq!(q(&s.db, "SELECT COUNT(*) FROM catalog_checked WHERE track_id=?1", s.id), 0, "not marked as checked");
    assert_eq!(call(&s.app, "online_queue_status", json!({}))["queued"], 1);

    // still offline: the retry does nothing
    let r = call(&s.app, "online_queue_retry", json!({}));
    assert_eq!(r["started"], false);
    assert_eq!(r["reason"], "offline");

    // back online: the queued check runs and combines everything
    NO_ROUTE.store(false, Ordering::SeqCst);
    let r = call(&s.app, "online_queue_retry", json!({}));
    assert_eq!(r["started"], true);
    let st = wait_online(&s.app);
    assert_eq!(st["state"], "completed", "{st}");
    assert_eq!(call(&s.app, "online_queue_status", json!({}))["queued"], 0);
    assert_eq!(q(&s.db, "SELECT COUNT(*) FROM catalog_checked WHERE track_id=?1", s.id), 1);

    let p = pending(&s.app, s.id);
    let get = |f: &str| p.iter().find(|x| x["field"] == f).cloned();
    // BPM: this computer's 121.97 and Deezer's 122 agree, so the slower
    // GetSongBPM isn't asked
    let bpm = get("bpm").expect("bpm suggestion");
    assert_eq!(bpm["suggested_value"], "122");
    assert_eq!(bpm["source"], "This computer + Deezer");
    assert!(bpm["confidence"].as_f64().unwrap() >= 0.85);
    // key: three spellings of D minor
    assert_eq!(get("key").expect("key suggestion")["suggested_value"], "7A");
    // album: two online sources
    let album = get("album").expect("album suggestion");
    assert_eq!(album["suggested_value"], "Coastline");
    assert_eq!(album["source"], "Deezer + Spotify");
    assert!(album["evidence"].as_str().unwrap().contains("2 of 2 sources agree"));
    // genre: Amapiano vs Gqom is flagged, not forced
    assert!(get("genre").is_none());
    let conflicts = call(&s.app, "outcome_conflicts", json!({}));
    let g = conflicts.as_array().unwrap().iter().find(|o| o["track_id"] == s.id && o["field"] == "genre").expect("genre flagged");
    assert_eq!(g["candidates"].as_array().unwrap().len(), 2);
    // nothing was applied without review
    assert_eq!(q(&s.db, "SELECT COUNT(*) FROM suggestions WHERE track_id=?1 AND status='accepted'", s.id), 0);
}

#[test]
fn connection_dropping_mid_run_queues_instead_of_marking_checked() {
    let _l = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let s = setup();
    REQUESTS_FAIL.store(true, Ordering::SeqCst);
    let r = run_online(&s);
    REQUESTS_FAIL.store(false, Ordering::SeqCst);
    assert!(r.offline);
    assert_eq!(r.queued, 1);
    assert_eq!(r.no_match, 0, "a lost connection is not 'not found online'");
    assert_eq!(q(&s.db, "SELECT COUNT(*) FROM online_queue WHERE track_id=?1", s.id), 1);
    assert_eq!(q(&s.db, "SELECT COUNT(*) FROM catalog_checked WHERE track_id=?1", s.id), 0);
    // the next run with a connection clears it
    let r = run_online(&s);
    assert!(!r.offline);
    assert_eq!(q(&s.db, "SELECT COUNT(*) FROM online_queue WHERE track_id=?1", s.id), 0);
}

#[test]
fn choosing_a_value_settles_a_disagreement_and_can_be_undone() {
    let _l = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let s = setup();
    run_online(&s);
    let r = call(&s.app, "outcome_choose", json!({"track_id": s.id, "field": "genre", "value": "Gqom"}));
    let sid = r["suggestion_id"].as_i64().unwrap();
    assert!(sid > 0);
    let d = call(&s.app, "track_detail", json!({"id": s.id}));
    assert!(d.to_string().contains("Gqom"));
    let acc = call(&s.app, "suggestions", json!({"status": "accepted", "track_id": s.id}));
    let a = acc.as_array().unwrap().iter().find(|x| x["id"] == sid).unwrap();
    assert_eq!(a["source"], "Your choice (Spotify)");
    let left = call(&s.app, "outcome_conflicts", json!({}));
    assert!(!left.as_array().unwrap().iter().any(|o| o["track_id"] == s.id && o["field"] == "genre"));
    // undo puts the empty genre back
    call(&s.app, "suggestion_undo", json!({"id": sid}));
    let genre: Option<String> = rusqlite::Connection::open(&s.db)
        .unwrap()
        .query_row("SELECT COALESCE(u.genre, t.genre) FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id WHERE t.id=?1", [s.id], |r| r.get(0))
        .unwrap();
    assert_eq!(genre, None);
    // "keep as is" just hides the flag
    run_online(&s);
    call(&s.app, "outcome_dismiss", json!({"track_id": s.id, "field": "genre"}));
    let left = call(&s.app, "outcome_conflicts", json!({}));
    assert!(!left.as_array().unwrap().iter().any(|o| o["track_id"] == s.id && o["field"] == "genre"));
}

#[test]
fn agreed_results_apply_by_themselves_only_when_the_dj_allows_it() {
    let _l = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let s = setup();
    call(&s.app, "set_setting", json!({"key": "online_auto_apply", "value": true}));
    assert_eq!(call(&s.app, "get_settings", json!({}))["online_auto_apply"], true);
    run_online(&s);
    let acc = call(&s.app, "suggestions", json!({"status": "accepted", "track_id": s.id}));
    let fields: Vec<&str> = acc.as_array().unwrap().iter().map(|x| x["field"].as_str().unwrap()).collect();
    assert!(fields.contains(&"bpm"), "{fields:?}");
    assert!(fields.contains(&"album"), "{fields:?}");
    assert!(!fields.contains(&"genre"), "a disagreement is never applied");
}
