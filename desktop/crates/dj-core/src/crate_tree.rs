//! Editable nested crate templates (2.7's auto-organiser, rebuilt for the
//! catalogue): a template such as Genre → Decade → Energy becomes a tree of
//! smart crates. Each crate is a live rule set, so it keeps itself up to date
//! as the library changes. Nothing is written to files or to Serato.
//!
//! Templates are the DJ's own: stored in the `crate_tree_templates` setting
//! (same key as 2.7, so imported templates carry over), editable, and the
//! built-in ones are only starting points.
use crate::crates::{self, CrateInput};
use crate::db;
use crate::error::{invalid, Result};
use crate::library::FROM;
use crate::rules::{self, MatchMode, RuleNode, RuleSet};
use rusqlite::{params_from_iter, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

pub const LEVEL_FIELDS: &[(&str, &str)] = &[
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
    #[serde(default)]
    pub step: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct TreeTemplate {
    pub id: String,
    pub name: String,
    /// Name of the top crate the tree is built under.
    pub root: String,
    pub levels: Vec<TreeLevel>,
    /// Which tracks go in (none: every present track).
    #[serde(default)]
    pub filter: Option<RuleSet>,
    /// Put tracks with no value for a level into a "No …" crate.
    #[serde(default)]
    pub include_unknown: bool,
    /// Leave out crates with fewer tracks than this.
    #[serde(default = "one")]
    pub min_tracks: i64,
}
fn one() -> i64 {
    1
}

pub fn builtin() -> Vec<TreeTemplate> {
    let t = |id: &str, name: &str, root: &str, levels: &[(&str, Option<i64>)]| TreeTemplate {
        id: id.into(),
        name: name.into(),
        root: root.into(),
        levels: levels.iter().map(|(f, s)| TreeLevel { field: (*f).into(), step: *s }).collect(),
        filter: None,
        include_unknown: false,
        min_tracks: 3,
    };
    vec![
        t("genre-decade", "Genre → Decade", "By genre", &[("genre", None), ("decade", None)]),
        t("genre-energy", "Genre → Energy", "Genre by energy", &[("genre", None), ("energy", Some(2))]),
        t("decade-genre", "Decade → Genre", "By decade", &[("decade", None), ("genre", None)]),
        t("energy", "Energy ladder", "Energy", &[("energy", Some(2))]),
        t("bpm", "BPM ranges", "Tempo", &[("bpm", Some(5))]),
        t("event-genre", "Event → Genre", "Events", &[("event", None), ("genre", None)]),
    ]
}

pub fn list(conn: &Connection) -> Result<Vec<TreeTemplate>> {
    match db::get_setting(conn, "crate_tree_templates")? {
        Some(s) => {
            // 2.7 stored a slightly different shape; anything that does not parse is
            // reported by `import_legacy` and the built-ins are offered instead.
            Ok(serde_json::from_str::<Vec<TreeTemplate>>(&s).unwrap_or_else(|_| builtin()))
        }
        None => Ok(builtin()),
    }
}

pub fn validate(t: &TreeTemplate) -> Result<()> {
    if t.name.trim().is_empty() || t.name.chars().count() > 80 {
        return invalid("template name must be 1–80 characters");
    }
    if t.root.trim().is_empty() || t.root.chars().count() > 120 {
        return invalid("top crate name must be 1–120 characters");
    }
    if t.levels.is_empty() || t.levels.len() > 4 {
        return invalid("a template needs 1 to 4 levels");
    }
    for l in &t.levels {
        if !LEVEL_FIELDS.iter().any(|(f, _)| *f == l.field) {
            return invalid(format!("can't split by '{}'", l.field));
        }
        if let Some(s) = l.step {
            if !(1..=50).contains(&s) {
                return invalid("range size must be between 1 and 50");
            }
        }
    }
    if !(1..=10_000).contains(&t.min_tracks) {
        return invalid("minimum tracks must be at least 1");
    }
    Ok(())
}

pub fn save(conn: &Connection, ts: &[TreeTemplate]) -> Result<()> {
    if ts.len() > 100 {
        return invalid("too many templates");
    }
    for t in ts {
        validate(t)?;
    }
    db::set_setting(conn, "crate_tree_templates", &serde_json::to_string(ts)?)
}

fn cond(field: &str, op: &str, value: Value) -> RuleNode {
    RuleNode::Condition { field: field.into(), op: op.into(), value }
}

/// SQL expression giving the bucket a track falls into for a level, plus how
/// a bucket value becomes a crate name and a rule.
fn bucket_expr(level: &TreeLevel, low: u32) -> Result<String> {
    let base = match level.field.as_str() {
        "decade" => "(COALESCE(u.year, t.year) / 10) * 10".to_string(),
        f => rules::field(f, low).map(|(e, _)| e).ok_or_else(|| crate::error::Error::Invalid(format!("unknown field {f}")))?,
    };
    Ok(match level.field.as_str() {
        "energy" => {
            let s = level.step.unwrap_or(2);
            format!("(((CAST(({base}) AS INTEGER) - 1) / {s}) * {s} + 1)")
        }
        "bpm" => {
            let s = level.step.unwrap_or(5);
            format!("(CAST(({base}) / {s} AS INTEGER) * {s})")
        }
        _ => base,
    })
}

fn node_for(level: &TreeLevel, v: &Value) -> (String, RuleNode) {
    let f = level.field.as_str();
    match (f, v) {
        (_, Value::Null) => {
            let label = LEVEL_FIELDS.iter().find(|(x, _)| *x == f).map(|(_, l)| *l).unwrap_or(f);
            (format!("No {}", label.to_lowercase()), cond(if f == "decade" { "year" } else { f }, "is_empty", Value::Null))
        }
        ("energy", v) => {
            let s = level.step.unwrap_or(2);
            let a = v.as_i64().unwrap_or(1);
            let b = (a + s - 1).min(10);
            (if a == b { format!("Energy {a}") } else { format!("Energy {a}-{b}") }, cond("energy", "between", json!([a, b])))
        }
        ("bpm", v) => {
            let s = level.step.unwrap_or(5);
            let a = v.as_i64().unwrap_or(0);
            (format!("{a}-{} BPM", a + s - 1), cond("bpm", "between", json!([a as f64, a as f64 + s as f64 - 0.001])))
        }
        ("decade", v) => (format!("{}s", v.as_i64().unwrap_or(0)), cond("decade", "eq", v.clone())),
        ("year", v) => (v.to_string(), cond("year", "eq", v.clone())),
        (f, v) => {
            let s = v.as_str().map(str::to_string).unwrap_or_else(|| v.to_string());
            (s.chars().take(100).collect(), cond(f, "equals", Value::String(s)))
        }
    }
}

#[derive(Debug, Clone, Serialize)]
pub struct PlannedCrate {
    pub path: Vec<String>,
    pub count: i64,
    #[serde(skip)]
    pub rules: Vec<RuleNode>,
}

fn base_rules(t: &TreeTemplate) -> (Vec<RuleNode>, Vec<RuleNode>) {
    match &t.filter {
        Some(f) if !f.rules.is_empty() => (
            vec![RuleNode::Group { match_mode: f.match_mode, rules: f.rules.clone() }],
            f.exclude.clone(),
        ),
        Some(f) => (vec![], f.exclude.clone()),
        None => (vec![], vec![]),
    }
}

fn expand(conn: &Connection, t: &TreeTemplate, depth: usize, path: &[String], rules_so_far: &[RuleNode], exclude: &[RuleNode], out: &mut Vec<PlannedCrate>, low: u32) -> Result<()> {
    if out.len() > 2000 {
        return invalid("this template would make more than 2,000 crates; add a filter or fewer levels");
    }
    let level = &t.levels[depth];
    let expr = bucket_expr(level, low)?;
    let rs = RuleSet { match_mode: MatchMode::All, rules: rules_so_far.to_vec(), exclude: exclude.to_vec() };
    let (where_sql, params) = if rs.rules.is_empty() && rs.exclude.is_empty() {
        ("1=1".to_string(), vec![])
    } else {
        let c = rules::compile(&rs, low, 0)?;
        (c.sql, c.params)
    };
    let text_level = !matches!(level.field.as_str(), "energy" | "bpm" | "decade" | "year");
    let group = if text_level { format!("fold({expr})") } else { "v".into() };
    let sql = format!(
        "SELECT {pick} AS v, COUNT(*) AS n {FROM} WHERE t.presence='present' AND t.removed_at IS NULL AND ({where_sql}) GROUP BY {group} ORDER BY {order}",
        pick = if text_level { format!("MIN(NULLIF(TRIM({expr}),''))") } else { expr.clone() },
        order = if text_level { "n DESC" } else { "v" },
    );
    let mut st = conn.prepare(&sql)?;
    let rows: Vec<(Value, i64)> = st
        .query_map(params_from_iter(params.iter()), |r| {
            let v: rusqlite::types::Value = r.get(0)?;
            let v = match v {
                rusqlite::types::Value::Integer(i) => json!(i),
                rusqlite::types::Value::Real(f) => json!(f as i64),
                rusqlite::types::Value::Text(s) => json!(s),
                _ => Value::Null,
            };
            Ok((v, r.get(1)?))
        })?
        .collect::<std::result::Result<_, _>>()?;
    for (v, n) in rows {
        if v.is_null() && !t.include_unknown {
            continue;
        }
        if n < t.min_tracks {
            continue;
        }
        let (name, node) = node_for(level, &v);
        let mut p = path.to_vec();
        p.push(name);
        let mut r = rules_so_far.to_vec();
        r.push(node);
        out.push(PlannedCrate { path: p.clone(), count: n, rules: r.clone() });
        if depth + 1 < t.levels.len() {
            expand(conn, t, depth + 1, &p, &r, exclude, out, low)?;
        }
    }
    Ok(())
}

pub fn plan(conn: &Connection, t: &TreeTemplate) -> Result<Vec<PlannedCrate>> {
    validate(t)?;
    let low = db::low_bitrate_threshold(conn)?;
    let (rules0, exclude) = base_rules(t);
    let mut out = Vec::new();
    expand(conn, t, 0, &[], &rules0, &exclude, &mut out, low)?;
    Ok(out)
}

fn find_child(conn: &Connection, parent: Option<i64>, name: &str) -> Result<Option<(i64, String)>> {
    Ok(conn
        .query_row(
            "SELECT id, kind FROM crates WHERE parent_id IS ?1 AND name=?2 ORDER BY id LIMIT 1",
            rusqlite::params![parent, name],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?)
}

/// Build (or refresh) the tree. Crates with the same name under the same
/// parent are updated, never duplicated; crates the DJ made by hand are left
/// alone, and nothing is deleted.
pub fn apply(conn: &Connection, t: &TreeTemplate) -> Result<Value> {
    let planned = plan(conn, t)?;
    if planned.is_empty() {
        return invalid("no crates to make: no tracks match (check the filter and minimum size)");
    }
    let tx = conn.unchecked_transaction()?;
    let root = match find_child(&tx, None, t.root.trim())? {
        Some((id, _)) => id,
        None => crates::create(&tx, &CrateInput { name: t.root.trim().into(), kind: "manual".into(), color: None, category: Some("Template".into()), parent_id: None, rules: None })?.id,
    };
    let (mut created, mut updated, mut kept) = (0, 0, 0);
    let mut ids: std::collections::HashMap<Vec<String>, i64> = Default::default();
    for pc in &planned {
        let parent = if pc.path.len() == 1 { root } else { ids[&pc.path[..pc.path.len() - 1].to_vec()] };
        let name = pc.path.last().expect("non-empty").clone();
        let input = CrateInput {
            name: name.clone(),
            kind: "smart".into(),
            color: None,
            category: Some("Template".into()),
            parent_id: Some(parent),
            rules: Some(RuleSet { match_mode: MatchMode::All, rules: pc.rules.clone(), exclude: base_rules(t).1 }),
        };
        let id = match find_child(&tx, Some(parent), &name)? {
            Some((id, kind)) if kind == "smart" => {
                crates::update(&tx, id, &input)?;
                updated += 1;
                id
            }
            Some((id, _)) => {
                kept += 1;
                id
            }
            None => {
                created += 1;
                crates::create(&tx, &input)?.id
            }
        };
        ids.insert(pc.path.clone(), id);
    }
    tx.commit()?;
    Ok(json!({"root_id": root, "created": created, "updated": updated, "kept_manual": kept}))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builtins_validate_and_bad_templates_are_refused() {
        for t in builtin() {
            validate(&t).unwrap();
        }
        let mut t = builtin()[0].clone();
        t.levels.push(TreeLevel { field: "path); DROP TABLE tracks; --".into(), step: None });
        assert!(validate(&t).is_err());
        t.levels = vec![];
        assert!(validate(&t).is_err());
    }

    #[test]
    fn buckets_name_ranges() {
        let l = TreeLevel { field: "energy".into(), step: Some(2) };
        assert_eq!(node_for(&l, &json!(7)).0, "Energy 7-8");
        let l = TreeLevel { field: "bpm".into(), step: Some(5) };
        assert_eq!(node_for(&l, &json!(120)).0, "120-124 BPM");
        let l = TreeLevel { field: "decade".into(), step: None };
        assert_eq!(node_for(&l, &json!(1990)).0, "1990s");
        assert_eq!(node_for(&l, &Value::Null).0, "No decade");
    }
}
