// Review: suggested corrections from analysis, filenames, folders and
// (opt-in) online sources. Nothing changes until you approve it, every
// decision can be undone, and approving changes the catalogue, not files.
import { useMemo, useState } from "react";
import { BadgeCheck, Check, RotateCcw, Sparkles, X } from "lucide-react";
import { api } from "../lib/api";
import { plural } from "../lib/format";
import { bump, fail, go, toast, useStore } from "../lib/store";
import type { Suggestion } from "../lib/types";
import { Btn, Dialog, Empty, ErrorState, Loading, Notice, useAsync } from "../components/ui";

type Status = "pending" | "accepted" | "rejected";
const FIELD: Record<string, string> = { bpm: "BPM", key: "Key", musical_key: "Key", energy: "Energy", genre: "Genre", year: "Year", artist: "Artist", title: "Title", album: "Album", label: "Label" };

export function ReviewPage() {
  const version = useStore((s) => s.version);
  const [status, setStatus] = useState<Status>("pending");
  const [field, setField] = useState("");
  const [source, setSource] = useState("");
  const [edit, setEdit] = useState<Suggestion | null>(null);
  const [bulk, setBulk] = useState(false);
  const list = useAsync(() => api.suggestions(status), [status, version]);
  const counts = useAsync(() => api.suggestionCounts(), [version]);

  const rows = useMemo(() => (list.data ?? []).filter((s) => (!field || s.field === field) && (!source || s.source === source)), [list.data, field, source]);
  const fields = useMemo(() => [...new Set((list.data ?? []).map((s) => s.field))], [list.data]);
  const sources = useMemo(() => [...new Set((list.data ?? []).map((s) => s.source))], [list.data]);

  const act = (p: Promise<unknown>, msg: string, undo?: () => Promise<unknown>) =>
    p.then(() => { toast(msg, "info", undo ? { label: "Undo", run: () => undo().then(bump, fail) } : undefined); bump(); }, fail);

  return (
    <div className="page">
      <div className="page-head">
        <div className="grow">
          <h1>Review suggestions</h1>
          <div className="sub">Corrections DJ Assistant found, each with where it came from and how sure it is. Approving updates the catalogue only. Writing to files is a separate, previewed step under Files.</div>
        </div>
        <Btn onClick={() => api.generateSuggestions().then((r) => { toast(r.created ? `Found ${plural(r.created, "new suggestion")}.` : "No new suggestions."); bump(); }, fail)}><Sparkles size={15} />Look for suggestions</Btn>
        <Btn variant="primary" disabled={status !== "pending" || !rows.length} onClick={() => setBulk(true)}><BadgeCheck size={15} />Approve many…</Btn>
      </div>
      <div className="tabs" role="tablist">
        {(["pending", "accepted", "rejected"] as Status[]).map((s) => (
          <button key={s} role="tab" aria-selected={status === s} onClick={() => setStatus(s)}>
            {{ pending: "Waiting", accepted: "Approved", rejected: "Rejected" }[s]} <span className="faint num">{counts.data?.[s] ?? ""}</span>
          </button>
        ))}
      </div>
      <div className="row wrap" style={{ marginBottom: 12 }}>
        <select className="input" aria-label="Field" value={field} onChange={(e) => setField(e.target.value)}><option value="">All fields</option>{fields.map((f) => <option key={f} value={f}>{FIELD[f] ?? f}</option>)}</select>
        <select className="input" aria-label="Source" value={source} onChange={(e) => setSource(e.target.value)}><option value="">All sources</option>{sources.map((s) => <option key={s} value={s}>{s}</option>)}</select>
        <span className="faint">{plural(rows.length, "suggestion")}</span>
      </div>
      {list.loading && !list.data ? <Loading /> : list.error ? <ErrorState error={list.error} retry={list.reload} /> : !rows.length ? (
        <Empty icon={<BadgeCheck />} title={status === "pending" ? "Nothing waiting for review" : "Nothing here yet"}>
          {status === "pending" ? "Run analysis or “Look for suggestions” to find likely BPM, key, genre and tag corrections." : "Decisions you make appear here and can be undone."}
        </Empty>
      ) : (
        <div className="card" style={{ padding: 0 }}>
          <table className="layers" style={{ fontSize: 13.5 }}>
            <thead><tr><th>Track</th><th>Field</th><th>Now</th><th>Suggested</th><th>Why</th><th>Sure</th><th /></tr></thead>
            <tbody>
              {rows.slice(0, 500).map((s) => (
                <tr key={s.id}>
                  <td><button className="btn ghost small" style={{ textAlign: "left" }} onClick={() => go("library", s.track_id)}>{s.track}</button></td>
                  <td>{FIELD[s.field] ?? s.field}</td>
                  <td className="diff-old">{s.current_value ?? "—"}</td>
                  <td className="diff-new">{s.suggested_value}</td>
                  <td className="faint" style={{ maxWidth: 320 }}><span className="badge">{s.source}</span> {s.evidence}</td>
                  <td className="num">{s.confidence != null ? `${Math.round(s.confidence * 100)}%` : "—"}</td>
                  <td style={{ whiteSpace: "nowrap" }}>
                    {s.status === "pending" ? (
                      <>
                        <Btn small icon aria-label={`Approve ${s.suggested_value} for ${s.track}`} onClick={() => act(api.acceptSuggestion(s.id), "Approved. The catalogue now uses this value.", () => api.resetSuggestion(s.id))}><Check size={13} /></Btn>
                        <Btn small onClick={() => setEdit(s)}>Edit…</Btn>
                        <Btn small icon variant="ghost" aria-label={`Reject suggestion for ${s.track}`} onClick={() => act(api.rejectSuggestion(s.id), "Rejected. It won't be suggested again.", () => api.resetSuggestion(s.id))}><X size={13} /></Btn>
                      </>
                    ) : <Btn small onClick={() => act(api.resetSuggestion(s.id), "Undone. The suggestion is waiting again and the previous value is back.")}><RotateCcw size={13} />Undo</Btn>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
          {rows.length > 500 ? <div className="faint" style={{ padding: 10 }}>Showing the first 500. Narrow by field or source to see the rest.</div> : null}
        </div>
      )}
      {edit ? <EditValue s={edit} onClose={() => setEdit(null)} /> : null}
      {bulk ? <BulkApprove sources={sources} onClose={() => setBulk(false)} /> : null}
    </div>
  );
}

function EditValue({ s, onClose }: { s: Suggestion; onClose: () => void }) {
  const [v, setV] = useState(s.suggested_value);
  return (
    <Dialog title={`${FIELD[s.field] ?? s.field} for ${s.track}`} onClose={onClose} foot={<><Btn onClick={onClose}>Cancel</Btn><Btn variant="primary" disabled={!v.trim()} onClick={() => api.acceptSuggestion(s.id, v.trim()).then(() => { toast("Saved your value. It takes priority over estimates."); bump(); onClose(); }, fail)}>Approve this value</Btn></>}>
      <p className="muted">Suggested “{s.suggested_value}” from {s.source}. Your value always wins over estimates.</p>
      <input className="input" autoFocus style={{ width: "100%" }} value={v} onChange={(e) => setV(e.target.value)} aria-label="Value" />
    </Dialog>
  );
}

function BulkApprove({ sources, onClose }: { sources: string[]; onClose: () => void }) {
  const [min, setMin] = useState(0.9);
  const [source, setSource] = useState("");
  return (
    <Dialog title="Approve many suggestions" onClose={onClose} foot={<><Btn onClick={onClose}>Cancel</Btn><Btn variant="primary" onClick={() => api.acceptBulk(min, source || null).then((r) => { toast(`Approved ${plural(r.accepted, "suggestion")}. Each can be undone from Approved.`); bump(); onClose(); }, fail)}>Approve</Btn></>}>
      <label className="col">Only when at least this sure: {Math.round(min * 100)}%<input type="range" min={0.5} max={1} step={0.05} value={min} onChange={(e) => setMin(Number(e.target.value))} aria-label="Minimum confidence" /></label>
      <label className="col" style={{ marginTop: 10 }}>From<select className="input" value={source} onChange={(e) => setSource(e.target.value)} aria-label="Source"><option value="">Any source</option>{sources.map((s) => <option key={s}>{s}</option>)}</select></label>
      <Notice>This updates DJ Assistant's catalogue only. Your music files are not changed.</Notice>
    </Dialog>
  );
}
