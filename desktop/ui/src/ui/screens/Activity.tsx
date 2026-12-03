// Scan Activity (2.x library_tools.dart ActivityScreen): folders, scans,
// audio analysis and the folder watcher. Files are only read.
import { useEffect, useState } from "react";
import { FolderPlus, HardDrive, RefreshCw, Trash2 } from "lucide-react";
import { api } from "../../lib/api";
import { dateTime } from "../../lib/format";
import { guard, setSetting, useApp, useVersion, userLimit } from "../../lib/state";
import type { Health, Root, WatchItem } from "../../lib/types";
import { Btn, HintText, IconBtn, PageFrame, Panel, ProgressLine, StatTile, Switch, Tile, confirm } from "../kit";
import { addMusicFolders } from "./Library";

const fmt = (n: number) => n.toLocaleString();

export function ActivityScreen() {
  const v = useVersion();
  const sc = useApp((s) => s.scan);
  const an = useApp((s) => s.jobs.find((j) => j.kind === "analysis") ?? null);
  const watchOn = useApp((s) => s.settings?.watch_enabled === true);
  const [roots, setRoots] = useState<Root[]>([]);
  const [summary, setSummary] = useState<{ analysed: number; errors: number; pending: number; method: string; version: number } | null>(null);
  const [events, setEvents] = useState<WatchItem[]>([]);
  const [last, setLast] = useState<Health["last_scan"]>(null);

  useEffect(() => {
    api.listRoots().then(setRoots, () => undefined);
    api.analysisSummary().then(setSummary, () => undefined);
    api.health().then((h) => setLast(h.last_scan), () => undefined);
    api.watchStatus().then((w) => setEvents(w.enabled ? w.pending : []), () => undefined);
  }, [v, watchOn]);

  const active = sc != null && sc.state !== "idle" ? sc : null;
  const scanning = active != null && (active.state === "running" || active.state === "paused");
  const anLive = an != null && (an.state === "running" || an.state === "paused");
  const rows = userLimit("list_rows");

  const scanLabel = (s: NonNullable<typeof active>) => {
    switch (s.state) {
      case "running":
        return s.phase === "discovering" ? "Finding music files…" : "Reading tags…";
      case "paused":
        return "Paused";
      case "cancelled":
        return "Cancelled. Everything read before cancelling was saved; nothing was marked missing.";
      case "completed":
        return "Scan complete";
      default:
        return `Scan ${s.state}`;
    }
  };

  return (
    <PageFrame
      title="Scan Activity"
      subtitle="Folders, scans, audio analysis and the folder watcher. Your files are only read."
      actions={
        <>
          <Btn icon={FolderPlus} onClick={() => void addMusicFolders()}>Add folder…</Btn>
          <Btn kind="filled" icon={RefreshCw} onClick={scanning || roots.length === 0 ? undefined : () => void guard(() => api.startScan(), { done: "Read-only scan started.", bump: true })}>
            Scan all
          </Btn>
        </>
      }
    >
      <div className="stack">
        <Panel title="Scan">
          {active == null ? (
            <div className="faint">{last == null ? "Not run yet." : `Last scan ${dateTime(last.finished_at)}: ${last.added} new, ${last.updated} updated, ${last.errors} problems.`}</div>
          ) : (
            <>
              <ProgressLine
                label={scanLabel(active)}
                done={active.files_processed}
                total={active.files_to_read}
                message={`${active.added} new · ${active.updated} updated · ${active.unchanged} unchanged · ${active.missing} missing · ${active.errors} problems`}
              />
              {scanning ? (
                <div className="wrap gap8">
                  <Btn onClick={() => void guard(() => api.pauseScan(active.state !== "paused"), { bump: true })}>{active.state === "paused" ? "Resume" : "Pause"}</Btn>
                  <Btn danger onClick={() => void guard(() => api.cancelScan(), { bump: true })}>Cancel</Btn>
                </div>
              ) : null}
            </>
          )}
        </Panel>
        <Panel title="Music folders" subtitle="Only folders you add are ever scanned. An unplugged drive is shown as offline; its tracks are kept.">
          {roots.length === 0 ? (
            <div className="faint">No folders yet. Only folders you add are ever scanned.</div>
          ) : (
            roots.map((r) => (
              <Tile
                key={r.id}
                leading={<HardDrive size={22} color={r.status === "offline" ? "var(--warn)" : "var(--ok)"} />}
                title={r.path}
                subtitle={r.status === "offline" ? "Offline — tracks kept, not deleted" : r.last_scan_at == null ? "Not scanned yet" : `Scanned ${dateTime(r.last_scan_at)}`}
                trailing={
                  <div className="row gap4">
                    <Btn kind="text" onClick={scanning ? undefined : () => void guard(() => api.startScan([r.id]), { bump: true })}>Scan</Btn>
                    <IconBtn
                      icon={Trash2}
                      tip="Remove folder from library"
                      onClick={async () => {
                        const ok = await confirm({
                          title: "Remove folder from library?",
                          message: "Its tracks leave DJ Assistant's catalogue (crates lose them). The files on disk are not touched. If the drive is just unplugged, keep it — its tracks are shown as offline.",
                          ok: "Remove",
                          danger: true,
                        });
                        if (ok) await guard(() => api.removeRoot(r.id), { done: "Folder removed. Files on disk were not touched.", bump: true });
                      }}
                    />
                  </div>
                }
              />
            ))
          )}
        </Panel>
        <Panel title="Audio analysis" subtitle="Energy (1–10) and loudness, plus BPM and key for tracks Serato has not analysed, measured on this computer. Start it from the Analyse tab.">
          <div className="wrap gap12">
            <StatTile label="Analysed" value={fmt(summary?.analysed ?? 0)} />
            <StatTile label="Waiting" value={fmt(summary?.pending ?? 0)} />
            <StatTile label="Could not analyse" value={fmt(summary?.errors ?? 0)} warn={(summary?.errors ?? 0) > 0} />
          </div>
          <div style={{ height: 10 }} />
          {anLive && an ? (
            <>
              <ProgressLine label={an.state === "paused" ? "Analysis paused" : "Analysing…"} done={an.done} total={an.total} message={an.message} />
              <div className="wrap gap8">
                <Btn onClick={() => void guard(() => api.pauseJob("analysis", an.state !== "paused"), { bump: true })}>{an.state === "paused" ? "Resume" : "Pause"}</Btn>
                <Btn danger onClick={() => void guard(() => api.cancelJob("analysis"), { bump: true })}>Cancel</Btn>
              </div>
            </>
          ) : null}
          <div style={{ height: 6 }} />
          <HintText>{`Ogg and Opus files need Microsoft's free Web Media Extensions to be analysed (method ${summary?.method ?? "?"} v${summary?.version ?? "?"}).`}</HintText>
        </Panel>
        <Panel
          title="Folder watcher"
          subtitle="Notices new and changed music files in your folders and suggests where they belong. It never moves anything."
          trailing={<Switch value={watchOn} onChange={(x) => void setSetting("watch_enabled", x)} label="Folder watcher" />}
        >
          {!watchOn ? (
            <div className="faint">Not watching.</div>
          ) : events.length === 0 ? (
            <div className="faint">Watching — no new files yet.</div>
          ) : (
            <>
              {(rows == null ? events : events.slice(0, rows)).map((e) => (
                <Tile key={e.id} dense title={<span className="ellipsis">{e.path}</span>} subtitle={`${e.kind}${e.suggested_folder != null ? ` · suggested folder: ${e.suggested_folder}` : ""}`} />
              ))}
              <div className="wrap gap8">
                <Btn
                  kind="filled"
                  onClick={
                    scanning
                      ? undefined
                      : () =>
                          void guard(
                            async () => {
                              await api.startScan();
                              await api.watchClear();
                            },
                            { bump: true },
                          )
                  }
                >
                  Scan now
                </Btn>
                <Btn onClick={() => void guard(() => api.watchClear(), { bump: true })}>Dismiss</Btn>
              </div>
            </>
          )}
        </Panel>
      </div>
    </PageFrame>
  );
}
