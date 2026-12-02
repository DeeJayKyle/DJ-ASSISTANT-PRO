// Health: what's missing, unreadable or incomplete, with a fix list for each.
// Fixes edit DJ Assistant's catalogue values ("yours"), never the files.
import { useState } from "react";
import { HeartPulse, Wrench } from "lucide-react";
import { api } from "../lib/api";
import { dateTime, plural } from "../lib/format";
import { bump, fail, go, showInLibrary, toast, useStore } from "../lib/store";
import type { FixRow, HealthItem } from "../lib/types";
import { Btn, Dialog, Empty, ErrorState, Loading, Notice, useAsync } from "../components/ui";

export function HealthPage() {
  const version = useStore((s) => s.version);
  const h = useAsync(() => api.health(), [version]);
  const [fixing, setFixing] = useState<HealthItem | null>(null);

  if (h.loading && !h.data) return <div className="page"><Loading /></div>;
  if (h.error || !h.data) return <div className="page"><ErrorState error={h.error ?? "Couldn't load"} retry={h.reload} /></div>;
  const d = h.data;
  const open = (it: HealthItem) => showInLibrary({ filters: it.filters, label: it.label });

  return (
    <div className="page">
      <div className="page-head">
        <div className="grow">
          <h1>Library health</h1>
          <div className="sub">Missing files, unreadable files and tracks missing the details DJs rely on. Fixes update DJ Assistant's catalogue; files are only changed from Files, with a preview.</div>
        </div>
      </div>
      {d.items.every((i) => i.count === 0) ? <Empty icon={<HeartPulse />} title="Everything looks healthy">No missing files, unreadable files or gaps found.</Empty> : (
        <div className="grid three">
          {d.items.map((it) => (
            <div key={it.id} className="card" style={{ opacity: it.count ? 1 : 0.6 }}>
              <div className="big num">{it.count.toLocaleString()}</div>
              <strong>{it.label}</strong>
              <p className="muted" style={{ fontSize: 13 }}>{it.explanation}</p>
              {it.count > 0 ? (
                <div className="row wrap" style={{ marginTop: "auto" }}>
                  {it.fix_fields.length ? <Btn small variant="primary" onClick={() => setFixing(it)} aria-label={`Fix ${it.label}`}><Wrench size={13} />Fix</Btn> : null}
                  <Btn small variant="ghost" onClick={() => open(it)}>Show in library</Btn>
                </div>
              ) : null}
            </div>
          ))}
        </div>
      )}
      <h2 style={{ margin: "24px 0 10px" }}>Last scan</h2>
      {d.last_scan ? (
        <div className="card">
          <div className="row wrap" style={{ gap: 28 }}>
            <KV k="Status" v={d.last_scan.status} /><KV k="Finished" v={dateTime(d.last_scan.finished_at)} /><KV k="Files seen" v={d.last_scan.files_seen.toLocaleString()} />
            <KV k="New / changed / same" v={`${d.last_scan.added} / ${d.last_scan.updated} / ${d.last_scan.unchanged}`} /><KV k="Not found" v={d.last_scan.missing} /><KV k="Problems" v={d.last_scan.errors} />
          </div>
          {d.last_scan.message ? <p className="faint">{d.last_scan.message}</p> : null}
        </div>
      ) : <p className="muted">No scan yet. <Btn small onClick={() => go("sources")}>Add a folder</Btn></p>}
      {d.recent_errors.length ? (
        <>
          <h2 style={{ margin: "24px 0 10px" }}>Problems in the last scan</h2>
          <div className="card" style={{ padding: 0, overflow: "auto" }}>
            <table className="layers"><thead><tr><th>Type</th><th>File or folder</th><th>What happened</th></tr></thead>
              <tbody>{d.recent_errors.map((e, i) => <tr key={i}><td>{e.kind}</td><td className="mono" style={{ fontSize: 12 }}>{e.path}</td><td>{e.message}</td></tr>)}</tbody></table>
          </div>
        </>
      ) : null}
      <Notice kind="info">Low-bitrate warnings use your threshold of {d.low_bitrate_threshold_kbps} kbps and apply only to lossy files with a known bitrate.</Notice>
      {fixing ? <FixDialog item={fixing} onClose={() => { setFixing(null); bump(); }} /> : null}
    </div>
  );
}

function KV({ k, v }: { k: string; v: React.ReactNode }) {
  return <div><div className="faint" style={{ fontSize: 12 }}>{k}</div><strong>{v}</strong></div>;
}

function FixDialog({ item, onClose }: { item: HealthItem; onClose: () => void }) {
  const [offset, setOffset] = useState(0);
  const [nonce, setNonce] = useState(0);
  const list = useAsync(() => api.healthFixList(item.id, 50, offset), [item.id, offset, nonce]);
  return (
    <Dialog wide title={`Fix: ${item.label}`} onClose={onClose}>
      <p className="muted">Type a value or pick a hint. Hints show where they came from. Values you save are yours and take priority over file tags and estimates.</p>
      {list.loading && !list.data ? <Loading /> : list.error ? <ErrorState error={list.error} retry={list.reload} /> : (
        <>
          <div className="list">{list.data!.rows.map((r) => <FixLine key={r.track.id} r={r} fields={list.data!.fields} onSaved={() => setNonce((n) => n + 1)} />)}</div>
          <div className="row" style={{ marginTop: 10 }}>
            <span className="grow faint">{offset + 1}–{offset + list.data!.rows.length} of {plural(list.data!.total, "track")}</span>
            <Btn small disabled={offset === 0} onClick={() => setOffset(Math.max(0, offset - 50))}>Previous</Btn>
            <Btn small disabled={offset + 50 >= list.data!.total} onClick={() => setOffset(offset + 50)}>Next</Btn>
          </div>
        </>
      )}
    </Dialog>
  );
}

function FixLine({ r, fields, onSaved }: { r: FixRow; fields: string[]; onSaved: () => void }) {
  const [vals, setVals] = useState<Record<string, string>>({});
  const save = (patch: Record<string, string>) => {
    const p: Record<string, unknown> = {};
    for (const [k, v] of Object.entries(patch)) if (v.trim()) p[k] = ["bpm", "energy", "year", "rating"].includes(k) ? Number(v) : v.trim();
    if (!Object.keys(p).length) return;
    api.updateUserFields([r.track.id], p).then(() => { toast("Saved."); onSaved(); }, fail);
  };
  return (
    <div className="item" style={{ flexWrap: "wrap" }}>
      <div style={{ minWidth: 220, flex: 1 }}>
        <div className="ellipsis">{r.track.artist ?? "Unknown artist"} – {r.track.title ?? r.track.file_name}</div>
        <div className="faint mono ellipsis" style={{ fontSize: 11.5 }}>{r.folder}</div>
      </div>
      {fields.map((f) => <input key={f} className="input" style={{ width: 120 }} placeholder={f} aria-label={`${f} for ${r.track.title ?? r.track.file_name}`} value={vals[f] ?? ""} onChange={(e) => setVals({ ...vals, [f]: e.target.value })} onKeyDown={(e) => e.key === "Enter" && save(vals)} />)}
      <Btn small onClick={() => save(vals)}>Save</Btn>
      {r.hints.length ? <div className="row wrap" style={{ width: "100%", gap: 6 }}>{r.hints.map((h, i) => <button key={i} className="chip" title={h.evidence} onClick={() => save({ [h.field]: h.value })}>{h.field}: {h.value} <span className="faint">· {h.source}</span></button>)}</div> : null}
    </div>
  );
}
