// Batch tag editor: edit catalogue fields for a crate or the tracks selected
// in Tracks, with fill-down, set-all and find-and-replace. Changes are
// reviewed, saved together, and can be undone exactly. Files are only changed
// by the separate, previewed "write to files" step.
// The Cue points tab is read-only: cue editing waits for real Serato testing.
import { useMemo, useState } from "react";
import { Disc3, PenLine, Undo2 } from "lucide-react";
import { api } from "../lib/api";
import { dateTime, plural } from "../lib/format";
import { bump, fail, toast, useStore } from "../lib/store";
import { tagTools, type CueOverview, type TagEdit, type TagField, type TagRow, type TagValue } from "../lib/tools";
import type { PlannedChange } from "../lib/types";
import { Btn, Dialog, Empty, Loading, Notice, useAsync } from "../components/ui";
import { TagPlan } from "./Files";

const LABELS: Record<TagField, string> = {
  title: "Title", artist: "Artist", album: "Album", genre: "Genre", year: "Year", original_year: "Original year",
  bpm: "BPM", key: "Key", energy: "Energy", rating: "Rating", mood: "Mood", color: "Colour", version_label: "Version",
  clean_explicit: "Clean/explicit", record_label: "Label", event: "Event", notes: "Notes",
};
const ALL = Object.keys(LABELS) as TagField[];
const DEFAULT_COLS: TagField[] = ["title", "artist", "genre", "year", "bpm", "key", "energy", "rating", "record_label"];

const show = (v: TagValue | undefined) => (v === null || v === undefined ? "" : String(v));

type Source = { kind: "selection" } | { kind: "crate"; id: number };

export function TagEditorPage() {
  const [tab, setTab] = useState<"edit" | "cues">("edit");
  const selection = useStore((s) => s.selection);
  const crates = useAsync(() => api.listCrates(), []);
  const [source, setSource] = useState<Source | null>(null);
  const src: Source | null = source ?? (selection.length ? { kind: "selection" } : null);
  const sel = src?.kind === "crate" ? { crate_id: src.id } : src ? { ids: selection } : null;
  const key = src ? (src.kind === "crate" ? `c${src.id}` : `s${selection.join(",")}`) : "";

  return (
    <div className="page">
      <div className="page-head">
        <div className="grow">
          <h1>Tag editor</h1>
          <div className="sub">Edit track info for a whole crate at once. Changes go into the DJ Assistant catalogue first and can be undone exactly; writing them into the music files is a separate step with its own preview.</div>
        </div>
      </div>
      <div className="row wrap" style={{ marginBottom: 12 }}>
        <label className="row">Tracks
          <select className="input" aria-label="Tracks to edit" value={src ? (src.kind === "crate" ? String(src.id) : "sel") : ""}
            onChange={(e) => setSource(e.target.value === "sel" ? { kind: "selection" } : e.target.value ? { kind: "crate", id: Number(e.target.value) } : null)}>
            <option value="">Choose a crate…</option>
            {selection.length ? <option value="sel">Selected in Tracks ({selection.length})</option> : null}
            {(crates.data ?? []).map((c) => <option key={c.id} value={c.id}>{c.name} ({c.track_count})</option>)}
          </select>
        </label>
        <div className="tabs" role="tablist" style={{ marginLeft: "auto" }}>
          <button role="tab" aria-selected={tab === "edit"} onClick={() => setTab("edit")}>Edit tags</button>
          <button role="tab" aria-selected={tab === "cues"} onClick={() => setTab("cues")}>Cue points (read-only)</button>
        </div>
      </div>
      {!sel ? <Empty icon={<PenLine />} title="Choose a crate to edit">Or select tracks in Tracks and come back here.</Empty>
        : tab === "edit" ? <Editor key={key} sel={sel} /> : <Cues key={key} sel={sel} />}
      {tab === "edit" ? <History /> : null}
    </div>
  );
}

function Editor({ sel }: { sel: { crate_id: number } | { ids: number[] } }) {
  const settings = useStore((s) => s.settings);
  const rows = useAsync(() => tagTools.rows(sel), []);
  const [cols, setCols] = useState<TagField[]>(DEFAULT_COLS);
  const [draft, setDraft] = useState<Record<string, string>>({});
  const [ticked, setTicked] = useState<Set<number>>(new Set());
  const [field, setField] = useState<TagField>("genre");
  const [value, setValue] = useState("");
  const [find, setFind] = useState("");
  const [review, setReview] = useState(false);
  const [saved, setSaved] = useState<number[] | null>(null);
  const [plan, setPlan] = useState<{ token: string; plan: PlannedChange[] } | null>(null);
  const data = rows.data ?? [];
  const target = (r: TagRow) => !ticked.size || ticked.has(r.id);
  const cell = (r: TagRow, f: TagField) => draft[`${r.id}:${f}`] ?? show(r.values[f]);

  const edits = useMemo(() => {
    const out: (TagEdit & { old: string; file: string })[] = [];
    for (const r of data) for (const f of ALL) {
      const d = draft[`${r.id}:${f}`];
      if (d === undefined || d.trim() === show(r.values[f]).trim()) continue;
      out.push({ id: r.id, field: f, value: d.trim() === "" ? null : d.trim(), old: show(r.values[f]), file: r.file_name });
    }
    return out;
  }, [draft, data]);

  const setMany = (fn: (r: TagRow, i: number) => string | null) => setDraft((d) => {
    const n = { ...d };
    data.filter(target).forEach((r, i) => { const v = fn(r, i); if (v !== null) n[`${r.id}:${field}`] = v; });
    return n;
  });
  const setAll = () => setMany(() => value);
  const fillDown = () => { const first = data.find(target); if (first) { const v = cell(first, field); setMany(() => v); } };
  const replace = () => {
    if (!find) return;
    const re = new RegExp(find.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"), "gi");
    setMany((r) => { const cur = cell(r, field); const next = cur.replace(re, value); return next === cur ? null : next; });
  };
  const titleCase = () => setMany((r) => cell(r, field).toLowerCase().replace(/(^|[\s(\-/])(\p{L})/gu, (_m, a: string, b: string) => a + b.toUpperCase()));

  const save = () => tagTools.apply(edits.map(({ id, field, value }) => ({ id, field, value })), `${plural(edits.length, "change")} in the tag editor`).then((r) => {
    toast(`Saved ${plural(r.changed, "change")} to the catalogue. The music files weren't changed.`, "info",
      r.batch_id ? { label: "Undo", run: () => tagTools.undo(r.batch_id!).then(() => { toast("Undone."); bump(); rows.reload(); setDraft({}); }, fail) } : undefined);
    setSaved([...new Set(edits.map((e) => e.id))]);
    setDraft({}); setReview(false); bump(); rows.reload();
  }, fail);

  if (rows.loading && !rows.data) return <Loading />;
  if (!data.length) return <Empty icon={<PenLine />} title="No tracks here" />;
  return (
    <section className="card">
      <div className="row wrap" style={{ gap: 6 }}>
        <label className="row">Field <select className="input" aria-label="Field" value={field} onChange={(e) => setField(e.target.value as TagField)}>{ALL.map((f) => <option key={f} value={f}>{LABELS[f]}</option>)}</select></label>
        <input className="input" placeholder="Find (optional)" aria-label="Find" value={find} onChange={(e) => setFind(e.target.value)} style={{ width: 130 }} />
        <input className="input" placeholder="Value / replace with" aria-label="Value" value={value} onChange={(e) => setValue(e.target.value)} style={{ width: 170 }} />
        <Btn small onClick={setAll}>Set {ticked.size ? "ticked" : "all"}</Btn>
        <Btn small onClick={fillDown}>Fill down from first</Btn>
        <Btn small disabled={!find} onClick={replace}>Replace</Btn>
        <Btn small onClick={titleCase}>Title Case</Btn>
        <span className="grow" />
        <Btn small variant="ghost" disabled={!edits.length} onClick={() => setDraft({})}>Discard</Btn>
        <Btn variant="primary" disabled={!edits.length} onClick={() => setReview(true)}>Review {plural(edits.length, "change")}</Btn>
      </div>
      <details style={{ margin: "8px 0" }}>
        <summary className="faint" style={{ fontSize: 12.5 }}>Columns</summary>
        <div className="row wrap">{ALL.map((f) => (
          <label key={f} className="row" style={{ fontSize: 12.5 }}><input type="checkbox" checked={cols.includes(f)} onChange={() => setCols((c) => c.includes(f) ? c.filter((x) => x !== f) : ALL.filter((x) => x === f || c.includes(x)))} />{LABELS[f]}</label>
        ))}</div>
      </details>
      <div style={{ overflow: "auto", maxHeight: "60vh" }}>
        <table className="layers">
          <thead><tr>
            <th><input type="checkbox" aria-label="Tick all" checked={ticked.size === data.length} onChange={() => setTicked(ticked.size === data.length ? new Set() : new Set(data.map((r) => r.id)))} /></th>
            <th>File</th>{cols.map((f) => <th key={f}>{LABELS[f]}</th>)}
          </tr></thead>
          <tbody>{data.map((r) => (
            <tr key={r.id} style={{ opacity: r.present ? 1 : 0.6 }}>
              <td><input type="checkbox" aria-label={`Tick ${r.file_name}`} checked={ticked.has(r.id)} onChange={() => setTicked((s) => { const n = new Set(s); if (n.has(r.id)) n.delete(r.id); else n.add(r.id); return n; })} /></td>
              <td className="ellipsis" style={{ maxWidth: 200, fontSize: 12 }} title={r.file_name}>{r.file_name}</td>
              {cols.map((f) => {
                const k = `${r.id}:${f}`, changed = draft[k] !== undefined && draft[k].trim() !== show(r.values[f]).trim();
                return <td key={f}><input className="input" aria-label={`${LABELS[f]} for ${r.file_name}`} value={cell(r, f)}
                  title={r.own.includes(f) ? "Your value (overrides the file's tag)" : "From the file or analysis"}
                  style={{ minWidth: f === "title" || f === "artist" || f === "notes" ? 160 : 70, fontWeight: r.own.includes(f) ? 600 : undefined, outline: changed ? "2px solid var(--accent)" : undefined }}
                  onChange={(e) => setDraft((d) => ({ ...d, [k]: e.target.value }))} /></td>;
              })}
            </tr>
          ))}</tbody>
        </table>
      </div>
      <p className="faint" style={{ fontSize: 12.5 }}>Bold values are your own; the rest come from the file's tags or analysis. Clearing a value goes back to the file's tag.</p>
      {saved ? (
        <Notice title="Saved to the catalogue">
          The music files still have their old tags. <Btn small onClick={() => api.fixFilesPreview({ ids: saved }, false).then(setPlan, fail)}>Preview writing to {plural(saved.length, "file")}…</Btn>
        </Notice>
      ) : null}
      {review ? (
        <Dialog wide title={`Review ${plural(edits.length, "change")}`} onClose={() => setReview(false)}
          foot={<><Btn onClick={() => setReview(false)}>Back</Btn><Btn variant="primary" onClick={save}>Save to catalogue</Btn></>}>
          <div style={{ maxHeight: 420, overflow: "auto" }}>
            <table className="layers"><thead><tr><th>File</th><th>Field</th><th>Now</th><th>New</th></tr></thead>
              <tbody>{edits.slice(0, 1000).map((e) => (
                <tr key={`${e.id}:${e.field}`}><td className="ellipsis" style={{ maxWidth: 220 }}>{e.file}</td><td>{LABELS[e.field]}</td><td className="faint">{e.old || "—"}</td><td>{e.value ?? <em className="faint">cleared</em>}</td></tr>
              ))}</tbody></table>
          </div>
          <p className="faint" style={{ fontSize: 12.5 }}>Only the catalogue changes. Every old value is kept, so the whole batch can be undone.</p>
        </Dialog>
      ) : null}
      {plan ? <TagPlan p={plan} on={!!settings?.allow_file_changes} onClose={() => setPlan(null)} /> : null}
    </section>
  );
}

function History() {
  const version = useStore((s) => s.version);
  const h = useAsync(() => tagTools.history(), [version]);
  if (!h.data?.length) return null;
  return (
    <section className="card" style={{ marginTop: 12 }}>
      <h3>Recent tag batches</h3>
      <table className="layers"><tbody>{h.data.map((b) => (
        <tr key={b.id}>
          <td>{dateTime(b.created_at)}</td><td>{b.label ?? "Batch edit"}</td><td className="num">{plural(b.tracks, "track")}</td>
          <td>{b.undone_at ? <span className="badge">undone</span> : <Btn small variant="ghost" onClick={() => tagTools.undo(b.id).then((r) => { toast(`Put back ${plural(r.restored, "value")}${r.kept_newer ? `; ${r.kept_newer} changed since were kept` : ""}.`); bump(); }, fail)}><Undo2 size={14} />Undo</Btn>}</td>
        </tr>
      ))}</tbody></table>
    </section>
  );
}

const fmtMs = (ms: number) => { const s = Math.floor(ms / 1000); return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`; };

function Cues({ sel }: { sel: { crate_id: number } | { ids: number[] } }) {
  const [o, setO] = useState<CueOverview | null>(null);
  const [busy, setBusy] = useState(false);
  const read = () => { setBusy(true); tagTools.cues(sel).then(setO, fail).finally(() => setBusy(false)); };
  return (
    <section className="card">
      <Notice kind="warn" title="Read-only, untested with real Serato setups">Cue points, loops and beatgrids are read from the Serato data stored in each file. Nothing is written. Editing or copying cues isn't offered until it has been tested on real Serato installs and players.</Notice>
      {!o ? <Btn variant="primary" busy={busy} onClick={read} style={{ marginTop: 8 }}><Disc3 size={15} />Read cue points</Btn> : (
        <>
          <div className="row wrap" style={{ gap: 8, margin: "8px 0" }}>
            <span className="badge ok">{o.with_cues} with cues</span>
            <span className="badge warn">{o.without_cues} without cues</span>
            {o.unreadable ? <span className="badge bad">{o.unreadable} not readable (missing or offline)</span> : null}
          </div>
          <table className="layers">
            <thead><tr><th>Track</th><th>Cues</th><th>Loops</th><th>Beatgrid</th></tr></thead>
            <tbody>{o.tracks.map((t) => (
              <tr key={t.id}>
                <td>{t.artist ?? "—"} – {t.title ?? t.file_name}</td>
                <td>{!t.readable ? <span className="faint">not readable</span> : t.cues?.length ? (
                  <div className="row wrap" style={{ gap: 4 }}>{t.cues.map((c) => <span key={c.slot} className="badge" style={{ borderLeft: `4px solid ${c.color}` }} title={c.name}>{c.slot + 1} · {fmtMs(c.start_ms)}{c.name ? ` ${c.name}` : ""}</span>)}</div>
                ) : <span className="faint">none</span>}</td>
                <td className="num">{t.loops?.length ?? ""}</td>
                <td>{t.has_grid ? `${t.grid_bpm ? t.grid_bpm.toFixed(2) : "?"} BPM${t.bpm_locked ? " · locked" : ""}` : t.readable ? <span className="faint">none</span> : ""}</td>
              </tr>
            ))}</tbody>
          </table>
        </>
      )}
    </section>
  );
}
