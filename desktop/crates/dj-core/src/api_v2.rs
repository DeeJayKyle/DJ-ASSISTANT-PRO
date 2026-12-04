//! Commands that make the app behave like 2.x: Serato crates changed in
//! place (with backups), crate templates written into Serato, the one
//! Analyse button with majority voting, write-through to the music files,
//! strict undo of changes, removing songs, and the 2.x settings.
use crate::api::{arg, lock, App};
use crate::db;
use crate::error::{invalid, Error, Result};
use crate::serato_crates::{self, Backups, SeratoLib};
use crate::{analyse, file_sync, jobs, removal, serato_tree, suggest};
use serde_json::{json, Value};
use std::path::{Path, PathBuf};

/// Every limit the DJ can set (2.x `limits.dart`); missing means no limit.
pub const LIMITS: &[(&str, &str, &str, &str)] = &[
    ("analysis_minutes", "Analysis: minutes read per track", "Energy is worked out from this much of each track. Without a limit the whole file is read (slower for long mixes).", "minutes"),
    ("suggestions_shown", "Changes: items shown", "Changes listed at once on the Changes page.", "items"),
    ("list_rows", "Long lists: rows before \"Show all\"", "Logs, histories, previews and reports show this many rows, then a Show all button. Without a limit everything is shown at once.", "rows"),
];

const FLAGS: &[&str] = &[
    "privacy_acknowledged",
    "sync_to_files",
    "write_backups",
    "auto_update",
    "auto_install_update",
    "premium_ui",
    "auto_prep",
    "energy_analysis",
    "energy_to_comment",
    "watch_enabled",
    "online_auto_apply",
];

fn home() -> Option<PathBuf> {
    std::env::var_os("USERPROFILE").or_else(|| std::env::var_os("HOME")).map(PathBuf::from)
}

fn flag(conn: &rusqlite::Connection, k: &str, def: bool) -> Result<bool> {
    Ok(db::get_setting(conn, k)?.map(|v| v == "1").unwrap_or(def))
}

impl App {
    /// The `_Serato_` folders used: the one chosen in Settings, else every
    /// one found on this computer.
    pub fn serato_dirs(&self) -> Vec<PathBuf> {
        let chosen = db::get_setting(&lock(&self.conn), "serato_dir").ok().flatten().unwrap_or_default();
        if !chosen.is_empty() && Path::new(&chosen).is_dir() {
            return vec![PathBuf::from(chosen)];
        }
        SeratoLib::find(home().as_deref())
    }

    fn backups(&self) -> Backups {
        Backups::new(self.data_dir().join("serato_backups"))
    }

    fn serato_lib(&self, dir: Option<String>) -> Result<SeratoLib> {
        let d = match dir.filter(|d| !d.is_empty()) {
            Some(d) => PathBuf::from(d),
            None => self
                .serato_dirs()
                .into_iter()
                .next()
                .ok_or_else(|| Error::Invalid("No _Serato_ folder found. Choose it under Settings.".into()))?,
        };
        Ok(SeratoLib::new(d, Some(self.backups())))
    }

    /// Starts the Analyse job (also run by itself after scans with
    /// auto-analyse on).
    pub fn start_analyse(&self, scope: &str, ids: Option<Vec<i64>>) -> Result<()> {
        let energy = flag(&lock(&self.conn), "energy_analysis", true)?;
        let plan = analyse::Plan {
            db_path: self.db_path.clone(),
            data_dir: self.data_dir(),
            scope: scope.into(),
            ids,
            serato_dirs: self.serato_dirs(),
            energy,
        };
        let (online, secrets) = (self.online.clone(), self.secrets.clone());
        self.jobs.start("online", false, move |ctl, p| analyse::run(&plan, online.as_ref(), secrets.as_ref(), ctl, p))
    }

    /// Runs the online checks that waited for a connection, if there are any
    /// and the internet can be reached. Called on a timer by the desktop app
    /// and when the UI sees the connection come back.
    pub fn retry_online_queue(&self) -> Result<Value> {
        let ids = {
            let conn = lock(&self.conn);
            let ids = crate::consensus::queued_ids(&conn)?;
            if ids.is_empty() {
                return Ok(json!({"started": false, "queued": 0}));
            }
            if crate::consensus::active_analysers(&conn, self.secrets.as_ref(), false)?.is_empty() {
                return Ok(json!({"started": false, "queued": ids.len(), "reason": "no online sources are switched on"}));
            }
            ids
        };
        if self.jobs.running("online") {
            return Ok(json!({"started": false, "queued": ids.len(), "reason": "busy"}));
        }
        db::set_setting(&lock(&self.conn), "online_queue_last_try", &crate::db::now_ms().to_string())?;
        if !self.online.reachable() {
            return Ok(json!({"started": false, "queued": ids.len(), "reason": "offline"}));
        }
        let (db_path, online, secrets) = (self.db_path.clone(), self.online.clone(), self.secrets.clone());
        let n = ids.len();
        self.jobs.start("online", false, move |ctl, p| {
            jobs::set_total(p, ids.len() as u64);
            jobs::message(p, "Back online: running the checks that waited for a connection…");
            let shared = std::sync::Mutex::new(db::open(&db_path)?);
            let pp = p.clone();
            let tick = move |ok: bool, msg: &str| {
                jobs::tick(&pp, ok);
                if !msg.is_empty() {
                    jobs::message(&pp, msg);
                }
            };
            let r = crate::consensus::analyse_online(&shared, online.as_ref(), secrets.as_ref(), &ids, &Default::default(), false, ctl, &tick)?;
            let summary = format!(
                "Checked {} queued track(s) online: {} change(s) wait for your review{}{}.",
                r.tracks - r.queued,
                r.fields,
                if r.conflicts > 0 { format!(", {} field(s) where the sources disagree", r.conflicts) } else { String::new() },
                if r.queued > 0 { format!(", {} still waiting for a connection", r.queued) } else { String::new() },
            );
            let mut s = jobs::lock(p);
            s.message = Some(summary.clone());
            s.result = Some(json!({"summary": summary, "checked": r.tracks - r.queued, "suggested": r.fields, "conflicts": r.conflicts, "queued": r.queued}));
            Ok(())
        })?;
        Ok(json!({"started": true, "queued": n}))
    }

    /// Writes queued catalogue changes into the files in the background.
    /// No-op when nothing is queued or write-through is off.
    pub fn start_file_sync(&self) -> Result<bool> {
        {
            let conn = lock(&self.conn);
            if !file_sync::on(&conn)? || file_sync::queued(&conn)? == 0 {
                return Ok(false);
            }
        }
        if self.jobs.running("file_sync") || self.jobs.running("online") {
            return Ok(false);
        }
        let (db_path, data_dir, dirs) = (self.db_path.clone(), self.data_dir(), self.serato_dirs());
        self.jobs.start("file_sync", false, move |ctl, p| {
            let conn = db::open(&db_path)?;
            let (w, _s, f) = file_sync::flush(&conn, &data_dir, Some(ctl), Some(p))?;
            let (st, _, note) = file_sync::flush_serato(&conn, &dirs, &data_dir.join("serato_backups"))?;
            let mut msg = format!("Wrote {w} file(s)");
            if f > 0 {
                msg += &format!("; {f} could not be written (see History)");
            }
            if st > 0 {
                msg += &format!("; updated {st} track(s) in Serato");
            }
            if let Some(n) = note {
                msg += &format!("; Serato not updated yet: {n}");
            }
            msg.push('.');
            let mut s = crate::jobs::lock(p);
            s.message = Some(msg);
            s.result = Some(json!({"written": w, "failed": f, "serato": st}));
            Ok(())
        })?;
        Ok(true)
    }

    fn settings_v2(&self) -> Result<Value> {
        let conn = lock(&self.conn);
        let prefs = db::get_setting(&conn, "ui_prefs")?.and_then(|v| serde_json::from_str::<Value>(&v).ok()).filter(|v| v.is_object()).unwrap_or_else(|| json!({}));
        let mut limits = serde_json::Map::new();
        for (k, ..) in LIMITS {
            let v = db::get_setting(&conn, &format!("limit_{k}"))?.and_then(|v| v.parse::<i64>().ok()).filter(|v| *v > 0);
            limits.insert((*k).into(), json!(v));
        }
        Ok(json!({
            "low_bitrate_kbps": db::low_bitrate_threshold(&conn)?,
            "theme": db::get_setting(&conn, "theme")?.unwrap_or_else(|| "dark".into()),
            "privacy_acknowledged": flag(&conn, "privacy_acknowledged", false)?,
            "sync_to_files": flag(&conn, "sync_to_files", true)?,
            "allow_file_changes": flag(&conn, "allow_file_changes", false)?,
            "write_backups": flag(&conn, "write_backups", false)?,
            "watch_enabled": flag(&conn, "watch_enabled", false)?,
            "auto_update": flag(&conn, "auto_update", true)?,
            "auto_install_update": flag(&conn, "auto_install_update", true)?,
            "surface": db::get_setting(&conn, "surface")?.unwrap_or_else(|| "glass".into()),
            "motion": db::get_setting(&conn, "motion")?.unwrap_or_else(|| "full".into()),
            "accent": db::get_setting(&conn, "accent")?.unwrap_or_else(|| "mint".into()),
            "key_notation": db::get_setting(&conn, "key_notation")?.unwrap_or_else(|| "camelot".into()),
            "premium_ui": flag(&conn, "premium_ui", false)?,
            "auto_prep": crate::autoprep::enabled(&conn)?,
            "energy_analysis": flag(&conn, "energy_analysis", true)?,
            "online_auto_apply": flag(&conn, "online_auto_apply", false)?,
            "energy_to_comment": flag(&conn, "energy_to_comment", false)?,
            "serato_dir": db::get_setting(&conn, "serato_dir")?.unwrap_or_default(),
            "folder_crates": db::get_setting(&conn, "folder_crates")?.and_then(|v| serde_json::from_str::<Vec<i64>>(&v).ok()).unwrap_or_default(),
            "ui_prefs": prefs,
            "limits": limits,
        }))
    }

    fn set_setting_v2(&self, key: &str, value: &Value) -> Result<()> {
        let conn = lock(&self.conn);
        let s = value.as_str().unwrap_or("");
        let choice = |ok: &[&str], msg: &str| -> Result<()> {
            if !ok.contains(&s) {
                return invalid(msg);
            }
            db::set_setting(&conn, key, s)
        };
        match key {
            "low_bitrate_kbps" => {
                let v = value.as_f64().filter(|v| v.fract() == 0.0).ok_or_else(|| Error::Invalid("threshold must be a whole number".into()))?;
                if !(8.0..=2000.0).contains(&v) {
                    return invalid("threshold must be between 8 and 2000 kbps");
                }
                db::set_setting(&conn, key, &(v as i64).to_string())?;
            }
            "theme" => choice(&["dark", "light"], "theme must be dark or light")?,
            "surface" => choice(&["glass", "solid"], "unknown surface style")?,
            "motion" => choice(&["full", "reduced"], "unknown motion setting")?,
            "serato_dir" => db::set_setting(&conn, key, s.trim())?,
            "accent" => choice(&["mint", "cyan", "violet", "amber", "rose"], "accent must be mint, cyan, violet, amber or rose")?,
            "key_notation" => choice(&["camelot", "musical"], "key notation must be camelot or musical")?,
            "folder_crates" => {
                let ids: Vec<i64> = serde_json::from_value(value.clone()).map_err(|_| Error::Invalid("folder_crates must be a list of crate ids".into()))?;
                db::set_setting(&conn, key, &serde_json::to_string(&ids)?)?;
            }
            "ui_prefs" => {
                if !value.is_object() {
                    return invalid("ui_prefs must be an object");
                }
                let t = value.to_string();
                if t.len() > 4096 {
                    return invalid("ui_prefs is too large");
                }
                db::set_setting(&conn, key, &t)?;
            }
            k if FLAGS.contains(&k) => db::set_setting(&conn, key, if value.as_bool().unwrap_or(false) { "1" } else { "0" })?,
            k if k.starts_with("limit_") && LIMITS.iter().any(|l| l.0 == &k[6..]) => match value.as_i64() {
                None => db::set_setting(&conn, key, "")?,
                Some(v) if v >= 1 => db::set_setting(&conn, key, &v.to_string())?,
                Some(_) => return invalid("a limit must be at least 1"),
            },
            _ => return invalid("unknown setting"),
        }
        drop(conn);
        if key == "watch_enabled" {
            self.restart_watcher();
        }
        if key == "sync_to_files" && value.as_bool() == Some(true) {
            // earlier edits follow into the files
            file_sync::enqueue_all_edited(&lock(&self.conn))?;
        }
        Ok(())
    }

    /// 2.x commands. Returns None for commands handled elsewhere.
    pub(crate) fn dispatch_v2(&self, cmd: &str, a: &Value) -> Result<Option<Value>> {
        let dir = || arg::<Option<String>>(a, "dir");
        Ok(Some(match cmd {
            // ---------- settings ----------
            "settings_v2" => self.settings_v2()?,
            "set_setting_v2" => {
                self.set_setting_v2(&arg::<String>(a, "key")?, &arg::<Value>(a, "value")?)?;
                json!({"ok": true})
            }
            "limit_defs" => json!(LIMITS.iter().map(|(k, l, h, u)| json!({"key": k, "label": l, "help": h, "unit": u})).collect::<Vec<_>>()),
            "reset_all_settings" => {
                for k in ["spotify", "youtube", "discogs"] {
                    let _ = self.secrets.delete(k);
                }
                lock(&self.conn).execute("DELETE FROM settings", [])?;
                json!({"ok": true})
            }
            "data_paths" => json!({
                "data_dir": self.data_dir().to_string_lossy(),
                "catalogue": self.db_path.to_string_lossy(),
                "backups": self.data_dir().join("serato_backups").to_string_lossy(),
                "file_backups": self.data_dir().join("backups").to_string_lossy(),
            }),

            // ---------- Serato folders, crates, backups ----------
            "serato_dirs_v2" => {
                let conn = lock(&self.conn);
                let chosen = db::get_setting(&conn, "serato_dir")?.unwrap_or_default();
                drop(conn);
                let found: Vec<String> = SeratoLib::find(home().as_deref()).into_iter().map(|p| p.to_string_lossy().into()).collect();
                let using: Vec<String> = self.serato_dirs().into_iter().map(|p| p.to_string_lossy().into()).collect();
                json!({"chosen": chosen, "found": found, "using": using})
            }
            "serato_running" => json!({"running": serato_crates::serato_running().ok()}),
            "serato_crates" => {
                let lib = self.serato_lib(dir()?)?;
                let crates = lib.crates()?;
                json!({
                    "dir": lib.dir.to_string_lossy(),
                    "crates": crates.iter().map(|c| json!({
                        "name": c.name, "label": c.label(), "depth": c.depth(), "count": c.paths.len(),
                        "children": crates.iter().filter(|x| x.depth() == c.depth() + 1 && x.name.starts_with(&format!("{}%%", c.name))).count(),
                    })).collect::<Vec<_>>(),
                })
            }
            "serato_crate_tracks" => {
                let lib = self.serato_lib(dir()?)?;
                let name: String = arg(a, "name")?;
                let c = lib.crate_named(&name)?.ok_or_else(|| Error::NotFound("crate".into()))?;
                let conn = lock(&self.conn);
                let facts = serato_crates::facts_for(&conn, &lib, &c.paths)?;
                json!(c
                    .paths
                    .iter()
                    .map(|p| {
                        let f = facts.get(p);
                        json!({"path": p, "abs": lib.absolute(p).to_string_lossy(), "exists": lib.absolute(p).is_file(), "facts": f})
                    })
                    .collect::<Vec<_>>())
            }
            "serato_new_crate" => {
                let lib = self.serato_lib(dir()?)?;
                let name: String = arg(a, "name")?;
                let parent: Option<String> = arg(a, "parent")?;
                let full = match parent {
                    Some(p) => format!("{p}%%{name}"),
                    None => name,
                };
                if lib.crate_named(&full)?.is_some_and(|c| Path::new(&c.file).is_file()) {
                    return invalid("There is already a crate with that name.");
                }
                lib.save(&full, &[])?;
                json!({"ok": true})
            }
            "serato_save_crate" => {
                // a crate from catalogue tracks (Smart crates → Save to Serato)
                let lib = self.serato_lib(dir()?)?;
                let ids: Vec<i64> = arg(a, "ids")?;
                let paths = self.paths_of(&ids)?;
                let (n, other) = lib.save(&arg::<String>(a, "name")?, &paths)?;
                json!({"tracks": n, "other_drive": other})
            }
            "serato_add_tracks" => {
                let lib = self.serato_lib(dir()?)?;
                let name: String = arg(a, "name")?;
                let ids: Vec<i64> = arg(a, "ids")?;
                let mut paths: Vec<String> = lib.crate_named(&name)?.map(|c| c.paths.iter().map(|p| lib.absolute(p).to_string_lossy().to_string()).collect()).unwrap_or_default();
                paths.extend(self.paths_of(&ids)?);
                let (n, other) = lib.save(&name, &paths)?;
                json!({"tracks": n, "other_drive": other})
            }
            "serato_remove_tracks" => {
                let lib = self.serato_lib(dir()?)?;
                let name: String = arg(a, "name")?;
                let drop: Vec<String> = arg(a, "paths")?;
                let c = lib.crate_named(&name)?.ok_or_else(|| Error::NotFound("crate".into()))?;
                let keep: Vec<String> = c.paths.into_iter().filter(|p| !drop.contains(p)).collect();
                lib.set_tracks(&name, &keep)?;
                json!({"tracks": keep.len()})
            }
            "serato_rename" => {
                let lib = self.serato_lib(dir()?)?;
                let name: String = arg(a, "name")?;
                let label: String = arg(a, "label")?;
                let to = match name.rfind("%%") {
                    Some(i) => format!("{}%%{label}", &name[..i]),
                    None => label,
                };
                lib.rename(&name, &to)?;
                json!({"name": to})
            }
            "serato_move" => {
                let lib = self.serato_lib(dir()?)?;
                lib.move_to(&arg::<String>(a, "name")?, arg::<Option<String>>(a, "parent")?.as_deref())?;
                json!({"ok": true})
            }
            "serato_sort" => {
                let lib = self.serato_lib(dir()?)?;
                let name: String = arg(a, "name")?;
                let by: String = arg(a, "by")?;
                if !serato_crates::CRATE_SORTS.iter().any(|s| s.0 == by) {
                    return invalid("unknown sort");
                }
                let c = lib.crate_named(&name)?.ok_or_else(|| Error::NotFound("crate".into()))?;
                let sorted = serato_crates::sort_crate_paths(&lock(&self.conn), &lib, &c.paths, &by, arg::<Option<bool>>(a, "descending")?.unwrap_or(false))?;
                lib.set_tracks(&name, &sorted)?;
                json!({"ok": true})
            }
            "serato_merge" => {
                let lib = self.serato_lib(dir()?)?;
                let n = lib.merge(&arg::<Vec<String>>(a, "names")?, &arg::<String>(a, "into")?, arg::<Option<bool>>(a, "remove_sources")?.unwrap_or(false))?;
                json!({"tracks": n})
            }
            "serato_missing" => json!(self.serato_lib(dir()?)?.missing(&arg::<String>(a, "name")?)?),
            "serato_remove_missing" => json!({"removed": self.serato_lib(dir()?)?.remove_missing(&arg::<String>(a, "name")?)?}),
            "serato_delete" => json!({"deleted": self.serato_lib(dir()?)?.delete(&arg::<String>(a, "name")?)?}),
            "serato_delete_all" => json!({"deleted": self.serato_lib(dir()?)?.delete_all()?}),
            "serato_copy_to_smart" => {
                let lib = self.serato_lib(dir()?)?;
                crate::serato::import_crates(&lock(&self.conn), &lib.dir)?
            }
            "serato_backups" => json!(self.backups().list(None)),
            "serato_backup_now" => {
                let dirs = match dir()? {
                    Some(d) => vec![PathBuf::from(d)],
                    None => self.serato_dirs(),
                };
                if dirs.is_empty() {
                    return invalid("No _Serato_ folder found.");
                }
                let mut made = vec![];
                for d in dirs {
                    made.push(self.backups().create(&d, "Backed up by hand")?);
                }
                json!(made)
            }
            "serato_save_virtual" => self.save_virtual_crates(arg(a, "crate_ids")?)?,
            "home_summary" => self.home_summary()?,
            "search_ids" => {
                let q: crate::library::TrackQuery = arg(a, "query")?;
                json!(crate::library::track_ids(&lock(&self.conn), &q, 5_000_000)?)
            }
            "account_empty" => {
                if self.busy() {
                    return Err(Error::Busy("a scan, analysis or copy is still running in this account; wait for it to finish or cancel it first".into()));
                }
                let conn = lock(&self.conn);
                let tables: Vec<String> = conn
                    .prepare("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' AND sql NOT LIKE 'CREATE VIRTUAL%'")?
                    .query_map([], |r| r.get(0))?
                    .collect::<std::result::Result<_, _>>()?;
                conn.execute_batch("PRAGMA foreign_keys=OFF; BEGIN;")?;
                let mut res = Ok(());
                for t in &tables {
                    if let Err(e) = conn.execute(&format!("DELETE FROM \"{}\"", t.replace('"', "")), []) {
                        res = Err(e);
                        break;
                    }
                }
                match res {
                    Ok(()) => conn.execute_batch("COMMIT; PRAGMA foreign_keys=ON;")?,
                    Err(e) => {
                        let _ = conn.execute_batch("ROLLBACK; PRAGMA foreign_keys=ON;");
                        return Err(e.into());
                    }
                }
                json!({"ok": true})
            }
            "serato_restore" => {
                let file: String = arg(a, "file")?;
                let b = self.backups().list(None).into_iter().find(|b| b.file == file).ok_or_else(|| Error::NotFound("backup".into()))?;
                let lib = SeratoLib::new(PathBuf::from(&b.source), Some(self.backups()));
                lib.restore(Path::new(&b.file), &arg::<Option<String>>(a, "label")?.unwrap_or_else(|| "then".into()))?;
                json!({"ok": true})
            }

            // ---------- crate templates written to Serato ----------
            "tree_fields" => json!(serato_tree::TREE_FIELDS.iter().map(|(k, v)| json!({"key": k, "label": v})).collect::<Vec<_>>()),
            "tree_presets" => json!(serato_tree::presets().into_iter().map(|(n, l)| json!({"name": n, "levels": l})).collect::<Vec<_>>()),
            "tree_build" => {
                let plan: serato_tree::TreePlan = arg(a, "plan")?;
                let tree = serato_tree::build(&lock(&self.conn), &plan)?;
                json!(tree.iter().map(|c| json!({"name": c.name, "label": c.label, "depth": c.depth, "count": c.paths.len()})).collect::<Vec<_>>())
            }
            "tree_write" => {
                let plan: serato_tree::TreePlan = arg(a, "plan")?;
                let lib = self.serato_lib(dir()?)?;
                let tree = serato_tree::build(&lock(&self.conn), &plan)?;
                let (n, other, removed) = serato_tree::write(&lib, &tree, arg::<Option<bool>>(a, "replace")?.unwrap_or(true))?;
                json!({"written": n, "other_drive": other, "removed": removed})
            }
            "tree_saved" => json!(serato_tree::saved(&lock(&self.conn))?),
            "tree_save" => {
                serato_tree::save(&lock(&self.conn), &arg::<serato_tree::TreePlan>(a, "plan")?)?;
                json!({"ok": true})
            }
            "tree_delete" => {
                serato_tree::delete(&lock(&self.conn), &arg::<String>(a, "root")?)?;
                json!({"ok": true})
            }

            // ---------- Analyse ----------
            "analyse_start" => {
                let scope = arg::<Option<String>>(a, "scope")?.unwrap_or_else(|| "new".into());
                if !analyse::SCOPES.iter().any(|s| s.0 == scope) {
                    return invalid("unknown scope");
                }
                self.start_analyse(&scope, arg(a, "ids")?)?;
                json!({"started": "online"})
            }
            "analyse_report" => json!(analyse::last_report(&lock(&self.conn))?),
            // ---------- combined results, disagreements, offline queue ----------
            "outcome_conflicts" => json!(crate::combine::conflicts(&lock(&self.conn), arg::<Option<i64>>(a, "limit")?.unwrap_or(500))?),
            "outcome_counts" => crate::combine::counts(&lock(&self.conn))?,
            "track_outcomes" => json!(crate::combine::for_track(&lock(&self.conn), arg(a, "id")?)?),
            "outcome_choose" => {
                let id = crate::combine::choose(&lock(&self.conn), arg(a, "track_id")?, &arg::<String>(a, "field")?, &arg::<String>(a, "value")?)?;
                let _ = self.start_file_sync();
                json!({"suggestion_id": id})
            }
            "outcome_dismiss" => {
                crate::combine::dismiss(&lock(&self.conn), arg(a, "track_id")?, &arg::<String>(a, "field")?)?;
                json!({"ok": true})
            }
            "online_queue_status" => crate::consensus::queue_status(&lock(&self.conn))?,
            "online_queue_retry" => self.retry_online_queue()?,
            "analysers" => {
                let conn = lock(&self.conn);
                json!(crate::consensus::active_analysers(&conn, self.secrets.as_ref(), false)?)
            }
            "serato_sync_analysis" => {
                let dirs = self.serato_dirs();
                let (u, n) = analyse::sync_serato_analysis(&lock(&self.conn), &dirs, None)?;
                json!({"updated": u, "not_analysed": n})
            }

            // ---------- Changes: undo, many ----------
            "suggestions_decided_by" => json!(suggest::decided_by(&lock(&self.conn), &arg::<Vec<i64>>(a, "ids")?)?),
            "suggestion_undo" => {
                suggest::undo(&lock(&self.conn), arg(a, "id")?)?;
                json!({"ok": true})
            }
            "suggestion_back" => {
                suggest::back_to_review(&lock(&self.conn), arg(a, "id")?)?;
                json!({"ok": true})
            }
            "suggestions_many" => {
                let ids: Vec<i64> = arg(a, "ids")?;
                let conn = lock(&self.conn);
                let (ok, failed) = match arg::<String>(a, "action")?.as_str() {
                    "accept" => suggest::accept_many(&conn, &ids),
                    "reject" => suggest::reject_many(&conn, &ids),
                    "undo" => suggest::undo_many(&conn, &ids),
                    "back" => suggest::many(&conn, &ids, |c, id| suggest::back_to_review(c, id).map(|_| true)),
                    _ => return invalid("unknown action"),
                };
                json!({"ok": ok, "failed": failed})
            }
            "suggestion_accept_v2" => {
                suggest::accept_by(&lock(&self.conn), arg(a, "id")?, arg::<Option<String>>(a, "value")?.as_deref(), "you")?;
                json!({"ok": true})
            }
            "undo_auto" => {
                let (ok, failed) = suggest::undo_auto(&lock(&self.conn))?;
                json!({"ok": ok, "failed": failed})
            }

            // ---------- write-through ----------
            "file_sync_status" => {
                let conn = lock(&self.conn);
                json!({"on": file_sync::on(&conn)?, "queued": file_sync::queued(&conn)?, "serato_queued": file_sync::serato_queued(&conn)?, "last": file_sync::last(&conn)?})
            }
            "file_sync_start" => json!({"started": self.start_file_sync()?}),

            // ---------- removing songs ----------
            "remove_from_library" => json!({"removed": removal::remove_from_library(&lock(&self.conn), &arg::<Vec<i64>>(a, "ids")?)?}),
            "hidden_songs" => json!(removal::hidden(&lock(&self.conn), 1000)?),
            "restore_hidden" => json!({"restored": removal::restore(&lock(&self.conn), &arg::<Vec<String>>(a, "keys")?)?}),

            // ---------- music dropped onto the window ----------
            "import_music" => json!({"message": self.import_music(&arg::<Vec<String>>(a, "paths")?)?}),
            _ => return Ok(None),
        }))
    }

    /// Smart crates → Save to Serato: each chosen crate (and everything inside
    /// it) becomes a Serato crate of the same name, nested with "%%". A Serato
    /// crate of that name is replaced. One backup covers the whole save.
    fn save_virtual_crates(&self, ids: Option<Vec<i64>>) -> Result<Value> {
        let lib = self.serato_lib(None)?;
        let conn = lock(&self.conn);
        let all = crate::crates::list(&conn)?;
        let mut pick: Vec<i64> = match ids {
            Some(v) => v,
            None => all.iter().map(|c| c.id).collect(),
        };
        let mut i = 0;
        while i < pick.len() {
            let cur = pick[i];
            for c in all.iter().filter(|c| c.parent_id == Some(cur)) {
                if !pick.contains(&c.id) {
                    pick.push(c.id);
                }
            }
            i += 1;
        }
        let chain = |id: i64| -> String {
            let mut names = vec![];
            let mut cur = all.iter().find(|c| c.id == id);
            let mut guard = 0;
            while let Some(c) = cur {
                names.push(serato_crates::crate_file_name(&c.name));
                guard += 1;
                if guard > 32 {
                    break;
                }
                cur = c.parent_id.and_then(|p| all.iter().find(|x| x.id == p));
            }
            names.reverse();
            names.join("%%")
        };
        let mut jobs = vec![];
        for id in &pick {
            let c = match all.iter().find(|c| c.id == *id) {
                Some(c) => c,
                None => continue,
            };
            let q = crate::library::TrackQuery { crate_id: Some(*id), ..Default::default() };
            let tids = crate::library::track_ids(&conn, &q, i64::MAX)?;
            let mut st = conn.prepare_cached("SELECT path FROM tracks WHERE id=?1 AND presence='present'")?;
            let mut paths = vec![];
            for t in tids {
                if let Ok(p) = st.query_row([t], |r| r.get::<_, String>(0)) {
                    paths.push(p);
                }
            }
            jobs.push((c.name.clone(), chain(*id), paths));
        }
        drop(conn);
        let (written, other) = lib.batch("Save crates from the app", || {
            let mut written = vec![];
            let mut other = 0;
            for (crate_name, name, paths) in &jobs {
                let (n, o) = lib.save(name, paths)?;
                other += o;
                written.push(json!({"crate": crate_name, "serato": name, "tracks": n}));
            }
            Ok((written, other))
        })?;
        Ok(json!({
            "written": written,
            "skipped_other_drive": other,
            "note": if other == 0 { "Start Serato to see the crates.".to_string() } else { format!("{other} track(s) are on another drive; they belong in that drive's own _Serato_ folder.") },
        }))
    }

    /// The numbers on the Home tiles that other commands don't give.
    fn home_summary(&self) -> Result<Value> {
        let conn = lock(&self.conn);
        let checked: i64 = conn.query_row("SELECT COUNT(*) FROM catalog_checked", [], |r| r.get(0)).unwrap_or(0);
        let serato_queued = file_sync::serato_queued(&conn).unwrap_or(0);
        let templates: Vec<String> = serato_tree::saved(&conn).map(|m| m.keys().cloned().collect()).unwrap_or_default();
        drop(conn);
        let dir = self.serato_dirs().into_iter().next();
        let crates = dir
            .as_ref()
            .map(|d| SeratoLib::new(d.clone(), None).crates().map(|c| c.len()).unwrap_or(0))
            .unwrap_or(0);
        let backups = self.backups().list(None);
        Ok(json!({
            "checked": checked,
            "serato_dir": dir.map(|d| d.to_string_lossy().to_string()),
            "serato_crates": crates,
            "backups": backups.len(),
            "latest_backup": backups.first().map(|b| b.at),
            "serato_queued": serato_queued,
            "templates": templates,
        }))
    }

    fn paths_of(&self, ids: &[i64]) -> Result<Vec<String>> {
        let conn = lock(&self.conn);
        let mut st = conn.prepare_cached("SELECT path FROM tracks WHERE id=?1")?;
        let mut out = vec![];
        for id in ids {
            if let Ok(p) = st.query_row([id], |r| r.get::<_, String>(0)) {
                out.push(p);
            }
        }
        Ok(out)
    }

    /// Folders (and the folders of dropped files) become library folders;
    /// nothing is copied. Then they are scanned and, with auto-analyse on,
    /// analysed and tagged.
    fn import_music(&self, paths: &[String]) -> Result<String> {
        let mut folders: Vec<String> = vec![];
        for x in paths {
            let p = Path::new(x);
            let f = if p.is_dir() { p.to_path_buf() } else { p.parent().map(Path::to_path_buf).unwrap_or_default() };
            let f = f.to_string_lossy().to_string();
            if !f.is_empty() && !folders.contains(&f) {
                folders.push(f);
            }
        }
        let mut root_ids = vec![];
        let mut notes = vec![];
        let mut added = 0;
        for f in &folders {
            let conn = lock(&self.conn);
            match crate::library::add_root(&conn, f) {
                Ok(r) => {
                    root_ids.push(r.id);
                    added += 1;
                }
                Err(e) => {
                    let k = crate::paths::path_key(Path::new(f)).unwrap_or_default();
                    let roots = crate::library::list_roots(&conn)?;
                    match roots.iter().find(|r| {
                        let rk = crate::paths::path_key(Path::new(&r.path)).unwrap_or_default();
                        crate::paths::key_is_within(&k, &rk)
                    }) {
                        Some(r) => root_ids.push(r.id),
                        None => notes.push(e.to_string().trim_start_matches("invalid input: ").to_string()),
                    }
                }
            }
        }
        if root_ids.is_empty() {
            return Ok(if notes.is_empty() { "Nothing to add.".into() } else { notes.join(" · ") });
        }
        if self.start_scan(Some(root_ids), false).is_err() {
            return Ok("A scan is already running; try again when it finishes.".into());
        }
        let prep = crate::autoprep::enabled(&lock(&self.conn))?;
        let mut parts = vec![];
        if added > 0 {
            parts.push(if added == 1 { "Added a folder".to_string() } else { format!("Added {added} folders") });
        }
        parts.push(if prep { "analysing and tagging the new songs now".into() } else { "Auto-analyse is off, so press Analyse when ready".into() });
        parts.extend(notes.into_iter().take(3));
        Ok(parts.join("; "))
    }
}
