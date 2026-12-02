// Missing tracks: songs that were moved or renamed outside the app. Each one
// shows its old location, the likely new location with the evidence, and is
// relinked only after the DJ ticks it and approves. Catalogue only; undoable.
import { useMemo, useState } from "react";
import { FileSearch, Link2, RotateCcw } from "lucide-react";
import { reveal } from "../lib/api";
import { dateTime, plural } from "../lib/format";
import { bump, fail, go, toast, useStore } from "../lib/store";
import { tools, type MissingTrack } from "../lib/tools";
import { Btn, Dialog, Empty, ErrorState, Loading, Notice, useAsync } from "../components/ui";

const CONF = { high: "ok", medium: "info", low: "warn" } as const;

export function MissingPage() {
  const version = useStore((s) => s.version);
  const list = useAsync(() => tools.relinkCandidates(), [version]);
  const hist = useAsync(() => tools.relinkHistory(), [version]);
  const [tab, setTab] = useState<"matches" | "none" | "history">("matches");
  // old id -> chosen new id
  const [pick, setPick] = useState<Record<number, number>>({});
  const [confirm, setConfirm] = useState(false);
  const [busy, setBusy] = useState(false);

  const withMatch = useMemo(() => (list.data ?? []).filter((m) => m.candidates.length), [list.data]);
  const without = useMemo(() => (list.data ?? []).filter((m) => !m.candidates.length), [list.data]);
  const chosen = Object.entries(pick).map(([o, n]) => ({ old_id: Number(o), new_id: n }));
  const usedNew = new Set(Object.values(pick));

  const tickHigh = () => {
    const p: Record<number, number> = {};
    const used = new Set<number>();
    for (const m of withMatch) {
      const c = m.candidates[0];
      if (c.confidence === "high" && !c.older_copy && !used.has(c.id)) { p[m.id] = c.id; used.add(c.id); }
    }
    setPick(p);
  };
  const apply = async () => {
    setBusy(true);
    try {
      const r = await tools.relinkApply(chosen);
      toast(`Relinked ${plural(r.relinked.length, "track")}${r.skipped.length ? `, skipped ${r.skipped.length}` : ""}. Only the catalogue changed.`);
      setPick({});
      setConfirm(false);
      bump();
    } catch (e) { fail(e); } finally { setBusy(false); }
  };

  return (
    <div className="page">
      <div className="page-head">
        <div className="grow">
          <h1>Missing tracks</h1>
          <div className="sub">Songs that were moved or renamed outside DJ Assistant. Pick the new location for each one and approve to relink it. Crates, edits, tags, play history and analysis stay with the track. Only the catalogue changes: your music files and Serato's crates are not touched.</div>
        </div>
        <Btn onClick={tickHigh} disabled={!withMatch.length}>Tick confident matches</Btn>
        <Btn variant="primary" disabled={!chosen.length} onClick={() => setConfirm(true)}><Link2 size={15} />Relink {chosen.length || ""}</Btn>
      </div>
      <div className="tabs" role="tablist">
        <button role="tab" aria-selected={tab === "matches"} onClick={() => setTab("matches")}>Likely found <span className="faint num">{withMatch.length}</span></button>
        <button role="tab" aria-selected={tab === "none"} onClick={() => setTab("none")}>Not found <span className="faint num">{without.length}</span></button>
        <button role="tab" aria-selected={tab === "history"} onClick={() => setTab("history")}>Relinked</button>
      </div>
      {list.loading && !list.data ? <Loading /> : list.error ? <ErrorState error={list.error} retry={list.reload} /> : tab === "history" ? (
        <History rows={hist.data ?? []} />
      ) : tab === "none" ? (
        !without.length ? <Empty icon={<FileSearch />} title="Nothing unaccounted for">Every missing track has a possible new location, or nothing is missing.</Empty> : (
          <div className="card"><p className="muted">No likely new location was found in your library folders. If you moved them to another drive or folder, add it under Folders & scans and scan it, then come back.</p>
            <table className="layers"><thead><tr><th>Track</th><th>Last location</th><th>Last seen</th><th>Crates</th></tr></thead>
              <tbody>{without.slice(0, 500).map((m) => <tr key={m.id}><td>{m.artist ?? "—"} – {m.title ?? "—"}</td><td className="mono ellipsis" style={{ maxWidth: 460, fontSize: 12 }} title={m.old_path}>{m.old_path}</td><td>{dateTime(m.last_seen_at)}</td><td className="num">{m.crates}</td></tr>)}</tbody></table>
          </div>
        )
      ) : !withMatch.length ? (
        <Empty icon={<FileSearch />} title="No moved tracks found">After a scan, tracks that disappeared from one place and appeared in another show up here.</Empty>
      ) : (
        <div className="grid">
          {withMatch.slice(0, 300).map((m) => <Item key={m.id} m={m} picked={pick[m.id] ?? null} usedNew={usedNew} onPick={(n) => setPick((p) => { const q = { ...p }; if (n === null) delete q[m.id]; else q[m.id] = n; return q; })} />)}
          {withMatch.length > 300 ? <div className="faint">Showing 300 of {withMatch.length}.</div> : null}
        </div>
      )}
      {confirm ? (
        <Dialog title={`Relink ${plural(chosen.length, "track")}?`} onClose={() => setConfirm(false)} foot={<><Btn onClick={() => setConfirm(false)}>Cancel</Btn><Btn variant="primary" busy={busy} onClick={apply}>Relink</Btn></>}>
          <p>Each track will point at its new location and keep its crates, edits, tags, history and analysis. The duplicate entry at the new location is folded into it.</p>
          <p className="muted">Music files are not moved, renamed or changed. Serato may still show these as missing until it's pointed at the new locations. You can undo each relink from the Relinked tab.</p>
        </Dialog>
      ) : null}
    </div>
  );
}

function Item({ m, picked, usedNew, onPick }: { m: MissingTrack; picked: number | null; usedNew: Set<number>; onPick: (n: number | null) => void }) {
  return (
    <section className="card">
      <div className="row wrap">
        <strong className="grow">{m.artist ?? "Unknown artist"} – {m.title ?? "Unknown title"}</strong>
        {m.crates ? <span className="badge accent">{plural(m.crates, "crate")}</span> : null}
        {m.has_edits ? <span className="badge info">your edits</span> : null}
        {m.plays ? <span className="badge info">{plural(m.plays, "play")}</span> : null}
        <Btn small variant="ghost" onClick={() => go("library", m.id)}>Details</Btn>
      </div>
      <div className="faint" style={{ fontSize: 12.5, marginTop: 4 }}>Was at <span className="mono">{m.old_path}</span> (last seen {dateTime(m.last_seen_at)})</div>
      <div className="list" style={{ marginTop: 8 }}>
        {m.candidates.map((c) => {
          const taken = usedNew.has(c.id) && picked !== c.id;
          return (
            <label key={c.id} className="item" style={{ alignItems: "flex-start", opacity: taken ? 0.55 : 1 }}>
              <input type="radio" name={`m${m.id}`} checked={picked === c.id} disabled={taken} onChange={() => onPick(c.id)} aria-label={`Relink to ${c.path}`} />
              <div className="grow col" style={{ gap: 2 }}>
                <span className="mono ellipsis" style={{ fontSize: 12 }} title={c.path}>{c.path}</span>
                <span className="faint" style={{ fontSize: 12 }}>{c.reasons.join(" · ")}</span>
                {c.older_copy ? <span className="faint" style={{ fontSize: 12 }}>This file was already in your library before the old one went missing, so it may be a copy you kept rather than the moved file.</span> : null}
              </div>
              <span className={`badge ${CONF[c.confidence]}`}>{c.confidence}</span>
              <Btn small variant="ghost" onClick={(e) => { e.preventDefault(); reveal(c.path); }}>Show</Btn>
            </label>
          );
        })}
        <label className="item"><input type="radio" name={`m${m.id}`} checked={picked === null} onChange={() => onPick(null)} /><span className="muted">Leave as missing for now</span></label>
      </div>
    </section>
  );
}

function History({ rows }: { rows: { id: number; old_path: string; new_path: string; at: number; undone_at: number | null; evidence: string | null }[] }) {
  if (!rows.length) return <Empty icon={<Link2 />} title="No relinks yet">Approved relinks are listed here and can be undone.</Empty>;
  return (
    <div className="card">
      <table className="layers"><thead><tr><th>When</th><th>From</th><th>To</th><th /></tr></thead>
        <tbody>{rows.map((r) => (
          <tr key={r.id}>
            <td>{dateTime(r.at)}</td>
            <td className="mono ellipsis" style={{ maxWidth: 320, fontSize: 12 }} title={r.old_path}>{r.old_path}</td>
            <td className="mono ellipsis" style={{ maxWidth: 320, fontSize: 12 }} title={r.new_path}>{r.new_path}</td>
            <td>{r.undone_at ? <span className="faint">Undone</span> : <Btn small onClick={() => tools.relinkUndo(r.id).then(() => { toast("Relink undone. The file at the new location will be picked up again by the next scan."); bump(); }, fail)}><RotateCcw size={13} />Undo</Btn>}</td>
          </tr>
        ))}</tbody></table>
      <Notice>Undo points the track back at its old location (shown as missing). It never moves files.</Notice>
    </div>
  );
}
