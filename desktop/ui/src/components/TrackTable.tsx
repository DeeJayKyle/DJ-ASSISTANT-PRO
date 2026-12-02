// Virtualised track table: only visible rows are rendered, and rows are fetched
// from the catalogue a page at a time, so a 100k-track library scrolls smoothly.
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { ArrowDown, ArrowUp, Music2 } from "lucide-react";
import { api, artUrl } from "../lib/api";
import { bpm as fmtBpm, duration, QUALITY_LABEL } from "../lib/format";
import { getState, setState, useStore } from "../lib/store";
import type { TrackQuery, TrackRow } from "../lib/types";
import { ContextMenu, Energy, ErrorState, KeyChip, Stars, type MenuItem } from "./ui";

const PAGE = 200;

interface Col { id: string; label: string; width: string; sort?: string; render: (t: TrackRow) => React.ReactNode }
export const COLUMNS: Record<string, Col> = {
  art: { id: "art", label: "", width: "40px", render: (t) => <Art id={t.id} /> },
  title: { id: "title", label: "Title", width: "minmax(220px, 2.2fr)", sort: "title", render: (t) => <span title={t.path}>{t.title ?? <span className="faint">{t.file_name}</span>}{t.version ? <span className="faint"> · {t.version}</span> : null}</span> },
  artist: { id: "artist", label: "Artist", width: "minmax(160px, 1.5fr)", sort: "artist", render: (t) => t.artist ?? <span className="faint">—</span> },
  album: { id: "album", label: "Album", width: "minmax(140px, 1.2fr)", sort: "album", render: (t) => t.album ?? <span className="faint">—</span> },
  genre: { id: "genre", label: "Genre", width: "minmax(110px, 1fr)", sort: "genre", render: (t) => t.genre ?? <span className="faint">—</span> },
  year: { id: "year", label: "Year", width: "64px", sort: "year", render: (t) => <span className="num">{t.year ?? "—"}</span> },
  bpm: { id: "bpm", label: "BPM", width: "72px", sort: "bpm", render: (t) => <span className="num">{fmtBpm(t.bpm)}{t.bpm_source === "analysis" ? <span className="est" title="Estimated by analysis">est</span> : null}</span> },
  key: { id: "key", label: "Key", width: "76px", sort: "key", render: (t) => <KeyChip k={t.key} est={t.key_source === "analysis"} /> },
  energy: { id: "energy", label: "Energy", width: "84px", sort: "energy", render: (t) => <Energy v={t.energy} /> },
  rating: { id: "rating", label: "Rating", width: "90px", sort: "rating", render: (t) => <Stars v={t.rating} /> },
  duration: { id: "duration", label: "Time", width: "64px", sort: "duration", render: (t) => <span className="num">{duration(t.duration_ms)}</span> },
  bitrate: { id: "bitrate", label: "kbps", width: "64px", sort: "bitrate", render: (t) => <span className="num">{t.bitrate_kbps ?? "—"}</span> },
  format: { id: "format", label: "Format", width: "72px", sort: "format", render: (t) => t.format ?? "—" },
  quality: {
    id: "quality", label: "Quality", width: "104px", render: (t) =>
      t.status !== "ok" ? <span className={`badge ${t.status === "offline" ? "info" : "bad"}`}>{t.status === "offline" ? "Offline" : t.status === "missing" ? "Missing" : "Unreadable"}</span>
        : <span className={`badge ${t.quality === "low_bitrate" ? "warn" : t.quality === "lossless" ? "ok" : ""}`}>{QUALITY_LABEL[t.quality]}</span>,
  },
  added: { id: "added", label: "Added", width: "96px", sort: "added", render: () => null },
};

function Art({ id }: { id: number }) {
  const [ok, setOk] = useState(true);
  return ok ? <img className="art" src={artUrl(id)} alt="" loading="lazy" onError={() => setOk(false)} /> : <span className="art" style={{ display: "grid", placeItems: "center" }}><Music2 size={12} className="faint" /></span>;
}

export interface TrackTableProps {
  query: TrackQuery;
  sort: string | null;
  desc: boolean;
  onSort: (sort: string, desc: boolean) => void;
  onOpen: (id: number) => void;
  menu: (ids: number[]) => MenuItem[];
  onTotal?: (n: number) => void;
  label?: string;
}

export function TrackTable(p: TrackTableProps) {
  const columns = useStore((s) => s.prefs.columns);
  const selection = useStore((s) => s.selection);
  const density = useStore((s) => s.prefs.density);
  const version = useStore((s) => s.version);
  const rowH = density === "compact" ? 28 : density === "comfy" ? 40 : 34;
  const box = useRef<HTMLDivElement>(null);
  const [total, setTotal] = useState<number | null>(null);
  const [pages, setPages] = useState<Map<number, TrackRow[]>>(new Map());
  const loading = useRef(new Set<number>());
  const [view, setView] = useState({ top: 0, height: 600 });
  const [focus, setFocus] = useState(0);
  const anchor = useRef<number | null>(null);
  const [menu, setMenu] = useState<{ x: number; y: number; ids: number[] } | null>(null);
  const [error, setError] = useState<string | null>(null);
  const qkey = JSON.stringify([p.query, p.sort, p.desc, version]);

  const load = useCallback(async (page: number, key: string) => {
    if (loading.current.has(page)) return;
    loading.current.add(page);
    try {
      const r = await api.search({ ...p.query, sort: p.sort, desc: p.desc, offset: page * PAGE, limit: PAGE });
      if (key !== qkeyRef.current) return;
      setTotal(r.total);
      p.onTotal?.(r.total);
      setPages((m) => new Map(m).set(page, r.rows));
      setError(null);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      loading.current.delete(page);
    }
  }, [qkey]); // eslint-disable-line react-hooks/exhaustive-deps
  const qkeyRef = useRef(qkey);
  useEffect(() => {
    qkeyRef.current = qkey;
    loading.current.clear();
    setPages(new Map());
    setTotal(null);
    load(0, qkey);
  }, [qkey]); // eslint-disable-line react-hooks/exhaustive-deps

  useLayoutEffect(() => {
    const el = box.current;
    if (!el) return;
    const onScroll = () => setView({ top: el.scrollTop, height: el.clientHeight });
    onScroll();
    el.addEventListener("scroll", onScroll, { passive: true });
    const ro = new ResizeObserver(onScroll);
    ro.observe(el);
    return () => {
      el.removeEventListener("scroll", onScroll);
      ro.disconnect();
    };
  }, []);

  const first = Math.max(0, Math.floor(view.top / rowH) - 10);
  const last = Math.min((total ?? 0) - 1, Math.ceil((view.top + view.height) / rowH) + 10);
  useEffect(() => {
    if (total == null) return;
    for (let pg = Math.floor(first / PAGE); pg <= Math.floor(Math.max(first, last) / PAGE); pg++) {
      if (!pages.has(pg)) load(pg, qkey);
    }
  }, [first, last, total, pages, load, qkey]);

  const rowAt = (i: number): TrackRow | undefined => pages.get(Math.floor(i / PAGE))?.[i % PAGE];
  const template = useMemo(() => columns.map((c) => COLUMNS[c]?.width ?? "100px").join(" "), [columns]);

  const select = (i: number, e: { ctrlKey: boolean; metaKey: boolean; shiftKey: boolean }) => {
    const t = rowAt(i);
    if (!t) return;
    setFocus(i);
    const cur = getState().selection;
    if (e.shiftKey && anchor.current != null) {
      const [a, b] = [Math.min(anchor.current, i), Math.max(anchor.current, i)];
      const ids: number[] = [];
      for (let k = a; k <= b; k++) {
        const r = rowAt(k);
        if (r) ids.push(r.id);
      }
      setState({ selection: e.ctrlKey || e.metaKey ? Array.from(new Set([...cur, ...ids])) : ids });
    } else if (e.ctrlKey || e.metaKey) {
      anchor.current = i;
      setState({ selection: cur.includes(t.id) ? cur.filter((x) => x !== t.id) : [...cur, t.id] });
    } else {
      anchor.current = i;
      setState({ selection: [t.id] });
    }
  };

  const scrollTo = (i: number) => {
    const el = box.current;
    if (!el) return;
    const y = i * rowH + 32;
    if (y < el.scrollTop + 32) el.scrollTop = y - 32;
    else if (y + rowH > el.scrollTop + el.clientHeight) el.scrollTop = y + rowH - el.clientHeight;
  };

  const onKey = async (e: React.KeyboardEvent) => {
    if (!total) return;
    if (e.key === "ArrowDown" || e.key === "ArrowUp" || e.key === "PageDown" || e.key === "PageUp" || e.key === "Home" || e.key === "End") {
      e.preventDefault();
      const step = e.key.startsWith("Page") ? Math.floor(view.height / rowH) : 1;
      let n = e.key === "Home" ? 0 : e.key === "End" ? total - 1 : focus + (e.key === "ArrowDown" || e.key === "PageDown" ? step : -step);
      n = Math.max(0, Math.min(total - 1, n));
      scrollTo(n);
      select(n, { ctrlKey: false, metaKey: false, shiftKey: e.shiftKey });
    } else if (e.key === "Enter") {
      const t = rowAt(focus);
      if (t) p.onOpen(t.id);
    } else if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "a") {
      e.preventDefault();
      // Select everything that matches, not only the rows on screen.
      const ids: number[] = [];
      for (let off = 0; off < total; off += 5000) {
        const r = await api.search({ ...p.query, sort: p.sort, desc: p.desc, offset: off, limit: 5000 });
        ids.push(...r.rows.map((x) => x.id));
      }
      setState({ selection: ids });
    } else if (e.key === "Escape") {
      setState({ selection: [] });
    } else if (e.key === "ContextMenu" || (e.shiftKey && e.key === "F10")) {
      e.preventDefault();
      const r = box.current?.getBoundingClientRect();
      const ids = getState().selection;
      if (ids.length && r) setMenu({ x: r.left + 80, y: r.top + (focus - first) * rowH + 60, ids });
    }
  };

  if (error && total == null) return <ErrorState error={error} retry={() => load(0, qkey)} />;
  const rows: React.ReactNode[] = [];
  for (let i = first; i <= last; i++) {
    const t = rowAt(i);
    const sel = t ? selection.includes(t.id) : false;
    rows.push(
      <div
        key={t?.id ?? `p${i}`}
        className={`tr ${i === focus ? "focus" : ""} ${t && t.status !== "ok" ? "dim" : ""}`}
        role="row"
        aria-rowindex={i + 2}
        aria-selected={sel}
        style={{ gridTemplateColumns: template, position: "absolute", top: 32 + i * rowH, left: 0, right: 0, height: rowH }}
        onMouseDown={(e) => e.button === 0 && select(i, e)}
        onDoubleClick={() => t && p.onOpen(t.id)}
        onContextMenu={(e) => {
          e.preventDefault();
          if (!t) return;
          let ids = getState().selection;
          if (!ids.includes(t.id)) {
            ids = [t.id];
            setState({ selection: ids });
          }
          setMenu({ x: e.clientX, y: e.clientY, ids });
        }}
      >
        {t ? columns.map((c) => <div key={c} role="gridcell">{COLUMNS[c]?.render(t)}</div>) : <div className="skeleton" style={{ height: 12, margin: "0 10px", gridColumn: "1 / -1" }} />}
      </div>,
    );
  }
  return (
    <div
      className="table"
      ref={box}
      role="grid"
      aria-label={p.label ?? "Tracks"}
      aria-rowcount={(total ?? 0) + 1}
      aria-multiselectable="true"
      tabIndex={0}
      onKeyDown={onKey}
    >
      <div className="thead" role="row" style={{ gridTemplateColumns: template }}>
        {columns.map((c) => {
          const col = COLUMNS[c];
          if (!col) return null;
          const active = col.sort && p.sort === col.sort;
          return (
            <div
              key={c}
              role="columnheader"
              aria-sort={active ? (p.desc ? "descending" : "ascending") : undefined}
              tabIndex={col.sort ? 0 : -1}
              onClick={() => col.sort && p.onSort(col.sort, active ? !p.desc : false)}
              onKeyDown={(e) => e.key === "Enter" && col.sort && p.onSort(col.sort, active ? !p.desc : false)}
            >
              {col.label}
              {active ? (p.desc ? <ArrowDown size={12} /> : <ArrowUp size={12} />) : null}
            </div>
          );
        })}
      </div>
      <div style={{ height: (total ?? 0) * rowH, position: "relative" }} />
      {rows}
      {menu ? <ContextMenu x={menu.x} y={menu.y} items={p.menu(menu.ids)} onClose={() => setMenu(null)} /> : null}
    </div>
  );
}
