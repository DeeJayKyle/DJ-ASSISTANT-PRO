//! Integration tests for the 3.0 library tools (catalogue-only features):
//! missing-track relinking, duplicate review, versions, crate manager,
//! playlist to crate and riddim matching. Run on copies of the fixtures.
mod common;
use common::*;
use serde_json::{json, Value};
use std::path::Path;

fn id_of(app: &dj_core::App, file: &str) -> i64 {
    find(
        &search(app, json!({"limit": 200, "include_missing": true})),
        file,
    )["id"]
        .as_i64()
        .unwrap()
}

#[test]
fn moved_track_is_relinked_keeping_crates_and_edits_then_undone() {
    let e = env();
    let app = e.app();
    add_and_scan(&app, &e.music);
    let total = search(&app, json!({}))["total"].clone();
    let id = id_of(&app, "Lagos Lights - Sunrise Groove.mp3");
    call(
        &app,
        "update_user_fields",
        json!({"ids": [id], "patch": {"energy": 9, "mood": "Sunset"}}),
    );
    let c = call(
        &app,
        "create_crate",
        json!({"input": {"name": "Warm-up", "kind": "manual"}}),
    );
    call(&app, "crate_add", json!({"crate_id": c["id"], "ids": [id]}));

    // The DJ moves and renames the file outside the app.
    let old = e.music.join("Afrobeats/Lagos Lights - Sunrise Groove.mp3");
    std::fs::create_dir_all(e.music.join("Sorted/Afro")).unwrap();
    let new = e
        .music
        .join("Sorted/Afro/Lagos Lights - Sunrise Groove.mp3");
    std::fs::rename(&old, &new).unwrap();
    scan(&app);
    let before = snapshot(&e.music);

    let cands = call(&app, "relink_candidates", json!({}));
    let item = cands
        .as_array()
        .unwrap()
        .iter()
        .find(|m| m["id"] == id)
        .expect("missing track listed");
    assert_eq!(item["crates"], 1);
    assert_eq!(item["has_edits"], true);
    let best = &item["candidates"][0];
    assert_eq!(Path::new(best["path"].as_str().unwrap()), new.as_path());
    assert_eq!(best["confidence"], "high");
    assert!(best["reasons"].to_string().contains("Same file size"));
    // The identical copy elsewhere is offered too, but flagged as an older copy.
    assert!(item["candidates"]
        .as_array()
        .unwrap()
        .iter()
        .any(|c| c["older_copy"] == true));

    // Approval is required.
    assert!(app
        .dispatch(
            "relink_apply",
            json!({"pairs": [{"old_id": id, "new_id": best["id"]}]})
        )
        .is_err());
    let res = call(
        &app,
        "relink_apply",
        json!({"approved": true, "pairs": [{"old_id": id, "new_id": best["id"]}]}),
    );
    assert_eq!(res["relinked"].as_array().unwrap().len(), 1);
    // Same entry (id), new place, crates and edits kept, nothing duplicated.
    let d = call(&app, "track_detail", json!({"id": id}));
    assert_eq!(Path::new(d["row"]["path"].as_str().unwrap()), new.as_path());
    assert_eq!(d["row"]["status"], "ok");
    assert_eq!(d["row"]["energy"], 9);
    assert_eq!(search(&app, json!({"crate_id": c["id"]}))["total"], 1);
    assert_eq!(search(&app, json!({}))["total"], total);
    assert_eq!(snapshot(&e.music), before, "relinking must not touch files");
    // A rescan leaves it alone.
    scan(&app);
    assert_eq!(search(&app, json!({}))["total"], total);

    // Undo puts the entry back at its old (missing) place.
    let h = call(&app, "relink_history", json!({}));
    let rid = h[0]["id"].clone();
    call(&app, "relink_undo", json!({"id": rid}));
    let d = call(&app, "track_detail", json!({"id": id}));
    assert_eq!(Path::new(d["row"]["path"].as_str().unwrap()), old.as_path());
    assert_eq!(d["row"]["status"], "missing");
    assert!(app.dispatch("relink_undo", json!({"id": rid})).is_err());
}

#[test]
fn duplicate_review_suggests_a_keeper_with_reasons() {
    let e = env();
    let app = e.app();
    add_and_scan(&app, &e.music);
    let a = id_of(&app, "Lagos Lights - Sunrise Groove.mp3");
    let b = id_of(&app, "Sunrise Groove (copy).mp3");
    let c = call(
        &app,
        "create_crate",
        json!({"input": {"name": "Peak", "kind": "manual"}}),
    );
    call(&app, "crate_add", json!({"crate_id": c["id"], "ids": [b]}));
    let r = call(&app, "dup_review", json!({"ids": [a, b]}));
    assert_eq!(r["copies"].as_array().unwrap().len(), 2);
    // Same file twice: the copy that's in a crate wins.
    assert_eq!(r["suggested_keep"], b);
    assert!(r["summary"].as_str().unwrap().contains("in 1 crate"));
    assert!(r["copies"][1]["crates"][0] == "Peak");
    assert!(app.dispatch("dup_review", json!({"ids": [a]})).is_err());
    // Existing duplicate groups still work and accept audio keys.
    call(&app, "duplicates", json!({}));
    call(
        &app,
        "set_dup_decision",
        json!({"key": "audio:1,2", "decision": "not_duplicate"}),
    );
}

#[test]
fn versions_are_grouped_apart_from_copies() {
    let e = env();
    let app = e.app();
    add_and_scan(&app, &e.music);
    let works = call(&app, "versions", json!({}));
    let w = works
        .as_array()
        .unwrap()
        .iter()
        .find(|w| w["title"].as_str().unwrap_or("").contains("sunrise groove"))
        .unwrap_or_else(|| panic!("{works}"));
    let fams: Vec<&str> = w["versions"]
        .as_array()
        .unwrap()
        .iter()
        .map(|v| v["family"].as_str().unwrap())
        .collect();
    assert_eq!(fams[0], "Original");
    assert!(fams.contains(&"Remix"), "{fams:?}");
    assert!(fams.contains(&"Live / acoustic"), "{fams:?}");
    let remix = w["versions"]
        .as_array()
        .unwrap()
        .iter()
        .find(|v| v["family"] == "Remix")
        .unwrap();
    assert_eq!(remix["detail"], "Kofi Remix");
    // The original has more than one copy, which is flagged for the duplicate finder.
    assert_eq!(w["has_copies"], true);
}

#[test]
fn crate_manager_finds_empty_crates_and_merges_without_touching_files() {
    let e = env();
    let app = e.app();
    add_and_scan(&app, &e.music);
    let before = snapshot(&e.music);
    let empty = call(
        &app,
        "create_crate",
        json!({"input": {"name": "Old ideas", "kind": "manual"}}),
    );
    let a = call(
        &app,
        "create_crate",
        json!({"input": {"name": "Afro A", "kind": "manual"}}),
    );
    let b = call(
        &app,
        "create_crate",
        json!({"input": {"name": "Afro B", "kind": "manual"}}),
    );
    let t1 = id_of(&app, "Night Market (Clean).mp3");
    let t2 = id_of(&app, "Sunrise Groove (Live).mp3");
    call(&app, "crate_add", json!({"crate_id": a["id"], "ids": [t1]}));
    call(
        &app,
        "crate_add",
        json!({"crate_id": b["id"], "ids": [t1, t2]}),
    );
    let tree = call(&app, "crate_tree", json!({}));
    let node = |id: &Value| {
        tree.as_array()
            .unwrap()
            .iter()
            .find(|n| &n["id"] == id)
            .unwrap()
            .clone()
    };
    assert_eq!(node(&empty["id"])["issues"], json!(["empty"]));
    assert_eq!(node(&a["id"])["issues"], json!([]));

    let r = call(
        &app,
        "crate_delete_empty",
        json!({"ids": [empty["id"], a["id"]]}),
    );
    assert_eq!(r["deleted"], json!([empty["id"]]));
    assert_eq!(r["skipped"], json!([a["id"]]));

    let r = call(
        &app,
        "crate_merge",
        json!({"target": a["id"], "sources": [b["id"]]}),
    );
    assert_eq!(r["merged"], 1);
    assert_eq!(search(&app, json!({"crate_id": a["id"]}))["total"], 2);
    assert!(app
        .dispatch(
            "crate_merge",
            json!({"target": a["id"], "sources": [a["id"]]})
        )
        .is_err());
    assert_eq!(snapshot(&e.music), before);
}

#[test]
fn serato_crate_tree_is_read_only_and_flags_problems() {
    let e = env();
    let app = e.app();
    add_and_scan(&app, &e.music);
    let serato = e.music.join("_Serato_");
    std::fs::create_dir_all(serato.join("Subcrates")).unwrap();
    let real = e.music.join("Afrobeats/Night Market (Clean).mp3");
    let gone = e.music.join("Afrobeats/Gone.mp3");
    std::fs::write(
        serato.join("Subcrates/House%%Deep.crate"),
        dj_core::serato::build_crate_for_tests(&[real.to_str().unwrap(), gone.to_str().unwrap()]),
    )
    .unwrap();
    std::fs::write(
        serato.join("Subcrates/Unused.crate"),
        dj_core::serato::build_crate_for_tests(&[]),
    )
    .unwrap();
    std::fs::write(
        serato.join("neworder.pref"),
        "[begin record]\n[crate]House%%Deep\n[end record]\n",
    )
    .unwrap();
    let before = snapshot(&serato);
    let t = call(
        &app,
        "serato_crate_tree",
        json!({"path": serato.to_str().unwrap()}),
    );
    let crates = t["crates"].as_array().unwrap();
    let deep = crates.iter().find(|c| c["path"] == "House / Deep").unwrap();
    assert_eq!(deep["tracks"], 2);
    assert_eq!(deep["in_library"], 1);
    assert_eq!(deep["missing"], 1);
    assert_eq!(deep["not_in_order"], false);
    let unused = crates.iter().find(|c| c["path"] == "Unused").unwrap();
    assert_eq!(unused["empty"], true);
    assert_eq!(unused["not_in_order"], true);
    assert_eq!(t["empty"], 1);
    assert_eq!(
        snapshot(&serato),
        before,
        "Serato's folder must only be read"
    );
}

#[test]
fn playlist_csv_and_m3u_become_a_crate_with_missing_listed() {
    let e = env();
    let app = e.app();
    add_and_scan(&app, &e.music);
    let csv = "\u{feff}Track URI,Track Name,Artist Name(s),Album Name\n\
               spotify:track:1,Sunrise Groove (feat. Ada),Lagos Lights;Ada,Coast\n\
               spotify:track:2,\"Never Owned, Part 2\",Nobody Here,X\n";
    let m = call(&app, "playlist_match", json!({"text": csv}));
    assert_eq!(m["format"], "csv");
    assert_eq!(m["missing"], 1, "{m}");
    let owned: Vec<i64> = m["lines"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|l| l["status"] != "missing")
        .filter_map(|l| l["track_id"].as_i64())
        .collect();
    assert_eq!(owned.len(), 1, "{m}");

    let real = e.music.join("House/Neon Steps.m4a");
    let m3u = format!("#EXTM3U\n#EXTINF:200,Someone - Neon Steps\n{}\n#EXTINF:100,Ghost - Track\nC:\\nope\\ghost.mp3\n", real.display());
    let m2 = call(&app, "playlist_match", json!({"text": m3u}));
    assert_eq!(m2["format"], "m3u");
    assert!(m2["owned"].as_i64().unwrap() >= 1, "{m2}");

    let r = call(
        &app,
        "playlist_create_crate",
        json!({"name": "From Spotify", "ids": owned}),
    );
    assert_eq!(r["added"], 1);
    assert_eq!(search(&app, json!({"crate_id": r["crate_id"]}))["total"], 1);
    assert!(app
        .dispatch("playlist_create_crate", json!({"name": "Empty", "ids": []}))
        .is_err());
    // Spotify needs the service switched on first.
    assert!(app
        .dispatch(
            "playlist_spotify",
            json!({"link": "https://open.spotify.com/playlist/abc123"})
        )
        .is_err());
}

#[test]
fn riddim_groups_are_reviewed_and_tagged() {
    let e = env();
    let app = e.app();
    add_and_scan(&app, &e.music);
    let a = id_of(&app, "Night Market (Clean).mp3");
    let b = id_of(&app, "Basement Hours.mp3");
    let c = id_of(&app, "Mirrorball.ogg");
    call(
        &app,
        "update_user_fields",
        json!({"ids": [a], "patch": {"title": "Wine Up (Diwali Riddim)"}}),
    );
    call(
        &app,
        "update_user_fields",
        json!({"ids": [b], "patch": {"album": "Diwali Riddim"}}),
    );
    let g = call(&app, "riddims", json!({}));
    let grp = g
        .as_array()
        .unwrap()
        .iter()
        .find(|x| x["key"] == "diwali")
        .unwrap_or_else(|| panic!("{g}"));
    assert_eq!(grp["members"].as_array().unwrap().len(), 2);
    // Confirm a third track by hand: it gets a tag and joins the group.
    call(
        &app,
        "riddim_review",
        json!({"ids": [c], "name": "Diwali", "decision": "confirmed"}),
    );
    let g = call(&app, "riddims", json!({}));
    let grp = g
        .as_array()
        .unwrap()
        .iter()
        .find(|x| x["key"] == "diwali")
        .unwrap();
    assert_eq!(grp["members"].as_array().unwrap().len(), 3);
    assert!(call(&app, "track_detail", json!({"id": c}))["row"]["tags"]
        .to_string()
        .contains("Riddim: Diwali"));
    // Rejecting two leaves fewer than two members, so the group goes.
    call(
        &app,
        "riddim_review",
        json!({"ids": [b, c], "name": "Diwali Riddim", "decision": "rejected"}),
    );
    let g = call(&app, "riddims", json!({}));
    assert!(
        g.as_array().unwrap().iter().all(|x| x["key"] != "diwali"),
        "{g}"
    );
}

/// 16-bit mono WAV: a melody of changing tones, scaled by `gain`.
fn write_wav(path: &std::path::Path, secs: u32, gain: f32, seed: u32) {
    let sr = 22050u32;
    let n = sr * secs;
    let mut data = Vec::with_capacity(n as usize * 2);
    let notes = [220.0f32, 277.2, 329.6, 392.0, 440.0, 523.3, 587.3, 659.3];
    for i in 0..n {
        let t = i as f32 / sr as f32;
        let step = (t * 3.0) as u32;
        let f = notes[((step.wrapping_mul(seed) ^ (step >> 1)) % 8) as usize];
        let v = ((2.0 * std::f32::consts::PI * f * t).sin() * 0.25
            + (2.0 * std::f32::consts::PI * f * 1.5 * t).sin() * 0.15)
            * gain;
        data.extend(((v * 32767.0) as i16).to_le_bytes());
    }
    let mut w = Vec::new();
    w.extend(b"RIFF");
    w.extend((36 + data.len() as u32).to_le_bytes());
    w.extend(b"WAVEfmt ");
    w.extend(16u32.to_le_bytes());
    w.extend(1u16.to_le_bytes());
    w.extend(1u16.to_le_bytes());
    w.extend(sr.to_le_bytes());
    w.extend((sr * 2).to_le_bytes());
    w.extend(2u16.to_le_bytes());
    w.extend(16u16.to_le_bytes());
    w.extend(b"data");
    w.extend((data.len() as u32).to_le_bytes());
    w.extend(data);
    std::fs::write(path, w).unwrap();
}

#[test]
fn same_audio_under_different_names_is_found_by_fingerprint() {
    let tmp = tempfile::tempdir().unwrap();
    let music = tmp.path().join("Music");
    std::fs::create_dir_all(&music).unwrap();
    write_wav(&music.join("track01.wav"), 40, 1.0, 5);
    write_wav(&music.join("Unknown Artist - New Song.wav"), 40, 0.8, 5);
    write_wav(&music.join("something else.wav"), 40, 1.0, 11);
    let app = dj_core::App::open(&tmp.path().join("data/cat.sqlite3")).unwrap();
    call(
        &app,
        "set_setting",
        json!({"key": "auto_prep", "value": false}),
    );
    add_and_scan(&app, &music);
    call(&app, "start_analysis", json!({}));
    app.jobs().wait("analysis");
    let groups = call(&app, "duplicates", json!({}));
    let audio: Vec<&Value> = groups
        .as_array()
        .unwrap()
        .iter()
        .filter(|g| g["kind"] == "audio")
        .collect();
    assert_eq!(audio.len(), 1, "{groups}");
    let mut names: Vec<String> = audio[0]["tracks"]
        .as_array()
        .unwrap()
        .iter()
        .map(|t| t["file_name"].as_str().unwrap().to_string())
        .collect();
    names.sort();
    assert_eq!(names, vec!["Unknown Artist - New Song.wav", "track01.wav"]);
    let ids: Vec<i64> = audio[0]["tracks"]
        .as_array()
        .unwrap()
        .iter()
        .map(|t| t["id"].as_i64().unwrap())
        .collect();
    let r = call(&app, "dup_review", json!({"ids": ids}));
    assert!(
        r["copies"][1]["audio_vs_first"].as_f64().unwrap() > 0.88,
        "{r}"
    );
}
