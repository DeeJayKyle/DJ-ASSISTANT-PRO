// Duplicates: exact copies (same audio file bytes, by full-file hash) kept
// apart from possible duplicates and alternate versions, each with a reason.
// Decisions are notes in the catalogue; nothing is deleted or replaced.
import { useMemo, useState } from "react";
import { Copy, Headphones, Play, Scale, Square } from "lucide-react";
import { api, reveal } from "../lib/api";
import { bytes, duration, plural } from "../lib/format";
import { bump, fail, go, toast, useStore } from "../lib/store";
import type { DupGroup } from "../lib/types";
import { Compare } from "../components/Compare";
import { Btn, Dialog, Empty, ErrorState, Loading, Notice, Progress, useAsync } from "../components/ui";
import { tools } from "../lib/tools";
import { OrgPlanDialog } from "./Files";
import type { OrgPlan } from "../lib/types";

const KIND = { exact: "Exact copies", possible: "Possible duplicates", audio: "Same audio", alternate: "Alternate versions" } as const;
const KIND_HINT = {
  exact: "The whole files are byte-for-byte identical (full-file hash).",
  possible: "Same artist and title with a similar length. They may be the same recording in different files or formats.",
  audio: "Audio fingerprints match although names or tags differ (needs analysis). Listen before deciding.",
  alternate: "Same artist and title but marked or timed as a different version (edit, remix, extended). The Versions page groups these by clean, explicit, remix and extended.",
} as const;
const DECISIONS: [string, string][] = [["confirmed_duplicate", "Same recording"], ["intentional_version", "Keep both on purpose"], ["not_duplicate", "Not a duplicate"]];

export function DuplicatesPage() {
  const version = useStore((s) => s.version);
  const jobs = useStore((s) => s.jobs);
  const groups = useAsync(() => api.duplicates(), [version]);
  const hash = useAsync(() => api.hashStatus(), [version, jobs.length]);
  const [kind, setKind] = useState<DupGroup["kind"]>("exact");
  const [showDecided, setShowDecided] = useState(false);
  const [compare, setCompare] = useState<number[] | null>(null);
  const [keep, setKeep] = useState<number[] | null>(null);
  const hashing = hash.data?.state === "running";

  const by = useMemo(() => {
    const m: Record<string, DupGroup[]> = { exact: [], possible: [], audio: [], alternate: [] };
    for (const g of groups.data ?? []) m[g.kind]?.push(g);
    return m;
  }, [groups.data]);
  const shown = (by[kind] ?? []).filter((g) => showDecided || !g.decision);

  return (
    <div className="page">
      <div className="page-head">
        <div className="grow">
          <h1>Duplicates</h1>
          <div className="sub">Exact copies are confirmed by hashing whole files. Possible duplicates and alternate versions are listed separately with the reason. Nothing is ever deleted or replaced automatically.</div>
        </div>
        {hashing ? <Btn onClick={() => api.cancelHash().then(bump, fail)}><Square size={15} />Stop hashing</Btn> : <Btn variant="primary" onClick={() => api.startHash().then(() => toast("Hashing files with the same size. This only reads them."), fail)}><Play size={15} />Find exact copies</Btn>}
      </div>
      {hashing && hash.data ? <div className="card" style={{ marginBottom: 12 }}><strong>Hashing {hash.data.hashed.toLocaleString()} of {hash.data.candidates.toLocaleString()} candidates</strong><Progress value={hash.data.hashed} max={hash.data.candidates} label="Hash progress" /></div> : null}
      <div className="tabs" role="tablist">
        {(Object.keys(KIND) as DupGroup["kind"][]).map((k) => <button key={k} role="tab" aria-selected={kind === k} onClick={() => setKind(k)}>{KIND[k]} <span className="faint num">{(by[k] ?? []).filter((g) => !g.decision).length}</span></button>)}
      </div>
      <div className="row" style={{ marginBottom: 12 }}>
        <span className="muted grow">{KIND_HINT[kind]}</span>
        <label className="row"><input type="checkbox" checked={showDecided} onChange={(e) => setShowDecided(e.target.checked)} />Show reviewed</label>
      </div>
      {groups.loading && !groups.data ? <Loading /> : groups.error ? <ErrorState error={groups.error} retry={groups.reload} /> : !shown.length ? (
        <Empty icon={<Copy />} title={`No ${KIND[kind].toLowerCase()} to review`}>{kind === "exact" ? "Run “Find exact copies” to hash files that share a size." : "Groups appear here after a scan."}</Empty>
      ) : (
        <div className="grid">
          {shown.slice(0, 200).map((g) => (
            <div key={g.key} className="card">
              <div className="row wrap">
                <strong className="grow">{g.tracks[0]?.artist} – {g.tracks[0]?.title}</strong>
                <span className="faint" style={{ fontSize: 12.5 }}>{g.reason}</span>
                {g.kind !== "alternate" ? <Btn small onClick={() => setKeep(g.tracks.map((t) => t.id))}><Scale size={13} />Which to keep?</Btn> : null}
                <Btn small onClick={() => setCompare(g.tracks.map((t) => t.id))}><Headphones size={13} />Compare</Btn>
              </div>
              <table className="layers" style={{ marginTop: 8 }}>
                <thead><tr><th>File</th><th>Format</th><th>Length</th><th>Size</th><th>Status</th><th /></tr></thead>
                <tbody>{g.tracks.map((t) => (
                  <tr key={t.id}>
                    <td className="mono ellipsis" style={{ maxWidth: 420, fontSize: 12 }} title={t.path}>{t.path}</td>
                    <td>{t.format?.toUpperCase()} {t.bitrate_kbps ? `${t.bitrate_kbps}k` : ""}</td>
                    <td className="num">{duration(t.duration_ms)}</td>
                    <td className="num">{bytes(t.file_size)}</td>
                    <td>{t.status === "ok" ? "" : <span className="badge info">{t.status}</span>}</td>
                    <td style={{ whiteSpace: "nowrap" }}><Btn small variant="ghost" onClick={() => go("library", t.id)}>Details</Btn><Btn small variant="ghost" onClick={() => reveal(t.path)}>Show</Btn></td>
                  </tr>
                ))}</tbody>
              </table>
              <div className="row wrap" style={{ marginTop: 8 }}>
                <span className="faint">Your decision:</span>
                {DECISIONS.map(([id, label]) => <button key={id} className="chip" aria-pressed={g.decision === id} onClick={() => api.setDupDecision(g.key, g.decision === id ? null : id).then(bump, fail)}>{label}</button>)}
              </div>
            </div>
          ))}
          {shown.length > 200 ? <div className="faint">Showing 200 of {plural(shown.length, "group")}.</div> : null}
        </div>
      )}
      <Notice>To remove a copy, use Files → Organise, which previews every change, keeps a verified backup and can be undone.</Notice>
      {compare ? <Compare ids={compare} onClose={() => setCompare(null)} /> : null}
      {keep ? <KeepReview ids={keep} onClose={() => setKeep(null)} /> : null}
    </div>
  );
}

/** Facts for each copy (quality, crates, Serato cues, plays, audio match) and a suggested keeper. */
function KeepReview({ ids, onClose }: { ids: number[]; onClose: () => void }) {
  const r = useAsync(() => tools.dupReview(ids), [ids.join(",")]);
  const settings = useStore((s) => s.settings);
  const on = !!settings?.allow_file_changes;
  const [keepId, setKeepId] = useState<number | null>(null);
  const [plan, setPlan] = useState<{ token: string; plan: OrgPlan; title: string } | null>(null);
  const chosen = keepId ?? r.data?.suggested_keep ?? null;
  const previewReplace = () => {
    if (chosen === null) return;
    api.organizePreview({ kind: "replace", keep: chosen, others: ids.filter((i) => i !== chosen) })
      .then((p) => setPlan({ ...p, title: "Keep one copy, move the others to the holding area" }), fail);
  };
  if (plan) return <OrgPlanDialog p={plan} on={on} onClose={() => { setPlan(null); onClose(); }} />;
  return (
    <Dialog wide title="Which copy to keep?" onClose={onClose} foot={<><Btn onClick={onClose}>Close</Btn>{on ? <Btn variant="primary" disabled={chosen === null} onClick={previewReplace}>Preview keeping the ★ copy…</Btn> : <Btn onClick={() => { onClose(); go("settings"); }}>Turn on file changes to replace copies…</Btn>}</>}>
      {r.loading && !r.data ? <Loading /> : r.error ? <ErrorState error={r.error} retry={r.reload} /> : r.data ? (
        <>
          <p><strong>{r.data.summary}</strong></p>
          <table className="layers">
            <thead><tr><th>File</th><th>Quality</th><th>Crates</th><th>Serato cues</th><th>Plays</th><th>Audio vs first</th><th className="num">Score</th></tr></thead>
            <tbody>{r.data.copies.map((c) => (
              <tr key={c.track.id} style={c.track.id === chosen ? { background: "var(--accent-soft)" } : undefined}>
                <td className="mono ellipsis" style={{ maxWidth: 300, fontSize: 12 }} title={c.track.path}><label className="row" style={{ gap: 6 }}><input type="radio" name="keep" checked={chosen === c.track.id} onChange={() => setKeepId(c.track.id)} aria-label={`Keep ${c.track.file_name}`} />{chosen === c.track.id ? "★ " : ""}{c.track.file_name}</label></td>
                <td>{c.track.lossless ? "lossless" : c.track.bitrate_kbps ? `${c.track.bitrate_kbps} kbps` : "—"} {c.track.format?.toUpperCase()}{c.sample_rate ? ` · ${(c.sample_rate / 1000).toFixed(1)} kHz` : ""}</td>
                <td title={c.crates.join(", ")}>{c.crates.length ? plural(c.crates.length, "crate") : "—"}</td>
                <td>{c.cue_points === null ? <span className="faint">can't read</span> : `${c.cue_points} cues, ${c.loops ?? 0} loops`}</td>
                <td className="num">{c.plays || "—"}</td>
                <td>{c.audio_vs_first === null ? <span className="faint">{c === r.data!.copies[0] ? "first" : "not analysed"}</span> : `${Math.round(c.audio_vs_first * 100)}%`}</td>
                <td className="num" title={c.reasons.join(", ")}>{c.score}</td>
              </tr>
            ))}</tbody>
          </table>
          <p className="muted" style={{ marginTop: 8 }}>The suggestion favours lossless or higher bitrate, then crate use, Serato cue points, plays and your edits. It's only a suggestion. Replacing copies happens in File changes, which first moves crates and edits onto the copy you keep, then puts the others in a holding area you can undo.</p>
        </>
      ) : null}
    </Dialog>
  );
}
