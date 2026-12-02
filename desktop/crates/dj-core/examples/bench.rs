//! Measure startup, scan, search and analysis on a synthetic library.
//!
//!   python scripts/synth_library.py /tmp/lib --tracks 20000
//!   cargo run --release -p dj-core --example bench -- /tmp/lib /tmp/bench-data [analyse_n]
//!
//! Writes only inside the data folder given. Prints a JSON report.
use dj_core::api::App;
use serde_json::{json, Value};
use std::time::{Duration, Instant};

fn peak_rss_mb() -> Option<f64> {
    let s = std::fs::read_to_string("/proc/self/status").ok()?;
    let l = s.lines().find(|l| l.starts_with("VmHWM:"))?;
    Some(l.split_whitespace().nth(1)?.parse::<f64>().ok()? / 1024.0)
}

fn pct(mut v: Vec<f64>, p: f64) -> f64 {
    v.sort_by(|a, b| a.partial_cmp(b).unwrap());
    v[((v.len() as f64 - 1.0) * p).round() as usize]
}

fn wait(app: &App, kind: &str) {
    loop {
        let s = if kind == "scan" { app.dispatch("scan_status", json!({})).unwrap() } else { app.dispatch("job_status", json!({"kind": kind})).unwrap() };
        let st = s["state"].as_str().unwrap_or("");
        if st != "running" && st != "paused" && st != "idle" { break; }
        std::thread::sleep(Duration::from_millis(50));
    }
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let (lib, data) = (std::path::PathBuf::from(&a[1]), std::path::PathBuf::from(&a[2]));
    let analyse_n: usize = a.get(3).and_then(|s| s.parse().ok()).unwrap_or(200);
    std::fs::create_dir_all(&data).unwrap();
    let db = data.join("catalogue.sqlite3");
    let _ = std::fs::remove_file(&db);
    let mut r = serde_json::Map::new();

    let t = Instant::now();
    let app = App::open(&db).unwrap();
    r.insert("open_empty_ms".into(), json!(t.elapsed().as_millis()));
    app.dispatch("set_setting", json!({"key": "auto_prep", "value": false})).unwrap();
    app.dispatch("add_root", json!({"path": lib.to_string_lossy()})).unwrap();

    let t = Instant::now();
    app.dispatch("start_scan", json!({"root_ids": null})).unwrap();
    wait(&app, "scan");
    let full = t.elapsed();
    let st = app.dispatch("stats", json!({})).unwrap();
    let n = st["tracks"].as_f64().unwrap();
    r.insert("tracks".into(), st["tracks"].clone());
    r.insert("scan_full_s".into(), json!(full.as_secs_f64()));
    r.insert("scan_files_per_s".into(), json!(n / full.as_secs_f64()));

    let t = Instant::now();
    app.dispatch("start_scan", json!({"root_ids": null})).unwrap();
    wait(&app, "scan");
    r.insert("rescan_unchanged_s".into(), json!(t.elapsed().as_secs_f64()));
    drop(app);

    let t = Instant::now();
    let app = App::open(&db).unwrap();
    app.dispatch("stats", json!({})).unwrap();
    app.dispatch("search", json!({"query": {"limit": 200}})).unwrap();
    r.insert("reopen_and_first_page_ms".into(), json!(t.elapsed().as_secs_f64() * 1000.0));

    let queries: Vec<Value> = vec![
        json!({"limit": 200}),
        json!({"text": "night", "limit": 200}),
        json!({"text": "café", "limit": 200}),
        json!({"text": "collective groove", "limit": 200}),
        json!({"sort": "bpm", "desc": true, "limit": 200}),
        json!({"filters": {"match": "all", "rules": [{"kind": "condition", "field": "genre", "op": "equals", "value": "House"}, {"kind": "condition", "field": "bpm", "op": "between", "value": [120, 128]}]}, "limit": 200}),
        json!({"filters": {"match": "all", "rules": [{"kind": "condition", "field": "decade", "op": "eq", "value": 1990}]}, "sort": "title", "limit": 200, "offset": 5000}),
    ];
    let mut times = vec![];
    for _ in 0..20 {
        for q in &queries {
            let t = Instant::now();
            app.dispatch("search", json!({"query": q})).unwrap();
            times.push(t.elapsed().as_secs_f64() * 1000.0);
        }
    }
    r.insert("search_ms_p50".into(), json!(pct(times.clone(), 0.5)));
    r.insert("search_ms_p95".into(), json!(pct(times.clone(), 0.95)));
    r.insert("search_ms_max".into(), json!(pct(times, 1.0)));

    let ids: Vec<i64> = app.dispatch("search", json!({"query": {"limit": analyse_n}})).unwrap()["rows"].as_array().unwrap().iter().map(|x| x["id"].as_i64().unwrap()).collect();
    let t = Instant::now();
    app.dispatch("start_analysis", json!({"ids": ids, "force": true})).unwrap();
    wait(&app, "analysis");
    let el = t.elapsed().as_secs_f64();
    r.insert("analysed".into(), json!(ids.len()));
    r.insert("analysis_s".into(), json!(el));
    r.insert("analysis_tracks_per_s".into(), json!(ids.len() as f64 / el));
    r.insert("peak_rss_mb".into(), json!(peak_rss_mb()));
    r.insert("db_mb".into(), json!(std::fs::metadata(&db).map(|m| m.len() as f64 / 1e6).unwrap_or(0.0)));
    println!("{}", serde_json::to_string_pretty(&Value::Object(r)).unwrap());
}
