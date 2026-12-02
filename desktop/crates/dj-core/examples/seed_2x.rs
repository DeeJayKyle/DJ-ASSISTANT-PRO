//! Writes a DJ Assistant 2.x-shaped data folder (schema 9 catalogue with a
//! track, ratings, a crate and settings, plus accounts.json) for the
//! installer upgrade test in CI. Synthetic data only.
//!
//!   cargo run -p dj-core --example seed_2x -- <2.x data folder>
use rusqlite::Connection;
use std::path::PathBuf;

fn main() {
    let dir = PathBuf::from(std::env::args().nth(1).expect("pass the 2.x data folder"));
    std::fs::create_dir_all(&dir).unwrap();
    let p = dir.join("catalogue.sqlite3");
    assert!(!p.exists(), "{} exists; not overwriting it", p.display());
    let c = Connection::open(&p).unwrap();
    for sql in &dj_core::db::MIGRATIONS[..9] {
        c.execute_batch(sql).unwrap();
    }
    c.pragma_update(None, "user_version", 9).unwrap();
    c.execute_batch(
        "INSERT INTO library_roots(id, path, path_key, added_at) VALUES (7, 'C:\\Music', 'c:\\music', 1);
         INSERT INTO tracks(id, uid, root_id, path, path_key, rel_path, file_name, extension, file_size, read_status, first_seen_at, last_seen_at, title, artist)
           VALUES (42, 'u42', 7, 'C:\\Music\\Ünï – a.mp3', 'c:\\music\\ünï – a.mp3', 'Ünï – a.mp3', 'Ünï – a.mp3', 'mp3', 10, 'ok', 1, 1, 'Ünï', 'Test Artist');
         INSERT INTO track_user(track_id, rating, notes, event, updated_at) VALUES (42, 5, 'peak time', 'Wedding', 1);
         INSERT INTO crates(id, name, kind, created_at, updated_at) VALUES (3, 'Warm up', 'manual', 1, 1);
         INSERT INTO crate_tracks(crate_id, track_id, position, added_at) VALUES (3, 42, 0, 1);
         INSERT INTO settings(key, value) VALUES ('theme','light'),('allow_file_changes','1');",
    )
    .unwrap();
    drop(c);
    std::fs::write(
        dir.join("accounts.json"),
        r#"{"accounts":[{"id":"main","name":"My library"}],"last":"main"}"#,
    )
    .unwrap();
    println!("seeded {}", p.display());
}
