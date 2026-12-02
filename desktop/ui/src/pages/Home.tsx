// Home: a bento overview. Every tile is a link to where the work happens.
import { BadgeCheck, Cpu, Disc3, FolderPlus, Gauge, HeartPulse, ListMusic, Lock, Pause, Play, ScanLine, ShieldCheck, Waves, X } from "lucide-react";
import { api, call } from "../lib/api";
import { bytes, longDuration, plural } from "../lib/format";
import { fail, go, useStore } from "../lib/store";
import type { Crate, Health, Service } from "../lib/types";
import { Btn, Progress, useAsync } from "../components/ui";

export function HomePage() {
  const stats = useStore((s) => s.stats);
  const scan = useStore((s) => s.scan);
  const worker = useStore((s) => s.worker);
  const settings = useStore((s) => s.settings);
  const version = useStore((s) => s.version);
  const jobs = useStore((s) => s.jobs);
  const analysis = useAsync(() => api.analysisSummary(), [version]);
  const counts = useAsync(() => api.suggestionCounts(), [version]);
  const health = useAsync(() => api.health() as Promise<Health>, [version]);
  const crates = useAsync(() => api.listCrates() as Promise<Crate[]>, [version]);
  const services = useAsync(() => api.services() as Promise<Service[]>, [version]);
  const recovery = useAsync(() => call<{ interrupted: number; holding: number }>("recovery_summary").catch(() => ({ interrupted: 0, holding: 0 })), [version]);
  const scanning = scan && (scan.state === "running" || scan.state === "paused");
  const aJob = jobs.find((j) => j.kind === "analysis" && (j.state === "running" || j.state === "paused"));
  const empty = stats && stats.tracks === 0;
  const a = analysis.data as { analysed: number; errors: number; pending: number } | null;
  const pending = Number((counts.data as Record<string, number> | null)?.pending ?? 0);
  const issues = (health.data?.items ?? []).filter((i) => i.count > 0);
  const onServices = (services.data ?? []).filter((s) => s.enabled);

  return (
    <div className="page">
      <div className="page-head">
        <div className="grow">
          <h1>Home</h1>
          <div className="sub">Your library at a glance. Everything here is read from your catalogue; nothing on this page changes a file.</div>
        </div>
      </div>
      <div className="bento">
        <section className="card tile hero w8 h2">
          <div className="glow" />
          <h4>Library</h4>
          {empty ? (
            <>
              <div className="big">Let's find your music</div>
              <p className="muted" style={{ maxWidth: 520 }}>Add your music folders or a USB drive. Scanning only reads files; your music, tags and Serato data are never changed.</p>
              <div className="row"><Btn variant="primary" onClick={() => go("sources")}><FolderPlus size={15} />Add a music folder</Btn><Btn onClick={() => go("migrate")}>Import from DJ Assistant 2.x</Btn></div>
            </>
          ) : (
            <>
              <div className="row" style={{ alignItems: "baseline", gap: 14, flexWrap: "wrap" }}>
                <span className="big num">{stats ? stats.tracks.toLocaleString() : "…"}</span>
                <span className="muted">tracks</span>
                {stats ? <span className="muted">· {longDuration(stats.total_duration_ms)} · {bytes(stats.total_bytes)} · {plural(stats.roots, "folder")}</span> : null}
              </div>
              <div className="grid three" style={{ marginTop: 8 }}>
                <Stat label="Lossless" value={stats?.lossless} onClick={() => go("quality")} />
                <Stat label="Low bitrate" value={stats?.low_bitrate} tone={stats?.low_bitrate ? "warn" : undefined} onClick={() => go("quality")} />
                <Stat label="Offline (kept)" value={stats?.offline} tone={stats?.offline ? "info" : undefined} onClick={() => go("sources")} />
                <Stat label="Missing" value={stats?.missing} tone={stats?.missing ? "warn" : undefined} onClick={() => go("health")} />
                <Stat label="Unreadable" value={stats?.errors} tone={stats?.errors ? "bad" : undefined} onClick={() => go("health")} />
                <Stat label="Crates" value={stats?.crates} onClick={() => go("crates")} />
              </div>
              <div className="row" style={{ marginTop: "auto" }}>
                <Btn variant="primary" onClick={() => go("library")}>Open tracks</Btn>
                <Btn onClick={() => api.startScan().then(() => undefined, fail)} disabled={!!scanning}><ScanLine size={15} />Rescan changes</Btn>
              </div>
            </>
          )}
        </section>

        <section className="card tile w4">
          <div className="card-head"><ScanLine size={16} /><h3 className="grow">Scanning</h3></div>
          {scanning ? (
            <>
              <div className="muted ellipsis">{scan!.phase === "walking" ? "Finding files…" : `Reading ${scan!.files_processed.toLocaleString()} of ${scan!.files_to_read.toLocaleString()}`}</div>
              <Progress value={scan!.files_processed} max={scan!.files_to_read || null} label="Scan progress" />
              <div className="row">
                <Btn small onClick={() => api.pauseScan(scan!.state !== "paused")}>{scan!.state === "paused" ? <><Play size={13} />Resume</> : <><Pause size={13} />Pause</>}</Btn>
                <Btn small variant="ghost" onClick={() => api.cancelScan()}><X size={13} />Cancel</Btn>
              </div>
            </>
          ) : (
            <div className="muted">{scan?.state === "completed" ? `Last scan: ${scan.added} added, ${scan.updated} updated, ${scan.unchanged.toLocaleString()} unchanged${scan.errors ? `, ${scan.errors} problems` : ""}.` : "No scan running. Rescans only read files that changed."}</div>
          )}
        </section>

        <section className="card tile link w4" onClick={() => go("analysis")} tabIndex={0} onKeyDown={(e) => e.key === "Enter" && go("analysis")}>
          <div className="card-head"><Waves size={16} /><h3 className="grow">Analysis</h3></div>
          {aJob ? <><div className="muted">Analysing {aJob.done} / {aJob.total}</div><Progress value={aJob.done} max={aJob.total} label="Analysis progress" /></> : (
            <>
              <div className="big num">{a ? a.analysed.toLocaleString() : "…"}</div>
              <div className="muted">tracks analysed{a?.pending ? ` · ${a.pending.toLocaleString()} waiting` : ""}{a?.errors ? ` · ${a.errors} couldn't be read` : ""}</div>
            </>
          )}
        </section>

        <section className="card tile link w4" onClick={() => go("review")} tabIndex={0} onKeyDown={(e) => e.key === "Enter" && go("review")}>
          <div className="card-head"><BadgeCheck size={16} /><h3 className="grow">Waiting for review</h3></div>
          <div className="big num">{pending.toLocaleString()}</div>
          <div className="muted">suggested corrections. Nothing changes until you approve it.</div>
        </section>

        <section className="card tile link w4" onClick={() => go("health")} tabIndex={0} onKeyDown={(e) => e.key === "Enter" && go("health")}>
          <div className="card-head"><HeartPulse size={16} /><h3 className="grow">Health</h3></div>
          {issues.length === 0 ? <div className="muted">{health.loading ? "Checking…" : "No problems found."}</div> : (
            <div className="list">{issues.slice(0, 4).map((i) => <div key={i.id} className="item"><span className="grow ellipsis">{i.label}</span><span className="badge num">{i.count}</span></div>)}</div>
          )}
        </section>

        <section className="card tile link w4" onClick={() => go("crates")} tabIndex={0} onKeyDown={(e) => e.key === "Enter" && go("crates")}>
          <div className="card-head"><ListMusic size={16} /><h3 className="grow">Crates</h3></div>
          {crates.data?.length ? (
            <div className="list">{crates.data.slice(0, 5).map((c) => <div key={c.id} className="item"><span className="grow ellipsis">{c.name}</span><span className="faint num">{c.track_count}</span></div>)}</div>
          ) : <div className="muted">No crates yet. Make one by hand, by rules, or from a template.</div>}
        </section>

        <section className="card tile w4">
          <div className="card-head"><ShieldCheck size={16} /><h3 className="grow">Safety</h3></div>
          <div className="list">
            <div className="item"><Lock size={14} /><span className="grow">Music files</span><span className={`badge ${settings?.allow_file_changes ? "warn" : "ok"}`}>{settings?.allow_file_changes ? "changes allowed" : "read-only"}</span></div>
            <div className="item"><Disc3 size={14} /><span className="grow">Serato data</span><span className="badge ok">never written</span></div>
            <div className="item"><span className="grow">Interrupted operations</span><span className={`badge ${recovery.data?.interrupted ? "warn" : ""}`}>{recovery.data?.interrupted ?? 0}</span></div>
          </div>
          {recovery.data?.interrupted ? <Btn small onClick={() => go("files")}>Review recovery</Btn> : null}
        </section>

        <section className="card tile w4">
          <div className="card-head"><Cpu size={16} /><h3 className="grow">Analysis worker</h3><span className={`badge ${worker?.available ? "ok" : "warn"}`}>{worker ? (worker.available ? "ready" : "unavailable") : "checking"}</span></div>
          {worker && !worker.available ? <div className="muted" style={{ fontSize: 13 }}>{worker.reason}. The rest of the app works normally.</div> : null}
          <div className="list">{(worker?.features ?? []).map((f) => <div key={f.id} className="item" style={{ fontSize: 13 }}><span className={`dot ${f.available ? "ok" : "warn"}`} /><span className="grow ellipsis" title={f.note}>{f.name}</span></div>)}</div>
        </section>

        <section className="card tile link w4" onClick={() => go("settings")} tabIndex={0} onKeyDown={(e) => e.key === "Enter" && go("settings")}>
          <div className="card-head"><Gauge size={16} /><h3 className="grow">Online & privacy</h3></div>
          {onServices.length === 0 ? <div className="muted">Everything is offline. Online lookups and AI are off until you switch them on, and each says what it sends.</div> : (
            <div className="list">{onServices.map((s) => <div key={s.id} className="item"><span className="dot info" /><span className="grow">{s.name}</span><span className="faint" style={{ fontSize: 12 }}>on</span></div>)}</div>
          )}
        </section>
      </div>
    </div>
  );
}

function Stat({ label, value, tone, onClick }: { label: string; value: number | undefined; tone?: "warn" | "bad" | "info"; onClick: () => void }) {
  return (
    <button className="card flat" style={{ textAlign: "left", cursor: "pointer", background: "color-mix(in oklab, var(--panel) 70%, transparent)" }} onClick={onClick}>
      <div className="faint" style={{ fontSize: 12 }}>{label}</div>
      <div className="num" style={{ fontSize: 20, fontWeight: 650, color: tone ? `var(--${tone})` : undefined }}>{value == null ? "…" : value.toLocaleString()}</div>
    </button>
  );
}
