//! Integration tests for the 3.0 batch tag editor, the read-only cue
//! overview, and the USB pack with a rekordbox.xml.
mod common;
use common::*;
use serde_json::{json, Value};
use std::path::Path;

fn ids(app: &dj_core::App, names: &[&str]) -> Vec<i64> {
    let page = search(app, json!({"limit": 200}));
    names
        .iter()
        .map(|n| find(&page, n)["id"].as_i64().unwrap())
        .collect()
}

fn row(rows: &Value, id: i64) -> &Value {
    rows.as_array()
        .unwrap()
        .iter()
        .find(|r| r["id"] == id)
        .unwrap()
}

#[test]
fn batch_edits_save_together_and_undo_exactly() {
    let e = env();
    let app = e.app();
    add_and_scan(&app, &e.music);
    let t = ids(&app, &["Neon Steps.m4a", "Low Tide.flac"]);
    let before = call(&app, "tag_rows", json!({"ids": t}));
    let genre_before = row(&before, t[1])["values"]["genre"].clone();
    assert!(row(&before, t[0])["own"].as_array().unwrap().is_empty());

    // One bad value: nothing is saved.
    assert!(app
        .dispatch(
            "tag_batch_apply",
            json!({"edits": [
                {"id": t[0], "field": "genre", "value": "Deep House"},
                {"id": t[1], "field": "energy", "value": 11}
            ]})
        )
        .is_err());
    assert!(app
        .dispatch(
            "tag_batch_apply",
            json!({"edits": [{"id": t[0], "field": "path", "value": "x"}]})
        )
        .is_err());
    assert_eq!(call(&app, "tag_rows", json!({"ids": t})), before);

    let files_before = snapshot(&e.music);
    let r = call(
        &app,
        "tag_batch_apply",
        json!({"label": "Fill genre", "edits": [
            {"id": t[0], "field": "genre", "value": "Deep House"},
            {"id": t[1], "field": "genre", "value": "Deep House"},
            {"id": t[0], "field": "bpm", "value": "122.5"},
            {"id": t[1], "field": "color", "value": "Blue"},
            {"id": t[0], "field": "rating", "value": 4}
        ]}),
    );
    assert_eq!(r["changed"], 5, "{r}");
    assert_eq!(
        snapshot(&e.music),
        files_before,
        "only the catalogue changes"
    );
    let after = call(&app, "tag_rows", json!({"ids": t}));
    assert_eq!(row(&after, t[0])["values"]["genre"], "Deep House");
    assert_eq!(row(&after, t[0])["values"]["bpm"], 122.5);
    assert_eq!(row(&after, t[1])["values"]["color"], "blue");
    assert!(row(&after, t[0])["own"]
        .as_array()
        .unwrap()
        .contains(&json!("genre")));
    let batch = r["batch_id"].as_i64().unwrap();

    // Saving the same values again changes nothing and adds no history.
    let again = call(
        &app,
        "tag_batch_apply",
        json!({"edits": [{"id": t[0], "field": "genre", "value": "Deep House"}]}),
    );
    assert_eq!(again["changed"], 0);
    assert_eq!(
        call(&app, "tag_batch_history", json!({}))
            .as_array()
            .unwrap()
            .len(),
        1
    );

    // A later edit to one value is kept when the batch is undone.
    call(
        &app,
        "update_user_fields",
        json!({"ids": [t[1]], "patch": {"genre": "Afro House"}}),
    );
    let u = call(&app, "tag_batch_undo", json!({"batch_id": batch}));
    assert_eq!(u["restored"], 4, "{u}");
    assert_eq!(u["kept_newer"], 1, "{u}");
    let undone = call(&app, "tag_rows", json!({"ids": t}));
    assert_eq!(row(&undone, t[0]), row(&before, t[0]), "back exactly");
    assert_eq!(row(&undone, t[1])["values"]["genre"], "Afro House");
    assert_ne!(row(&undone, t[1])["values"]["genre"], genre_before);
    assert!(row(&undone, t[1])["values"]["color"].is_null());
    assert!(app
        .dispatch("tag_batch_undo", json!({"batch_id": batch}))
        .is_err());
    assert!(call(&app, "tag_batch_history", json!({}))[0]["undone_at"].is_i64());
}

#[test]
fn cue_overview_only_reads() {
    let e = env();
    let app = e.app();
    add_and_scan(&app, &e.music);
    let t = ids(&app, &["Neon Steps.m4a", "Low Tide.flac"]);
    let before = snapshot(&e.music);
    let o = call(&app, "cue_overview", json!({"ids": t}));
    assert_eq!(o["tracks"].as_array().unwrap().len(), 2);
    assert_eq!(
        o["with_cues"].as_i64().unwrap() + o["without_cues"].as_i64().unwrap(),
        2
    );
    assert_eq!(snapshot(&e.music), before);
}

#[test]
fn usb_pack_writes_folders_playlists_and_a_rekordbox_xml_for_the_copies() {
    let e = env();
    let app = e.app();
    add_and_scan(&app, &e.music);
    let t = ids(&app, &["Neon Steps.m4a", "Low Tide.flac"]);
    let usb = e._tmp.path().join("USB");
    std::fs::create_dir_all(&usb).unwrap();
    // Two crates, one track in both: copied once, listed in both playlists.
    let house = call(
        &app,
        "create_crate",
        json!({"input": {"name": "House", "kind": "manual"}}),
    );
    let chill = call(
        &app,
        "create_crate",
        json!({"input": {"name": "Chill", "kind": "manual"}}),
    );
    call(
        &app,
        "crate_add",
        json!({"crate_id": house["id"], "ids": [t[0]]}),
    );
    call(
        &app,
        "crate_add",
        json!({"crate_id": chill["id"], "ids": [t[1], t[0]]}),
    );
    let layout = call(
        &app,
        "usb_layout",
        json!({"crate_ids": [house["id"], chill["id"]]}),
    );
    assert_eq!(layout["items"].as_array().unwrap().len(), 2, "{layout}");
    assert_eq!(layout["playlists"].as_array().unwrap().len(), 2, "{layout}");
    let mut options =
        json!({"items": layout["items"], "playlists": layout["playlists"], "rekordbox_xml": true});
    options["zip"] = json!(false);
    let p = call(
        &app,
        "gigpack_preview",
        json!({"dest": usb, "name": "DJ Assistant USB", "options": options}),
    );
    assert!(p["plan"]["warnings"].to_string().contains("untested"));
    let before = snapshot(&e.music);
    call(&app, "gigpack_start", json!({"token": p["token"]}));
    app.jobs().wait("gigpack");
    let st = call(&app, "job_status", json!({"kind": "gigpack"}));
    assert_eq!(st["state"], "completed", "{st}");
    assert_eq!(snapshot(&e.music), before, "originals only read");
    let pack = Path::new(p["plan"]["pack_dir"].as_str().unwrap());
    assert!(pack.join("House/Neon Steps.m4a").is_file());
    assert!(pack.join("Playlists/Chill.m3u8").is_file());
    let xml = std::fs::read_to_string(pack.join("rekordbox.xml")).unwrap();
    assert!(xml.contains("<COLLECTION Entries=\"2\">"), "{xml}");
    assert!(
        xml.contains("Name=\"Chill\" Type=\"1\" KeyType=\"0\" Entries=\"2\""),
        "{xml}"
    );
    // Locations point at the USB copies, not the library.
    let usb_url = dj_core::dj_export::file_url(&pack.to_string_lossy());
    assert_eq!(xml.matches("Location=").count(), 2);
    assert_eq!(xml.matches(usb_url.as_str()).count(), 2, "{xml}");
    let lib_url = dj_core::dj_export::file_url(&e.music.to_string_lossy());
    assert!(!xml.contains(lib_url.as_str()));

    // ZIP packs don't get one.
    let mut zopt = options.clone();
    zopt["zip"] = json!(true);
    let z = call(
        &app,
        "gigpack_preview",
        json!({"dest": usb, "name": "Zip pack", "options": zopt}),
    );
    assert_eq!(z["plan"]["rekordbox_xml"], false);
}
