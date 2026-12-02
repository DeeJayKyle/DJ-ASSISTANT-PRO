//! Commands added by the 3.0 rebuild (worker, quality clues, journal and
//! recovery, Serato read-only import, migration from 2.x). Reached from
//! `dispatch_v1` for any command it does not know.
use crate::api::{arg, lock, App};
use crate::error::{invalid, Result};
use serde_json::{json, Value};
use std::time::Duration;

impl App {
    pub(crate) fn dispatch_next(&self, cmd: &str, a: &Value) -> Result<Value> {
        Ok(match cmd {
            // ---------- analysis worker ----------
            "worker_status" => self.worker.status(),
            "start_spectrum" => {
                let ids = arg::<Option<Vec<i64>>>(a, "ids")?;
                let lossless = arg::<Option<bool>>(a, "include_lossless")?.unwrap_or(false);
                let force = arg::<Option<bool>>(a, "force")?.unwrap_or(false);
                let (db, w) = (self.db_path.clone(), self.worker.clone());
                self.jobs.start("spectrum", false, move |ctl, p| {
                    crate::quality::run_spectrum_job(&db, &w, ids, lossless, force, ctl, p)
                })?;
                json!({"started": true})
            }
            "spectrum_list" => crate::quality::list(
                &lock(&self.conn),
                arg::<Option<String>>(a, "reading")?.as_deref(),
                arg::<Option<i64>>(a, "limit")?.unwrap_or(500),
            )?,
            "spectrum_result" => crate::quality::result_for(&lock(&self.conn), arg(a, "id")?)?,
            "tags_inventory" => {
                let id: i64 = arg(a, "id")?;
                let path = self
                    .playable_path(id)
                    .ok_or_else(|| crate::error::Error::Invalid("file not found (drive offline?)".into()))?;
                let v = self
                    .worker
                    .call("tags", json!({"path": path.to_string_lossy()}), Duration::from_secs(60), None)
                    .map_err(|e| crate::error::Error::Invalid(e.to_string()))?;
                crate::worker::validate_tags(&v).map_err(crate::error::Error::Invalid)?
            }
            // ---------- operation journal and recovery ----------
            "recovery_summary" => crate::journal::summary(&lock(&self.conn))?,
            "recovery_list" => json!(crate::journal::list(
                &lock(&self.conn),
                arg::<Option<bool>>(a, "open_only")?.unwrap_or(true),
                arg::<Option<i64>>(a, "limit")?.unwrap_or(200),
            )?),
            "recovery_dismiss" => {
                crate::journal::dismiss(&lock(&self.conn), arg(a, "id")?)?;
                json!({"ok": true})
            }
            "recovery_restore" => {
                if !arg::<Option<bool>>(a, "approved")?.unwrap_or(false) {
                    return invalid("restoring a backup must be explicitly approved");
                }
                crate::journal::restore_backup(&lock(&self.conn), arg(a, "id")?)?;
                json!({"ok": true})
            }
            // ---------- Serato (read-only) ----------
            "serato_detect" => {
                let home = std::env::var_os("USERPROFILE").or_else(|| std::env::var_os("HOME")).map(std::path::PathBuf::from);
                json!(crate::serato_lib::detect(&lock(&self.conn), home.as_deref())?)
            }
            "serato_import_library" => {
                let p: String = arg(a, "path")?;
                crate::serato_lib::import_library(&lock(&self.conn), std::path::Path::new(&p))?
            }
            "serato_summary" => crate::serato_lib::summary(&lock(&self.conn))?,
            "serato_differences" => json!(crate::serato_lib::differences(&lock(&self.conn), arg::<Option<i64>>(a, "limit")?.unwrap_or(500))?),
            "serato_markers" => {
                let id: i64 = arg(a, "id")?;
                let path = self
                    .playable_path(id)
                    .ok_or_else(|| crate::error::Error::Invalid("file not found (drive offline?)".into()))?;
                json!(crate::serato_lib::read_markers(&path))
            }
            // ---------- editable nested crate templates ----------
            "tree_templates" => json!({"templates": crate::crate_tree::list(&lock(&self.conn))?,
                "fields": crate::crate_tree::LEVEL_FIELDS.iter().map(|(id, label)| json!({"id": id, "label": label})).collect::<Vec<_>>(),
                "builtin": crate::crate_tree::builtin()}),
            "save_tree_templates" => {
                let ts: Vec<crate::crate_tree::TreeTemplate> = arg(a, "templates")?;
                crate::crate_tree::save(&lock(&self.conn), &ts)?;
                json!({"saved": ts.len()})
            }
            "preview_tree" => {
                let t: crate::crate_tree::TreeTemplate = arg(a, "template")?;
                let plan = crate::crate_tree::plan(&lock(&self.conn), &t)?;
                json!({"crates": plan, "total": plan.len()})
            }
            "apply_tree" => {
                let t: crate::crate_tree::TreeTemplate = arg(a, "template")?;
                crate::crate_tree::apply(&lock(&self.conn), &t)?
            }
            _ => return invalid(format!("unknown command '{cmd}'")),
        })
    }
}
