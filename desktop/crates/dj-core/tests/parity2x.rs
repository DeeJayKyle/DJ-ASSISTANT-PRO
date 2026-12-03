//! 2.x behaviours in v3, on a copy of the fixture library and a synthetic
//! `_Serato_` folder in a temporary directory (never a real one).
mod common;
use common::*;
use serde_json::json;
use std::path::PathBuf;

fn serato(e: &Env) -> PathBuf {
    let d = e.music.parent().unwrap().join("_Serato_");
    std::fs::create_dir_all(d.join("Subcrates")).unwrap();
    d
}

#[test]
fn serato_crates_change_in_place_with_backups() {
    dj_core::serato_crates::RUNNING_OVERRIDE.store(1, std::sync::atomic::Ordering::Relaxed);
    let e = env();
    let dir = serato(&e);
    let app = e.app();
    add_and_scan(&app, &e.music);
    call(&app, "set_setting_v2", json!({"key": "serato_dir", "value": dir.to_string_lossy()}));
    let page = search(&app, json!({"limit": 200}));
    let ids: Vec<i64> = page["rows"].as_array().unwrap().iter().take(3).map(|r| r["id"].as_i64().unwrap()).collect();
    call(&app, "serato_new_crate", json!({"name": "House"}));
    call(&app, "serato_new_crate", json!({"name": "Deep", "parent": "House"}));
    let r = call(&app, "serato_add_tracks", json!({"name": "House%%Deep", "ids": ids}));
    assert_eq!(r["tracks"], 3);
    let crates = call(&app, "serato_crates", json!({}));
    let names: Vec<&str> = crates["crates"].as_array().unwrap().iter().map(|c| c["name"].as_str().unwrap()).collect();
    assert_eq!(names, vec!["House", "House%%Deep"]);
    let tracks = call(&app, "serato_crate_tracks", json!({"name": "House%%Deep"}));
    assert_eq!(tracks.as_array().unwrap().len(), 3);
    assert!(tracks[0]["facts"]["id"].as_i64().is_some(), "{tracks}");
    call(&app, "serato_sort", json!({"name": "House%%Deep", "by": "title"}));
    call(&app, "serato_rename", json!({"name": "House", "label": "Club"}));
    call(&app, "serato_move", json!({"name": "Club%%Deep", "parent": null}));
    let names: Vec<String> = call(&app, "serato_crates", json!({}))["crates"].as_array().unwrap().iter().map(|c| c["name"].as_str().unwrap().to_string()).collect();
    assert_eq!(names, vec!["Club", "Deep"]);
    // a backup before every change, newest first, and a restore puts it back
    let backups = call(&app, "serato_backups", json!({}));
    let list = backups.as_array().unwrap();
    assert!(list.len() >= 5, "{backups}");
    let first = list.last().unwrap()["file"].as_str().unwrap().to_string();
    call(&app, "serato_restore", json!({"file": first}));
    assert_eq!(call(&app, "serato_crates", json!({}))["crates"].as_array().unwrap().len(), 0);
    // refused while Serato DJ is open
    dj_core::serato_crates::RUNNING_OVERRIDE.store(2, std::sync::atomic::Ordering::Relaxed);
    let err = app.dispatch("serato_new_crate", json!({"name": "X"})).unwrap_err().to_string();
    assert!(err.contains("Close Serato DJ first"), "{err}");
    dj_core::serato_crates::RUNNING_OVERRIDE.store(1, std::sync::atomic::Ordering::Relaxed);
}

#[test]
fn crate_templates_are_written_into_serato() {
    dj_core::serato_crates::RUNNING_OVERRIDE.store(1, std::sync::atomic::Ordering::Relaxed);
    let e = env();
    let dir = serato(&e);
    let app = e.app();
    add_and_scan(&app, &e.music);
    call(&app, "set_setting_v2", json!({"key": "serato_dir", "value": dir.to_string_lossy()}));
    let plan = json!({"root": "Auto crates", "levels": [{"field": "genre"}, {"field": "decade"}], "include_unknown": true});
    let tree = call(&app, "tree_build", json!({"plan": plan}));
    let t = tree.as_array().unwrap();
    assert_eq!(t[0]["name"], "Auto crates");
    assert!(t.iter().any(|c| c["label"] == "No genre"));
    let r = call(&app, "tree_write", json!({"plan": plan, "replace": true}));
    assert_eq!(r["written"].as_u64().unwrap() as usize, t.len());
    let on_disk = call(&app, "serato_crates", json!({}))["crates"].as_array().unwrap().len();
    assert_eq!(on_disk, t.len());
    call(&app, "tree_save", json!({"plan": plan}));
    assert!(call(&app, "tree_saved", json!({}))["Auto crates"].is_object());
    call(&app, "tree_delete", json!({"root": "Auto crates"}));
    assert!(call(&app, "tree_saved", json!({})).as_object().unwrap().is_empty());
}

#[test]
fn edits_are_written_into_the_files_and_undo_is_exact() {
    let e = env();
    let app = e.app();
    add_and_scan(&app, &e.music);
    // on by default, as in 2.x
    assert_eq!(call(&app, "settings_v2", json!({}))["sync_to_files"], true);
    let id = find(&search(&app, json!({"limit": 200})), "Lagos Lights - Sunrise Groove.mp3")["id"].as_i64().unwrap();
    call(&app, "update_user_fields", json!({"ids": [id], "patch": {"genre": "Afro Pop", "energy": 7, "mood": "Uplifting"}}));
    assert_eq!(call(&app, "file_sync_status", json!({}))["queued"], 1);
    call(&app, "file_sync_start", json!({}));
    app.jobs().wait("file_sync");
    let st = call(&app, "file_sync_status", json!({}));
    assert_eq!(st["last"]["written"], 1, "{st}");
    let log = call(&app, "change_log", json!({}));
    let ch = &log[0]["changes"];
    assert_eq!(ch["genre"][1], "Afro Pop", "{log}");
    assert_eq!(ch["grouping"][1], "E7 · Uplifting", "{log}");
    // no backup by default, so rollback explains itself
    let err = app.dispatch("rollback_change", json!({"id": log[0]["id"]})).unwrap_err().to_string();
    assert!(err.contains("No backup was kept"), "{err}");
}

#[test]
fn removed_songs_stay_out_until_restored() {
    let e = env();
    let app = e.app();
    add_and_scan(&app, &e.music);
    let total = search(&app, json!({"limit": 1}))["total"].as_i64().unwrap();
    let id = find(&search(&app, json!({"limit": 200})), "Lagos Lights - Sunrise Groove.mp3")["id"].as_i64().unwrap();
    call(&app, "remove_from_library", json!({"ids": [id]}));
    scan(&app);
    assert_eq!(search(&app, json!({"limit": 1}))["total"].as_i64().unwrap(), total - 1);
    let hidden = call(&app, "hidden_songs", json!({}));
    let key = hidden[0]["path_key"].as_str().unwrap().to_string();
    call(&app, "restore_hidden", json!({"keys": [key]}));
    scan(&app);
    assert_eq!(search(&app, json!({"limit": 1}))["total"].as_i64().unwrap(), total);
}
