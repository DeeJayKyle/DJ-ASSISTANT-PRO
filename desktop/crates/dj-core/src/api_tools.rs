//! Commands for the 3.0 library tools: missing-track relinking, duplicate
//! review, versions, crate manager, playlist to crate and riddim matching.
//! All of them change the catalogue only. Reached from `dispatch_next`.
use crate::api::{arg, lock, App};
use crate::error::{invalid, Error, Result};
use serde_json::{json, Value};
use std::path::Path;

fn approved(a: &Value, what: &str) -> Result<()> {
    if arg::<Option<bool>>(a, "approved")?.unwrap_or(false) {
        Ok(())
    } else {
        invalid(format!("{what} must be explicitly approved"))
    }
}

impl App {
    pub(crate) fn dispatch_tools(&self, cmd: &str, a: &Value) -> Result<Value> {
        Ok(match cmd {
            // ---------- missing tracks ----------
            "relink_candidates" => json!(crate::relink::candidates(
                &lock(&self.conn),
                arg::<Option<usize>>(a, "limit")?.unwrap_or(500).min(5000),
            )?),
            "relink_apply" => {
                if !arg::<Option<bool>>(a, "approved")?.unwrap_or(false) {
                    return invalid("relinking must be explicitly approved");
                }
                let pairs: Vec<crate::relink::Pair> = arg(a, "pairs")?;
                crate::relink::apply(&lock(&self.conn), &pairs)?
            }
            "relink_history" => json!(crate::relink::history(
                &lock(&self.conn),
                arg::<Option<i64>>(a, "limit")?.unwrap_or(200),
            )?),
            "relink_undo" => {
                crate::relink::undo(&lock(&self.conn), arg(a, "id")?)?;
                json!({"ok": true})
            }
            // ---------- duplicates and versions ----------
            "dup_review" => {
                let ids: Vec<i64> = arg(a, "ids")?;
                json!(crate::dupe_review::review(&lock(&self.conn), &ids)?)
            }
            "versions" => json!(crate::versions::works(
                &lock(&self.conn),
                arg::<Option<String>>(a, "text")?.as_deref(),
                arg::<Option<usize>>(a, "limit")?.unwrap_or(300).min(2000),
            )?),
            // ---------- crate manager ----------
            "crate_tree" => json!(crate::crate_manager::app_tree(&lock(&self.conn))?),
            "crate_delete_empty" => {
                let ids: Vec<i64> = arg(a, "ids")?;
                crate::crate_manager::delete_empty(&lock(&self.conn), &ids)?
            }
            "crate_merge" => {
                let sources: Vec<i64> = arg(a, "sources")?;
                crate::crate_manager::merge(&lock(&self.conn), arg(a, "target")?, &sources)?
            }
            "serato_crate_tree" => {
                let p: String = arg(a, "path")?;
                crate::crate_manager::serato_tree(&lock(&self.conn), std::path::Path::new(&p))?
            }
            // ---------- playlist to crate ----------
            "playlist_match" => {
                let text: String = arg(a, "text")?;
                crate::playlist::match_list(&lock(&self.conn), &text)?
            }
            "playlist_spotify" => {
                let link: String = arg(a, "link")?;
                let id = crate::playlist::spotify_id(&link).ok_or_else(|| {
                    Error::Invalid(
                        "paste a Spotify playlist link (open.spotify.com/playlist/…)".into(),
                    )
                })?;
                {
                    let conn = lock(&self.conn);
                    crate::suggest::require_service(&conn, "spotify")?;
                }
                let creds = self
                    .secrets
                    .get("spotify")
                    .ok_or_else(|| Error::Invalid("add your Spotify app's Client ID and secret in Settings → Online services first".into()))?;
                let (name, items) = self
                    .online
                    .spotify_playlist(&creds, &id)
                    .map_err(Error::Network)?;
                let text = items
                    .iter()
                    .map(|(ar, t)| format!("{ar} - {t}"))
                    .collect::<Vec<_>>()
                    .join("\n");
                let mut res = crate::discovery::match_tracklist(&lock(&self.conn), &text)?;
                res["format"] = json!("spotify");
                res["playlist_name"] = json!(name);
                res
            }
            "playlist_create_crate" => {
                let ids: Vec<i64> = arg(a, "ids")?;
                let name: String = arg(a, "name")?;
                crate::playlist::create_crate(&lock(&self.conn), &name, &ids, arg(a, "parent_id")?)?
            }
            // ---------- riddims ----------
            "riddims" => json!(crate::riddim::groups(
                &lock(&self.conn),
                arg::<Option<bool>>(a, "possible")?.unwrap_or(true),
            )?),
            "riddim_review" => {
                let ids: Vec<i64> = arg(a, "ids")?;
                crate::riddim::review(
                    &lock(&self.conn),
                    &ids,
                    &arg::<String>(a, "name")?,
                    &arg::<String>(a, "decision")?,
                )?
            }
            // ---------- backup and restore ----------
            "backup_plan" => {
                let req: crate::backup::Request = arg(a, "request")?;
                json!(crate::backup::plan(&lock(&self.conn), &self.db_path, &req)?)
            }
            "backup_start" => {
                approved(a, "a backup")?;
                let req: crate::backup::Request = arg(a, "request")?;
                let plan = crate::backup::plan(&lock(&self.conn), &self.db_path, &req)?;
                let db = self.db_path.clone();
                self.start_job("backup", move |ctl, p| {
                    crate::backup::run(&db, &plan, ctl, p)
                })?
            }
            "backup_list" => json!(crate::backup::list(&lock(&self.conn))?),
            "backup_verify" | "backup_test" => {
                let path: String = arg(a, "path")?;
                crate::backup::read_manifest(Path::new(&path))?;
                let (db, scratch, test) =
                    (self.db_path.clone(), self.data_dir(), cmd == "backup_test");
                self.start_job(cmd, move |ctl, p| {
                    let r = if test {
                        crate::backup::test_restore(Path::new(&path), &scratch, ctl, p)?
                    } else {
                        crate::backup::verify(Path::new(&path), Some(ctl), Some(p))?
                    };
                    let ok = r["ok"].as_bool().unwrap_or(false);
                    crate::backup::record_check(
                        &crate::db::open(&db)?,
                        &path,
                        if test { "test" } else { "verify" },
                        ok,
                    )?;
                    crate::jobs::lock(p).result = Some(r);
                    Ok(())
                })?
            }
            "restore_preview" => {
                let path: String = arg(a, "path")?;
                let parts: Vec<String> = arg(a, "parts")?;
                crate::backup::restore_preview(Path::new(&path), &parts)?
            }
            "restore_start" => {
                approved(a, "restoring a backup")?;
                let path: String = arg(a, "path")?;
                let parts: Vec<String> = arg(a, "parts")?;
                if parts.is_empty() {
                    return invalid("choose what to restore");
                }
                if self.busy() {
                    return Err(Error::Busy(
                        "wait for scans and other background work to finish before restoring"
                            .into(),
                    ));
                }
                if parts.iter().any(|p| p.starts_with("music-"))
                    && !crate::safe_write::enabled(&lock(&self.conn))?
                {
                    return invalid("restoring music files needs \"Allow file changes\" switched on in Settings");
                }
                let db = self.db_path.clone();
                self.start_job("restore", move |ctl, p| {
                    crate::backup::restore(&db, Path::new(&path), &parts, ctl, p)
                })?
            }
            // ---------- library migration ----------
            "library_move_plan" => json!(crate::libmove::plan(
                &lock(&self.conn),
                arg(a, "root_id")?,
                &arg::<String>(a, "dest")?
            )?),
            "library_move_copy" => {
                approved(a, "copying the library")?;
                let plan = crate::libmove::plan(
                    &lock(&self.conn),
                    arg(a, "root_id")?,
                    &arg::<String>(a, "dest")?,
                )?;
                let db = self.db_path.clone();
                self.start_job("library_move", move |ctl, p| {
                    crate::libmove::copy(&db, &plan, ctl, p)
                })?
            }
            "library_move_switch" => {
                approved(a, "switching the library to the new location")?;
                if self.busy() {
                    return Err(Error::Busy(
                        "wait for scans and other background work to finish first".into(),
                    ));
                }
                crate::libmove::switch(&lock(&self.conn), arg(a, "id")?)?
            }
            "library_move_back" => {
                if self.busy() {
                    return Err(Error::Busy(
                        "wait for scans and other background work to finish first".into(),
                    ));
                }
                crate::libmove::switch_back(&lock(&self.conn), arg(a, "id")?)?
            }
            "library_moves" => json!(crate::libmove::list(&lock(&self.conn))?),
            // ---------- new music intake ----------
            "intake_plan" => json!(crate::intake::plan(
                &lock(&self.conn),
                &arg::<String>(a, "source")?,
                arg(a, "root_id")?,
                &arg::<Option<String>>(a, "template")?.unwrap_or_else(|| "{genre}/{artist}".into()),
                arg(a, "crate_name")?,
            )?),
            "intake_start" => {
                approved(a, "adding new music")?;
                if !crate::safe_write::enabled(&lock(&self.conn))? {
                    return invalid("adding files to a library folder needs \"Allow file changes\" switched on in Settings");
                }
                let chosen: Vec<String> = arg(a, "chosen")?;
                let plan = crate::intake::plan(
                    &lock(&self.conn),
                    &arg::<String>(a, "source")?,
                    arg(a, "root_id")?,
                    &arg::<Option<String>>(a, "template")?
                        .unwrap_or_else(|| "{genre}/{artist}".into()),
                    arg(a, "crate_name")?,
                )?;
                let db = self.db_path.clone();
                self.start_job("intake", move |ctl, p| {
                    crate::intake::run(&db, &plan, &chosen, ctl, p)
                })?
            }
            // ---------- batch tag editor (catalogue only, undoable) ----------
            "tag_fields" => json!(crate::tag_batch::field_names()),
            "tag_rows" => {
                let ids = self.resolve_ids(a)?;
                json!(crate::tag_batch::rows(&lock(&self.conn), &ids)?)
            }
            "tag_batch_apply" => {
                let edits: Vec<crate::tag_batch::Edit> = arg(a, "edits")?;
                let label: Option<String> = arg(a, "label")?;
                crate::tag_batch::apply(&lock(&self.conn), &edits, label.as_deref())?
            }
            "tag_batch_undo" => crate::tag_batch::undo(&lock(&self.conn), arg(a, "batch_id")?)?,
            "tag_batch_history" => json!(crate::tag_batch::history(
                &lock(&self.conn),
                arg::<Option<i64>>(a, "limit")?.unwrap_or(50).clamp(1, 500)
            )?),
            // ---------- USB / rekordbox prep (layout for a gig pack) ----------
            "usb_layout" => crate::dj_export::usb_layout(&lock(&self.conn), &arg::<Vec<i64>>(a, "crate_ids")?)?,
            // ---------- cue overview (read-only) ----------
            "cue_overview" => {
                let ids = self.resolve_ids(a)?;
                crate::tag_batch::cue_overview(&lock(&self.conn), &ids)?
            }
            _ => return invalid(format!("unknown command '{cmd}'")),
        })
    }
}
