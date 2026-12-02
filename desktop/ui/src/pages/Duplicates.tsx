// Duplicates: exact copies (same audio file bytes, by full-file hash) kept
// apart from possible duplicates and alternate versions, each with a reason.
// Decisions are notes in the catalogue; nothing is deleted or replaced.
import { useMemo, useState } from "react";
import { Copy, Headphones, Play, Square } from "lucide-react";
import { api, reveal } from "../lib/api";
import { bytes, duration, plural } from "../lib/format";
import { bump, fail, go, toast, useStore } from "../lib/store";
import type { DupGroup } from "../lib/types";
import { Compare } from "../components/Compare";
import { Btn, Empty, ErrorState, Loading, Notice, Progress, useAsync } from "../components/ui";

const KIND = { exact: "Exact copies", possible: "Possible duplicates", alternate: "Alternate versions" } as const;
const KIND_HINT = {
  exact: "The whole files are byte-for-byte identical (full-file hash).",
  possible: "Same artist and title with a similar length. They may be the same recording in different files or formats.",
  alternate: "Same artist and title but marked or timed as a different version (edit, remix, extended).",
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
  const hashing = hash.data?.state === "running";

  const by = useMemo(() => {
    const m: Record<string, DupGroup[]> = { exact: [], possible: [], alternate: [] };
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
    </div>
  );
}
