// Crates: manual and smart crates, nested folders, rules, editable tree
// templates, hygiene and exports. Crates live in DJ Assistant's catalogue;
// exports write new files only where you choose and never overwrite.
import { useEffect, useMemo, useState } from "react";
import { ChevronDown, ChevronRight, Download, FolderTree, ListMusic, Pencil, Plus, Sparkles, Trash2, Wand2 } from "lucide-react";
import { api, call, pickSave } from "../lib/api";
import { plural } from "../lib/format";
import { cleanRuleSet, countRules, emptyRuleSet } from "../lib/rules";
import { bump, fail, go, toast, useStore } from "../lib/store";
import type { Crate, CrateTemplate, FieldInfo, RuleSet, TrackRow } from "../lib/types";
import { TrackTable } from "../components/TrackTable";
import { RuleBuilder } from "../components/RuleBuilder";
import { COLOURS } from "../components/TrackDrawer";
import { Btn, Dialog, Empty, ErrorState, Loading, Notice, useAsync, type MenuItem } from "../components/ui";

type Tab = "crates" | "templates" | "hygiene";

export function CratesPage() {
  const version = useStore((s) => s.version);
  const route = useStore((s) => s.route);
  const crates = useAsync(() => api.listCrates(), [version]);
  const fields = useAsync(() => api.ruleFields(), []);
  const [tab, setTab] = useState<Tab>("crates");
  const [sel, setSel] = useState<number | null>(route.arg ? Number(route.arg) : null);
  const [edit, setEdit] = useState<Crate | "new-manual" | "new-smart" | null>(null);
  const [del, setDel] = useState<Crate | null>(null);
  const [sort, setSort] = useState<string | null>(null);
  const [desc, setDesc] = useState(false);
  const [closed, setClosed] = useState<Set<number>>(new Set());

  const list = crates.data ?? [];
  const current = list.find((c) => c.id === sel) ?? null;
  useEffect(() => {
    if (sel == null && list.length) setSel(list[0].id);
  }, [list, sel]);

  const tree = useMemo(() => flatten(list, closed), [list, closed]);

  const exportSel = async (kind: "m3u8" | "csv") => {
    if (!current) return;
    const path = await pickSave(`Export ${current.name}`, `${current.name}.${kind}`, [kind]);
    if (!path) return;
    try {
      const r = kind === "csv" ? await api.exportCsv({ crate_id: current.id }, path, false) : await api.exportM3u({ crate_id: current.id }, path, false);
      toast(`Wrote ${plural(r.written, "track")} to ${path}`);
    } catch (e) { fail(e); }
  };

  const menu = (ids: number[]): MenuItem[] => current?.kind === "manual" ? [
    { label: `Remove ${plural(ids.length, "track")} from ${current.name}`, onClick: () => api.crateRemove(current.id, ids).then((r) => { toast(`Removed ${plural(r.removed, "track")} from the crate. Files untouched.`); bump(); }, fail) },
  ] : [];

  return (
    <div className="page" style={{ display: "flex", flexDirection: "column" }}>
      <div className="page-head">
        <div className="grow">
          <h1>Crates</h1>
          <div className="sub">Hand-picked crates, smart crates that fill themselves from rules, and folders to nest them. Nothing here changes your music files or Serato.</div>
        </div>
        <Btn onClick={() => setEdit("new-manual")}><Plus size={15} />Crate</Btn>
        <Btn variant="primary" onClick={() => setEdit("new-smart")}><Sparkles size={15} />Smart crate</Btn>
      </div>
      <div className="tabs" role="tablist">
        {(["crates", "templates", "hygiene"] as Tab[]).map((t) => <button key={t} role="tab" aria-selected={tab === t} onClick={() => setTab(t)}>{{ crates: "Crates", templates: "Templates & trees", hygiene: "Tidy up" }[t]}</button>)}
      </div>
      {tab === "templates" ? <Templates crates={list} fields={fields.data ?? []} /> : tab === "hygiene" ? <Hygiene /> : crates.loading && !crates.data ? <Loading /> : crates.error ? <ErrorState error={crates.error} retry={crates.reload} /> : !list.length ? (
        <Empty icon={<ListMusic />} title="No crates yet" action={<Btn variant="primary" onClick={() => setTab("templates")}><Wand2 size={15} />Start from a template</Btn>}>
          Make a crate by hand, describe one with rules, or build a whole tree such as Genre → Decade from a template.
        </Empty>
      ) : (
        <div className="split">
          <div className="card" style={{ padding: 6, overflow: "auto" }}>
            <div className="list tree" role="tree" aria-label="Crates">
              {tree.map(({ c, depth, kids }) => (
                <div key={c.id} role="treeitem" aria-selected={c.id === sel} aria-expanded={kids ? !closed.has(c.id) : undefined} tabIndex={c.id === sel ? 0 : -1} className="item" style={{ ["--depth" as string]: depth }}
                  onClick={() => setSel(c.id)} onKeyDown={(e) => {
                    const i = tree.findIndex((x) => x.c.id === c.id);
                    if (e.key === "ArrowDown" && tree[i + 1]) { setSel(tree[i + 1].c.id); e.preventDefault(); }
                    if (e.key === "ArrowUp" && tree[i - 1]) { setSel(tree[i - 1].c.id); e.preventDefault(); }
                    if ((e.key === "ArrowLeft" || e.key === "ArrowRight") && kids) toggle(setClosed, c.id, e.key === "ArrowLeft");
                    if (e.key === "Delete") setDel(c);
                  }}>
                  {kids ? <button className="btn ghost icon small" aria-label={closed.has(c.id) ? "Expand" : "Collapse"} onClick={(e) => { e.stopPropagation(); toggle(setClosed, c.id); }}>{closed.has(c.id) ? <ChevronRight size={13} /> : <ChevronDown size={13} />}</button> : <span style={{ width: 22 }} />}
                  {c.color ? <span className="dot" style={{ background: COLOURS.find(([n]) => n === c.color)?.[1] }} /> : null}
                  {c.kind === "smart" ? <Sparkles size={13} aria-label="Smart crate" /> : kids ? <FolderTree size={13} /> : <ListMusic size={13} />}
                  <span className="grow ellipsis">{c.name}</span>
                  <span className="faint num" style={{ fontSize: 12 }}>{c.track_count}</span>
                </div>
              ))}
            </div>
          </div>
          {current ? (
            <div style={{ display: "flex", flexDirection: "column", minHeight: 0, gap: 10 }}>
              <div className="row wrap">
                <div className="grow">
                  <h2 style={{ margin: 0 }}>{current.name}</h2>
                  <div className="faint" style={{ fontSize: 12.5 }}>{current.kind === "smart" ? `Smart crate · ${plural(countRules(current.rules), "rule")} · updates itself` : "Hand-picked crate"}{current.category ? ` · ${current.category}` : ""}</div>
                </div>
                <Btn small onClick={() => setEdit(current)}><Pencil size={13} />Edit</Btn>
                <Btn small onClick={() => exportSel("m3u8")}><Download size={13} />M3U8</Btn>
                <Btn small onClick={() => exportSel("csv")}><Download size={13} />CSV</Btn>
                <Btn small onClick={() => go("serato")}>Serato / rekordbox…</Btn>
                <Btn small variant="ghost" icon aria-label={`Delete crate ${current.name}`} onClick={() => setDel(current)}><Trash2 size={13} /></Btn>
              </div>
              <TrackTable key={current.id} label={`Tracks in ${current.name}`} query={{ crate_id: current.id }} sort={sort} desc={desc} onSort={(s, d) => { setSort(s); setDesc(d); }} onOpen={(id) => go("library", id)} menu={menu} />
            </div>
          ) : null}
        </div>
      )}
      {edit ? <CrateEditor crate={typeof edit === "string" ? null : edit} kind={edit === "new-smart" ? "smart" : edit === "new-manual" ? "manual" : (edit as Crate).kind} crates={list} fields={fields.data ?? []} onClose={() => setEdit(null)} onSaved={(c) => { setEdit(null); setSel(c.id); bump(); }} /> : null}
      {del ? (
        <Dialog title={`Delete “${del.name}”?`} onClose={() => setDel(null)} foot={<><Btn onClick={() => setDel(null)}>Keep it</Btn><Btn variant="danger" onClick={() => api.deleteCrate(del.id).then(() => { toast("Crate deleted. Its tracks and files are untouched."); setDel(null); setSel(null); bump(); }, fail)}>Delete crate</Btn></>}>
          <p>Only the crate is removed from DJ Assistant. Tracks stay in your library and no files change. {list.some((c) => c.parent_id === del.id) ? "Crates inside it move up one level." : ""}</p>
        </Dialog>
      ) : null}
    </div>
  );
}

function toggle(set: React.Dispatch<React.SetStateAction<Set<number>>>, id: number, close?: boolean) {
  set((s) => { const n = new Set(s); if (close ?? !n.has(id)) n.add(id); else n.delete(id); return n; });
}

export function flatten(list: Crate[], closed: Set<number>) {
  const by = new Map<number | null, Crate[]>();
  for (const c of list) {
    const p = c.parent_id != null && list.some((x) => x.id === c.parent_id) ? c.parent_id : null;
    by.set(p, [...(by.get(p) ?? []), c]);
  }
  const out: { c: Crate; depth: number; kids: boolean }[] = [];
  const walk = (p: number | null, depth: number) => {
    for (const c of (by.get(p) ?? []).sort((a, b) => a.sort_order - b.sort_order || a.name.localeCompare(b.name))) {
      const kids = (by.get(c.id) ?? []).length > 0;
      out.push({ c, depth, kids });
      if (kids && !closed.has(c.id) && depth < 12) walk(c.id, depth + 1);
    }
  };
  walk(null, 0);
  return out;
}

function CrateEditor({ crate, kind, crates, fields, onClose, onSaved }: { crate: Crate | null; kind: "manual" | "smart"; crates: Crate[]; fields: FieldInfo[]; onClose: () => void; onSaved: (c: Crate) => void }) {
  const [name, setName] = useState(crate?.name ?? "");
  const [color, setColor] = useState<string | null>(crate?.color ?? null);
  const [category, setCategory] = useState(crate?.category ?? "");
  const [parent, setParent] = useState<number | null>(crate?.parent_id ?? null);
  const [rules, setRules] = useState<RuleSet>(crate?.rules ?? emptyRuleSet());
  const [preview, setPreview] = useState<{ total: number; sample: TrackRow[] } | null>(null);
  const [busy, setBusy] = useState(false);
  const clean = kind === "smart" ? cleanRuleSet(rules, fields) : null;
  const dupName = crates.some((c) => c.id !== crate?.id && (c.parent_id ?? null) === parent && c.name.trim().toLowerCase() === name.trim().toLowerCase());

  useEffect(() => {
    if (kind !== "smart" || !clean) { setPreview(null); return; }
    const t = setTimeout(() => api.previewRules(clean).then(setPreview, () => setPreview(null)), 250);
    return () => clearTimeout(t);
  }, [JSON.stringify(clean)]); // eslint-disable-line react-hooks/exhaustive-deps

  const save = async () => {
    setBusy(true);
    const input = { name: name.trim(), kind, color, category: category.trim() || null, parent_id: parent, rules: clean };
    try {
      const c = crate ? await api.updateCrate(crate.id, input) : await api.createCrate(input);
      if (crate && (crate.parent_id ?? null) !== parent) await api.moveCrate(crate.id, parent);
      toast(crate ? "Crate saved." : `Created “${c.name}”.`);
      onSaved(c);
    } catch (e) { fail(e); } finally { setBusy(false); }
  };
  const descendants = (id: number): number[] => crates.filter((c) => c.parent_id === id).flatMap((c) => [c.id, ...descendants(c.id)]);
  const blocked = crate ? new Set([crate.id, ...descendants(crate.id)]) : new Set<number>();

  return (
    <Dialog wide title={crate ? `Edit ${crate.name}` : kind === "smart" ? "New smart crate" : "New crate"} onClose={onClose}
      foot={<><Btn onClick={onClose}>Cancel</Btn><Btn variant="primary" busy={busy} disabled={!name.trim() || (kind === "smart" && !clean)} onClick={save}>{crate ? "Save" : "Create"}</Btn></>}>
      <div className="grid two">
        <label className="col">Name<input className="input" autoFocus value={name} onChange={(e) => setName(e.target.value)} aria-label="Crate name" /></label>
        <label className="col">Inside folder<select className="input" value={parent ?? ""} onChange={(e) => setParent(e.target.value ? Number(e.target.value) : null)} aria-label="Parent crate">
          <option value="">Top level</option>
          {flatten(crates, new Set()).filter(({ c }) => !blocked.has(c.id)).map(({ c, depth }) => <option key={c.id} value={c.id}>{"  ".repeat(depth)}{c.name}</option>)}
        </select></label>
        <label className="col">Category (optional)<input className="input" value={category} onChange={(e) => setCategory(e.target.value)} placeholder="e.g. Weddings" aria-label="Category" /></label>
        <div className="col">Colour
          <div className="row" role="radiogroup" aria-label="Crate colour">
            <button role="radio" aria-checked={color == null} className="chip" onClick={() => setColor(null)}>None</button>
            {COLOURS.map(([n, hex]) => <button key={n} role="radio" aria-checked={color === n} aria-label={n} className="dot" style={{ width: 18, height: 18, background: hex, outline: color === n ? "2px solid var(--text)" : undefined, border: 0, cursor: "pointer" }} onClick={() => setColor(n)} />)}
          </div>
        </div>
      </div>
      {dupName ? <Notice kind="warn">Another crate here already has this name. Serato and other apps may merge or confuse crates with the same name.</Notice> : null}
      {kind === "smart" ? (
        <div style={{ marginTop: 14 }}>
          <RuleBuilder value={rules} onChange={setRules} fields={fields} />
          <div className="card flat" style={{ marginTop: 12 }}>
            <strong>{preview ? `${preview.total.toLocaleString()} tracks match` : clean ? "Checking…" : "Add a complete rule to see matches"}</strong>
            {preview?.sample.length ? <div className="list" style={{ marginTop: 6 }}>{preview.sample.slice(0, 6).map((t) => <div key={t.id} className="item faint" style={{ fontSize: 13 }}>{t.artist ?? "Unknown artist"} – {t.title ?? "Untitled"}</div>)}</div> : null}
          </div>
        </div>
      ) : <p className="muted" style={{ marginTop: 12 }}>Add tracks from the library: select them and choose “Add to crate” (or press C).</p>}
    </Dialog>
  );
}

interface TreeLevel { field: string; step?: number | null }
interface TreeTemplate { id: string; name: string; root: string; levels: TreeLevel[]; filter?: RuleSet | null; include_unknown: boolean; min_tracks: number }
interface Planned { path: string[]; count: number }

function Templates({ crates, fields }: { crates: Crate[]; fields: FieldInfo[] }) {
  const simple = useAsync(() => api.crateTemplates(), []);
  const trees = useAsync(() => call<{ templates: TreeTemplate[]; fields: { id: string; label: string }[]; builtin: TreeTemplate[] }>("tree_templates"), []);
  const [editing, setEditing] = useState<TreeTemplate | null>(null);
  const [genreFor, setGenreFor] = useState<CrateTemplate | null>(null);

  const saveAll = async (list: TreeTemplate[]) => {
    try { await call("save_tree_templates", { templates: list }); trees.reload(); } catch (e) { fail(e); }
  };

  return (
    <div className="grid two" style={{ alignItems: "start" }}>
      <section className="card">
        <div className="card-head"><FolderTree size={16} /><h3 className="grow">Crate trees</h3><Btn small onClick={() => setEditing({ id: `custom-${Date.now()}`, name: "My tree", root: "My tree", levels: [{ field: "genre" }], include_unknown: false, min_tracks: 1 })}><Plus size={13} />New tree</Btn></div>
        <p className="muted" style={{ fontSize: 13 }}>Build nested smart crates such as Genre → Decade → Energy in one step. Every template is editable; preview shows exactly what will be created first.</p>
        {trees.loading && !trees.data ? <Loading lines={3} /> : trees.error ? <ErrorState error={trees.error} retry={trees.reload} /> : (
          <div className="list">{(trees.data?.templates ?? []).map((t) => (
            <div key={t.id} className="item">
              <div className="grow"><div>{t.name}</div><div className="faint" style={{ fontSize: 12 }}>{t.levels.map((l) => trees.data!.fields.find((f) => f.id === l.field)?.label ?? l.field).join(" → ")}</div></div>
              <Btn small onClick={() => setEditing(t)}>Open</Btn>
            </div>
          ))}</div>
        )}
      </section>
      <section className="card">
        <div className="card-head"><Wand2 size={16} /><h3 className="grow">Quick crate sets</h3></div>
        {simple.loading && !simple.data ? <Loading lines={3} /> : (
          <div className="list">{(simple.data ?? []).map((t) => (
            <div key={t.id} className="item">
              <div className="grow"><div>{t.name}</div><div className="faint" style={{ fontSize: 12 }}>{t.description}</div></div>
              <Btn small onClick={() => t.needs_genre ? setGenreFor(t) : api.applyTemplate(t.id).then((r) => { toast(`Created ${plural(r.created, "crate")} under “${r.parent}”${r.skipped ? `, ${r.skipped} already existed` : ""}.`); bump(); }, fail)}>Create</Btn>
            </div>
          ))}</div>
        )}
      </section>
      {editing && trees.data ? <TreeEditor t={editing} levelFields={trees.data.fields} ruleFields={fields} existing={crates}
        onClose={() => setEditing(null)}
        onSave={(t) => { const l = trees.data!.templates.filter((x) => x.id !== t.id); saveAll([...l, t]); setEditing(null); toast("Template saved."); }}
        onDelete={() => { saveAll(trees.data!.templates.filter((x) => x.id !== editing.id)); setEditing(null); }}
        onReset={() => saveAll(trees.data!.builtin).then(() => setEditing(null))} /> : null}
      {genreFor ? <GenrePrompt t={genreFor} onClose={() => setGenreFor(null)} /> : null}
    </div>
  );
}

function GenrePrompt({ t, onClose }: { t: CrateTemplate; onClose: () => void }) {
  const [g, setG] = useState("");
  const genres = useAsync(() => api.facet("genre"), []);
  return (
    <Dialog title={t.name} onClose={onClose} foot={<><Btn onClick={onClose}>Cancel</Btn><Btn variant="primary" disabled={!g} onClick={() => api.applyTemplate(t.id, g).then((r) => { toast(`Created ${plural(r.created, "crate")}.`); bump(); onClose(); }, fail)}>Create</Btn></>}>
      <label className="col">Genre<select className="input" value={g} onChange={(e) => setG(e.target.value)} aria-label="Genre"><option value="">Choose…</option>{(genres.data ?? []).map(([v, n]) => <option key={v} value={v}>{v} ({n})</option>)}</select></label>
    </Dialog>
  );
}

function TreeEditor({ t: initial, levelFields, ruleFields, existing, onClose, onSave, onDelete, onReset }: {
  t: TreeTemplate; levelFields: { id: string; label: string }[]; ruleFields: FieldInfo[]; existing: Crate[];
  onClose: () => void; onSave: (t: TreeTemplate) => void; onDelete: () => void; onReset: () => void;
}) {
  const [t, setT] = useState<TreeTemplate>(initial);
  const [plan, setPlan] = useState<Planned[] | null>(null);
  const [busy, setBusy] = useState(false);
  const [useFilter, setUseFilter] = useState(!!initial.filter);
  const tpl = { ...t, filter: useFilter ? cleanRuleSet(t.filter ?? emptyRuleSet(), ruleFields) : null };
  const stepFor = (f: string) => (f === "bpm" ? 5 : f === "energy" ? 2 : f === "year" || f === "decade" ? null : undefined);

  useEffect(() => { setPlan(null); }, [JSON.stringify(tpl)]); // eslint-disable-line react-hooks/exhaustive-deps
  const preview = () => call<{ crates: Planned[] }>("preview_tree", { template: tpl }).then((r) => setPlan(r.crates), fail);
  const apply = async () => {
    setBusy(true);
    try {
      const r = await call<{ created: number; updated: number; kept_manual: number }>("apply_tree", { template: tpl });
      toast(`Created ${plural(r.created, "crate")}, updated ${r.updated}${r.kept_manual ? `, left ${r.kept_manual} hand-made crates alone` : ""}.`);
      bump(); onClose();
    } catch (e) { fail(e); } finally { setBusy(false); }
  };
  const rootExists = existing.some((c) => c.parent_id == null && c.name.toLowerCase() === t.root.trim().toLowerCase());

  return (
    <Dialog wide title={`Crate tree: ${t.name}`} onClose={onClose} foot={<>
      <Btn variant="ghost" onClick={onReset}>Restore built-in templates</Btn>
      <Btn variant="ghost" onClick={onDelete}>Delete template</Btn>
      <span className="grow" />
      <Btn onClick={() => onSave(tpl)}>Save template</Btn>
      <Btn onClick={preview}>Preview</Btn>
      <Btn variant="primary" disabled={!plan || !plan.length} busy={busy} onClick={apply}>Create {plan ? plural(plan.length, "crate") : "crates"}</Btn>
    </>}>
      <div className="grid two">
        <label className="col">Template name<input className="input" value={t.name} onChange={(e) => setT({ ...t, name: e.target.value })} aria-label="Template name" /></label>
        <label className="col">Top crate name<input className="input" value={t.root} onChange={(e) => setT({ ...t, root: e.target.value })} aria-label="Top crate name" /></label>
      </div>
      {rootExists ? <Notice kind="info">A top-level crate called “{t.root}” exists. Smart crates with matching names inside it are updated; hand-made crates are left alone; nothing is deleted.</Notice> : null}
      <h4 style={{ margin: "14px 0 6px" }}>Levels</h4>
      <div className="rules">
        {t.levels.map((l, i) => (
          <div key={i} className="row">
            <span className="faint num" style={{ width: 18 }}>{i + 1}</span>
            <select className="input" aria-label={`Level ${i + 1} field`} value={l.field} onChange={(e) => setT({ ...t, levels: t.levels.map((x, j) => j === i ? { field: e.target.value, step: stepFor(e.target.value) ?? null } : x) })}>
              {levelFields.map((f) => <option key={f.id} value={f.id}>{f.label}</option>)}
            </select>
            {l.field === "bpm" || l.field === "energy" ? <label className="row faint" style={{ gap: 6 }}>step<input className="input" style={{ width: 64 }} inputMode="numeric" aria-label={`Level ${i + 1} step`} value={l.step ?? ""} onChange={(e) => setT({ ...t, levels: t.levels.map((x, j) => j === i ? { ...x, step: Number(e.target.value) || null } : x) })} /></label> : null}
            <span className="grow" />
            <Btn small variant="ghost" disabled={i === 0} aria-label="Move level up" onClick={() => { const l2 = [...t.levels]; [l2[i - 1], l2[i]] = [l2[i], l2[i - 1]]; setT({ ...t, levels: l2 }); }}>↑</Btn>
            <Btn small variant="ghost" disabled={t.levels.length === 1} aria-label={`Remove level ${i + 1}`} onClick={() => setT({ ...t, levels: t.levels.filter((_, j) => j !== i) })}>Remove</Btn>
          </div>
        ))}
        {t.levels.length < 4 ? <div><Btn small onClick={() => setT({ ...t, levels: [...t.levels, { field: "decade" }] })}><Plus size={13} />Add level</Btn></div> : null}
      </div>
      <div className="grid two" style={{ marginTop: 12 }}>
        <label className="row"><input type="checkbox" checked={t.include_unknown} onChange={(e) => setT({ ...t, include_unknown: e.target.checked })} />Make “No genre / No decade …” crates for tracks without a value</label>
        <label className="row">Skip crates with fewer than<input className="input" style={{ width: 64 }} inputMode="numeric" aria-label="Minimum tracks" value={t.min_tracks} onChange={(e) => setT({ ...t, min_tracks: Math.max(1, Number(e.target.value) || 1) })} />tracks</label>
        <label className="row"><input type="checkbox" checked={useFilter} onChange={(e) => setUseFilter(e.target.checked)} />Only include some tracks</label>
      </div>
      {useFilter ? <div className="card flat" style={{ marginTop: 10 }}><RuleBuilder value={t.filter ?? emptyRuleSet()} onChange={(f) => setT({ ...t, filter: f })} fields={ruleFields} /></div> : null}
      {plan ? (
        <div className="card flat" style={{ marginTop: 12, maxHeight: 260, overflow: "auto" }}>
          <strong>{plan.length ? `${plural(plan.length, "smart crate")} will be created or updated under “${t.root}”` : "No crates would be created. Try fewer levels or a lower minimum."}</strong>
          <div className="list" style={{ marginTop: 6 }}>{plan.slice(0, 300).map((p) => <div key={p.path.join("/")} className="item" style={{ paddingLeft: 4 + (p.path.length - 1) * 16, fontSize: 13 }}><span className="grow">{p.path[p.path.length - 1]}</span><span className="faint num">{p.count}</span></div>)}</div>
        </div>
      ) : <p className="faint" style={{ marginTop: 12, fontSize: 13 }}>Preview to see every crate before anything is created.</p>}
    </Dialog>
  );
}

function Hygiene() {
  const version = useStore((s) => s.version);
  const h = useAsync(() => api.crateHygiene(), [version]);
  if (h.loading && !h.data) return <Loading />;
  if (h.error) return <ErrorState error={h.error} retry={h.reload} />;
  const issues = h.data?.issues ?? [];
  return (
    <div className="card">
      <div className="card-head"><h3 className="grow">Tidy up crates</h3></div>
      {h.data?.untagged_unrated ? <Notice kind="info">{plural(h.data.untagged_unrated, "track")} have no tags, rating or crate yet.</Notice> : null}
      {!issues.length ? <p className="muted">No problems found: no empty, oversized or duplicate-named crates.</p> : (
        <div className="list">{issues.map((i, n) => <div key={n} className="item"><div className="grow"><strong>{i.crate}</strong> <span className="badge warn">{i.issue}</span><div className="faint" style={{ fontSize: 13 }}>{i.advice}</div></div><Btn small onClick={() => go("crates", i.crate_id)}>Open</Btn></div>)}</div>
      )}
    </div>
  );
}
