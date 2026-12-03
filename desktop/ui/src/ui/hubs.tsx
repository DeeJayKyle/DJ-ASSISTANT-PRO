// The app's places, as 2.x hubs.dart: Home, then three hubs whose pages are
// tabs. Each hub has its own colour for its sidebar entry, tabs and tiles.
import { type CSSProperties } from "react";
import { ChartSpline, Disc3, FolderCog, Heart, History, LayoutDashboard, ListMusic, Network, RefreshCw, Archive, ScanSearch, Settings, type LucideIcon } from "lucide-react";

export interface HubTab {
  id: string;
  label: string;
  icon: LucideIcon;
  /** The page's own fixed title, hidden under the tabs because the tab says it. */
  pageTitle?: string;
  hint: string;
}

export interface Hub {
  id: string;
  label: string;
  icon: LucideIcon;
  hint: string;
  /** CSS variable holding the hub's colour for the current theme. */
  color: string;
  tabs: HubTab[];
}

export const homePage: HubTab = {
  id: "home",
  label: "Home",
  icon: LayoutDashboard,
  hint: "Overview of your library with a link to everything. Ctrl+0",
};
export const homeColor = "var(--home)";

export const hubs: Hub[] = [
  {
    id: "hub:crates",
    label: "Serato Crates",
    icon: Disc3,
    hint: "Your Serato crates: tree, editor, smart crates and templates.",
    color: "var(--hub-crates)",
    tabs: [
      { id: "serato", label: "Crates", icon: Disc3, pageTitle: "Serato crates", hint: "The crates saved in Serato: rename, move, sort, edit and delete them. Serato must be closed while you change them." },
      { id: "templates", label: "Templates", icon: Network, pageTitle: "Crate templates", hint: "Auto-organise: nested crates by genre, decade, energy, BPM, key… sorted harmonically and written into Serato." },
      { id: "crates", label: "Smart crates", icon: FolderCog, pageTitle: "Virtual Crates", hint: "Rule-based smart crates and hand-picked crates, saved into Serato." },
    ],
  },
  {
    id: "hub:metadata",
    label: "Metadata & Analysis",
    icon: ChartSpline,
    hint: "Your tracks, audio analysis and online tag lookup, synced to files and Serato.",
    color: "var(--hub-metadata)",
    tabs: [
      { id: "library", label: "Tracks", icon: ListMusic, pageTitle: "Music Library", hint: "Search, filter, select and edit every track. Ctrl+F searches." },
      { id: "analyse", label: "Analyse", icon: ScanSearch, hint: "One button: BPM and key (Serato first, then this computer), energy, and every online analyser at once. The majority answer is written into your files and Serato." },
      { id: "suggestions", label: "Changes", icon: History, pageTitle: "Suggestions", hint: "Every change the analysers made, with its sources. Undo puts the old value back in the file." },
      { id: "health", label: "Health", icon: Heart, pageTitle: "Library Health", hint: "Tracks missing genre, year, BPM or key, unreadable or missing files." },
      { id: "activity", label: "Sources", icon: RefreshCw, pageTitle: "Scan Activity", hint: "Add music folders and scan them. New songs are tagged automatically." },
    ],
  },
  {
    id: "hub:settings",
    label: "Backups & Settings",
    icon: Settings,
    hint: "Serato backups, app settings, reset and updates.",
    color: "var(--hub-settings)",
    tabs: [
      { id: "settings", label: "Settings", icon: Settings, hint: "Appearance, library, Serato folder, file changes, reset. Ctrl+," },
      { id: "backups", label: "Serato backups", icon: Archive, pageTitle: "Serato backups", hint: "ZIPs of Serato's crates and library, taken before every change. Restore puts one back." },
    ],
  },
];

export const owns = (h: Hub, viewId: string) => h.tabs.some((t) => t.id === viewId);

/** The hub a page belongs to. A crate shows as part of Serato Crates, a
 *  source folder as part of Metadata & Analysis, without the hub's tabs. */
export function hubOf(viewId: string): Hub | undefined {
  if (viewId === "crate") return hubs[0];
  if (viewId === "root") return hubs[1];
  return hubs.find((h) => owns(h, viewId));
}

export function tabOf(viewId: string): HubTab | undefined {
  if (viewId === homePage.id) return homePage;
  return hubs.flatMap((h) => h.tabs).find((t) => t.id === viewId);
}

/** The tab `step` places after `viewId` in its hub, wrapping round. */
export function stepTab(viewId: string, step: number): string | null {
  const h = hubOf(viewId);
  if (!h || !owns(h, viewId)) return null;
  const i = h.tabs.findIndex((t) => t.id === viewId);
  const n = h.tabs.length;
  return h.tabs[(((i + step) % n) + n) % n].id;
}

export function shortcutOf(viewId: string): string | null {
  if (viewId === homePage.id) return "Ctrl+0";
  const i = hubs.findIndex((h) => h.tabs[0].id === viewId);
  return i < 0 ? null : `Ctrl+${i + 1}`;
}

export function repeats(tab: HubTab, title: string): boolean {
  const x = title.toLowerCase();
  return x === tab.label.toLowerCase() || x === tab.pageTitle?.toLowerCase();
}

/** The hub's tabs: one pill per page in the hub's colour, the open one filled. */
export function HubTabs(props: { hub: Hub; current: string; onSelect: (id: string) => void }) {
  const { hub, current, onSelect } = props;
  return (
    <div
      className="hubtabs"
      role="tablist"
      onWheel={(e) => {
        const d = e.deltaY + e.deltaX;
        if (!d) return;
        const next = stepTab(current, d > 0 ? 1 : -1);
        if (next) onSelect(next);
      }}
    >
      {hub.tabs.map((tab, i) => {
        const on = tab.id === current;
        const key = i === 0 ? `${shortcutOf(tab.id)} · ` : "";
        const I = tab.icon;
        return (
          <button
            key={tab.id}
            type="button"
            role="tab"
            aria-selected={on}
            className={`hubtab${on ? " on" : ""}`}
            style={{ "--hue": hub.color } as CSSProperties}
            data-tip={`${tab.hint}\n${key}Ctrl+Tab: next tab · mouse wheel over the tabs`}
            data-tip-wait="350"
            onClick={on ? undefined : () => onSelect(tab.id)}
          >
            <I size={18} />
            {tab.label}
          </button>
        );
      })}
    </div>
  );
}
