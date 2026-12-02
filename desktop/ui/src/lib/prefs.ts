// Interface preferences. Saved in the catalogue (setting "ui_prefs") so they
// follow the account, and mirrored in localStorage so the first frame is right.

export type SideMode = "open" | "hidden" | "full";
export interface UiPrefs {
  theme: "dark" | "light" | "system";
  accent: string;
  density: "compact" | "normal" | "comfy";
  motion: "full" | "reduced";
  navCollapsed: boolean;
  sideMode: SideMode;
  sideWidth: number;
  columns: string[];
  keyNotation: "camelot" | "musical";
  homeTiles: string[];
}

export const ACCENTS: { id: string; label: string; value: string; ink: string }[] = [
  { id: "mint", label: "Mint", value: "#2ee6b8", ink: "#04140f" },
  { id: "cyan", label: "Cyan", value: "#38c7ff", ink: "#03131c" },
  { id: "violet", label: "Violet", value: "#a78bfa", ink: "#120a26" },
  { id: "amber", label: "Amber", value: "#fbbf24", ink: "#1f1300" },
  { id: "rose", label: "Rose", value: "#fb7185", ink: "#25060c" },
  { id: "lime", label: "Lime", value: "#a3e635", ink: "#101a02" },
];

export const ALL_COLUMNS = [
  "art", "title", "artist", "album", "genre", "year", "bpm", "key", "energy", "rating", "duration", "bitrate", "format", "quality", "added",
] as const;

export const DEFAULT_PREFS: UiPrefs = {
  theme: "dark",
  accent: "#2ee6b8",
  density: "normal",
  motion: "full",
  navCollapsed: false,
  sideMode: "open",
  sideWidth: 360,
  columns: ["art", "title", "artist", "genre", "year", "bpm", "key", "energy", "rating", "duration", "quality"],
  keyNotation: "camelot",
  homeTiles: ["library", "scan", "analysis", "review", "health", "quality", "crates", "worker", "privacy"],
};

export function normalise(p: Partial<UiPrefs> | null | undefined): UiPrefs {
  const out = { ...DEFAULT_PREFS, ...(p ?? {}) } as UiPrefs;
  if (!/^#[0-9a-f]{6}$/i.test(out.accent)) out.accent = DEFAULT_PREFS.accent;
  out.sideWidth = Math.min(900, Math.max(280, Number(out.sideWidth) || DEFAULT_PREFS.sideWidth));
  if (!["open", "hidden", "full"].includes(out.sideMode)) out.sideMode = "open";
  if (!Array.isArray(out.columns) || out.columns.length === 0) out.columns = DEFAULT_PREFS.columns;
  out.columns = out.columns.filter((c) => (ALL_COLUMNS as readonly string[]).includes(c));
  if (!out.columns.includes("title")) out.columns.unshift("title");
  return out;
}

/** Readable text colour on an accent (WCAG luminance check). */
export function inkFor(hex: string): string {
  const n = parseInt(hex.slice(1), 16);
  const ch = [(n >> 16) & 255, (n >> 8) & 255, n & 255].map((c) => {
    const s = c / 255;
    return s <= 0.03928 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4;
  });
  const L = 0.2126 * ch[0] + 0.7152 * ch[1] + 0.0722 * ch[2];
  return L > 0.35 ? "#0b0d10" : "#ffffff";
}

export function applyPrefs(p: UiPrefs) {
  const root = document.documentElement;
  const dark = p.theme === "system" ? window.matchMedia?.("(prefers-color-scheme: dark)").matches !== false : p.theme === "dark";
  root.dataset.theme = dark ? "dark" : "light";
  root.dataset.density = p.density;
  root.dataset.motion = p.motion;
  root.style.setProperty("--accent", p.accent);
  root.style.setProperty("--accent-ink", inkFor(p.accent));
  try {
    localStorage.setItem("djn.prefs", JSON.stringify(p));
  } catch {
    /* storage unavailable: prefs still apply for this session */
  }
}

export function cachedPrefs(): UiPrefs {
  try {
    return normalise(JSON.parse(localStorage.getItem("djn.prefs") ?? "null"));
  } catch {
    return DEFAULT_PREFS;
  }
}
