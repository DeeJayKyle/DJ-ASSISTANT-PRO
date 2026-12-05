// App state, as 2.x keeps it (state.dart): the open view with back/forward
// history, a version bumped after every change so pages re-read, the
// settings, stats and accounts, the Library query and the Analyse target.
// Components read it with useApp().
import { useSyncExternalStore } from "react";
import { api, call } from "./api";
import { setKeyNotation } from "./format";
import type { AccountList, Crate, JobState, RuleSet, ScanProgress, Service, Stats } from "./types";

export interface View {
  id: string;
  crateId?: number | null;
  rootId?: number | null;
  params?: Record<string, unknown> | null;
}

export interface LibraryQuery {
  text: string;
  filters: RuleSet | null;
  sort: string | null;
  desc: boolean;
  label?: string | null;
}

export interface SettingsV2 {
  low_bitrate_kbps: number;
  theme: "dark" | "light";
  sync_to_files: boolean;
  write_backups: boolean;
  watch_enabled: boolean;
  auto_update: boolean;
  auto_install_update: boolean;
  surface: "glass" | "solid";
  motion: "full" | "reduced";
  accent: "mint" | "cyan" | "violet" | "amber" | "rose";
  key_notation: "camelot" | "musical";
  auto_prep: boolean;
  energy_analysis: boolean;
  /** Agreed online results apply by themselves (undoable); off = everything waits for review. */
  online_auto_apply?: boolean;
  energy_to_comment: boolean;
  serato_dir: string;
  folder_crates: number[];
  allow_file_changes?: boolean;
  limits: Record<string, number | null>;
  [k: string]: unknown;
}

export interface Snack {
  id: number;
  text: string;
  error: boolean;
}

export interface AppState {
  view: View;
  back: View[];
  forward: View[];
  version: number;
  settings: SettingsV2 | null;
  stats: Stats | null;
  accounts: AccountList | null;
  services: Service[];
  pending: number;
  crateCount: number;
  crates: Crate[];
  scan: ScanProgress | null;
  jobs: JobState[];
  query: LibraryQuery;
  analyseTarget: { label: string; ids: number[] } | null;
  snack: Snack | null;
  appVersion: string;
  update: { version: string } | null;
  backendError: string | null;
}

const emptyQuery: LibraryQuery = { text: "", filters: null, sort: null, desc: false };

let state: AppState = {
  view: { id: "home" },
  back: [],
  forward: [],
  version: 0,
  settings: null,
  stats: null,
  accounts: null,
  services: [],
  pending: 0,
  crateCount: 0,
  crates: [],
  scan: null,
  jobs: [],
  query: emptyQuery,
  analyseTarget: null,
  snack: null,
  appVersion: "",
  update: null,
  backendError: null,
};
const listeners = new Set<() => void>();

export function getApp(): AppState {
  return state;
}
export function setApp(patch: Partial<AppState> | ((s: AppState) => Partial<AppState>)) {
  const p = typeof patch === "function" ? patch(state) : patch;
  state = { ...state, ...p };
  listeners.forEach((l) => l());
}
export function subscribe(l: () => void) {
  listeners.add(l);
  return () => {
    listeners.delete(l);
  };
}
export function useApp<T>(sel: (s: AppState) => T): T {
  return useSyncExternalStore(subscribe, () => sel(state), () => sel(state));
}

// ---- navigation (2.x ViewNotifier) ---------------------------------------
const sameView = (a: View, b: View) => a.id === b.id && (a.crateId ?? null) === (b.crateId ?? null) && (a.rootId ?? null) === (b.rootId ?? null);

export function go(id: string, opts: Omit<View, "id"> = {}) {
  const next: View = { id, ...opts };
  if (sameView(next, state.view)) {
    setApp({ view: next }); // same page: refresh its parameters only
    return;
  }
  setApp((s) => ({ view: next, back: [...s.back, s.view].slice(-50), forward: [] }));
}
export function back() {
  if (!state.back.length) return;
  setApp((s) => ({ view: s.back[s.back.length - 1], back: s.back.slice(0, -1), forward: [...s.forward, s.view] }));
}
export function forward() {
  if (!state.forward.length) return;
  setApp((s) => ({ view: s.forward[s.forward.length - 1], forward: s.forward.slice(0, -1), back: [...s.back, s.view] }));
}

export function setQuery(q: LibraryQuery) {
  setApp({ query: q });
}

// ---- messages ------------------------------------------------------------
let snackId = 0;
let snackTimer: ReturnType<typeof setTimeout> | undefined;
/** A short message at the bottom of the window. */
export function toast(text: string, error = false) {
  const id = ++snackId;
  clearTimeout(snackTimer);
  setApp({ snack: { id, text, error } });
  snackTimer = setTimeout(() => {
    if (state.snack?.id === id) setApp({ snack: null });
  }, error ? 6500 : 3400);
}

function plain(e: unknown): string {
  const s = e instanceof Error ? e.message : String(e);
  return s.startsWith("Exception: ") ? s.slice(11) : s;
}

/** Runs f; shows its error as a toast instead of throwing. Returns undefined
 *  when it failed. With `bump`, pages re-read afterwards. */
export async function guard<T>(f: () => Promise<T> | T, opts: { done?: string; bump?: boolean } = {}): Promise<T | undefined> {
  try {
    const r = await f();
    if (opts.done) toast(opts.done);
    if (opts.bump) await bump();
    return r;
  } catch (e) {
    toast(plain(e), true);
    return undefined;
  }
}

// ---- data ----------------------------------------------------------------
/** Re-reads settings, stats, accounts and counts; pages re-read their data. */
export async function bump() {
  await refresh();
  setApp((s) => ({ version: s.version + 1 }));
}

export function applyLook(s: SettingsV2) {
  const root = document.documentElement;
  root.dataset.theme = s.theme === "light" ? "light" : "dark";
  root.dataset.motion = s.motion === "reduced" ? "reduced" : "full";
  const presets: Record<string, [string, string]> = {
    mint: ["#3DDBB0", "#08765B"],
    cyan: ["#4CC9F0", "#0A6C8C"],
    violet: ["#A78BFA", "#6D4BD8"],
    amber: ["#FBBF24", "#8A5A00"],
    rose: ["#FB7185", "#B4234A"],
  };
  const light = s.theme === "light";
  const [d, l] = presets[s.accent] ?? presets.mint;
  const a = light ? l : d;
  root.style.setProperty("--accent", a);
  root.style.setProperty("--on-accent", light ? "#FFFFFF" : luminance(a) > 0.4 ? "#0B1210" : "#FFFFFF");
  const glass = s.surface !== "solid" && !light;
  root.style.setProperty("--card", glass ? "rgba(19, 20, 23, 0.86)" : light ? "#FFFFFF" : "#131417");
  setKeyNotation(s.key_notation);
}

/** Relative luminance (as Flutter's Color.computeLuminance). */
export function luminance(hex: string): number {
  const n = parseInt(hex.replace("#", ""), 16);
  const ch = (v: number) => {
    const c = v / 255;
    return c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
  };
  return 0.2126 * ch((n >> 16) & 255) + 0.7152 * ch((n >> 8) & 255) + 0.0722 * ch(n & 255);
}

export async function refresh() {
  try {
    const [settings, stats, accounts, services, counts, crates] = await Promise.all([
      call<SettingsV2>("settings_v2"),
      api.stats(),
      api.accounts(),
      api.services(),
      api.suggestionCounts(),
      api.listCrates(),
    ]);
    applyLook(settings);
    setApp({ settings, stats, accounts, services, pending: counts.pending ?? 0, crateCount: crates.length, crates, backendError: null });
  } catch (e) {
    setApp({ backendError: plain(e) });
  }
}

export function useVersion(): number {
  return useApp((s) => s.version);
}

/** Online services that are on (the status bar), as 2.x lists them. */
export function onlineOn(s: AppState): string[] {
  return s.services.filter((x) => x.enabled && x.id !== "updates").map((x) => x.name);
}

/** A limit from Settings → Limits; null means no limit. */
export function userLimit(key: string): number | null {
  return state.settings?.limits?.[key] ?? null;
}

export function resetQuery() {
  setApp({ query: emptyQuery });
}

/** Saves one setting (settings_v2 keys) and re-reads everything. */
export async function setSetting(key: string, value: unknown): Promise<boolean> {
  const ok = await guard(() => call("set_setting_v2", { key, value }), { bump: true });
  return ok !== undefined;
}
