//! Integration tests for the 3.0 tools that copy or restore files: backup
//! and restore, library migration to a new folder, and new music intake.
mod common;
use common::*;
use serde_json::{json, Value};
use std::path::Path;

fn wait(app: &dj_core::App, kind: &str) -> Value {
    app.jobs().wait(kind);
    call(app, "job_status", json!({"kind": kind}))
}

fn fake_serato(dir: &Path, track: &Path) {
    std::fs::create_dir_all(dir.join("Subcrates")).unwrap();
    std::fs::write(
        dir.join("Subcrates/House.crate"),
        dj_core::serato::build_crate_for_tests(&[track.to_str().unwrap()]),
    )
    .unwrap();
    std::fs::write(
        dir.join("Subcrates/Old.crate"),
        dj_core::serato::build_crate_for_tests(&[]),
    )
    .unwrap();
    std::fs::write(dir.join("neworder.pref"), "[crate]House\n").unwrap();
}

#[test]
fn backup_verifies_tests_and_restores_with_a_safety_copy() {
    let e = env();
    let app = e.app();
    add_and_scan(&app, &e.music);
    let serato = e._tmp.path().join("_Serato_");
    let track = e.music.join("House/Neon Steps.m4a");
    fake_serato(&serato, &track);
    let dest = e._tmp.path().join("Backups");
    std::fs::create_dir_all(&dest).unwrap();
    let req = json!({"dest": dest, "catalogue": true, "serato_dirs": [serato], "root_ids": [1], "label": "Before cleanup"});
    let plan = call(&app, "backup_plan", json!({"request": req}));
    assert_eq!(plan["parts"].as_array().unwrap().len(), 3);
    assert!(plan["enough_space"].as_bool().unwrap());
    // A backup inside the folder it backs up is refused.
    assert!(app
        .dispatch(
            "backup_plan",
            json!({"request": {"dest": e.music, "root_ids": [1]}})
        )
        .is_err());
    assert!(
        app.dispatch("backup_start", json!({"request": req}))
            .is_err(),
        "needs approval"
    );
    let before_music = snapshot(&e.music);
    call(
        &app,
        "backup_start",
        json!({"request": req, "approved": true}),
    );
    let st = wait(&app, "backup");
    assert_eq!(st["state"], "completed", "{st}");
    assert_eq!(st["result"]["complete"], true, "{st}");
    assert_eq!(
        snapshot(&e.music),
        before_music,
        "a backup only reads the music"
    );
    let list = call(&app, "backup_list", json!({}));
    let folder = list[0]["path"].as_str().unwrap().to_string();
    assert_eq!(list[0]["label"], "Before cleanup");

    call(&app, "backup_verify", json!({"path": folder}));
    assert_eq!(wait(&app, "backup_verify")["result"]["ok"], true);
    call(&app, "backup_test", json!({"path": folder}));
    let t = wait(&app, "backup_test");
    assert_eq!(t["result"]["ok"], true, "{t}");
    assert!(t["result"]["checks"]
        .to_string()
        .contains("crate files read"));
    assert_eq!(
        call(&app, "backup_list", json!({}))[0]["test_restore_ok"],
        true
    );

    // Things go wrong after the backup: a crate is changed, one is deleted, a new one appears,
    // and a catalogue crate is created.
    let changed = std::fs::read(serato.join("Subcrates/House.crate")).unwrap();
    std::fs::write(serato.join("Subcrates/House.crate"), b"broken").unwrap();
    std::fs::remove_file(serato.join("Subcrates/Old.crate")).unwrap();
    std::fs::write(serato.join("Subcrates/New.crate"), b"new").unwrap();
    call(
        &app,
        "create_crate",
        json!({"input": {"name": "Made later", "kind": "manual"}}),
    );

    let pv = call(
        &app,
        "restore_preview",
        json!({"path": folder, "parts": ["serato-1", "catalogue"]}),
    );
    assert_eq!(pv["changed"], 1, "{pv}");
    assert_eq!(pv["missing"], 1, "{pv}");
    assert!(pv["catalogue"]["tracks"].as_i64().unwrap() > 0);
    assert!(
        app.dispatch(
            "restore_start",
            json!({"path": folder, "parts": ["serato-1"]})
        )
        .is_err(),
        "needs approval"
    );
    // Music restore needs file changes switched on.
    assert!(app
        .dispatch(
            "restore_start",
            json!({"path": folder, "parts": ["music-1"], "approved": true})
        )
        .is_err());

    call(
        &app,
        "restore_start",
        json!({"path": folder, "parts": ["serato-1", "catalogue"], "approved": true}),
    );
    let r = wait(&app, "restore");
    assert_eq!(r["state"], "completed", "{r}");
    assert_eq!(
        std::fs::read(serato.join("Subcrates/House.crate")).unwrap(),
        changed
    );
    assert!(serato.join("Subcrates/Old.crate").is_file());
    assert_eq!(
        std::fs::read(serato.join("Subcrates/New.crate")).unwrap(),
        b"new",
        "files not in the backup are left alone"
    );
    // The broken version was kept in the safety folder first.
    let safety = Path::new(r["result"]["safety_folder"].as_str().unwrap());
    assert_eq!(
        std::fs::read(safety.join("serato-1/Subcrates/House.crate")).unwrap(),
        b"broken"
    );
    assert!(safety.join("catalogue/catalogue.sqlite3").is_file());
    // The catalogue is back to the backup (no "Made later"), and still knows its backups.
    let crates = call(&app, "list_crates", json!({}));
    assert!(
        crates
            .as_array()
            .unwrap()
            .iter()
            .all(|c| c["name"] != "Made later"),
        "{crates}"
    );
    assert_eq!(
        call(&app, "backup_list", json!({}))
            .as_array()
            .unwrap()
            .len(),
        1
    );
    // A damaged backup is refused before anything is touched.
    let crate_copy = Path::new(&folder).join("serato-1/Subcrates/House.crate");
    std::fs::write(&crate_copy, b"tampered").unwrap();
    call(&app, "backup_verify", json!({"path": folder}));
    assert_eq!(wait(&app, "backup_verify")["result"]["ok"], false);
    call(
        &app,
        "restore_start",
        json!({"path": folder, "parts": ["serato-1"], "approved": true}),
    );
    assert_eq!(wait(&app, "restore")["state"], "failed");
}

#[test]
fn library_moves_to_a_new_folder_and_can_switch_back() {
    let e = env();
    let app = e.app();
    add_and_scan(&app, &e.music);
    let total = search(&app, json!({}))["total"].clone();
    let id = find(&search(&app, json!({"limit": 200})), "Neon Steps.m4a")["id"].clone();
    let c = call(
        &app,
        "create_crate",
        json!({"input": {"name": "Keep me", "kind": "manual"}}),
    );
    call(&app, "crate_add", json!({"crate_id": c["id"], "ids": [id]}));
    let dest = e._tmp.path().join("New Drive/Music");
    let plan = call(
        &app,
        "library_move_plan",
        json!({"root_id": 1, "dest": dest}),
    );
    assert!(plan["files"].as_u64().unwrap() > 10);
    assert!(app
        .dispatch(
            "library_move_plan",
            json!({"root_id": 1, "dest": e.music.join("inside")})
        )
        .is_err());
    let before = snapshot(&e.music);
    call(
        &app,
        "library_move_copy",
        json!({"root_id": 1, "dest": dest, "approved": true}),
    );
    let st = wait(&app, "library_move");
    assert_eq!(st["state"], "completed", "{st}");
    assert_eq!(snapshot(&e.music), before, "originals untouched");
    let mv = st["result"]["move_id"].clone();
    let r = call(
        &app,
        "library_move_switch",
        json!({"id": mv, "approved": true}),
    );
    assert!(r["tracks"].as_i64().unwrap() > 10);
    let d = call(&app, "track_detail", json!({"id": id}));
    assert!(d["row"]["path"]
        .as_str()
        .unwrap()
        .starts_with(dest.to_str().unwrap()));
    assert_eq!(search(&app, json!({"crate_id": c["id"]}))["total"], 1);
    scan(&app);
    assert_eq!(
        search(&app, json!({}))["total"],
        total,
        "nothing went missing or doubled"
    );
    assert!(app
        .dispatch("library_move_switch", json!({"id": mv, "approved": true}))
        .is_err());
    call(&app, "library_move_back", json!({"id": mv}));
    let d = call(&app, "track_detail", json!({"id": id}));
    assert!(d["row"]["path"]
        .as_str()
        .unwrap()
        .starts_with(e.music.to_str().unwrap()));
}

#[test]
fn new_music_intake_copies_reviewed_tracks_into_a_crate() {
    let e = env();
    let app = e.app();
    add_and_scan(&app, &e.music);
    let downloads = e._tmp.path().join("Downloads");
    std::fs::create_dir_all(&downloads).unwrap();
    // One file you already own, one new one.
    std::fs::copy(
        e.music.join("House/Neon Steps.m4a"),
        downloads.join("Neon Steps (1).m4a"),
    )
    .unwrap();
    std::fs::copy(
        e.music.join("Lossless/Low Tide.flac"),
        downloads.join("tmp.flac"),
    )
    .unwrap();
    let mut b = std::fs::read(downloads.join("tmp.flac")).unwrap();
    std::fs::remove_file(downloads.join("tmp.flac")).unwrap();
    b.extend_from_slice(&[0u8; 16]); // different bytes, still a readable FLAC
    std::fs::write(downloads.join("Fresh Promo.flac"), b).unwrap();

    let args = json!({"source": downloads, "root_id": 1, "template": "Inbox/{genre}", "crate_name": "New this week"});
    let plan = call(&app, "intake_plan", args.clone());
    let items = plan["items"].as_array().unwrap();
    assert_eq!(items.len(), 2);
    let owned = items
        .iter()
        .find(|i| i["from"].as_str().unwrap().ends_with("(1).m4a"))
        .unwrap();
    assert_eq!(owned["status"], "owned");
    let fresh = items
        .iter()
        .find(|i| i["from"].as_str().unwrap().ends_with("Fresh Promo.flac"))
        .unwrap();
    assert_eq!(fresh["status"], "ready", "{fresh}");
    assert!(fresh["to"].as_str().unwrap().contains("Inbox"));
    let mut start = args.clone();
    start["chosen"] = json!([fresh["from"]]);
    start["approved"] = json!(true);
    // File changes must be on.
    assert!(app.dispatch("intake_start", start.clone()).is_err());
    call(
        &app,
        "set_setting",
        json!({"key": "allow_file_changes", "value": true}),
    );
    let src_before = snapshot(&downloads);
    call(&app, "intake_start", start);
    let st = wait(&app, "intake");
    assert_eq!(st["state"], "completed", "{st}");
    assert_eq!(st["result"]["added"], 1, "{st}");
    assert_eq!(snapshot(&downloads), src_before, "downloads are only read");
    assert!(Path::new(fresh["to"].as_str().unwrap()).is_file());
    let crates = call(&app, "list_crates", json!({}));
    let c = crates
        .as_array()
        .unwrap()
        .iter()
        .find(|c| c["name"] == "New this week")
        .unwrap();
    assert_eq!(c["track_count"], 1);
    // Running the same plan again: the copied file is now owned.
    let again = call(&app, "intake_plan", args);
    assert!(
        again["items"]
            .as_array()
            .unwrap()
            .iter()
            .all(|i| i["status"] != "ready"),
        "{again}"
    );
}
