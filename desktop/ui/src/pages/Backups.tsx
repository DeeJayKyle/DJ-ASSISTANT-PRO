// Backup & restore, and moving the library to a new drive. Backups are
// verified copies with a manifest; a test restore proves they work. Restores
// and library switches are previewed and approved, and a safety copy of
// everything being replaced is made first.
import { useState } from "react";
import { ArchiveRestore, CheckCircle2, HardDriveDownload, ShieldCheck, Truck } from "lucide-react";
import { api, call, isDesktop, pickFolder } from "../lib/api";
import { bytes, dateTime, plural } from "../lib/format";
import { bump, fail, toast, useStore } from "../lib/store";
import { fileTools, waitJob, type BackupPlan, type BackupRequest, type BackupRow, type MovePlan, type RestorePreview } from "../lib/tools";
import { Btn, Dialog, Empty, Loading, Notice, Progress, useAsync } from "../components/ui";

async function choose(title: string): Promise<string | null> {
  if (isDesktop()) return pickFolder(title);
  const p = window.prompt(`${title} (type the full path)`); // dev/e2e browser only
  return p?.trim() || null;
}

export function BackupsPage() {
  const [tab, setTab] = useState<"backup" | "move">("backup");
  return (
    <div className="page">
      <div className="page-head">
        <div className="grow">
          <h1>Backup & move</h1>
          <div className="sub">Back up your DJ Assistant catalogue, Serato's crates and library, and your music, then test that the backup restores. Move your music to a new drive without losing crates, edits or analysis.</div>
        </div>
      </div>
      <div className="tabs" role="tablist">
        <button role="tab" aria-selected={tab === "backup"} onClick={() => setTab("backup")}>Backup & restore</button>
        <button role="tab" aria-selected={tab === "move"} onClick={() => setTab("move")}>Move library</button>
      </div>
      {tab === "backup" ? <BackupTab /> : <MoveTab />}
    </div>
  );
}

function useJob() {
  const jobs = useStore((s) => s.jobs);
  return (kind: string) => jobs.find((j) => j.kind === kind && (j.state === "running" || j.state === "paused"));
}

function BackupTab() {
  const version = useStore((s) => s.version);
  const list = useAsync(() => fileTools.backupList(), [version]);
  const roots = useAsync(() => api.listRoots(), [version]);
  const serato = useAsync(() => call<{ path: string }[]>("serato_detect"), [version]);
  const running = useJob();
  const [cat, setCat] = useState(true);
  const [sel, setSel] = useState<Set<string>>(new Set());
  const [rootSel, setRootSel] = useState<Set<number>>(new Set());
  const [label, setLabel] = useState("");
  const [plan, setPlan] = useState<{ req: BackupRequest; plan: BackupPlan } | null>(null);
  const [restore, setRestore] = useState<BackupRow | null>(null);
  const seratoDirs = [...new Set([...(serato.data ?? []).map((s) => s.path), ...sel])];

  const preview = async () => {
    const dest = await choose("Choose where to put the backup (ideally another drive)");
    if (!dest) return;
    const req: BackupRequest = { dest, catalogue: cat, serato_dirs: [...sel], root_ids: [...rootSel], label: label || null };
    fileTools.backupPlan(req).then((p) => setPlan({ req, plan: p }), fail);
  };
  const start = (req: BackupRequest) => fileTools.backupStart(req).then(async () => {
    setPlan(null);
    toast("Backing up. Every file is copied and checked.");
    const s = await waitJob("backup");
    const r = s.result as { files: number; complete: boolean } | null;
    toast(s.state === "completed" && r?.complete ? `Backup finished: ${plural(r.files, "file")} copied and checked. Run a test restore next.` : `Backup ${s.state}${s.message ? `: ${s.message}` : ""}`, s.state === "completed" && r?.complete ? "info" : "bad");
    bump();
  }, fail);
  const check = (row: BackupRow, kind: "backup_verify" | "backup_test") => (kind === "backup_test" ? fileTools.backupTest(row.path) : fileTools.backupVerify(row.path)).then(async () => {
    toast(kind === "backup_test" ? "Test restore running (into a scratch folder that's removed after)." : "Checking every file in the backup.");
    const s = await waitJob(kind);
    const ok = (s.result as { ok?: boolean } | null)?.ok;
    toast(ok ? (kind === "backup_test" ? "Test restore passed." : "Every file matches.") : `Check failed${s.message ? `: ${s.message}` : ""}. Make a new backup before major changes.`, ok ? "info" : "bad");
    bump();
  }, fail);

  const busy = running("backup") || running("backup_test") || running("backup_verify") || running("restore");
  return (
    <div className="grid two" style={{ alignItems: "start" }}>
      <section className="card">
        <div className="card-head"><HardDriveDownload size={16} /><h3 className="grow">New backup</h3></div>
        <label className="row"><input type="checkbox" checked={cat} onChange={(e) => setCat(e.target.checked)} />DJ Assistant catalogue (crates, edits, tags, analysis, history)</label>
        <div className="faint" style={{ marginTop: 8 }}>Serato folders</div>
        {seratoDirs.length ? seratoDirs.map((p) => <label key={p} className="row"><input type="checkbox" checked={sel.has(p)} onChange={() => setSel((s) => { const n = new Set(s); if (n.has(p)) n.delete(p); else n.add(p); return n; })} /><span className="mono" style={{ fontSize: 12 }}>{p}</span></label>) : <p className="muted">No _Serato_ folder found.</p>}
        <Btn small variant="ghost" onClick={async () => { const p = await choose("Choose a _Serato_ folder"); if (p) setSel((s) => new Set(s).add(p)); }}>Add a Serato folder…</Btn>
        <div className="faint" style={{ marginTop: 8 }}>Music folders (can be large)</div>
        {(roots.data ?? []).map((r) => <label key={r.id} className="row"><input type="checkbox" checked={rootSel.has(r.id)} disabled={r.status === "offline"} onChange={() => setRootSel((s) => { const n = new Set(s); if (n.has(r.id)) n.delete(r.id); else n.add(r.id); return n; })} /><span className="mono" style={{ fontSize: 12 }}>{r.path}</span><span className="faint">{plural(r.track_count, "track")}</span></label>)}
        <input className="input" style={{ width: "100%", marginTop: 8 }} placeholder="Label (optional), e.g. Before big cleanup" value={label} onChange={(e) => setLabel(e.target.value)} aria-label="Backup label" />
        <Btn variant="primary" style={{ marginTop: 8 }} disabled={!!busy || (!cat && !sel.size && !rootSel.size)} onClick={preview}>Choose destination and preview…</Btn>
        {busy ? <div style={{ marginTop: 10 }}><strong>{busy.kind.replace("_", " ")}: {busy.done.toLocaleString()} of {busy.total.toLocaleString()}</strong><Progress value={busy.done} max={busy.total} label="Progress" /></div> : null}
        <Notice>Backups only read what they copy. Close Serato while backing up or restoring Serato's folder.</Notice>
      </section>
      <section className="card">
        <div className="card-head"><ShieldCheck size={16} /><h3 className="grow">Your backups</h3></div>
        {list.loading && !list.data ? <Loading lines={3} /> : !list.data?.length ? <Empty icon={<ShieldCheck />} title="No backups yet">Make one before big changes, then run a test restore.</Empty> : (
          <div className="list">{list.data.map((b) => (
            <div key={b.id} className="item" style={{ flexWrap: "wrap", alignItems: "flex-start" }}>
              <div className="grow col" style={{ minWidth: 0, gap: 2 }}>
                <strong>{b.label ?? dateTime(b.created_at)}</strong>
                <span className="faint" style={{ fontSize: 12 }}>{dateTime(b.created_at)} · {b.parts.map((p) => p.kind).join(", ")} · {plural(b.files, "file")}, {bytes(b.bytes)}</span>
                <span className="mono ellipsis" style={{ fontSize: 11.5 }} title={b.path}>{b.path}</span>
                <span style={{ fontSize: 12 }}>
                  {!b.exists ? <span className="badge bad">folder not found</span> : !b.complete ? <span className="badge bad">incomplete</span> : null}
                  {b.test_restore_ok ? <span className="badge ok"><CheckCircle2 size={11} /> test restore passed {dateTime(b.test_restored_at)}</span> : b.test_restore_ok === false ? <span className="badge bad">test restore failed</span> : <span className="badge warn">not test-restored yet</span>}
                </span>
              </div>
              <Btn small disabled={!b.exists || !!busy} onClick={() => check(b, "backup_verify")}>Verify</Btn>
              <Btn small disabled={!b.exists || !!busy} onClick={() => check(b, "backup_test")}>Test restore</Btn>
              <Btn small disabled={!b.exists || !b.complete || !!busy} onClick={() => setRestore(b)}><ArchiveRestore size={13} />Restore…</Btn>
            </div>
          ))}</div>
        )}
      </section>
      {plan ? (
        <Dialog title="Back up these?" onClose={() => setPlan(null)} foot={<><Btn onClick={() => setPlan(null)}>Cancel</Btn><Btn variant="primary" disabled={!plan.plan.enough_space} onClick={() => start(plan.req)}>Start backup</Btn></>}>
          <p>Into <span className="mono">{plan.plan.folder}</span></p>
          <table className="layers"><thead><tr><th>Part</th><th>From</th><th className="num">Files</th><th className="num">Size</th></tr></thead>
            <tbody>{plan.plan.parts.map((p) => <tr key={p.name}><td>{p.kind}</td><td className="mono ellipsis" style={{ maxWidth: 260, fontSize: 12 }} title={p.source}>{p.source}</td><td className="num">{p.files.toLocaleString()}</td><td className="num">{bytes(p.bytes)}</td></tr>)}</tbody></table>
          <p>{bytes(plan.plan.total_bytes)} needed{plan.plan.free_bytes !== null ? `, ${bytes(plan.plan.free_bytes)} free` : ""}.</p>
          {!plan.plan.enough_space ? <Notice kind="bad">There isn't enough space there.</Notice> : null}
          {plan.plan.warnings.map((w) => <Notice key={w} kind="warn">{w}</Notice>)}
        </Dialog>
      ) : null}
      {restore ? <RestoreDialog b={restore} onClose={() => setRestore(null)} /> : null}
    </div>
  );
}

function RestoreDialog({ b, onClose }: { b: BackupRow; onClose: () => void }) {
  const settings = useStore((s) => s.settings);
  const [parts, setParts] = useState<Set<string>>(new Set(b.parts.filter((p) => p.kind !== "music").map((p) => p.name)));
  const [pv, setPv] = useState<RestorePreview | null>(null);
  const [typed, setTyped] = useState("");
  const musicOff = !settings?.allow_file_changes;
  const run = () => fileTools.restoreStart(b.path, [...parts]).then(async () => {
    onClose();
    toast("Restoring. A safety copy of everything being replaced is made first.");
    const s = await waitJob("restore");
    const r = s.result as { restored: number; failed: string[]; safety_folder: string } | null;
    toast(s.state === "completed" && r ? `Restored ${plural(r.restored, "item")}${r.failed.length ? `, ${r.failed.length} failed` : ""}. Safety copy: ${r.safety_folder}` : `Restore ${s.state}${s.message ? `: ${s.message}` : ""}`, s.state === "completed" && r && !r.failed.length ? "info" : "bad");
    bump();
  }, fail);
  return (
    <Dialog wide title={`Restore from ${b.label ?? dateTime(b.created_at)}`} onClose={onClose}
      foot={<><Btn onClick={onClose}>Cancel</Btn>{pv ? <Btn variant="danger" disabled={typed.trim().toUpperCase() !== "RESTORE"} onClick={run}>Restore</Btn> : <Btn variant="primary" disabled={!parts.size} onClick={() => fileTools.restorePreview(b.path, [...parts]).then(setPv, fail)}>Preview</Btn>}</>}>
      {!b.test_restore_ok ? <Notice kind="warn">This backup hasn't passed a test restore. Run one first if you can.</Notice> : null}
      <div className="list">{b.parts.map((p) => (
        <label key={p.name} className="item"><input type="checkbox" checked={parts.has(p.name)} disabled={p.kind === "music" && musicOff} onChange={() => { setPv(null); setParts((s) => { const n = new Set(s); if (n.has(p.name)) n.delete(p.name); else n.add(p.name); return n; }); }} />
          <span className="grow">{p.kind === "catalogue" ? "DJ Assistant catalogue (replaces the current one)" : p.kind === "serato" ? "Serato folder" : "Music folder"} <span className="mono faint" style={{ fontSize: 12 }}>{p.source}</span></span>
          {p.kind === "music" && musicOff ? <span className="faint">needs file changes on</span> : null}</label>
      ))}</div>
      {pv ? (
        <>
          {pv.catalogue ? <p>The catalogue goes back to {dateTime(pv.catalogue.created_at)}: {pv.catalogue.tracks.toLocaleString()} tracks, {pv.catalogue.crates} crates. Changes since then (new crates, edits) are replaced; the current catalogue is kept in the safety folder.</p> : null}
          <p>{plural(pv.changed, "file")} will be put back to the backed-up version, {pv.missing} missing file{pv.missing === 1 ? "" : "s"} restored, {pv.same} already match.</p>
          <div style={{ maxHeight: 240, overflow: "auto" }}><table className="layers"><tbody>{pv.items.slice(0, 500).map((i) => <tr key={i.target}><td><span className={`badge ${i.status === "changed" ? "warn" : "info"}`}>{i.status}</span></td><td className="mono" style={{ fontSize: 12, overflowWrap: "anywhere" }}>{i.target}</td></tr>)}</tbody></table></div>
          <Notice>{pv.note} Close Serato first.</Notice>
          <input className="input" style={{ width: "100%" }} placeholder='Type RESTORE to confirm' value={typed} onChange={(e) => setTyped(e.target.value)} aria-label="Type RESTORE to confirm" />
        </>
      ) : null}
    </Dialog>
  );
}

function MoveTab() {
  const version = useStore((s) => s.version);
  const roots = useAsync(() => api.listRoots(), [version]);
  const moves = useAsync(() => fileTools.moves(), [version]);
  const lastBackup = useAsync(() => fileTools.backupList(), [version]);
  const running = useJob()("library_move");
  const [plan, setPlan] = useState<MovePlan | null>(null);
  const [switchId, setSwitchId] = useState<number | null>(null);
  const tested = (lastBackup.data ?? []).some((b) => b.test_restore_ok);
  const pick = async (root_id: number) => {
    const dest = await choose("Choose a new, empty folder on the new drive");
    if (dest) fileTools.movePlan(root_id, dest).then(setPlan, fail);
  };
  const copy = (p: MovePlan) => fileTools.moveCopy(p.root_id, p.to).then(async () => {
    setPlan(null);
    toast("Copying your music. Every file is checked; the originals stay where they are.");
    const s = await waitJob("library_move");
    toast(s.state === "completed" ? "Copy finished and checked. Switch the library over when you're ready." : `Copy ${s.state}${s.message ? `: ${s.message}` : ""}`, s.state === "completed" ? "info" : "bad");
    bump();
  }, fail);
  return (
    <div className="grid two" style={{ alignItems: "start" }}>
      <section className="card">
        <div className="card-head"><Truck size={16} /><h3 className="grow">Move a music folder</h3></div>
        <p className="muted">Step 1 copies the folder to the new place and checks every file. Step 2 switches DJ Assistant over, keeping every crate, edit and analysis. Your originals are never deleted; remove them yourself once you're happy.</p>
        {!tested ? <Notice kind="warn">Make a backup and run a test restore first (Backup & restore tab).</Notice> : null}
        <div className="list">{(roots.data ?? []).map((r) => <div key={r.id} className="item"><span className="grow mono ellipsis" style={{ fontSize: 12 }}>{r.path}</span><span className="faint">{plural(r.track_count, "track")}</span><Btn small disabled={!!running || r.status === "offline"} onClick={() => pick(r.id)}>Copy to…</Btn></div>)}</div>
        {running ? <div style={{ marginTop: 10 }}><strong>Copying {running.done.toLocaleString()} of {running.total.toLocaleString()}</strong><Progress value={running.done} max={running.total} label="Copy progress" /></div> : null}
      </section>
      <section className="card">
        <div className="card-head"><h3 className="grow">Copies and switches</h3></div>
        {!moves.data?.length ? <p className="muted">Nothing yet.</p> : <div className="list">{moves.data.map((m) => (
          <div key={m.id} className="item" style={{ flexWrap: "wrap" }}>
            <div className="grow col" style={{ minWidth: 0 }}>
              <span className="mono ellipsis" style={{ fontSize: 12 }}>{m.old_path} → {m.new_path}</span>
              <span className="faint" style={{ fontSize: 12 }}>{plural(m.files, "file")}, {bytes(m.bytes)} · {m.copied_at ? `copied ${dateTime(m.copied_at)}` : "copy didn't finish"}{m.switched_at ? ` · switched ${dateTime(m.switched_at)}` : ""}{m.switched_back_at ? ` · switched back ${dateTime(m.switched_back_at)}` : ""}</span>
            </div>
            {m.copied_at && !m.switched_at ? <Btn small variant="primary" onClick={() => setSwitchId(m.id)}>Switch library…</Btn> : null}
            {m.switched_at && !m.switched_back_at ? <Btn small onClick={() => fileTools.moveBack(m.id).then(() => { toast("Switched back to the old location."); bump(); }, fail)}>Switch back</Btn> : null}
          </div>
        ))}</div>}
        <Notice kind="warn">Serato keeps its own paths. After switching, write crates for the new drive from Serato & exports (it only adds new crate files), or use Serato's own “Relocate lost files”. This Serato step hasn't been tested on real Serato installs yet.</Notice>
      </section>
      {plan ? (
        <Dialog title="Copy this music folder?" onClose={() => setPlan(null)} foot={<><Btn onClick={() => setPlan(null)}>Cancel</Btn><Btn variant="primary" disabled={!plan.enough_space} onClick={() => copy(plan)}>Copy and check</Btn></>}>
          <p><span className="mono">{plan.from}</span> → <span className="mono">{plan.to}</span></p>
          <p>{plural(plan.files, "file")} ({bytes(plan.bytes)}), {plural(plan.tracks, "track")} in the catalogue.{plan.free_bytes !== null ? ` ${bytes(plan.free_bytes)} free there.` : ""}</p>
          {!plan.enough_space ? <Notice kind="bad">There isn't enough space there.</Notice> : null}
        </Dialog>
      ) : null}
      {switchId !== null ? (
        <Dialog title="Switch the library to the new location?" onClose={() => setSwitchId(null)} foot={<><Btn onClick={() => setSwitchId(null)}>Cancel</Btn><Btn variant="primary" onClick={() => fileTools.moveSwitch(switchId).then((r) => { toast(`Switched ${plural(r.tracks, "track")}.`); setSwitchId(null); bump(); }, fail)}>Switch</Btn></>}>
          <p>Every track in this folder will point at its copy in the new location. Each copy is checked first; if any is missing, nothing changes. You can switch back while the old folder exists.</p>
        </Dialog>
      ) : null}
    </div>
  );
}
