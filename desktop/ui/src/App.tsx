import { useEffect, useState } from "react";
import {
  Activity, BadgeCheck, Bot, Copy, Database, Disc3, FileCog, FolderInput, Gauge, HeartPulse, Home, Library, ListMusic,
  Minus, PanelLeftClose, PanelLeftOpen, Radar, Search, Settings as Cog, Square, Waves, X,
} from "lucide-react";
import { call, isDesktop } from "./lib/api";
import { getState as snapshot, go, setPrefs, setState, useStore, type Page } from "./lib/store";
import { Assistant } from "./components/Assistant";
import { Palette } from "./components/Palette";
import { TrackDrawer } from "./components/TrackDrawer";
import { Btn, Dialog, ErrorState, Notice } from "./components/ui";
import { HomePage } from "./pages/Home";
import { LibraryPage } from "./pages/Library";
import { CratesPage } from "./pages/Crates";
import { ReviewPage } from "./pages/Review";
import { AnalysisPage } from "./pages/Analysis";
import { DuplicatesPage } from "./pages/Duplicates";
import { QualityPage } from "./pages/Quality";
import { HealthPage } from "./pages/Health";
import { FilesPage } from "./pages/Files";
import { SeratoPage } from "./pages/Serato";
import { DiscoveryPage } from "./pages/Discovery";
import { SetsPage } from "./pages/Sets";
import { MigratePage } from "./pages/Migrate";
import { SettingsPage } from "./pages/Settings";
import { SourcesPage } from "./pages/Sources";

interface NavItem { page: Page; label: string; icon: React.ReactNode; key?: string }
const NAV: { group: string; items: NavItem[] }[] = [
  { group: "", items: [{ page: "home", label: "Home", icon: <Home size={17} />, key: "Ctrl+0" }] },
  {
    group: "Library",
    items: [
      { page: "library", label: "Tracks", icon: <Library size={17} />, key: "Ctrl+1" },
      { page: "crates", label: "Crates", icon: <ListMusic size={17} />, key: "Ctrl+2" },
      { page: "sources", label: "Folders & scans", icon: <FolderInput size={17} /> },
    ],
  },
  {
    group: "Analyse",
    items: [
      { page: "analysis", label: "Analysis", icon: <Waves size={17} />, key: "Ctrl+3" },
      { page: "review", label: "Review changes", icon: <BadgeCheck size={17} /> },
      { page: "health", label: "Health", icon: <HeartPulse size={17} /> },
      { page: "duplicates", label: "Duplicates", icon: <Copy size={17} /> },
      { page: "quality", label: "Quality & upgrades", icon: <Gauge size={17} /> },
    ],
  },
  {
    group: "Prepare",
    items: [
      { page: "sets", label: "Set builder", icon: <Activity size={17} /> },
      { page: "discovery", label: "Discovery", icon: <Radar size={17} /> },
      { page: "serato", label: "Serato & exports", icon: <Disc3 size={17} /> },
    ],
  },
  {
    group: "Safety",
    items: [
      { page: "files", label: "File changes", icon: <FileCog size={17} /> },
      { page: "migrate", label: "Import from 2.x", icon: <Database size={17} /> },
      { page: "settings", label: "Settings", icon: <Cog size={17} />, key: "Ctrl+," },
    ],
  },
];
const KEYPAGES: Record<string, Page> = { "0": "home", "1": "library", "2": "crates", "3": "analysis", ",": "settings" };

function TitleBar() {
  const desktop = isDesktop();
  const win = async (a: "min" | "max" | "close") => {
    const { getCurrentWindow } = await import("@tauri-apps/api/window");
    const w = getCurrentWindow();
    if (a === "min") w.minimize();
    else if (a === "max") w.toggleMaximize();
    else w.close();
  };
  return (
    <header className="titlebar" data-tauri-drag-region>
      <div className="brand" data-tauri-drag-region>
        <span className="logo" aria-hidden />
        <span>DJ Assistant</span>
        <span className="badge-preview" title="Version 3 alpha">3.0 alpha</span>
      </div>
      <button className="search-launch" onClick={() => setState({ palette: true })} aria-label="Search tracks and commands (Ctrl+K)">
        <Search size={14} /> <span className="grow" style={{ textAlign: "left" }}>Search tracks, crates, commands…</span> <kbd>Ctrl K</kbd>
      </button>
      <Btn icon variant="ghost" small aria-label="Assistant (Ctrl+J)" title="Assistant (Ctrl+J)" onClick={() => setPrefs({ sideMode: snapshot().prefs.sideMode === "hidden" ? "open" : "hidden" })}>
        <Bot size={16} />
      </Btn>
      {desktop ? (
        <div className="winctl">
          <button aria-label="Minimise" onClick={() => win("min")}><Minus size={14} /></button>
          <button aria-label="Maximise" onClick={() => win("max")}><Square size={12} /></button>
          <button aria-label="Close" className="close" onClick={() => win("close")}><X size={15} /></button>
        </div>
      ) : <span style={{ width: 12 }} />}
    </header>
  );
}
function Nav() {
  const route = useStore((s) => s.route);
  const collapsed = useStore((s) => s.prefs.navCollapsed);
  const stats = useStore((s) => s.stats);
  const counts = { crates: stats?.crates ?? 0, tracks: stats?.tracks ?? 0 };
  return (
    <nav className="nav" aria-label="Main">
      {NAV.map((g) => (
        <div key={g.group || "top"} className="col" style={{ gap: 2 }}>
          {g.group ? <div className="group-label">{g.group}</div> : null}
          {g.items.map((it) => (
            <a key={it.page} href={`#/${it.page}`} aria-current={route.page === it.page ? "page" : undefined} title={`${it.label}${it.key ? ` (${it.key})` : ""}`}>
              {it.icon}
              <span className="label">{it.label}</span>
              {it.page === "library" && counts.tracks ? <span className="count num">{counts.tracks.toLocaleString()}</span> : null}
              {it.page === "crates" && counts.crates ? <span className="count num">{counts.crates}</span> : null}
            </a>
          ))}
        </div>
      ))}
      <div className="spacer" />
      <Btn variant="ghost" small onClick={() => setPrefs({ navCollapsed: !collapsed })} aria-label={collapsed ? "Expand sidebar" : "Collapse sidebar"}>
        {collapsed ? <PanelLeftOpen size={16} /> : <><PanelLeftClose size={16} /><span className="label">Collapse</span></>}
      </Btn>
    </nav>
  );
}

function StatusBar() {
  const scan = useStore((s) => s.scan);
  const jobs = useStore((s) => s.jobs);
  const settings = useStore((s) => s.settings);
  const worker = useStore((s) => s.worker);
  const stats = useStore((s) => s.stats);
  const running = jobs.filter((j) => j.state === "running" || j.state === "paused");
  const scanning = scan && (scan.state === "running" || scan.state === "paused");
  const fileChanges = settings?.allow_file_changes;
  return (
    <footer className="statusbar" role="status" aria-live="polite">
      <span className="pill" title={fileChanges ? "File changes are switched on (each still needs a preview and your approval)" : "Music files are only read"}>
        <span className={`dot ${fileChanges ? "warn" : "ok"}`} /> {fileChanges ? "File changes allowed (previewed)" : "Music files read-only"}
      </span>
      <span className="pill"><span className="dot ok" /> Serato data never written</span>
      {scanning ? (
        <span className="pill"><span className="dot info pulse" /> Scanning {scan!.files_processed.toLocaleString()} / {scan!.files_to_read.toLocaleString()}{scan!.state === "paused" ? " (paused)" : ""}</span>
      ) : null}
      {running.map((j) => (
        <span key={j.kind} className="pill"><span className="dot info pulse" /> {jobLabel(j.kind)} {j.total ? `${j.done}/${j.total}` : ""}{j.state === "paused" ? " (paused)" : ""}</span>
      ))}
      <span className="spacer" />
      {stats ? <span className="num">{stats.tracks.toLocaleString()} tracks{stats.offline ? ` · ${stats.offline} offline` : ""}</span> : null}
      <span className="pill" title={worker?.available ? "Analysis worker running" : `Analysis worker unavailable: ${worker?.reason ?? "checking…"}`}>
        <span className={`dot ${worker?.available ? "ok" : worker ? "warn" : ""}`} /> Worker
      </span>
      <span className="pill"><span className={`dot ${settings?.privacy_acknowledged ? "" : "ok"}`} /> Offline-first</span>
    </footer>
  );
}

export function jobLabel(kind: string): string {
  return ({ analysis: "Analysing", hash: "Hashing", spectrum: "Measuring spectrum", autoprep: "Auto-prep", lookup: "Looking up", gigpack: "Copying", organize: "Changing files", write: "Writing tags", migrate: "Importing" } as Record<string, string>)[kind] ?? kind;
}

function Toasts() {
  const toasts = useStore((s) => s.toasts);
  return (
    <div className="toasts" aria-live="assertive">
      {toasts.map((t) => (
        <div key={t.id} className={`toast ${t.kind}`} role={t.kind === "bad" ? "alert" : "status"}>
          <span>{t.text}</span>
          {t.action ? <Btn small onClick={t.action.run}>{t.action.label}</Btn> : null}
        </div>
      ))}
    </div>
  );
}

function Shortcuts({ onClose }: { onClose: () => void }) {
  const rows: [string, string][] = [
    ["Ctrl+K", "Search tracks, crates and commands"], ["Ctrl+F", "Focus the library search"], ["Ctrl+0 … 3", "Home, Tracks, Crates, Analysis"],
    ["Ctrl+,", "Settings"], ["Ctrl+J", "Show or hide the assistant"], ["Ctrl+Shift+J", "Assistant full width"], ["Ctrl+B", "Collapse the sidebar"],
    ["↑ ↓ PgUp PgDn Home End", "Move in the track list (Shift extends the selection)"], ["Ctrl+A / Esc", "Select all matches / clear selection"],
    ["Enter", "Open track details"], ["Shift+F10 or Menu key", "Track context menu"], ["F1", "This list"],
  ];
  return (
    <Dialog title="Keyboard shortcuts" onClose={onClose}>
      <table className="plain"><tbody>{rows.map(([k, v]) => <tr key={k}><td style={{ width: 220 }}><kbd>{k}</kbd></td><td>{v}</td></tr>)}</tbody></table>
    </Dialog>
  );
}

function PageView() {
  const route = useStore((s) => s.route);
  switch (route.page) {
    case "home": return <HomePage />;
    case "library": return <LibraryPage />;
    case "crates": return <CratesPage key={route.arg ?? ""} />;
    case "review": return <ReviewPage />;
    case "analysis": return <AnalysisPage />;
    case "duplicates": return <DuplicatesPage />;
    case "quality": return <QualityPage />;
    case "health": return <HealthPage />;
    case "files": return <FilesPage />;
    case "serato": return <SeratoPage />;
    case "discovery": return <DiscoveryPage />;
    case "sets": return <SetsPage />;
    case "migrate": return <MigratePage />;
    case "settings": return <SettingsPage />;
    case "sources": return <SourcesPage />;
  }
}

export default function App() {
  const prefs = useStore((s) => s.prefs);
  const palette = useStore((s) => s.palette);
  const drawer = useStore((s) => s.drawer);
  const backendError = useStore((s) => s.backendError);
  const [help, setHelp] = useState(false);

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const mod = e.ctrlKey || e.metaKey;
      if (e.key === "F1") {
        e.preventDefault();
        setHelp(true);
      } else if (mod && e.key.toLowerCase() === "k") {
        e.preventDefault();
        setState({ palette: true });
      } else if (mod && e.shiftKey && e.key.toLowerCase() === "j") {
        e.preventDefault();
        const m = snapshot().prefs.sideMode;
        setPrefs({ sideMode: m === "full" ? "open" : "full" });
      } else if (mod && e.key.toLowerCase() === "j") {
        e.preventDefault();
        const m = snapshot().prefs.sideMode;
        setPrefs({ sideMode: m === "hidden" ? "open" : "hidden" });
      } else if (mod && e.key.toLowerCase() === "b") {
        e.preventDefault();
        setPrefs({ navCollapsed: !snapshot().prefs.navCollapsed });
      } else if (mod && !e.shiftKey && KEYPAGES[e.key]) {
        e.preventDefault();
        go(KEYPAGES[e.key]);
      } else if (mod && e.key.toLowerCase() === "f") {
        const el = document.getElementById("library-search");
        if (el) {
          e.preventDefault();
          (el as HTMLInputElement).focus();
        } else {
          e.preventDefault();
          go("library");
        }
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, []);

  const cls = ["app", prefs.navCollapsed ? "nav-collapsed" : "", prefs.sideMode === "full" ? "side-full" : ""].join(" ");
  return (
    <div className={cls} style={{ gridTemplateColumns: prefs.sideMode === "full" ? undefined : `var(--nav-w, 220px) 1fr ${prefs.sideMode === "hidden" ? "0px" : `${prefs.sideWidth}px`}` }}>
      <TitleBar />
      <Nav />
      <main className="main" id="main">
        <UpgradeNote />
        {backendError ? <ErrorState error={`The app's engine could not be reached: ${backendError}`} retry={() => location.reload()} /> : <PageView />}
        {drawer != null ? <TrackDrawer id={drawer} onClose={() => setState({ drawer: null })} /> : null}
      </main>
      <Assistant />
      <StatusBar />
      <Toasts />
      {palette ? <Palette onClose={() => setState({ palette: false })} /> : null}
      {help ? <Shortcuts onClose={() => setHelp(false)} /> : null}
    </div>
  );
}

interface UpgradeReport { ok: boolean; seen: boolean; accounts: { name: string; tracks?: number; crates?: number; verified?: boolean; error?: string }[] }

/** Shown once after updating from 2.x: what came over, and that 2.x data was kept. */
function UpgradeNote() {
  const [r, setR] = useState<UpgradeReport | null>(null);
  useEffect(() => { call<UpgradeReport | null>("upgrade_report").then((x) => setR(x && !x.seen ? x : null), () => undefined); }, []);
  if (!r) return null;
  const done = r.accounts.filter((a) => !a.error);
  const failed = r.accounts.filter((a) => a.error);
  return (
    <div style={{ padding: "12px 16px 0" }}>
      <Notice kind={r.ok ? "info" : "warn"} title="Updated from DJ Assistant 2.x">
        {done.map((a) => `${a.name}: ${(a.tracks ?? 0).toLocaleString()} tracks, ${(a.crates ?? 0).toLocaleString()} crates${a.verified ? "" : " (some counts differ)"}`).join(" · ")}.
        {failed.length ? ` Not brought over: ${failed.map((a) => `${a.name} (${a.error})`).join("; ")}. You can try again from Import from 2.x.` : ""}
        {" "}Your ratings, notes, crates, analysis and settings came with them. The 2.x files were only read and are kept as they were.
        <div style={{ marginTop: 6 }}><Btn small onClick={() => call("upgrade_report_seen").then(() => setR(null), () => setR(null))}>Got it</Btn></div>
      </Notice>
    </div>
  );
}
