//! The 2.x auto-reorganiser (`crate_tree.dart`): a nested crate template such
//! as Genre → Decade → Energy turns the library into a tree of Serato crates
//! (`Root%%House%%1990s%%Energy 7-8`), each sorted harmonically (Camelot key
//! round the wheel, then BPM), and written into Serato in one go.
use crate::db;
use crate::error::{invalid, Result};
use crate::library::FROM;
use crate::rules::{self, RuleSet};
use crate::serato_crates::{camelot_sort_key, crate_file_name, SeratoLib};
use rusqlite::{params_from_iter, Connection};
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use std::collections::BTreeMap;

/// What a level can split by, with its label.
pub const TREE_FIELDS: &[(&str, &str)] = &[
    ("genre", "Genre"),
    ("decade", "Decade"),
    ("year", "Year"),
    ("energy", "Energy"),
    ("bpm", "BPM range"),
    ("key", "Key (Camelot)"),
    ("mood", "Mood"),
    ("event", "Event"),
    ("label", "Record label"),
    ("artist", "Artist"),
];

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct TreeLevel {
    pub field: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub step: Option<i64>,
}

fn yes() -> bool {
    true
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct TreePlan {
    pub root: String,
    pub levels: Vec<TreeLevel>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rules: Option<Value>,
    #[serde(default = "yes")]
    pub include_unknown: bool,
}

/// Ready-made templates offered first.
pub fn presets() -> Vec<(&'static str, Vec<TreeLevel>)> {
    let l = |f: &str| TreeLevel { field: f.into(), step: None };
    vec![
        ("Genre → Decade → Energy", vec![l("genre"), l("decade"), l("energy")]),
        ("Genre → BPM range", vec![l("genre"), l("bpm")]),
        ("Energy → Key", vec![l("energy"), l("key")]),
        ("Event → Genre", vec![l("event"), l("genre")]),
    ]
}

#[derive(Debug, Clone, Serialize)]
pub struct TreeCrate {
    /// Full name ("Root%%House%%1990s").
    pub name: String,
    pub label: String,
    pub depth: usize,
    /// Track paths in harmonic order.
    pub paths: Vec<String>,
}

fn text(v: &Value) -> Option<String> {
    let s = match v {
        Value::Null => return None,
        Value::String(s) => s.trim().to_string(),
        other => other.to_string(),
    };
    (!s.is_empty()).then_some(s)
}

/// The crate a track falls in at `level`, or None when it has no value.
pub fn bucket_of(level: &TreeLevel, v: &Map<String, Value>) -> Option<String> {
    let get = |k: &str| v.get(k).cloned().unwrap_or(Value::Null);
    match level.field.as_str() {
        "decade" => get("year").as_f64().map(|y| y as i64).filter(|y| *y >= 1900).map(|y| format!("{}s", y / 10 * 10)),
        "year" => get("year").as_f64().map(|y| y as i64).filter(|y| *y >= 1900).map(|y| y.to_string()),
        "energy" => {
            let e = get("energy").as_f64()?.round() as i64;
            let step = level.step.unwrap_or(2);
            let lo = (e - 1).div_euclid(step) * step + 1;
            let hi = (lo + step - 1).clamp(lo, 10);
            Some(if step <= 1 { format!("Energy {e}") } else { format!("Energy {lo}-{hi}") })
        }
        "bpm" => {
            let b = get("bpm").as_f64().filter(|b| *b > 0.0)?.round() as i64;
            let step = level.step.unwrap_or(5);
            let lo = b.div_euclid(step) * step;
            Some(if step <= 1 { format!("{lo} BPM") } else { format!("{lo}-{} BPM", lo + step - 1) })
        }
        f => text(&get(f)),
    }
}

fn unknown(field: &str) -> String {
    match field {
        "genre" => "No genre".into(),
        "decade" | "year" => "No year".into(),
        "energy" => "No energy".into(),
        "bpm" => "No BPM".into(),
        "key" => "No key".into(),
        "label" => "No label".into(),
        f => format!("No {}", f.to_lowercase()),
    }
}

/// Sort key for crate names inside one parent: numbers in order, Camelot
/// keys round the wheel, the "No …" crate last.
fn name_key(name: &str) -> String {
    if name.starts_with("No ") {
        return format!("~{name}");
    }
    // a bare key like "8A" (not "Energy 8")
    let is_key = name.len() <= 3 && name.ends_with(['A', 'B']) && name[..name.len() - 1].chars().all(|c| c.is_ascii_digit());
    if is_key {
        if let Some(c) = camelot_sort_key(Some(name)) {
            return format!("{c:04}");
        }
    }
    let digits: String = name.chars().skip_while(|c| !c.is_ascii_digit()).take_while(|c| c.is_ascii_digit()).collect();
    if !digits.is_empty() {
        return format!("{digits:0>6}{name}").to_lowercase();
    }
    name.to_lowercase()
}

fn harmonic(a: (Option<i64>, Option<f64>), b: (Option<i64>, Option<f64>)) -> std::cmp::Ordering {
    use std::cmp::Ordering::*;
    if a.0 != b.0 {
        return match (a.0, b.0) {
            (None, _) => Greater,
            (_, None) => Less,
            (Some(x), Some(y)) => x.cmp(&y),
        };
    }
    match (a.1, b.1) {
        (x, y) if x == y => Equal,
        (None, _) => Greater,
        (_, None) => Less,
        (Some(x), Some(y)) => x.partial_cmp(&y).unwrap_or(Equal),
    }
}

/// Works the tree out from the catalogue: every crate, parents first, each
/// sorted harmonically. Nothing is written.
pub fn build(conn: &Connection, plan: &TreePlan) -> Result<Vec<TreeCrate>> {
    let root: String = plan.root.split("%%").map(crate_file_name).filter(|x| !x.is_empty()).collect::<Vec<_>>().join("%%");
    if root.is_empty() {
        return invalid("Give the top crate a name.");
    }
    if plan.levels.is_empty() {
        return invalid("Choose at least one level.");
    }
    if plan.levels.len() > 5 {
        return invalid("Five levels at most.");
    }
    for l in &plan.levels {
        if !TREE_FIELDS.iter().any(|(f, _)| *f == l.field) {
            return invalid(format!("Unknown level \"{}\".", l.field));
        }
        if let Some(s) = l.step {
            if !(1..=50).contains(&s) {
                return invalid("A range must be between 1 and 50.");
            }
        }
    }
    let low = db::low_bitrate_threshold(conn)?;
    let mut where_sql = "t.presence='present' AND t.media_kind IS NOT 'video' AND t.removed_at IS NULL".to_string();
    let mut params = vec![];
    if let Some(r) = &plan.rules {
        let rs: RuleSet = serde_json::from_value(r.clone()).map_err(|e| crate::Error::Invalid(format!("rules: {e}")))?;
        if !rs.rules.is_empty() || !rs.exclude.is_empty() {
            let c = rules::compile(&rs, low, 0)?;
            where_sql = format!("{where_sql} AND ({})", c.sql);
            params = c.params;
        }
    }
    let sql = format!(
        "SELECT t.id, t.path, COALESCE(u.genre, t.genre), COALESCE(u.year, t.year), COALESCE(u.energy, a.energy), \
         COALESCE(u.bpm, t.bpm_tag, a.bpm), keynorm(COALESCE(u.musical_key, t.key_tag, a.camelot)), u.mood, u.event, \
         COALESCE(u.record_label, t.label), COALESCE(u.artist, t.artist) {FROM} WHERE {where_sql}"
    );
    let mut st = conn.prepare(&sql)?;
    let cols = ["genre", "year", "energy", "bpm", "key", "mood", "event", "label", "artist"];
    let tracks: Vec<(String, Map<String, Value>)> = st
        .query_map(params_from_iter(params.iter()), |r| {
            let mut m = Map::new();
            for (i, c) in cols.iter().enumerate() {
                let v: rusqlite::types::Value = r.get(i + 2)?;
                m.insert(
                    (*c).into(),
                    match v {
                        rusqlite::types::Value::Integer(i) => json!(i),
                        rusqlite::types::Value::Real(f) => json!(f),
                        rusqlite::types::Value::Text(s) => json!(s),
                        _ => Value::Null,
                    },
                );
            }
            Ok((r.get::<_, String>(1)?, m))
        })?
        .collect::<std::result::Result<_, _>>()?;
    let mut by: BTreeMap<String, Vec<usize>> = BTreeMap::new();
    for (i, (_, v)) in tracks.iter().enumerate() {
        let mut names = vec![root.clone()];
        let mut name = root.clone();
        let mut ok = true;
        for l in &plan.levels {
            let b = bucket_of(l, v).or_else(|| plan.include_unknown.then(|| unknown(&l.field)));
            let Some(b) = b else {
                ok = false;
                break;
            };
            name = format!("{name}%%{}", crate_file_name(&b));
            names.push(name.clone());
        }
        if ok {
            for n in names {
                by.entry(n).or_default().push(i);
            }
        }
    }
    let ordered = |ix: &[usize]| -> Vec<String> {
        let mut s: Vec<usize> = ix.to_vec();
        s.sort_by(|&a, &b| {
            let ka = (camelot_sort_key(tracks[a].1.get("key").and_then(|v| v.as_str())), tracks[a].1.get("bpm").and_then(|v| v.as_f64()));
            let kb = (camelot_sort_key(tracks[b].1.get("key").and_then(|v| v.as_str())), tracks[b].1.get("bpm").and_then(|v| v.as_f64()));
            harmonic(ka, kb)
        });
        s.into_iter().map(|i| tracks[i].0.clone()).collect()
    };
    let mut names: Vec<&String> = by.keys().collect();
    names.sort_by(|a, b| {
        let (pa, pb): (Vec<&str>, Vec<&str>) = (a.split("%%").collect(), b.split("%%").collect());
        for i in 0..pa.len().min(pb.len()) {
            if pa[i] != pb[i] {
                return name_key(pa[i]).cmp(&name_key(pb[i]));
            }
        }
        pa.len().cmp(&pb.len())
    });
    Ok(names
        .into_iter()
        .map(|n| TreeCrate {
            name: n.clone(),
            label: n.rsplit("%%").next().unwrap_or(n).to_string(),
            depth: n.matches("%%").count(),
            paths: ordered(&by[n]),
        })
        .collect())
}

/// Writes the tree into Serato (one check that Serato is closed, one
/// backup). With `replace`, crates under the top crate that the tree no
/// longer has are deleted. Returns (written, other-drive tracks, removed).
pub fn write(lib: &SeratoLib, tree: &[TreeCrate], replace: bool) -> Result<(usize, usize, usize)> {
    let Some(first) = tree.first() else { return Ok((0, 0, 0)) };
    let root = first.name.split("%%").next().unwrap_or("").to_string();
    lib.batch(&format!("Write crate template “{root}”"), || {
        let mut removed = 0;
        if replace {
            let keep: std::collections::HashSet<&str> = tree.iter().map(|c| c.name.as_str()).collect();
            for c in lib.crates()? {
                if (c.name == root || c.name.starts_with(&format!("{root}%%"))) && !keep.contains(c.name.as_str()) {
                    removed += lib.delete(&c.name)?;
                }
            }
        }
        let mut other = 0;
        for c in tree {
            let (_, o) = lib.save(&c.name, &c.paths)?;
            if c.depth == 0 {
                other = o;
            }
        }
        Ok((tree.len(), other, removed))
    })
}

/// Templates the DJ saved (setting `crate_tree_templates`), by top crate.
/// v3 alphas stored a list there; that format reads as none.
pub fn saved(conn: &Connection) -> Result<BTreeMap<String, TreePlan>> {
    let Some(raw) = db::get_setting(conn, "crate_tree_templates")? else { return Ok(BTreeMap::new()) };
    Ok(serde_json::from_str::<BTreeMap<String, TreePlan>>(&raw).unwrap_or_default())
}

pub fn save(conn: &Connection, plan: &TreePlan) -> Result<()> {
    build(conn, plan)?;
    let mut all = saved(conn)?;
    all.insert(plan.root.clone(), plan.clone());
    db::set_setting(conn, "crate_tree_templates", &serde_json::to_string(&all)?)
}

pub fn delete(conn: &Connection, root: &str) -> Result<()> {
    let mut all = saved(conn)?;
    all.remove(root);
    db::set_setting(conn, "crate_tree_templates", &serde_json::to_string(&all)?)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn m(pairs: &[(&str, Value)]) -> Map<String, Value> {
        pairs.iter().map(|(k, v)| (k.to_string(), v.clone())).collect()
    }

    #[test]
    fn buckets_match_2x() {
        let e = TreeLevel { field: "energy".into(), step: None };
        assert_eq!(bucket_of(&e, &m(&[("energy", json!(7))])).as_deref(), Some("Energy 7-8"));
        assert_eq!(bucket_of(&e, &m(&[("energy", json!(10))])).as_deref(), Some("Energy 9-10"));
        let b = TreeLevel { field: "bpm".into(), step: None };
        assert_eq!(bucket_of(&b, &m(&[("bpm", json!(122.4))])).as_deref(), Some("120-124 BPM"));
        let d = TreeLevel { field: "decade".into(), step: None };
        assert_eq!(bucket_of(&d, &m(&[("year", json!(1997))])).as_deref(), Some("1990s"));
        assert_eq!(bucket_of(&d, &m(&[("year", json!(1800))])), None);
    }

    #[test]
    fn names_sort_numbers_keys_and_no_last() {
        let mut v = vec!["No energy", "Energy 9-10", "Energy 1-2", "Energy 3-4"];
        v.sort_by_key(|n| name_key(n));
        assert_eq!(v, vec!["Energy 1-2", "Energy 3-4", "Energy 9-10", "No energy"]);
        let mut k = vec!["9A", "8B", "8A", "10A"];
        k.sort_by_key(|n| name_key(n));
        assert_eq!(k, vec!["8A", "8B", "9A", "10A"]);
    }
}
