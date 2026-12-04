//! The one Analyse button, as in 2.x (`analyse_job.dart`), and what runs by
//! itself after new music is scanned. In order:
//!
//! 1. **Names**: tracks with no artist or title get them from the file name.
//! 2. **Serato**: BPM and key from Serato DJ's own database (no audio read).
//! 3. **This computer**: a 1–10 energy score (switchable), and BPM/key for
//!    tracks Serato hasn't analysed, alongside steps 4–5.
//! 4. **Online analysers**: only tracks still missing something. Their
//!    answers and this computer's BPM/key are combined into one outcome per
//!    field (combine.rs): agreed values wait for review under Changes,
//!    disagreements are flagged, and without a connection the online check is
//!    queued and runs once the computer is back online.
//! 5. **Write**: every change goes into the music files and then Serato's
//!    library.
//!
//! Everything it changes is listed under Analysis → Changes and can be undone.
use crate::db::{self, now_ms};
use crate::error::Result;
use crate::jobs::{self, Progress};
use crate::online::{Online, Secrets};
use crate::scanner::ScanControl;
use crate::serato_crates::SeratoLib;
use crate::{consensus, file_sync, suggest};
use rusqlite::{params, Connection};
use serde_json::{json, Value};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

pub const SCOPES: &[(&str, &str)] = &[
    ("new", "New and incomplete tracks"),
    ("all", "Every track (check all again)"),
    ("ids", "The tracks you chose"),
];

const PRESENT: &str = "t.presence='present' AND t.read_status='ok' AND t.media_kind IS NOT 'video'";

fn ids_where(conn: &Connection, w: &str) -> Result<Vec<i64>> {
    let mut st = conn.prepare(&format!(
        "SELECT t.id FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id WHERE {PRESENT} AND t.removed_at IS NULL AND ({w}) ORDER BY t.id"
    ))?;
    let v = st.query_map([], |r| r.get(0))?.collect::<std::result::Result<_, _>>()?;
    Ok(v)
}

/// The tracks a run covers.
pub fn scope_ids(conn: &Connection, scope: &str, chosen: Option<&[i64]>) -> Result<Vec<i64>> {
    match scope {
        "ids" => Ok(ids_where(conn, "1")?.into_iter().filter(|i| chosen.map(|c| c.contains(i)).unwrap_or(false)).collect()),
        "all" => ids_where(conn, "1"),
        _ => ids_where(
            conn,
            "t.id NOT IN (SELECT track_id FROM catalog_checked) OR t.id NOT IN (SELECT track_id FROM analysis) OR \
             COALESCE(u.title, t.title) IS NULL OR COALESCE(u.artist, t.artist) IS NULL OR \
             COALESCE(u.genre, t.genre) IS NULL OR COALESCE(u.year, t.year) IS NULL OR \
             COALESCE(u.bpm, t.bpm_tag) IS NULL OR COALESCE(u.musical_key, t.key_tag) IS NULL",
        ),
    }
}

/// Fills empty artist and title fields from file names. Returns how many.
pub fn fill_from_names(conn: &Connection, ids: &[i64]) -> Result<usize> {
    suggest::generate_local(conn)?;
    if ids.is_empty() {
        return Ok(0);
    }
    let want: std::collections::HashSet<i64> = ids.iter().copied().collect();
    let rows: Vec<(i64, i64)> = conn
        .prepare(
            "SELECT id, track_id FROM suggestions WHERE status='pending' AND field IN ('artist','title') AND current_value IS NULL \
             AND source IN ('File name','Folder name') ORDER BY confidence DESC",
        )?
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<std::result::Result<_, _>>()?;
    let mut n = 0;
    for (sid, tid) in rows {
        if !want.contains(&tid) {
            continue;
        }
        let still: bool = conn.query_row("SELECT status='pending' FROM suggestions WHERE id=?1", [sid], |r| r.get(0)).unwrap_or(false);
        if still && suggest::accept_by(conn, sid, None, "auto").is_ok() {
            n += 1;
        }
    }
    Ok(n)
}

/// Tracks the online analysers still need to see: on "new" runs, tracks
/// whose genre, year, album and label are all filled and tracks checked in
/// the last 90 days are skipped.
pub fn online_scope(conn: &Connection, scope: &str, ids: &[i64]) -> Result<Vec<i64>> {
    if scope != "new" || ids.is_empty() {
        return Ok(ids.to_vec());
    }
    let since = now_ms() - 90 * 24 * 3600 * 1000;
    let want: std::collections::HashSet<i64> = ids.iter().copied().collect();
    let v: Vec<i64> = conn
        .prepare(
            "SELECT t.id FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id \
             WHERE t.id NOT IN (SELECT track_id FROM catalog_checked WHERE checked_at>?1) \
             AND (NULLIF(TRIM(COALESCE(u.genre, t.genre)), '') IS NULL OR COALESCE(u.year, t.year) IS NULL \
             OR NULLIF(TRIM(COALESCE(u.album, t.album)), '') IS NULL OR NULLIF(TRIM(COALESCE(u.record_label, t.label)), '') IS NULL \
             OR COALESCE(u.bpm, t.bpm_tag) IS NULL OR NULLIF(TRIM(COALESCE(u.musical_key, t.key_tag)), '') IS NULL \
             OR t.id IN (SELECT track_id FROM online_queue)) ORDER BY t.id",
        )?
        .query_map([since], |r| r.get(0))?
        .collect::<std::result::Result<_, _>>()?;
    Ok(v.into_iter().filter(|i| want.contains(i)).collect())
}

/// Reads Serato's own BPM and key (database V2, then the file's Serato
/// beatgrid, then its BPM/key tags) into the catalogue as automatic changes
/// from "Serato". Returns (tracks updated, tracks Serato hasn't analysed).
pub fn sync_serato_analysis(conn: &Connection, serato_dirs: &[PathBuf], ids: Option<&[i64]>) -> Result<(usize, usize)> {
    let mut dbv = std::collections::HashMap::new();
    for d in serato_dirs {
        dbv.extend(SeratoLib::new(d, None).database_values());
    }
    let filter = match ids {
        Some(i) if i.is_empty() => " AND t.id IN (0)".to_string(),
        Some(i) => format!(" AND t.id IN ({})", i.iter().map(|x| x.to_string()).collect::<Vec<_>>().join(",")),
        None => String::new(),
    };
    let rows: Vec<(i64, String, String, Option<f64>, Option<String>, Option<f64>, Option<String>)> = conn
        .prepare(&format!(
            "SELECT t.id, t.path, t.path_key, t.bpm_tag, t.key_tag, COALESCE(u.bpm, t.bpm_tag), keynorm(COALESCE(u.musical_key, t.key_tag)) \
             FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id WHERE t.presence='present' AND t.media_kind IS NOT 'video'{filter}"
        ))?
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?, r.get(5)?, r.get(6)?)))?
        .collect::<std::result::Result<_, _>>()?;
    let (mut updated, mut unanalysed) = (0, 0);
    for (id, path, pkey, bpm_tag, key_tag, cur_bpm, cur_key) in rows {
        let mut v = dbv.get(&pkey).cloned();
        let mut src = "Serato library";
        if v.as_ref().map(|x| x.0.is_none() || x.1.is_none()).unwrap_or(true) {
            let mut bpm = v.as_ref().and_then(|x| x.0);
            let mut key = v.as_ref().and_then(|x| x.1.clone());
            if bpm.is_none() && (cur_bpm.is_none() || cur_key.is_none()) {
                bpm = crate::serato_lib::read_markers(Path::new(&path)).grid_bpm.map(|b| b as f64).filter(|b| *b > 0.0);
            }
            bpm = bpm.or(bpm_tag);
            key = key.or_else(|| key_tag.as_deref().and_then(crate::analysis::normalize_key));
            if v.is_none() {
                src = "Serato tags";
            }
            v = if bpm.is_none() && key.is_none() { None } else { Some((bpm, key)) };
        }
        let Some((bpm, key)) = v else {
            unanalysed += 1;
            continue;
        };
        let mut changed = false;
        let mut apply = |field: &str, current: Option<String>, value: String| -> Result<()> {
            suggest::insert(conn, id, field, current.as_deref(), &value, "Serato", &format!("From {src}: Serato DJ analysed this track as {value}."), 1.0)?;
            let sid: Option<i64> = conn
                .query_row(
                    "SELECT id FROM suggestions WHERE track_id=?1 AND field=?2 AND suggested_value=?3 AND source='Serato' AND status='pending'",
                    params![id, field, value],
                    |r| r.get(0),
                )
                .ok();
            if let Some(sid) = sid {
                suggest::accept_by(conn, sid, None, "auto")?;
                changed = true;
            }
            Ok(())
        };
        if let Some(b) = bpm {
            let b = (b * 100.0).round() / 100.0;
            if cur_bpm.map(|c| (c - b).abs() > 0.05).unwrap_or(true) {
                apply("bpm", cur_bpm.map(file_sync::num_text), file_sync::num_text(b))?;
            }
        }
        if let Some(k) = key {
            if cur_key.as_deref() != Some(k.as_str()) {
                apply("key", cur_key.clone(), k)?;
            }
        }
        if changed {
            updated += 1;
        }
    }
    Ok((updated, unanalysed))
}

pub struct Plan {
    pub db_path: PathBuf,
    pub data_dir: PathBuf,
    pub scope: String,
    pub ids: Option<Vec<i64>>,
    pub serato_dirs: Vec<PathBuf>,
    pub energy: bool,
}

/// The whole Analyse run as one background job.
pub fn run(plan: &Plan, online: &dyn Online, secrets: &dyn Secrets, ctl: &ScanControl, p: &Progress) -> Result<()> {
    let started = std::time::Instant::now();
    let conn = db::open(&plan.db_path)?;
    let mut steps: Vec<String> = vec![];
    let ids = scope_ids(&conn, &plan.scope, plan.ids.as_deref())?;
    if ids.is_empty() {
        let m = "Nothing to do: every track is analysed and tagged.";
        jobs::message(p, m);
        jobs::lock(p).result = Some(json!({"summary": m}));
        return Ok(());
    }

    // 1. names
    jobs::message(p, "Reading artist and title from file names…");
    let named = fill_from_names(&conn, &ids)?;
    if named > 0 {
        steps.push(format!("{named} field(s) filled from file names"));
    }

    // 2. Serato
    if jobs::wait_or_cancelled(ctl) {
        return Ok(());
    }
    jobs::message(p, "Reading Serato's BPM and key…");
    let (from_serato, not_in) = sync_serato_analysis(&conn, &plan.serato_dirs, Some(&ids))?;
    steps.push(format!(
        "Serato BPM/key for {from_serato} track(s){}",
        if not_in > 0 { format!(" ({not_in} not analysed in Serato yet)") } else { String::new() }
    ));

    // what each part will do
    let id_list = ids.iter().map(|x| x.to_string()).collect::<Vec<_>>().join(",");
    let no_bpm_key = ids_where(&conn, &format!("t.id IN ({id_list}) AND (COALESCE(u.bpm, t.bpm_tag) IS NULL OR COALESCE(u.musical_key, t.key_tag) IS NULL)"))?;
    let audio_only: Vec<i64> = if plan.energy { ids.clone() } else { no_bpm_key.clone() };
    let audio_todo = if no_bpm_key.is_empty() && !plan.energy {
        vec![]
    } else {
        crate::analysis_store::pending_ids(&conn, Some(&audio_only), false)?
    };
    let online_ids = online_scope(&conn, &plan.scope, &ids)?;
    let voters = consensus::active_analysers(&conn, secrets, false)?;
    let online_total = if voters.is_empty() { 0 } else { online_ids.len() };
    jobs::set_total(p, (audio_todo.len() + online_total) as u64);

    // 3. this computer, alongside the online part
    let audio_p: Progress = Arc::new(Mutex::new(Default::default()));
    let online_done = Arc::new(Mutex::new((0u64, 0u64, String::new())));
    let audio_ids: Vec<i64> = audio_todo.iter().map(|x| x.0).collect();
    let show = {
        let (p, ap, od, energy, an, on) = (p.clone(), audio_p.clone(), online_done.clone(), plan.energy, audio_todo.len(), online_total);
        move || {
            let a = jobs::lock(&ap).clone();
            let (od_n, od_err, note) = jobs::lock(&od).clone();
            let mut parts = vec![];
            if on > 0 {
                parts.push(format!("online {od_n} of {on}"));
            }
            if an > 0 {
                parts.push(format!("{} {} of {an}", if energy { "energy" } else { "BPM/key" }, a.done));
            }
            let mut s = jobs::lock(&p);
            s.done = od_n + a.done;
            s.errors = od_err + a.errors;
            let now = if od_n < on as u64 { note } else { "measuring the audio on this computer".into() };
            s.message = Some([parts.join(" · "), now].into_iter().filter(|x| !x.is_empty()).collect::<Vec<_>>().join(" — "));
        }
    };
    let watcher_stop = std::sync::atomic::AtomicBool::new(false);
    struct Stop<'a>(&'a std::sync::atomic::AtomicBool);
    impl Drop for Stop<'_> {
        fn drop(&mut self) {
            self.0.store(true, std::sync::atomic::Ordering::Relaxed);
        }
    }
    let res = std::thread::scope(|sc| -> Result<()> {
        let _stop = Stop(&watcher_stop);
        let audio_h = (!audio_todo.is_empty()).then(|| {
            let (db, ap, ids) = (plan.db_path.clone(), audio_p.clone(), audio_ids.clone());
            sc.spawn(move || crate::analysis_store::run_job(&db, Some(ids), false, ctl, &ap))
        });
        sc.spawn(|| {
            while !watcher_stop.load(std::sync::atomic::Ordering::Relaxed) {
                show();
                std::thread::sleep(std::time::Duration::from_millis(300));
            }
        });

        // 4. online analysers, majority wins
        if voters.is_empty() {
            steps.push("no online analysers are switched on".into());
        } else if online_ids.is_empty() {
            steps.push("online: every track is already complete or checked".into());
        } else if !jobs::wait_or_cancelled(ctl) {
            let shared = Mutex::new(db::open(&plan.db_path)?);
            let od = online_done.clone();
            let tick = move |ok: bool, msg: &str| {
                let mut g = jobs::lock(&od);
                g.0 += 1;
                if !ok {
                    g.1 += 1;
                }
                if !msg.is_empty() {
                    g.2 = msg.to_string();
                }
            };
            let r = consensus::analyse_online(&shared, online, secrets, &online_ids, &Default::default(), plan.scope != "all", ctl, &tick)?;
            if r.offline && r.queued == r.tracks {
                steps.push(format!("offline: kept this computer's results and queued {} online check(s) for when you're connected", r.queued));
            } else {
                steps.push(format!(
                    "{} online analyser(s) checked {} track(s): {} change(s) on {} track(s) wait for your review{}{}{}{}",
                    voters.len(),
                    r.tracks - r.queued,
                    r.fields,
                    r.changed,
                    if r.conflicts > 0 { format!("; {} field(s) where the sources disagree", r.conflicts) } else { String::new() },
                    if r.no_match > 0 { format!(" ({} not found online)", r.no_match) } else { String::new() },
                    if r.album_hits > 0 { format!("; {} answered from their album", r.album_hits) } else { String::new() },
                    if r.queued > 0 { format!("; {} queued until you're connected", r.queued) } else { String::new() },
                ));
            }
            if !r.errors.is_empty() {
                steps.push(format!("problems: {}", r.errors.iter().take(3).cloned().collect::<Vec<_>>().join("; ")));
            }
        }
        let skipped = ids.len() - online_ids.len();
        if skipped > 0 && !voters.is_empty() {
            steps.push(format!("{skipped} complete or recently checked track(s) skipped"));
        }

        // 5. the tags into the files now, without waiting for the audio part
        let (mut written, mut failed) = (0, 0);
        let mut flush = |conn: &Connection| -> Result<()> {
            if !file_sync::on(conn)? || file_sync::queued(conn)? == 0 {
                return Ok(());
            }
            let (w, _, f) = file_sync::flush(conn, &plan.data_dir, Some(ctl), None)?;
            written += w;
            failed += f;
            Ok(())
        };
        jobs::lock(&online_done).2 = "writing the changes into your music files".into();
        flush(&conn)?;

        // the audio part, then its energy into the Grouping tag
        if let Some(h) = audio_h {
            h.join().unwrap_or_else(|_| Err(crate::Error::Invalid("audio analysis failed".into())))?;
            let a = jobs::lock(&audio_p).clone();
            if a.done > 0 {
                steps.push(format!("{} for {} track(s) on this computer", if plan.energy { "energy" } else { "BPM/key" }, a.done - a.errors));
                if file_sync::on(&conn)? {
                    file_sync::enqueue(&conn, &audio_ids, &["energy"])?;
                    flush(&conn)?;
                }
            }
        }
        watcher_stop.store(true, std::sync::atomic::Ordering::Relaxed);
        if written > 0 || failed > 0 {
            steps.push(format!("wrote {written} file(s){}", if failed > 0 { format!(" ({failed} could not be written)") } else { String::new() }));
        }
        if file_sync::serato_queued(&conn)? > 0 {
            jobs::message(p, "Updating Serato's library…");
            let (st, sf, note) = file_sync::flush_serato(&conn, &plan.serato_dirs, &plan.data_dir.join("serato_backups"))?;
            if let Some(n) = note {
                steps.push(format!("Serato's library waits until Serato DJ is closed ({n})"));
            } else if st > 0 {
                steps.push(format!("updated {sf} field(s) of {st} track(s) in Serato"));
            }
        }
        let secs = started.elapsed().as_secs();
        let took = if secs < 90 { format!("{secs} s") } else { format!("{} min", (secs as f64 / 60.0).round()) };
        let summary = format!("Analysed {} track(s) in {took}: {}.", ids.len(), steps.join("; "));
        let report = json!({
            "finished_at": now_ms(), "tracks": ids.len(), "online_tracks": online_ids.len(), "seconds": secs,
            "summary": summary, "files_written": written, "files_failed": failed,
        });
        db::set_setting(&conn, "analyse_report", &report.to_string())?;
        show();
        let mut s = jobs::lock(p);
        s.message = Some(summary);
        s.result = Some(report);
        Ok(())
    });
    res
}

/// The last run's report, if any.
pub fn last_report(conn: &Connection) -> Result<Option<Value>> {
    Ok(db::get_setting(conn, "analyse_report")?.and_then(|r| serde_json::from_str(&r).ok()))
}
