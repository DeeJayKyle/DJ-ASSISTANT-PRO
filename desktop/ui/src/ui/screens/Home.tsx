// Home: a colourful bento grid (2.x home_screen.dart). Every tile, number
// and line on it is a link; right-click a tile for its links as a menu.
import { useEffect, useLayoutEffect, useRef, useState, type CSSProperties } from "react";
import { ArchiveIcon, ArrowUpRight, Disc3, Heart, ListMusic, Network, ScanSearch, SquareArrowOutUpRight, type LucideIcon } from "lucide-react";
import { call } from "../../lib/api";
import { bytes, dateTime, longDuration, plural } from "../../lib/format";
import { go, onlineOn, useApp, useVersion } from "../../lib/state";
import { DjLink, PageFrame, openMenu } from "../kit";
import { hubOf, hubs, tabOf } from "../hubs";

interface BentoLink {
  label: string;
  go: () => void;
  hint?: string;
  icon?: LucideIcon;
  color?: string;
}

interface Tile {
  span?: number;
  color: string;
  icon: LucideIcon;
  title: string;
  hint: string;
  onOpen: () => void;
  value?: string;
  caption?: string;
  progress?: number;
  links?: BentoLink[];
}

interface Summary {
  checked: number;
  serato_dir: string | null;
  serato_crates: number;
  backups: number;
  latest_backup: number | null;
  serato_queued: number;
  templates: string[];
}

const fmt = (n: number) => n.toLocaleString();

export function HomeScreen() {
  const v = useVersion();
  const stats = useApp((s) => s.stats);
  const online = useApp((s) => onlineOn(s).length);
  const [sum, setSum] = useState<Summary | null>(null);
  useEffect(() => {
    call<Summary>("home_summary").then(setSum, () => undefined);
  }, [v]);

  const page = (id: string, label?: string): BentoLink => {
    const tab = tabOf(id)!;
    return { label: label ?? tab.label, go: () => go(id), hint: tab.hint, icon: tab.icon, color: hubOf(id)?.color };
  };
  const cr = hubs[0], ana = hubs[1], settingsHub = hubs[2];
  const tracks = stats?.tracks ?? 0;
  const checked = sum?.checked ?? 0;
  const problems = (stats?.errors ?? 0) + (stats?.missing ?? 0);
  const pct = tracks === 0 ? 0 : Math.max(0, Math.min(1, checked / tracks));
  const waiting = sum?.serato_queued ?? 0;
  const templates = sum?.templates ?? [];
  const tiles: Tile[] = [
    {
      span: 2,
      color: cr.color,
      icon: Disc3,
      title: "Serato crates",
      hint: tabOf("serato")!.hint,
      onOpen: () => go("serato"),
      value: fmt(sum?.serato_crates ?? 0),
      caption: !sum?.serato_dir ? "No _Serato_ folder found yet. Choose it in Settings." : `crates in ${sum.serato_dir}`,
      links: [page("templates", "Auto-organise with a template"), page("crates", "Smart crates")],
    },
    {
      span: 2,
      color: ana.color,
      icon: ListMusic,
      title: "Library",
      hint: tabOf("library")!.hint,
      onOpen: () => go("library"),
      value: fmt(tracks),
      caption: tracks === 0 ? "No tracks yet. Add a music folder to start." : `${longDuration(stats?.total_duration_ms ?? 0)} of music · ${bytes(stats?.total_bytes)} · ${plural(stats?.roots ?? 0, "folder")}`,
      links: [(stats?.roots ?? 0) === 0 ? page("activity", "Add a music folder") : page("activity", "Scan for new music")],
    },
    {
      color: ana.color,
      icon: ScanSearch,
      title: "Analysis",
      hint: tabOf("analyse")!.hint,
      onOpen: () => go("analyse"),
      value: `${Math.round(pct * 100)}%`,
      caption: `${fmt(checked)} of ${fmt(tracks)} checked online · ${online === 0 ? "no analysers on" : `${plural(online, "analyser")} on`}`,
      progress: pct,
      links: [page("suggestions", "Changes")],
    },
    {
      color: problems > 0 ? "var(--warn)" : "var(--ok)",
      icon: Heart,
      title: "Health",
      hint: tabOf("health")!.hint,
      onOpen: () => go("health"),
      value: fmt(problems),
      caption: problems === 0 ? "No problems found." : `${stats?.missing ?? 0} missing · ${stats?.errors ?? 0} unreadable`,
    },
    {
      color: cr.color,
      icon: Network,
      title: "Templates",
      hint: tabOf("templates")!.hint,
      onOpen: () => go("templates"),
      value: fmt(templates.length),
      caption: templates.length === 0 ? "Genre → Decade → Energy and more, written into Serato." : templates.slice(0, 3).join(" · "),
    },
    {
      color: settingsHub.color,
      icon: ArchiveIcon,
      title: "Serato backups",
      hint: tabOf("backups")!.hint,
      onOpen: () => go("backups"),
      value: fmt(sum?.backups ?? 0),
      caption: sum?.latest_backup == null ? "Made automatically before every change to Serato." : `latest ${dateTime(sum.latest_backup)}${waiting > 0 ? ` · ${plural(waiting, "track")} wait for Serato to close` : ""}`,
    },
  ];
  return (
    <PageFrame title="Home">
      <BentoGrid tiles={tiles} />
    </PageFrame>
  );
}

/** Rows of 4, 2 or 1 columns by width; the last tile of a short row fills it. */
function BentoGrid({ tiles }: { tiles: Tile[] }) {
  const ref = useRef<HTMLDivElement>(null);
  const [w, setW] = useState(1200);
  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    const ro = new ResizeObserver(() => setW(el.clientWidth));
    ro.observe(el);
    return () => ro.disconnect();
  }, []);
  const cols = w >= 1000 ? 4 : w >= 560 ? 2 : 1;
  const rows: [Tile, number][][] = [];
  let row: [Tile, number][] = [];
  let used = 0;
  for (const x of tiles) {
    const span = Math.max(1, Math.min(x.span ?? 1, cols));
    if (used + span > cols) {
      rows.push(row);
      row = [];
      used = 0;
    }
    row.push([x, span]);
    used += span;
  }
  if (row.length) rows.push(row);
  return (
    <div className="bento" ref={ref}>
      {rows.map((r, i) => (
        <div className="brow" key={i}>
          {r.map(([tile, span], j) => {
            const flex = j === r.length - 1 ? cols - r.slice(0, -1).reduce((a, b) => a + b[1], 0) : span;
            return (
              <div key={tile.title} style={{ flex: `${flex} 1 0`, minWidth: 0, display: "flex" }}>
                <BentoTile t={tile} />
              </div>
            );
          })}
        </div>
      ))}
    </div>
  );
}

function BentoTile({ t }: { t: Tile }) {
  const I = t.icon;
  const menu = (e: React.MouseEvent) => {
    e.preventDefault();
    const items = [{ label: `Open ${t.title}`, go: t.onOpen, icon: SquareArrowOutUpRight as LucideIcon }, ...(t.links ?? [])];
    openMenu(e.clientX, e.clientY, items.map((l) => ({ label: l.label, icon: l.icon ?? ArrowUpRight, run: l.go })));
  };
  return (
    <div
      className="tilecard"
      style={{ "--c": t.color, flex: 1 } as CSSProperties}
      role="button"
      tabIndex={0}
      onClick={t.onOpen}
      onKeyDown={(e) => (e.key === "Enter" || e.key === " ") && t.onOpen()}
      onContextMenu={menu}
      data-tip={`${t.hint}\nClick to open · right-click for links`}
      data-tip-wait="600"
    >
      <div className="stripe" />
      <div className="row">
        <span className="ico"><I size={22} /></span>
        <span className="ttl ellipsis">{t.title}</span>
        <ArrowUpRight size={18} className="go" />
      </div>
      {t.value != null ? <div className="val">{t.value}</div> : null}
      {t.caption != null ? <div className="cap">{t.caption}</div> : null}
      {t.progress != null ? (
        <div className="bar">
          <div style={{ width: `${t.progress * 100}%` }} />
        </div>
      ) : null}
      {t.links?.length ? (
        <div className="links">
          {t.links.map((l) => (
            <DjLink key={l.label} label={l.label} hint={l.hint} icon={l.icon} color={l.color ?? t.color} onClick={l.go} />
          ))}
        </div>
      ) : null}
    </div>
  );
}
