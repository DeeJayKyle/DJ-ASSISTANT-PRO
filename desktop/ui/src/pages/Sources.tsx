// Music folders and scans. Scanning only reads; offline drives keep their tracks.
import { useState } from "react";
import { FolderPlus, HardDrive, Pause, Play, RefreshCw, Trash2, Usb, X } from "lucide-react";
import { api, isDesktop, pickFolders } from "../lib/api";
import { dateTime, plural } from "../lib/format";
import { bump, fail, refreshCore, toast, useStore } from "../lib/store";
import type { Root } from "../lib/types";
import { Btn, Dialog, Empty, ErrorState, Loading, Notice, Progress, useAsync } from "../components/ui";

export function SourcesPage() {
  const version = useStore((s) => s.version);
  const scan = useStore((s) => s.scan);
  const roots = useAsync(() => api.listRoots() as Promise<Root[]>, [version]);
  const [typed, setTyped] = useState<string | null>(null);
  const [remove, setRemove] = useState<Root | null>(null);
  const scanning = scan && (scan.state === "running" || scan.state === "paused");

  const add = async () => {
    if (!isDesktop()) {
      setTyped("");
      return;
    }
    const picked = await pickFolders();
    if (!picked?.length) return;
    await addPaths(picked);
  };
  const addPaths = async (paths: string[]) => {
    try {
      for (const p of paths) await api.addRoot(p);
      toast(`Added ${plural(paths.length, "folder")}. Scanning (read-only)…`);
      await api.startScan();
      roots.reload();
      refreshCore();
    } catch (e) {
      fail(e);
    }
  };

  return (
    <div className="page">
      <div className="page-head">
        <div className="grow">
          <h1>Folders & scans</h1>
          <div className="sub">Choose music folders or drives, including USB drives. Scanning only reads files. Unchanged files are skipped on rescans, and a disconnected drive never removes tracks from your catalogue.</div>
        </div>
        <Btn variant="primary" onClick={add}><FolderPlus size={15} />Add folder or drive</Btn>
        <Btn onClick={() => api.startScan().then(() => undefined, fail)} disabled={!!scanning || !roots.data?.length}><RefreshCw size={15} />Rescan all</Btn>
      </div>
      {scanning ? (
        <div className="card" style={{ marginBottom: 14 }}>
          <div className="row" style={{ marginBottom: 8 }}>
            <strong className="grow">{scan!.state === "paused" ? "Scan paused" : scan!.phase === "walking" ? "Finding music files…" : "Reading tags and properties…"}</strong>
            <Btn small onClick={() => api.pauseScan(scan!.state !== "paused")}>{scan!.state === "paused" ? <><Play size={13} />Resume</> : <><Pause size={13} />Pause</>}</Btn>
            <Btn small variant="ghost" onClick={() => api.cancelScan()}><X size={13} />Cancel</Btn>
          </div>
          <Progress value={scan!.files_processed} max={scan!.files_to_read || null} label="Scan progress" />
          <div className="row wrap faint num" style={{ marginTop: 8, fontSize: 12.5, gap: 14 }}>
            <span>{scan!.files_found.toLocaleString()} found</span><span>{scan!.files_processed.toLocaleString()} / {scan!.files_to_read.toLocaleString()} read</span>
            <span>{scan!.added} new</span><span>{scan!.updated} changed</span><span>{scan!.unchanged.toLocaleString()} unchanged</span>
            {scan!.errors ? <span style={{ color: "var(--bad)" }}>{scan!.errors} problems</span> : null}
            {scan!.current_root ? <span className="ellipsis" style={{ maxWidth: 420 }}>{scan!.current_root}</span> : null}
          </div>
        </div>
      ) : scan && scan.state !== "idle" ? (
        <Notice kind={scan.state === "failed" ? "bad" : scan.offline_roots ? "info" : undefined} title={`Last scan ${scan.state}`}>
          {scan.added} added, {scan.updated} updated, {scan.unchanged.toLocaleString()} unchanged, {scan.missing} not found{scan.errors ? `, ${scan.errors} couldn't be read (see Health)` : ""}.
          {scan.offline_roots ? ` ${plural(scan.offline_roots, "folder")} offline: their tracks were kept.` : ""}
          {scan.message ? ` ${scan.message}` : ""}
        </Notice>
      ) : null}
      <div style={{ height: 14 }} />
      {roots.loading && !roots.data ? <Loading /> : roots.error ? <ErrorState error={roots.error} retry={roots.reload} /> : !roots.data?.length ? (
        <Empty icon={<FolderPlus />} title="No music folders yet" action={<Btn variant="primary" onClick={add}>Add folder or drive</Btn>}>
          Add the folders where your music lives. Shortcuts, junctions and links that point outside a folder are not followed.
        </Empty>
      ) : (
        <div className="grid two">
          {roots.data.map((r) => (
            <div key={r.id} className="card">
              <div className="row">
                {/^[A-Z]:\\?$/i.test(r.path) || r.path.length <= 3 ? <Usb size={18} /> : <HardDrive size={18} />}
                <strong className="grow ellipsis" title={r.path}>{r.label ?? r.path}</strong>
                <span className={`badge ${r.status === "online" ? "ok" : r.status === "offline" ? "info" : ""}`}>{r.status === "offline" ? "offline (kept)" : r.status}</span>
              </div>
              <div className="faint mono ellipsis" style={{ fontSize: 12, marginTop: 4 }} title={r.path}>{r.path}</div>
              <div className="row" style={{ marginTop: 10 }}>
                <span className="grow muted num">{r.track_count.toLocaleString()} tracks · last scan {dateTime(r.last_scan_at)}{r.last_scan_status ? ` (${r.last_scan_status})` : ""}</span>
                <Btn small onClick={() => api.startScan([r.id]).then(() => undefined, fail)} disabled={!!scanning}><RefreshCw size={13} />Rescan</Btn>
                <Btn small variant="ghost" icon aria-label={`Remove ${r.path} from the catalogue`} onClick={() => setRemove(r)}><Trash2 size={13} /></Btn>
              </div>
            </div>
          ))}
        </div>
      )}
      {typed != null ? (
        <Dialog title="Add a music folder" onClose={() => setTyped(null)} foot={<><Btn onClick={() => setTyped(null)}>Cancel</Btn><Btn variant="primary" disabled={!typed.trim()} onClick={() => { addPaths([typed.trim()]); setTyped(null); }}>Add and scan</Btn></>}>
          <p className="muted">The folder picker is only available in the desktop app. Type the full path of a folder:</p>
          <input className="input" style={{ width: "100%", marginTop: 8 }} value={typed} onChange={(e) => setTyped(e.target.value)} placeholder="/path/to/music" aria-label="Folder path" />
        </Dialog>
      ) : null}
      {remove ? (
        <Dialog title="Remove this folder from DJ Assistant?" onClose={() => setRemove(null)} foot={<><Btn onClick={() => setRemove(null)}>Keep it</Btn><Btn variant="danger" onClick={() => api.removeRoot(remove.id).then((x) => { toast(`Removed from the catalogue (${plural(x.removed_tracks, "track")}). No files were touched.`); setRemove(null); roots.reload(); refreshCore(); bump(); }, fail)}>Remove from catalogue</Btn></>}>
          <p>{remove.path}</p>
          <Notice>Only DJ Assistant's records for its {remove.track_count.toLocaleString()} tracks are removed (with their crate memberships and your notes). <strong>The music files and folders are not touched.</strong> If the drive is just unplugged, keep it: offline tracks come back when it is connected.</Notice>
        </Dialog>
      ) : null}
    </div>
  );
}
