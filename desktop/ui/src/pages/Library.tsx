// The library: quick search, filters, a virtualised table and multi-selection.
// Every action here changes DJ Assistant's catalogue only, never the files.
import { useEffect, useMemo, useState } from "react";
import { Columns3, Crosshair, Filter, FolderOpen, ListPlus, Search, Sparkles, Star, Tag, Waves, X } from "lucide-react";
import { api, call, reveal } from "../lib/api";
import { plural } from "../lib/format";
import { ALL_COLUMNS } from "../lib/prefs";
import { bump, fail, getState, go, setPrefs, setState, toast, useStore } from "../lib/store";
import type { Crate, RuleNode, RuleSet, TrackQuery } from "../lib/types";
import { COLUMNS, TrackTable } from "../components/TrackTable";
import { Btn, Dialog, type MenuItem } from "../components/ui";

export interface Filters {
  genre?: string; decade?: string; bpmMin?: string; bpmMax?: string; key?: string; energyMin?: string; energyMax?: string;
  rating?: string; format?: string; quality?: string; status?: string; mood?: string; tag?: string;
}
const CAMELOT = Array.from({ length: 12 }, (_, i) => [`${i + 1}A`, `${i + 1}B`]).flat();

export function filtersToRules(f: Filters): RuleSet | null {
  const r: RuleNode[] = [];
  const c = (field: string, op: string, value?: unknown): RuleNode => ({ kind: "condition", field, op, value });
  if (f.genre) r.push(c("genre", "equals", f.genre));
  if (f.decade) r.push(c("decade", "eq", Number(f.decade)));
  if (f.bpmMin || f.bpmMax) r.push(c("bpm", "between", [Number(f.bpmMin || 0), Number(f.bpmMax || 999)]));
  if (f.key) r.push(c("key", "equals", f.key));
  if (f.energyMin || f.energyMax) r.push(c("energy", "between", [Number(f.energyMin || 1), Number(f.energyMax || 10)]));
  if (f.rating) r.push(c("rating", "gte", Number(f.rating)));
  if (f.format) r.push(c("format", "equals", f.format));
  if (f.quality) r.push(c("quality", "equals", f.quality));
  if (f.status) r.push(c("status", "equals", f.status));
  if (f.mood) r.push(c("mood", "contains", f.mood));
  if (f.tag) r.push(c("tag", "has", f.tag));
  return r.length ? { match: "all", rules: r } : null;
}

const LABELS: Record<keyof Filters, string> = { genre: "Genre", decade: "Decade", bpmMin: "BPM from", bpmMax: "BPM to", key: "Key", energyMin: "Energy from", energyMax: "Energy to", rating: "Rating ≥", format: "Format", quality: "Quality", status: "Availability", mood: "Mood", tag: "Tag" };

export function LibraryPage() {
  const handed = useStore((s) => s.libraryQuery);
  const selection = useStore((s) => s.selection);
  const [text, setText] = useState("");
  const [debounced, setDebounced] = useState("");
  const [filters, setFilters] = useState<Filters>({});
  const [extra, setExtra] = useState<{ rules: RuleSet; label: string } | null>(null);
  const [sort, setSort] = useState<string | null>("artist");
  const [desc, setDesc] = useState(false);
  const [total, setTotal] = useState<number | null>(null);
  const [showFilters, setShowFilters] = useState(false);
  const [showCols, setShowCols] = useState(false);
  const [crateFor, setCrateFor] = useState<number[] | null>(null);
  const [facets, setFacets] = useState<Record<string, [string, number][]>>({});

  useEffect(() => {
    if (!handed) return;
    setText(handed.text ?? "");
    setDebounced(handed.text ?? "");
    setFilters({});
    setExtra(handed.filters ? { rules: handed.filters, label: handed.label ?? "Assistant filter" } : null);
    setState({ libraryQuery: null });
  }, [handed]);
  useEffect(() => {
    const t = setTimeout(() => setDebounced(text), 150);
    return () => clearTimeout(t);
  }, [text]);
  useEffect(() => {
    Promise.all(["genre", "decade", "format", "mood"].map((f) => api.facet(f).then((v) => [f, v] as const, () => [f, []] as const))).then((all) => setFacets(Object.fromEntries(all)));
  }, []);

  const query: TrackQuery = useMemo(() => {
    const base = filtersToRules(filters);
    const rules: RuleNode[] = [...(base?.rules ?? [])];
    if (extra) rules.push({ kind: "group", match: extra.rules.match, rules: extra.rules.rules });
    return { text: debounced || null, filters: rules.length ? { match: "all", rules, exclude: extra?.rules.exclude } : null, include_missing: filters.status === "missing" };
  }, [debounced, filters, extra]);

  const active = (Object.keys(filters) as (keyof Filters)[]).filter((k) => filters[k]);
  const menu = (ids: number[]): MenuItem[] => [
    { label: ids.length === 1 ? "Open details" : `${plural(ids.length, "track")} selected`, onClick: () => ids.length === 1 && setState({ drawer: ids[0] }), disabled: ids.length !== 1, hint: "Enter" },
    { label: "Add to crate…", icon: <ListPlus size={14} />, onClick: () => setCrateFor(ids) },
    { label: "Analyse", icon: <Waves size={14} />, onClick: () => api.startAnalysis(ids, true).then(() => toast(`Analysing ${plural(ids.length, "track")} in the background`), fail) },
    { label: "Measure frequency clue", icon: <Crosshair size={14} />, onClick: () => call("start_spectrum", { ids, include_lossless: true }).then(() => toast("Measuring in the background"), fail) },
    { label: "Find suggestions", icon: <Sparkles size={14} />, onClick: () => api.generateSuggestions().then(() => go("review"), fail) },
    { sep: true, label: "" },
    ...[5, 4, 3, 0].map((n) => ({ label: n ? `Rate ${"★".repeat(n)}` : "Clear rating", icon: <Star size={14} />, onClick: () => api.updateUserFields(ids, { rating: n || null }).then(bump, fail) })),
    { label: "Add tag…", icon: <Tag size={14} />, onClick: () => setTagFor(ids) },
    { sep: true, label: "" },
    { label: "Show in Explorer", icon: <FolderOpen size={14} />, disabled: ids.length !== 1, onClick: async () => { const d = await api.trackDetail(ids[0]); reveal(d.row.path); } },
    { label: "Organise files… (preview first)", onClick: () => { setState({ selection: ids }); go("files"); } },
  ];
  const [tagFor, setTagFor] = useState<number[] | null>(null);

  return (
    <div className="page" style={{ display: "flex", flexDirection: "column", paddingBottom: 12 }}>
      <div className="page-head" style={{ marginBottom: 10 }}>
        <div className="grow">
          <h1>Tracks</h1>
          <div className="sub">{total == null ? "Loading…" : `${total.toLocaleString()} ${total === 1 ? "track" : "tracks"}`}{selection.length ? ` · ${selection.length.toLocaleString()} selected` : ""}</div>
        </div>
        <div className="search" style={{ width: "min(420px, 100%)" }}>
          <Search size={15} />
          <input id="library-search" type="search" className="input" placeholder="Search title, artist, album, genre, label, path…  (Ctrl+F)" value={text} onChange={(e) => setText(e.target.value)} aria-label="Search the library" onKeyDown={(e) => e.key === "Escape" && setText("")} />
        </div>
        <Btn onClick={() => setShowFilters((v) => !v)} aria-expanded={showFilters}><Filter size={15} />Filters{active.length ? ` (${active.length})` : ""}</Btn>
        <Btn icon onClick={() => setShowCols(true)} aria-label="Choose columns" title="Columns"><Columns3 size={15} /></Btn>
      </div>
      {showFilters ? (
        <div className="card flat" style={{ marginBottom: 10 }}>
          <div className="grid" style={{ gridTemplateColumns: "repeat(auto-fill, minmax(150px, 1fr))", gap: 10 }}>
            <FacetSelect label="Genre" value={filters.genre} options={facets.genre} onChange={(v) => setFilters({ ...filters, genre: v })} />
            <FacetSelect label="Decade" value={filters.decade} options={facets.decade?.map(([d, n]) => [d, n] as [string, number])} fmt={(d) => `${d}s`} onChange={(v) => setFilters({ ...filters, decade: v })} />
            <label className="field">BPM range<span className="row"><input className="input" style={{ width: "50%" }} inputMode="decimal" placeholder="min" value={filters.bpmMin ?? ""} onChange={(e) => setFilters({ ...filters, bpmMin: e.target.value })} aria-label="BPM from" /><input className="input" style={{ width: "50%" }} inputMode="decimal" placeholder="max" value={filters.bpmMax ?? ""} onChange={(e) => setFilters({ ...filters, bpmMax: e.target.value })} aria-label="BPM to" /></span></label>
            <label className="field">Key<select className="input" value={filters.key ?? ""} onChange={(e) => setFilters({ ...filters, key: e.target.value || undefined })}><option value="">Any</option>{CAMELOT.map((k) => <option key={k}>{k}</option>)}</select></label>
            <label className="field">Energy<span className="row"><input className="input" style={{ width: "50%" }} inputMode="numeric" placeholder="1" value={filters.energyMin ?? ""} onChange={(e) => setFilters({ ...filters, energyMin: e.target.value })} aria-label="Energy from" /><input className="input" style={{ width: "50%" }} inputMode="numeric" placeholder="10" value={filters.energyMax ?? ""} onChange={(e) => setFilters({ ...filters, energyMax: e.target.value })} aria-label="Energy to" /></span></label>
            <label className="field">Rating at least<select className="input" value={filters.rating ?? ""} onChange={(e) => setFilters({ ...filters, rating: e.target.value || undefined })}><option value="">Any</option>{[1, 2, 3, 4, 5].map((n) => <option key={n} value={n}>{"★".repeat(n)}</option>)}</select></label>
            <FacetSelect label="Mood" value={filters.mood} options={facets.mood} onChange={(v) => setFilters({ ...filters, mood: v })} />
            <FacetSelect label="Format" value={filters.format} options={facets.format} onChange={(v) => setFilters({ ...filters, format: v })} />
            <label className="field">Quality<select className="input" value={filters.quality ?? ""} onChange={(e) => setFilters({ ...filters, quality: e.target.value || undefined })}><option value="">Any</option><option value="lossless">Lossless</option><option value="lossy">Lossy</option><option value="low_bitrate">Low bitrate</option><option value="unknown">Unknown</option></select></label>
            <label className="field">Availability<select className="input" value={filters.status ?? ""} onChange={(e) => setFilters({ ...filters, status: e.target.value || undefined })}><option value="">Available</option><option value="offline">Offline drive</option><option value="missing">Missing</option><option value="error">Unreadable</option></select></label>
          </div>
        </div>
      ) : null}
      {active.length || extra ? (
        <div className="row wrap" style={{ marginBottom: 10 }}>
          {active.map((k) => <button key={k} className="chip on" onClick={() => setFilters({ ...filters, [k]: undefined })} aria-label={`Remove filter ${LABELS[k]}`}>{LABELS[k]}: {filters[k]}<X size={12} className="x" /></button>)}
          {extra ? <button className="chip on" onClick={() => setExtra(null)}>{extra.label}<X size={12} className="x" /></button> : null}
          <Btn small variant="ghost" onClick={() => { setFilters({}); setExtra(null); }}>Clear all</Btn>
          {query.filters ? <Btn small variant="ghost" onClick={() => setCrateFor([])}><ListPlus size={13} />Save as smart crate</Btn> : null}
        </div>
      ) : null}
      {selection.length > 1 ? (
        <div className="row card flat" style={{ marginBottom: 10, padding: "6px 10px" }} role="toolbar" aria-label="Selection actions">
          <strong className="num">{selection.length.toLocaleString()} selected</strong>
          <span className="spacer" />
          <Btn small onClick={() => setCrateFor(selection)}><ListPlus size={13} />Add to crate</Btn>
          <Btn small onClick={() => api.startAnalysis(selection, true).then(() => toast("Analysing in the background"), fail)}><Waves size={13} />Analyse</Btn>
          <Btn small onClick={() => setTagFor(selection)}><Tag size={13} />Tag</Btn>
          <Btn small variant="ghost" onClick={() => setState({ selection: [] })}>Clear</Btn>
        </div>
      ) : null}
      <TrackTable query={query} sort={sort} desc={desc} onSort={(s, d) => { setSort(s); setDesc(d); }} onOpen={(id) => setState({ drawer: id })} menu={menu} onTotal={setTotal} />
      {showCols ? <ColumnsDialog onClose={() => setShowCols(false)} /> : null}
      {crateFor ? <AddToCrate ids={crateFor} rules={crateFor.length === 0 ? query.filters ?? null : null} onClose={() => setCrateFor(null)} /> : null}
      {tagFor ? <TagDialog ids={tagFor} onClose={() => setTagFor(null)} /> : null}
    </div>
  );
}

function FacetSelect(p: { label: string; value?: string; options?: [string, number][]; onChange: (v?: string) => void; fmt?: (v: string) => string }) {
  return (
    <label className="field">{p.label}
      <select className="input" value={p.value ?? ""} onChange={(e) => p.onChange(e.target.value || undefined)}>
        <option value="">Any</option>
        {(p.options ?? []).map(([v, n]) => <option key={v} value={v}>{p.fmt ? p.fmt(v) : v} ({n})</option>)}
      </select>
    </label>
  );
}

function ColumnsDialog({ onClose }: { onClose: () => void }) {
  const cols = useStore((s) => s.prefs.columns);
  const toggle = (c: string) => setPrefs({ columns: cols.includes(c) ? cols.filter((x) => x !== c) : ALL_COLUMNS.filter((x) => x === c || cols.includes(x)) });
  return (
    <Dialog title="Columns" onClose={onClose} foot={<Btn variant="primary" onClick={onClose}>Done</Btn>}>
      <div className="grid three">
        {ALL_COLUMNS.filter((c) => c !== "added").map((c) => (
          <label key={c} className="switch"><input type="checkbox" checked={cols.includes(c)} disabled={c === "title"} onChange={() => toggle(c)} />{COLUMNS[c].label || "Artwork"}</label>
        ))}
      </div>
      <p className="faint" style={{ marginTop: 12 }}>Saved with your layout. Density is in Settings → Appearance.</p>
    </Dialog>
  );
}

export function AddToCrate({ ids, rules, onClose }: { ids: number[]; rules: RuleSet | null; onClose: () => void }) {
  const [crates, setCrates] = useState<Crate[]>([]);
  const [name, setName] = useState("");
  useEffect(() => {
    api.listCrates().then((c) => setCrates(c.filter((x) => x.kind === "manual")), fail);
  }, []);
  const add = async (crateId: number) => {
    try {
      const r = await api.crateAdd(crateId, ids);
      toast(`Added ${plural(r.added, "track")}`);
      bump();
      onClose();
    } catch (e) {
      fail(e);
    }
  };
  const create = async () => {
    try {
      const c = await api.createCrate({ name: name.trim(), kind: rules ? "smart" : "manual", rules });
      if (!rules) await api.crateAdd(c.id, ids);
      toast(`Crate "${c.name}" created`);
      bump();
      onClose();
      if (rules) go("crates", c.id);
    } catch (e) {
      fail(e);
    }
  };
  return (
    <Dialog title={rules ? "Save as smart crate" : `Add ${plural(ids.length, "track")} to a crate`} onClose={onClose}>
      <form className="row" onSubmit={(e) => { e.preventDefault(); if (name.trim()) create(); }}>
        <input className="input grow" placeholder={rules ? "Smart crate name" : "New crate name"} value={name} onChange={(e) => setName(e.target.value)} aria-label="Crate name" />
        <Btn type="submit" variant="primary" disabled={!name.trim()}>Create</Btn>
      </form>
      {!rules ? (
        <div className="list" style={{ marginTop: 12, maxHeight: 320, overflow: "auto" }}>
          {crates.map((c) => <button key={c.id} className="item btn ghost" style={{ justifyContent: "flex-start", height: "auto" }} onClick={() => add(c.id)}><span className="grow ellipsis" style={{ textAlign: "left" }}>{c.name}</span><span className="faint num">{c.track_count}</span></button>)}
          {crates.length === 0 ? <p className="faint">No hand-picked crates yet.</p> : null}
        </div>
      ) : null}
    </Dialog>
  );
}

function TagDialog({ ids, onClose }: { ids: number[]; onClose: () => void }) {
  const [t, setT] = useState("");
  return (
    <Dialog title={`Tag ${plural(ids.length, "track")}`} onClose={onClose} foot={<><Btn onClick={onClose}>Cancel</Btn><Btn variant="primary" disabled={!t.trim()} onClick={() => api.setTags(ids, [t.trim()]).then(() => { bump(); toast("Tagged"); onClose(); }, fail)}>Add tag</Btn></>}>
      <input className="input" style={{ width: "100%" }} placeholder="e.g. warm-up, vocal, wedding" value={t} onChange={(e) => setT(e.target.value)} aria-label="Tag" />
      <p className="faint" style={{ marginTop: 8 }}>Tags live in DJ Assistant only; files are not changed.</p>
    </Dialog>
  );
}

export function selectionNow() {
  return getState().selection;
}
