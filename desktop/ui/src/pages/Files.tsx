// Files: the only place music files are ever changed. Off by default.
// Every change is previewed exactly, needs explicit approval, is re-checked
// right before it happens, backed up and verified, journalled, and can be
// undone. Removals go to a holding area, never straight to deletion.
import { useState } from "react";
import { AlertTriangle, Archive, Eye, FileAudio, History, LifeBuoy, Lock, RotateCcw, Undo2 } from "lucide-react";
import { api, call } from "../lib/api";
import { bytes, dateTime, plural } from "../lib/format";
import { bump, fail, go, toast, useStore } from "../lib/store";
import type { OrgPlan, PlannedChange } from "../lib/types";
import { Btn, Dialog, Empty, ErrorState, Loading, Notice, useAsync } from "../components/ui";

type Tab = "tags" | "organise" | "holding" | "history" | "recovery";
interface JournalRow { id: number; batch: string; kind: string; src_path: string | null; dst_path: string | null; backup_path: string | null; state: string; detail: string | null; created_at: number; advice: string; src_matches_before: boolean | null; backup_exists: boolean | null }

export function FilesPage() {
  const settings = useStore((s) => s.settings);
  const version = useStore((s) => s.version);
  const rec = useAsync(() => call<{ interrupted: number; failed: number; holding: number }>("recovery_summary"), [version]);
  const [tab, setTab] = useState<Tab>(rec.data?.interrupted ? "recovery" : "tags");
  const on = !!settings?.allow_file_changes;
  const TABS: [Tab, string][] = [["tags", "Write tags"], ["organise", "Rename & sort"], ["holding", "Holding area"], ["history", "History & undo"], ["recovery", "Recovery"]];

  return (
    <div className="page">
      <div className="page-head">
        <div className="grow">
          <h1>Files</h1>
          <div className="sub">Changes to music files happen only here, only when switched on, and only after you approve an exact preview. Each one is backed up, verified, journalled and can be undone. Serato data in your files is preserved and checked.</div>
        </div>
      </div>
      {!on ? (
        <Notice kind="info" title={<><Lock size={14} /> Music files are read-only</>}>
          You can still preview below. To apply changes, switch on “Allow file changes” in <Btn small onClick={() => go("settings")}>Settings</Btn>
        </Notice>
      ) : <Notice kind="warn" title="File changes are on">Close Serato (or any app using these files) before applying changes. Moving or renaming files breaks Serato's links to them.</Notice>}
      {rec.data?.interrupted ? <Notice kind="warn" title={<><AlertTriangle size={14} /> {plural(rec.data.interrupted, "file operation")} didn't finish</>}>The app closed while changing files. <Btn small onClick={() => setTab("recovery")}>Review</Btn></Notice> : null}
      <div className="tabs" role="tablist" style={{ marginTop: 12 }}>
        {TABS.map(([t, l]) => <button key={t} role="tab" aria-selected={tab === t} onClick={() => setTab(t)}>{l}{t === "recovery" && rec.data?.interrupted ? <span className="badge warn" style={{ marginLeft: 6 }}>{rec.data.interrupted}</span> : null}</button>)}
      </div>
      {tab === "tags" ? <WriteTags on={on} /> : tab === "organise" ? <Organise on={on} /> : tab === "holding" ? <Holding /> : tab === "history" ? <HistoryTab /> : <Recovery />}
    </div>
  );
}

function useScopes() {
  const crates = useAsync(() => api.listCrates(), []);
  return [{ label: "Whole library", sel: { query: {} } }, ...(crates.data ?? []).map((c) => ({ label: `Crate: ${c.name}`, sel: { crate_id: c.id } }))];
}

function WriteTags({ on }: { on: boolean }) {
  const scopes = useScopes();
  const [scope, setScope] = useState(0);
  const [est, setEst] = useState(false);
  const [plan, setPlan] = useState<{ token: string; plan: PlannedChange[] } | null>(null);
  const [busy, setBusy] = useState(false);
  const preview = () => { setBusy(true); api.fixFilesPreview(scopes[scope].sel, est).then(setPlan, fail).finally(() => setBusy(false)); };
  return (
    <section className="card">
      <div className="card-head"><FileAudio size={16} /><h3 className="grow">Write your catalogue values into file tags</h3></div>
      <p className="muted">Copies the values you approved or typed (genre, BPM, key, year…) into the files, so other DJ software sees them. Only fields that differ are written. Audio data and unrelated tags, including Serato cues, loops and beatgrids, are kept and verified.</p>
      <div className="row wrap">
        <select className="input" aria-label="Which files" value={scope} onChange={(e) => setScope(Number(e.target.value))}>{scopes.map((s, i) => <option key={i} value={i}>{s.label}</option>)}</select>
        <label className="row"><input type="checkbox" checked={est} onChange={(e) => setEst(e.target.checked)} />Include analysis estimates you haven't approved</label>
        <Btn busy={busy} onClick={preview}><Eye size={15} />Preview changes</Btn>
      </div>
      {plan ? <TagPlan p={plan} on={on} onClose={() => setPlan(null)} /> : null}
    </section>
  );
}

export function TagPlan({ p, on, onClose }: { p: { token: string; plan: PlannedChange[] }; on: boolean; onClose: () => void }) {
  const [busy, setBusy] = useState(false);
  const ready = p.plan.filter((c) => !c.blocked && Object.keys(c.changes).length);
  const apply = async () => {
    setBusy(true);
    try {
      const r = await api.writeApply(p.token);
      const done = r.filter((x) => x.status === "done").length, failed = r.filter((x) => x.status === "failed");
      toast(`Updated ${plural(done, "file")}${failed.length ? `; ${failed.length} not changed (${failed[0].message})` : ""}. Undo from History.`, failed.length ? "bad" : "info");
      bump(); onClose();
    } catch (e) { fail(e); } finally { setBusy(false); }
  };
  return (
    <Dialog wide title={`Preview: ${plural(ready.length, "file")} would change`} onClose={onClose}
      foot={<><Btn onClick={onClose}>Cancel</Btn><Btn variant="primary" disabled={!on || !ready.length} busy={busy} onClick={apply}>{on ? `Approve and write ${plural(ready.length, "file")}` : "File changes are off"}</Btn></>}>
      {!p.plan.length ? <p className="muted">Nothing to write: the files already match.</p> : (
        <div style={{ maxHeight: 420, overflow: "auto" }}>
          <table className="layers">
            <thead><tr><th>File</th><th>Change</th><th>Notes</th></tr></thead>
            <tbody>{p.plan.slice(0, 500).map((c) => (
              <tr key={c.track_id}>
                <td className="mono" style={{ fontSize: 12, maxWidth: 320, overflowWrap: "anywhere" }}>{c.path}</td>
                <td>{Object.entries(c.changes).map(([k, [a, b]]) => <div key={k}>{k}: <span className="diff-old">{a ?? "—"}</span> → <span className="diff-new">{b ?? "(remove)"}</span></div>)}</td>
                <td>{c.blocked ? <span className="badge bad">{c.blocked}</span> : c.warnings.map((w, i) => <div key={i} className="faint" style={{ fontSize: 12 }}>{w}</div>)}</td>
              </tr>
            ))}</tbody>
          </table>
        </div>
      )}
      <Notice>Before each file: checks it hasn't changed since this preview, makes a backup and verifies it, writes to a temporary copy, verifies audio and other tags are untouched, then swaps it in. Anything that can't be verified is skipped.</Notice>
    </Dialog>
  );
}

function Organise({ on }: { on: boolean }) {
  const scopes = useScopes();
  const [rs, setRs] = useState(0);
  const [rt, setRt] = useState("{artist} - {title}");
  const [ms, setMs] = useState(0);
  const [mt, setMt] = useState("{genre}/{artist}");
  const [plan, setPlan] = useState<{ token: string; plan: OrgPlan; title: string } | null>(null);
  const preview = (title: string, args: Record<string, unknown>) => api.organizePreview(args).then((r) => setPlan({ ...r, title }), fail);
  return (
    <div className="grid two">
      <section className="card">
        <h3>Rename files</h3>
        <p className="muted" style={{ fontSize: 13 }}>Fields: {"{artist} {title} {album} {genre} {year} {bpm} {key} {track}"}</p>
        <select className="input" aria-label="Files to rename" value={rs} onChange={(e) => setRs(Number(e.target.value))}>{scopes.map((s, i) => <option key={i} value={i}>{s.label}</option>)}</select>
        <input className="input" style={{ width: "100%", marginTop: 8 }} aria-label="Rename pattern" value={rt} onChange={(e) => setRt(e.target.value)} />
        <Btn style={{ marginTop: 8 }} onClick={() => preview("Rename files", { kind: "rename", template: rt, ...scopes[rs].sel })}><Eye size={15} />Preview renames</Btn>
      </section>
      <section className="card">
        <h3>Sort into folders</h3>
        <p className="muted" style={{ fontSize: 13 }}>Folders are created inside each file's music folder. Nothing leaves your chosen folders.</p>
        <select className="input" aria-label="Files to sort" value={ms} onChange={(e) => setMs(Number(e.target.value))}>{scopes.map((s, i) => <option key={i} value={i}>{s.label}</option>)}</select>
        <input className="input" style={{ width: "100%", marginTop: 8 }} aria-label="Folder pattern" value={mt} onChange={(e) => setMt(e.target.value)} />
        <Btn style={{ marginTop: 8 }} onClick={() => preview("Sort into folders", { kind: "move", template: mt, ...scopes[ms].sel })}><Eye size={15} />Preview moves</Btn>
      </section>
      <section className="card">
        <h3>Unreadable files</h3>
        <p className="muted" style={{ fontSize: 13 }}>Moves files that couldn't be read at all to the holding area, where you can restore them.</p>
        <Btn onClick={() => preview("Move unreadable files to the holding area", { kind: "bad_files" })}><Eye size={15} />Preview</Btn>
      </section>
      {plan ? <OrgPlanDialog p={plan} on={on} onClose={() => setPlan(null)} /> : null}
    </div>
  );
}

export function OrgPlanDialog({ p, on, onClose }: { p: { token: string; plan: OrgPlan; title: string }; on: boolean; onClose: () => void }) {
  const [busy, setBusy] = useState(false);
  const apply = async () => {
    setBusy(true);
    try {
      const r = await api.organizeApply(p.token);
      toast(`${plural(r.done, "change")} made${r.skipped.length ? `, ${r.skipped.length} skipped (${r.skipped[0][1]})` : ""}.`, "info", { label: "Undo", run: () => api.organizeUndo(r.batch).then((u) => { toast(`Undid ${plural(u.undone, "change")}.`); bump(); }, fail) });
      bump(); onClose();
    } catch (e) { fail(e); } finally { setBusy(false); }
  };
  return (
    <Dialog wide title={`${p.title}: ${p.plan.ready} ready, ${p.plan.blocked} blocked`} onClose={onClose}
      foot={<><Btn onClick={onClose}>Cancel</Btn><Btn variant="primary" disabled={!on || !p.plan.ready} busy={busy} onClick={apply}>{on ? `Approve ${plural(p.plan.ready, "change")}` : "File changes are off"}</Btn></>}>
      {p.plan.warning ? <Notice kind="warn">{p.plan.warning}</Notice> : null}
      <div style={{ maxHeight: 420, overflow: "auto" }}>
        <table className="layers"><thead><tr><th>From</th><th>To</th><th /></tr></thead>
          <tbody>{p.plan.ops.slice(0, 1000).map((o, i) => <tr key={i}><td className="mono diff-old" style={{ fontSize: 12, overflowWrap: "anywhere" }}>{o.from}</td><td className="mono diff-new" style={{ fontSize: 12, overflowWrap: "anywhere" }}>{o.to}</td><td>{o.blocked ? <span className="badge bad">{o.blocked}</span> : null}</td></tr>)}</tbody></table>
      </div>
      <Notice>Each item is re-checked right before it moves; anything that changed or would collide is skipped. Moves across drives are copied, verified by hash, then the original is removed.</Notice>
    </Dialog>
  );
}

function Holding() {
  const version = useStore((s) => s.version);
  const s = useAsync(() => api.removedSummary(), [version]);
  const h = useAsync(() => api.organizeHistory(), [version]);
  const [confirm, setConfirm] = useState(false);
  const items = (h.data ?? []).filter((x) => x.op === "remove" && x.status === "done");
  return (
    <section className="card">
      <div className="card-head"><Archive size={16} /><h3 className="grow">Holding area</h3><span className="muted">{s.data ? `${plural(s.data.files, "file")}, ${bytes(s.data.bytes)}` : ""}</span></div>
      <p className="muted">Files you remove are moved here first, not deleted. Restore any of them, or empty the holding area when you're sure.</p>
      {!items.length ? <Empty icon={<Archive />} title="The holding area is empty" /> : (
        <div className="list">{items.slice(0, 300).map((x) => <div key={x.id} className="item"><span className="grow mono ellipsis" style={{ fontSize: 12 }} title={x.from}>{x.from}</span><span className="faint">{dateTime(x.at)}</span><Btn small onClick={() => api.organizeUndo(null, x.id).then(() => { toast("Restored to its original place."); bump(); }, fail)}><Undo2 size={13} />Restore</Btn></div>)}</div>
      )}
      <Btn variant="danger" disabled={!s.data?.files} onClick={() => setConfirm(true)} style={{ marginTop: 10 }}>Empty holding area…</Btn>
      {confirm ? (
        <Dialog title="Permanently delete the files in the holding area?" onClose={() => setConfirm(false)} foot={<><Btn onClick={() => setConfirm(false)}>Keep them</Btn><Btn variant="danger" onClick={() => api.emptyRemoved().then((r) => { toast(`Deleted ${plural(r.deleted, "file")}.`); setConfirm(false); bump(); }, fail)}>Delete permanently</Btn></>}>
          <Notice kind="bad">This can't be undone. {s.data ? `${plural(s.data.files, "file")} (${bytes(s.data.bytes)})` : ""} will be deleted from disk.</Notice>
        </Dialog>
      ) : null}
    </section>
  );
}

function HistoryTab() {
  const version = useStore((s) => s.version);
  const org = useAsync(() => api.organizeHistory(), [version]);
  const tags = useAsync(() => api.changeLog(), [version]);
  const batches = Object.entries((org.data ?? []).reduce<Record<string, typeof org.data & object>>((m, x) => { (m[x.batch] ??= []).push(x); return m; }, {})).sort((a, b) => b[0].localeCompare(a[0]));
  return (
    <div className="grid two" style={{ alignItems: "start" }}>
      <section className="card">
        <div className="card-head"><History size={16} /><h3 className="grow">Renames and moves</h3></div>
        {org.loading && !org.data ? <Loading lines={3} /> : !batches.length ? <p className="muted">No changes yet.</p> : (
          <div className="list">{batches.slice(0, 50).map(([b, ops]) => {
            const live = ops.filter((o) => o.status === "done").length;
            return <div key={b} className="item"><div className="grow"><div>{plural(ops.length, ops[0].op === "remove" ? "removal" : ops[0].op === "rename" ? "rename" : "move")}</div><div className="faint" style={{ fontSize: 12 }}>{dateTime(ops[0].at)} · {live} active</div></div>
              <Btn small disabled={!live} onClick={() => api.organizeUndo(b).then((u) => { toast(`Undid ${plural(u.undone, "change")}.`); bump(); }, fail)}><Undo2 size={13} />Undo</Btn></div>;
          })}</div>
        )}
      </section>
      <section className="card">
        <div className="card-head"><RotateCcw size={16} /><h3 className="grow">Tag writes</h3></div>
        {tags.loading && !tags.data ? <Loading lines={3} /> : !tags.data?.length ? <p className="muted">No tag writes yet.</p> : (
          <div className="list">{tags.data.slice(0, 100).map((c) => (
            <div key={c.id} className="item">
              <div className="grow" style={{ minWidth: 0 }}><div className="mono ellipsis" style={{ fontSize: 12 }} title={c.path}>{c.path}</div><div className="faint" style={{ fontSize: 12 }}>{dateTime(c.at)} · {c.status}{c.error ? ` · ${c.error}` : ""}</div></div>
              {c.action === "tag_write" && c.status === "done" ? <Btn small onClick={() => api.rollback(c.id).then(() => { toast("Restored the file from its verified backup."); bump(); }, fail)}><Undo2 size={13} />Undo</Btn> : null}
            </div>
          ))}</div>
        )}
      </section>
    </div>
  );
}

function Recovery() {
  const version = useStore((s) => s.version);
  const [all, setAll] = useState(false);
  const l = useAsync(() => call<JournalRow[]>("recovery_list", { open_only: !all, limit: 300 }), [version, all]);
  const [restore, setRestore] = useState<JournalRow | null>(null);
  return (
    <section className="card">
      <div className="card-head"><LifeBuoy size={16} /><h3 className="grow">Recovery</h3><label className="row"><input type="checkbox" checked={all} onChange={(e) => setAll(e.target.checked)} />Show the full journal</label></div>
      <p className="muted">Every file change is written to a journal before it happens. If the app or computer stops mid-change, the step shows up here with what's on disk now. Nothing is retried automatically.</p>
      {l.loading && !l.data ? <Loading /> : l.error ? <ErrorState error={l.error} retry={l.reload} /> : !l.data?.length ? <Empty icon={<LifeBuoy />} title="Nothing to recover">All file changes finished cleanly.</Empty> : (
        <div className="list">{l.data.map((r) => (
          <div key={r.id} className="item" style={{ alignItems: "flex-start" }}>
            <span className={`badge ${r.state === "interrupted" ? "warn" : r.state === "failed" ? "bad" : "ok"}`}>{r.state}</span>
            <div className="grow" style={{ minWidth: 0 }}>
              <div>{r.kind.replace("_", " ")} · <span className="faint">{dateTime(r.created_at)}</span></div>
              <div className="mono" style={{ fontSize: 12, overflowWrap: "anywhere" }}>{r.src_path}{r.dst_path ? ` → ${r.dst_path}` : ""}</div>
              {r.advice ? <div style={{ fontSize: 13 }}>{r.advice}</div> : null}
              {r.detail ? <div className="faint" style={{ fontSize: 12 }}>{r.detail}</div> : null}
            </div>
            {r.kind === "tag_write" && r.state === "interrupted" && r.backup_exists && r.src_matches_before === false ? <Btn small onClick={() => setRestore(r)}>Restore backup</Btn> : null}
            {r.state === "interrupted" || (r.state === "failed" && !(r.detail ?? "").includes("[reviewed]")) ? <Btn small variant="ghost" onClick={() => call("recovery_dismiss", { id: r.id }).then(bump, fail)}>Dismiss</Btn> : null}
          </div>
        ))}</div>
      )}
      {restore ? (
        <Dialog title="Restore this file from its backup?" onClose={() => setRestore(null)} foot={<><Btn onClick={() => setRestore(null)}>Cancel</Btn><Btn variant="primary" onClick={() => call("recovery_restore", { id: restore.id, approved: true }).then(() => { toast("Restored and verified."); setRestore(null); bump(); }, fail)}>Restore</Btn></>}>
          <p className="mono" style={{ fontSize: 12 }}>{restore.src_path}</p>
          <Notice>The backup is checked against the original's hash first, copied next to the file, verified again, then swapped in.</Notice>
        </Dialog>
      ) : null}
    </section>
  );
}
