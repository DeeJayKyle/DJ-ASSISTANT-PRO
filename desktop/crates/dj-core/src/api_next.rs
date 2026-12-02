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
            _ => return invalid(format!("unknown command '{cmd}'")),
        })
    }
}
