// A tiny global store (no framework): route, preferences, selection, toasts,
// and a poller for background work. Components read it with useStore().
import { useSyncExternalStore } from "react";
import { api, call } from "./api";
import { applyPrefs, cachedPrefs, normalise, type UiPrefs } from "./prefs";
import { setKeyNotation } from "./format";
import type { JobState, ScanProgress, Settings, Stats } from "./types";

export type Page =
  | "home" | "library" | "crates" | "review" | "analysis" | "duplicates" | "quality" | "health"
  | "files" | "serato" | "discovery" | "sets" | "migrate" | "settings" | "sources"
  | "missing" | "versions" | "cratemanager" | "playlist" | "riddims" | "backups" | "intake" | "tags" | "usb";

export interface Route { page: Page; arg: string | null }
export interface Toast { id: number; text: string; kind: "info" | "bad"; action?: { label: string; run: () => void } }
export interface WorkerStatus { available: boolean; reason?: string; features: { id: string; name: string; available: boolean; note: string }[]; hello?: Record<string, unknown> }

export interface AppState {
  route: Route;
  prefs: UiPrefs;
  selection: number[];
  toasts: Toast[];
  jobs: JobState[];
  scan: ScanProgress | null;
  stats: Stats | null;
  settings: Settings | null;
  worker: WorkerStatus | null;
  palette: boolean;
  drawer: number | null;
  shortcuts: boolean;
  version: number; // bumps when data changed, so pages reload
  backendError: string | null;
  /** A search handed to the library by the assistant or another page. */
  libraryQuery: { text?: string | null; filters?: import("./types").RuleSet | null; label?: string } | null;
}

const PAGES: Page[] = ["home", "library", "crates", "review", "analysis", "duplicates", "quality", "health", "files", "serato", "discovery", "sets", "migrate", "settings", "sources", "missing", "versions", "cratemanager", "playlist", "riddims", "backups", "intake", "tags", "usb"];

export function parseHash(h: string): Route {
  const [p, ...rest] = h.replace(/^#\/?/, "").split("/");
  const page = (PAGES as string[]).includes(p) ? (p as Page) : "home";
  return { page, arg: rest.length ? decodeURIComponent(rest.join("/")) : null };
}

let state: AppState = {
  route: parseHash(typeof location !== "undefined" ? location.hash : ""),
  prefs: cachedPrefs(),
  selection: [],
  toasts: [],
  jobs: [],
  scan: null,
  stats: null,
  settings: null,
  worker: null,
  palette: false,
  drawer: null,
  shortcuts: false,
  version: 0,
  backendError: null,
  libraryQuery: null,
};
const listeners = new Set<() => void>();

export function getState() {
  return state;
}
export function setState(patch: Partial<AppState> | ((s: AppState) => Partial<AppState>)) {
  const p = typeof patch === "function" ? patch(state) : patch;
  state = { ...state, ...p };
  listeners.forEach((l) => l());
}
export function subscribe(l: () => void) {
  listeners.add(l);
  return () => listeners.delete(l);
}
export function useStore<T>(sel: (s: AppState) => T): T {
  return useSyncExternalStore(subscribe, () => sel(state), () => sel(state));
}

export function go(page: Page, arg?: string | number | null) {
  const h = `#/${page}${arg != null ? `/${encodeURIComponent(String(arg))}` : ""}`;
  if (location.hash !== h) location.hash = h;
  else { const route = parseHash(h); setState({ route, drawer: route.page === "library" && route.arg && /^\d+$/.test(route.arg) ? Number(route.arg) : null }); }
}
if (typeof window !== "undefined") {
  // "#/library/<id>" opens that track's details; any other move closes them.
  const drawerFor = (r: Route) => (r.page === "library" && r.arg && /^\d+$/.test(r.arg) ? Number(r.arg) : null);
  window.addEventListener("hashchange", () => { const route = parseHash(location.hash); setState({ route, drawer: drawerFor(route) }); });
}

let toastId = 0;
export function showInLibrary(q: NonNullable<AppState["libraryQuery"]>) {
  setState({ libraryQuery: q });
  go("library");
}

export function toast(text: string, kind: Toast["kind"] = "info", action?: Toast["action"]) {
  const id = ++toastId;
  setState((s) => ({ toasts: [...s.toasts.slice(-3), { id, text, kind, action }] }));
  setTimeout(() => setState((s) => ({ toasts: s.toasts.filter((t) => t.id !== id) })), kind === "bad" ? 9000 : 5000);
}
export function fail(e: unknown) {
  toast(e instanceof Error ? e.message : String(e), "bad");
}
export function bump() {
  setState((s) => ({ version: s.version + 1 }));
}

// ---- preferences ---------------------------------------------------------
let saveTimer: ReturnType<typeof setTimeout> | undefined;
export function setPrefs(patch: Partial<UiPrefs>) {
  const prefs = normalise({ ...state.prefs, ...patch });
  applyPrefs(prefs);
  setKeyNotation(prefs.keyNotation);
  setState({ prefs });
  clearTimeout(saveTimer);
  saveTimer = setTimeout(() => {
    call("set_setting", { key: "ui_prefs", value: prefs }).catch(() => undefined);
  }, 400);
}

// ---- polling -------------------------------------------------------------
let polling = false;
export async function refreshCore() {
  try {
    const [stats, settings] = await Promise.all([api.stats(), api.getSettings()]);
    setState({ stats, settings, backendError: null });
    return settings;
  } catch (e) {
    setState({ backendError: e instanceof Error ? e.message : String(e) });
    return null;
  }
}
export async function refreshWorker() {
  try {
    setState({ worker: await call<WorkerStatus>("worker_status") });
  } catch {
    setState({ worker: { available: false, reason: "not reachable", features: [] } });
  }
}

export function startPolling() {
  if (polling) return;
  polling = true;
  let lastBusy = false;
  const tick = async () => {
    try {
      const [scan, jobs] = await Promise.all([api.scanStatus(), api.jobs()]);
      const busy = scan.state === "running" || scan.state === "paused" || jobs.some((j) => j.state === "running" || j.state === "paused");
      setState({ scan, jobs });
      if (lastBusy && !busy) {
        await refreshCore();
        bump();
      }
      lastBusy = busy;
      setTimeout(tick, busy ? 700 : 3000);
    } catch {
      setTimeout(tick, 5000);
    }
  };
  tick();
}

export async function boot() {
  applyPrefs(state.prefs);
  setKeyNotation(state.prefs.keyNotation);
  // First run: make the first (local, no sign-in) account.
  try {
    const a = await api.accounts();
    if (!a.accounts.length) await api.accountCreate("My library");
  } catch { /* shown by refreshCore below */ }
  const settings = await refreshCore();
  const saved = settings?.ui_prefs as Partial<UiPrefs> | undefined;
  if (saved && Object.keys(saved).length) {
    const prefs = normalise({ ...state.prefs, ...saved });
    applyPrefs(prefs);
    setKeyNotation(prefs.keyNotation);
    setState({ prefs });
  }
  startPolling();
  refreshWorker();
}
