//! Commands for the 3.0 library tools: missing-track relinking, duplicate
//! review, versions, crate manager, playlist to crate and riddim matching.
//! All of them change the catalogue only. Reached from `dispatch_next`.
use crate::api::{arg, lock, App};
use crate::error::{invalid, Error, Result};
use serde_json::{json, Value};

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
            _ => return invalid(format!("unknown command '{cmd}'")),
        })
    }
}
