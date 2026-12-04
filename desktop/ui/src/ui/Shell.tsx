// The window, as 2.x shell.dart: title bar (back, forward, Go to, account
// menu), the sidebar (a rail on narrow windows), the page, the status bar;
// keyboard shortcuts, mouse side buttons, music dropped onto the window, and
// the 800 ms watch over scans and jobs.
import { useEffect, useRef, useState, type CSSProperties, type ReactNode } from "react";
import { ArrowLeft, ArrowRight, Check, Circle, Lock, LockOpen, Pencil, Search, Trash2, User, UserCog, UserPlus } from "lucide-react";
import { api, call, checkForUpdate, isDesktop } from "../lib/api";
import { back, forward, getApp, go, guard, onlineOn, refresh, setApp, bump, toast, useApp } from "../lib/state";
import type { JobState, ScanProgress } from "../lib/types";
import { Dialog, DialogHost, HintText, HubScope, IconBtn, MenuHost, Progress, SnackHost, TextField, Tile, TooltipHost, anyDialogOpen, askText, confirm, openDialog, openMenuAt, Btn } from "./kit";
import { homeColor, homePage, hubOf, hubs, owns, repeats, stepTab, tabOf, HubTabs, type Hub } from "./hubs";
import { HomeScreen } from "./screens/Home";
import { LibraryScreen } from "./screens/Library";
import { AnalyseScreen } from "./screens/Analyse";
import { ChangesScreen } from "./screens/Changes";
import { HealthScreen } from "./screens/Health";
import { ActivityScreen } from "./screens/Activity";
import { SeratoCratesScreen } from "./screens/SeratoCrates";
import { TemplatesScreen } from "./screens/Templates";
import { SmartCratesScreen } from "./screens/SmartCrates";
import { SettingsScreen } from "./screens/Settings";
import { BackupsScreen } from "./screens/Backups";
import { showShortcuts } from "./screens/Shortcuts";

/** Every page, hub by hub, for Go to (Ctrl+K). */
const allPages = hubs.flatMap((h) => h.tabs.map((x) => ({ id: x.id, label: x.pageTitle ?? x.label, icon: x.icon })));

function GoTo(props: { close: (id?: string) => void }) {
  const [q, setQ] = useState("");
  const hits = allPages.filter((p) => p.label.toLowerCase().includes(q.toLowerCase()));
  return (
    <Dialog title="Go to" width={468}>
      <div style={{ width: 420, height: 380, display: "flex", flexDirection: "column", paddingBottom: 24 }}>
        <TextField prefix={Search} placeholder="Page name" value={q} onChange={setQ} autoFocus onSubmit={() => hits.length && props.close(hits[0].id)} />
        <div style={{ height: 8 }} />
        <div style={{ flex: 1, overflowY: "auto" }}>
          {hits.map((p, i) => {
            const n = hubs.findIndex((h) => h.tabs[0].id === p.id);
            const I = p.icon;
            return (
              <Tile key={p.id} dense leading={<I size={18} />} title={<span className="on-text">{p.label}</span>} trailing={i === 0 ? <span className="on-text">Enter</span> : n >= 0 ? <span className="on-text">Ctrl+{n + 1}</span> : null} onClick={() => props.close(p.id)} />
            );
          })}
        </div>
      </div>
    </Dialog>
  );
}

export async function showGoTo() {
  const id = await openDialog<string>((close) => <GoTo close={close} />);
  if (id) go(id);
}

function screenFor(id: string, crateId?: number | null, rootId?: number | null, params?: Record<string, unknown> | null): ReactNode {
  switch (id) {
    case "crate":
      return <LibraryScreen key={`crate${crateId}`} crateId={crateId ?? undefined} />;
    case "root":
      return <LibraryScreen key={`root${rootId}`} rootId={rootId ?? undefined} />;
    case "home":
      return <HomeScreen />;
    case "crates":
      return <SmartCratesScreen />;
    case "serato":
      return <SeratoCratesScreen />;
    case "activity":
      return <ActivityScreen />;
    case "health":
      return <HealthScreen key={String(params?.fix ?? "")} fix={(params?.fix as string | undefined) ?? null} />;
    case "analyse":
      return <AnalyseScreen />;
    case "suggestions":
      return <ChangesScreen />;
    case "settings":
      return <SettingsScreen />;
    case "backups":
      return <BackupsScreen />;
    case "templates":
      return <TemplatesScreen />;
    default:
      return <LibraryScreen key="library" />;
  }
}

const live = (st: string) => st === "running" || st === "paused";

export function Shell() {
  const view = useApp((s) => s.view);
  const [dragging, setDragging] = useState(false);
  const [rail, setRail] = useState(() => window.innerWidth < 1240);
  const prev = useRef<Record<string, string>>({});
  const prevScan = useRef("idle");
  const lastDone = useRef(0);

  useEffect(() => {
    const f = () => setRail(window.innerWidth < 1240);
    window.addEventListener("resize", f);
    return () => window.removeEventListener("resize", f);
  }, []);

  // ---- back online: run the online checks that waited for a connection
  // (the desktop core also retries on its own every two minutes)
  useEffect(() => {
    const f = () => {
      void call<{ started: boolean }>("online_queue_retry")
        .then((r) => {
          if (r.started) toast("Back online: checking the tracks that waited for their online check.");
        })
        .catch(() => undefined);
    };
    window.addEventListener("online", f);
    return () => window.removeEventListener("online", f);
  }, []);

  // ---- scan and job progress: toasts when they finish, catalogue refresh
  useEffect(() => {
    let stop = false;
    let timer: ReturnType<typeof setTimeout>;
    const watch = async () => {
      try {
        // write-through: catalogue changes waiting for their files
        await call("file_sync_start").catch(() => undefined);
        const [sc, jobs] = await Promise.all([api.scanStatus(), api.jobs()]);
        let changed = false;
        if (sc) {
          if (live(prevScan.current) && !live(sc.state)) {
            changed = true;
            toast(sc.state === "completed" ? `Scan complete: ${sc.added} new, ${sc.updated} updated, ${sc.errors} problem${sc.errors === 1 ? "" : "s"}.` : `Scan ${sc.state}.`, sc.state === "failed");
          }
          const done = sc.files_processed + sc.unchanged;
          if (sc.state === "running" && done - lastDone.current >= 500) {
            lastDone.current = done;
            changed = true;
          }
          prevScan.current = sc.state;
        }
        for (const j of jobs) {
          const was = prev.current[j.kind];
          if (was != null && live(was) && !live(j.state)) {
            changed = true;
            const name = ({ online: "Online analysis", serato_sync: "Reading Serato BPM and key", file_sync: "Writing to music files" } as Record<string, string>)[j.kind] ?? j.kind[0].toUpperCase() + j.kind.slice(1);
            toast(j.state === "failed" ? `${j.kind} failed: ${j.message ?? ""}` : `${name} ${j.state}${j.errors > 0 ? ` (${j.errors} could not be processed)` : ""}.`, j.state === "failed");
          }
          prev.current[j.kind] = j.state;
        }
        setApp({ scan: sc as ScanProgress, jobs: jobs as JobState[] });
        if (changed) await bump();
      } catch {
        /* a busy database: next tick */
      }
      if (!stop) timer = setTimeout(watch, 800);
    };
    watch();
    return () => {
      stop = true;
      clearTimeout(timer);
    };
  }, []);

  // ---- automatic update checks (start and every few hours)
  useEffect(() => {
    const check = async () => {
      const s = getApp().settings;
      if (!s?.auto_update || !isDesktop()) return;
      try {
        const u = await checkForUpdate();
        if (!u.available || !u.version) return;
        if (getApp().update?.version === u.version) return;
        setApp({ update: { version: u.version } });
        toast(`DJ Assistant ${u.version} is available. Settings → Updates.`);
      } catch {
        /* offline: tried again later */
      }
    };
    const first = setTimeout(check, 4000);
    const again = setInterval(check, 6 * 3600 * 1000);
    return () => {
      clearTimeout(first);
      clearInterval(again);
    };
  }, []);

  // ---- music dropped onto the window
  useEffect(() => {
    if (!isDesktop()) return;
    let un: (() => void) | undefined;
    import("@tauri-apps/api/webview").then(({ getCurrentWebview }) =>
      getCurrentWebview()
        .onDragDropEvent(async (e) => {
          const p = e.payload;
          if (p.type === "enter" || p.type === "over") setDragging(true);
          else if (p.type === "leave") setDragging(false);
          else if (p.type === "drop") {
            setDragging(false);
            if (!p.paths.length) return;
            toast(`Adding ${p.paths.length === 1 ? "1 item" : `${p.paths.length} items`}…`);
            const r = await guard(() => call<{ message: string }>("import_music", { paths: p.paths }), { bump: true });
            if (r) toast(r.message);
          }
        })
        .then((f) => (un = f)),
    );
    return () => un?.();
  }, []);

  // ---- keyboard shortcuts and the mouse's side buttons
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (anyDialogOpen()) return;
      const ctl = e.ctrlKey || e.metaKey;
      const k = e.key;
      const run = (f: () => void) => {
        e.preventDefault();
        f();
      };
      if (k === "F1" || (ctl && k === "/")) return run(showShortcuts);
      if (e.altKey && k === "ArrowLeft") return run(back);
      if (e.altKey && k === "ArrowRight") return run(forward);
      if (k === "BrowserBack") return run(back);
      if (k === "BrowserForward") return run(forward);
      if (ctl && (k === "k" || k === "K" || k === "p" || k === "P")) return run(showGoTo);
      if (ctl && k === ",") return run(() => go("settings"));
      if (ctl && k === "0") return run(() => go("home"));
      if (e.altKey && k === "Home") return run(() => go("home"));
      if (ctl && (k === "Tab" || k === "PageDown" || k === "PageUp")) {
        return run(() => {
          const next = stepTab(getApp().view.id, k === "PageUp" || (k === "Tab" && e.shiftKey) ? -1 : 1);
          if (next) go(next);
        });
      }
      if (ctl && /^[1-3]$/.test(k)) return run(() => go(hubs[Number(k) - 1].tabs[0].id));
    };
    const onMouse = (e: MouseEvent) => {
      if (e.button === 3) {
        e.preventDefault();
        back();
      } else if (e.button === 4) {
        e.preventDefault();
        forward();
      }
    };
    window.addEventListener("keydown", onKey);
    window.addEventListener("mouseup", onMouse);
    return () => {
      window.removeEventListener("keydown", onKey);
      window.removeEventListener("mouseup", onMouse);
    };
  }, []);

  const hub = hubOf(view.id);
  const page = screenFor(view.id, view.crateId, view.rootId, view.params);
  const body =
    hub && owns(hub, view.id) ? (
      <HubScope.Provider value={{ render: () => <HubTabs hub={hub} current={view.id} onSelect={(id) => go(id)} />, repeats: (t) => repeats(tabOf(view.id)!, t) }}>{page}</HubScope.Provider>
    ) : (
      page
    );
  return (
    <div className={`shell${dragging ? " dragging" : ""}`}>
      <TitleBar />
      <div className="middle">
        <Sidebar rail={rail} />
        <div className="content">{body}</div>
      </div>
      <StatusBar />
      <DialogHost />
      <MenuHost />
      <TooltipHost />
      <SnackHost />
    </div>
  );
}

function TitleBar() {
  const accounts = useApp((s) => s.accounts);
  const canBack = useApp((s) => s.back.length > 0);
  const canForward = useApp((s) => s.forward.length > 0);
  const cur = accounts?.accounts.find((a) => a.id === accounts.current);
  const menu = (el: Element) =>
    openMenuAt(el, [
      ...(accounts?.accounts ?? []).map((a) => ({
        label: a.name,
        icon: a.id === accounts?.current ? Check : User,
        run:
          a.id === accounts?.current
            ? undefined
            : () =>
                guard(
                  async () => {
                    await api.accountSwitch(a.id);
                    go("library");
                  },
                  { done: `Opened ${a.name}.`, bump: true },
                ),
      })),
      { label: "", divider: true },
      {
        label: "New account…",
        icon: UserPlus,
        run: async () => {
          const n = await askText({ title: "New account", label: "Name (e.g. Club nights, Weddings)", ok: "Create" });
          if (n == null) return;
          await guard(() => api.accountCreate(n), { done: `Created ${n}. It has its own library, crates and settings.`, bump: true });
        },
      },
      { label: "Manage accounts…", icon: UserCog, run: () => manageAccounts() },
    ]);
  return (
    <div className="titlebar">
      <IconBtn icon={ArrowLeft} compact tip="Back (Alt+Left)" onClick={canBack ? back : undefined} />
      <IconBtn icon={ArrowRight} compact tip="Forward (Alt+Right)" onClick={canForward ? forward : undefined} />
      <IconBtn icon={Search} compact tip="Go to a page (Ctrl+K)" onClick={showGoTo} />
      <img className="appicon" src="/app_icon_256.png" alt="" />
      <span className="brand">DJ Assistant</span>
      <span style={{ width: 16 }} />
      <button type="button" className="btn text" onClick={(e) => menu(e.currentTarget)}>
        <span style={{ width: 18, height: 18, borderRadius: "50%", background: cur?.color ?? "#3DDBB0", display: "inline-block" }} />
        {cur?.name ?? "Account"}
      </button>
    </div>
  );
}

function ManageAccounts() {
  const accounts = useApp((s) => s.accounts);
  return (
    <div style={{ width: 460 }}>
      <HintText>Each account has its own library folders, catalogue, crates, sets and settings. Music files are shared on disk and never copied.</HintText>
      {(accounts?.accounts ?? []).map((a) => (
        <Tile
          key={a.id}
          title={<span className="on-text">{a.name}</span>}
          subtitle={a.id === accounts?.current ? "Open now" : undefined}
          trailing={
            <>
              <IconBtn
                icon={Pencil}
                tip="Rename"
                onClick={async () => {
                  const n = await askText({ title: "Rename account", initial: a.name });
                  if (n != null) await guard(() => api.accountRename(a.id, n), { bump: true });
                }}
              />
              <IconBtn
                icon={Trash2}
                tip="Remove"
                onClick={async () => {
                  const ok = await confirm({
                    title: `Remove “${a.name}”?`,
                    message: "This deletes the account's catalogue (crates, sets, ratings and notes). Your music files are not touched.",
                    ok: "Remove",
                    danger: true,
                  });
                  if (ok) await guard(() => api.accountDelete(a.id), { bump: true });
                }}
              />
            </>
          }
        />
      ))}
    </div>
  );
}

function manageAccounts() {
  return openDialog((close) => (
    <Dialog title="Accounts" actions={<Btn kind="text" onClick={() => close()}>Close</Btn>}>
      <ManageAccounts />
    </Dialog>
  ));
}

function NavItem(props: { label: string; icon: Hub["icon"]; color: string; hint: string; selected: boolean; rail: boolean; count?: string | null; warn?: boolean; onClick: () => void }) {
  const I = props.icon;
  const name = props.count == null ? props.label : `${props.label} (${props.count})`;
  return (
    <div
      className={`navitem${props.selected ? " on" : ""}`}
      style={{ "--hue": props.color } as CSSProperties}
      role="button"
      aria-selected={props.selected}
      aria-label={props.label}
      tabIndex={0}
      onClick={props.onClick}
      onKeyDown={(e) => (e.key === "Enter" || e.key === " ") && props.onClick()}
      data-tip={`${name}\n${props.hint}`}
      data-tip-wait={props.rail ? "0" : "400"}
      data-tip-side="right"
    >
      <span className="marker" />
      <I size={19} color={props.color} />
      {props.rail ? (
        props.count != null ? <span className={`dot${props.warn ? " warn" : ""}`} /> : null
      ) : (
        <>
          <span className="label ellipsis">{props.label}</span>
          {props.count != null ? <span className={`count${props.warn ? " warn" : ""}`}>{props.count}</span> : null}
        </>
      )}
    </div>
  );
}

function Sidebar({ rail }: { rail: boolean }) {
  const view = useApp((s) => s.view);
  const stats = useApp((s) => s.stats);
  const pending = useApp((s) => s.pending);
  const crates = useApp((s) => s.crateCount);
  const problems = (stats?.errors ?? 0) + (stats?.missing ?? 0) + (stats?.low_bitrate ?? 0);
  const here = hubOf(view.id);
  return (
    <nav className={`sidebar${rail ? " rail" : ""}`}>
      <NavItem label="Home" icon={homePage.icon} color={homeColor} hint={homePage.hint} selected={view.id === "home"} rail={rail} onClick={() => go("home")} />
      {hubs.map((h, i) => {
        let count: string | null = null;
        let warn = false;
        if (h.id === "hub:metadata") {
          if (pending > 0) count = String(pending);
          else if (problems > 0) {
            count = String(problems);
            warn = true;
          } else count = (stats?.tracks ?? 0).toLocaleString();
        } else if (h.id === "hub:crates" && crates > 0) count = String(crates);
        return (
          <NavItem
            key={h.id}
            label={h.label}
            icon={h.icon}
            color={h.color}
            hint={`${h.hint}\nCtrl+${i + 1} · tabs: ${h.tabs.map((x) => x.label).join(", ")}`}
            selected={here === h}
            rail={rail}
            count={rail && h.id === "hub:metadata" ? null : count}
            warn={warn}
            onClick={() => go(h.tabs[0].id)}
          />
        );
      })}
    </nav>
  );
}

function StatusBar() {
  const settings = useApp((s) => s.settings);
  const on = useApp((s) => onlineOn(s).join("|"));
  const scan = useApp((s) => s.scan);
  const jobs = useApp((s) => s.jobs);
  const version = useApp((s) => s.appVersion);
  const services = on ? on.split("|") : [];
  const scanning = scan != null && (scan.state === "running" || scan.state === "paused");
  const active = jobs.filter((j) => j.state === "running" || j.state === "paused");
  const tags = settings?.allow_file_changes === true;
  const sync = settings?.sync_to_files === true;
  const writable = tags || sync;
  return (
    <div className="statusbar">
      <span className="item">
        <Circle size={8} fill="var(--ok)" color="var(--ok)" />
        Local catalogue
      </span>
      <span
        className="item"
        style={writable ? { color: "var(--warn)" } : undefined}
        data-tip={
          sync
            ? "Your changes to title, artist, album, genre, year, BPM and key are written into the music files, each after a verified backup, and can be rolled back. Turn it off in Settings → Changes to music files."
            : writable
              ? "Tag writing is on: music files can change, but only after a preview you approve, with a verified backup or restorable copy. Turn it off in Settings → Changes to music files."
              : "Music files are only read. Tag writing and Organise Files mode are off."
        }
      >
        {writable ? <LockOpen size={13} /> : <Lock size={13} />}
        {sync ? "Changes write to files" : writable ? "Tag writing on" : "Source files read-only"}
      </span>
      <span className="item" data-tip={services.length ? `On: ${services.join(", ")}` : "No online services are turned on"}>
        <Circle size={8} fill={services.length ? "var(--accent)" : "var(--faint)"} color={services.length ? "var(--accent)" : "var(--faint)"} />
        {services.length ? `Online: ${services.join(", ")}` : "Online services off"}
      </span>
      {scanning ? (
        <>
          <span className="item link" onClick={() => go("activity")} style={{ marginRight: 6 }}>
            {scan!.state === "paused" ? "Scan paused" : "Scanning"} {scan!.files_processed + scan!.unchanged}/{scan!.files_found}
          </span>
          <span className="bar" style={{ marginRight: 16 }}>
            <Progress value={scan!.files_to_read > 0 ? scan!.files_processed / scan!.files_to_read : null} />
          </span>
        </>
      ) : null}
      {active.map((j) => (
        <span
          key={j.kind}
          className="item link"
          style={{ marginRight: 14 }}
          onClick={() => go(j.kind === "analysis" || j.kind === "hash" ? "activity" : j.kind === "online" || j.kind === "serato_sync" ? "analyse" : "suggestions")}
        >
          {j.state === "paused" ? "⏸" : "⟳"} {j.kind} {j.done}/{j.total}
        </span>
      ))}
      <span className="grow" />
      <span>v{version}</span>
    </div>
  );
}

/** Loads everything the shell shows, once at start. */
export async function startApp() {
  try {
    const a = await api.accounts();
    if (!a.accounts.length) await api.accountCreate("My library");
  } catch {
    /* shown below */
  }
  await refresh();
  try {
    const info = await api.appInfo();
    setApp({ appVersion: info.version });
  } catch {
    /* no engine: the error page shows */
  }
}

