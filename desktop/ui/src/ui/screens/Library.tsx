// Metadata & Analysis → Tracks (2.x library_screen.dart): search, quick
// filters, rule filters, the track table with keyboard selection, the bulk
// bar, the right-click menu and the detail pane.
import { useCallback, useEffect, useMemo, useRef, useState, type CSSProperties } from "react";
import { ArrowDown, ArrowUp, Film, Funnel, FolderPlus, Music, Pencil, Plus, ScanSearch, Search, SearchX, Trash2, Package, FilePen } from "lucide-react";
import { api, call, pickFolders } from "../../lib/api";
import { UNKNOWN, bpm as fmtBpm, duration as fmtDuration, keyHint, keyName, plural, STATUS_LABEL, text as fmtText } from "../../lib/format";
import { cond, emptyRuleSet } from "../../lib/rules";
import { getApp, go, guard, setApp, setQuery, toast, useApp, useVersion, type LibraryQuery } from "../../lib/state";
import type { Crate, RuleNode, RuleSet, TrackQuery, TrackRow } from "../../lib/types";
import { Btn, Chip, EmptyState, PageFrame, Pill, TextField, askText, confirm, openMenu, openMenuAt, pick, type MenuItem } from "../kit";
import { cleanRuleSet, countRules, describeRule, editRules, formatOptions, qualityOptions, useFields, type QuickOption } from "../rules";
import { TrackDetailPane } from "./TrackDetail";
import { showWriteDialog } from "./WriteDialog";
import { showCrateDialog } from "./SmartCrates";

interface Col {
  id: string;
  label: string;
  width: number;
  sort?: string;
  flex?: number;
  minTable?: number;
}

const COLS: Col[] = [
  { id: "title", label: "Title", width: 170, sort: "title", flex: 16 },
  { id: "artist", label: "Artist", width: 120, sort: "artist", flex: 12 },
  { id: "genre", label: "Genre", width: 90, sort: "genre", flex: 8, minTable: 1050 },
  { id: "year", label: "Year", width: 52, sort: "year", minTable: 640 },
  { id: "bpm", label: "BPM", width: 70, sort: "bpm", minTable: 720 },
  { id: "key", label: "Key", width: 60, sort: "key", minTable: 780 },
  { id: "energy", label: "Energy", width: 70, sort: "energy", minTable: 560 },
  { id: "rating", label: "Rating", width: 74, sort: "rating", minTable: 1180 },
  { id: "time", label: "Time", width: 54, sort: "duration", minTable: 980 },
  { id: "format", label: "Format", width: 90, sort: "format", minTable: 880 },
  { id: "bitrate", label: "Bitrate", width: 104, sort: "bitrate" },
];

const PAGE = 200;
const ROW = 34;

/** The crates a track can be added to (not folders, not this one). */
export function addableCrates(crates: Crate[], except?: number | null): Crate[] {
  const folders = getApp().settings?.folder_crates ?? [];
  return crates.filter((c) => !folders.includes(c.id) && c.id !== except);
}

/** Runs Analyse on these tracks straight away and opens the page. */
export async function startOnlineAnalysis(ids: number[]) {
  if (!ids.length) return;
  setApp({ analyseTarget: { label: `${plural(ids.length, "selected track")} from the Library`, ids } });
  await guard(() => call("analyse_start", { scope: "ids", ids }), { done: `Analysing ${plural(ids.length, "track")}…` });
  go("analyse");
}

/** Picks music folders and adds them as library folders, then scans. */
export async function addMusicFolders() {
  const dirs = await pickFolders();
  if (!dirs?.length) return;
  let added = 0;
  for (const d of dirs) {
    try {
      await api.addRoot(d);
      added++;
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e), true);
    }
  }
  if (added > 0) {
    await guard(() => api.startScan(), { done: `Added ${plural(added, "folder")}. Read-only scan started.`, bump: true });
  }
}

/** Asks before removing songs from the library. True when something went. */
export async function showRemoveDialog(ids: number[]): Promise<boolean> {
  if (!ids.length) return false;
  const ok = await confirm({
    title: `Remove ${plural(ids.length, "song")} from the library?`,
    message: "Crates, ratings and analysis for these songs are removed. The files stay on disk and scans skip them. Bring them back from Settings → Library.",
    ok: "Remove",
    danger: true,
  });
  if (!ok) return false;
  const r = await guard(() => call<{ removed: number }>("remove_from_library", { ids }), { bump: true });
  if (r) toast(`Removed ${plural(r.removed, "song")} from the library. The files are untouched.`);
  return r != null;
}

/** An energy meter (1–10), editable when onChange is set. */
export function EnergyMeter(props: { value: number | null | undefined; estimate?: boolean; onChange?: (v: number | null) => void; big?: boolean }) {
  const v = props.value ?? 0;
  const lerp = (i: number) => `color-mix(in srgb, var(--warn) ${i * 10}%, var(--accent))`;
  return (
    <span className="meter" data-tip={props.value == null ? "Not rated" : `${props.value}/10${props.estimate ? " (estimate)" : ""}`}>
      {Array.from({ length: 10 }, (_, k) => k + 1).map((i) => (
        <span
          key={i}
          onClick={props.onChange ? () => props.onChange!(props.value === i ? null : i) : undefined}
          style={{
            width: props.big ? 14 : 4,
            height: props.big ? 18 : 12,
            cursor: props.onChange ? "pointer" : undefined,
            background: i <= v ? lerp(i) : undefined,
            opacity: i <= v && props.estimate ? 0.55 : 1,
          }}
        />
      ))}
    </span>
  );
}

export function Stars(props: { value: number | null | undefined; onChange?: (v: number | null) => void }) {
  const size = props.onChange ? 20 : 13;
  return (
    <span className="stars">
      {[1, 2, 3, 4, 5].map((i) => (
        <svg
          key={i}
          width={size}
          height={size}
          viewBox="0 0 24 24"
          style={{ cursor: props.onChange ? "pointer" : undefined }}
          onClick={props.onChange ? () => props.onChange!(props.value === i ? null : i) : undefined}
        >
          <path d="M12 3.6l2.6 5.3 5.8.8-4.2 4.1 1 5.8L12 16.9l-5.2 2.7 1-5.8L3.6 9.7l5.8-.8z" fill={(props.value ?? 0) >= i ? "var(--warn)" : "var(--line)"} strokeLinejoin="round" stroke={(props.value ?? 0) >= i ? "var(--warn)" : "var(--line)"} strokeWidth="1.6" />
        </svg>
      ))}
    </span>
  );
}

function Src({ x }: { x: string | null }) {
  if (x === "analysis") return <span className="est" data-tip="Estimated by local analysis">est</span>;
  if (x === "you") return <span className="est you" data-tip="Your catalogue value">you</span>;
  return null;
}

export function LibraryScreen(props: { crateId?: number; rootId?: number }) {
  const scoped = props.crateId != null || props.rootId != null;
  const v = useVersion();
  const globalQ = useApp((s) => s.query);
  const notation = useApp((s) => s.settings?.key_notation ?? "camelot");
  const stats = useApp((s) => s.stats);
  const accounts = useApp((s) => s.accounts);
  const [sub, setSub] = useState<LibraryQuery>({ text: "", filters: null, sort: null, desc: false });
  const q = scoped ? sub : globalQ;
  const setQ = (n: LibraryQuery) => (scoped ? setSub(n) : setQuery(n));
  const [quick, setQuick] = useState<Record<string, QuickOption | null>>({});
  const [crates, setCrates] = useState<Crate[]>([]);
  const [roots, setRoots] = useState<{ id: number; path: string; label: string | null; status: string }[]>([]);
  const [total, setTotal] = useState<number | null>(null);
  const [error, setError] = useState<string | null>(null);
  const pages = useRef(new Map<number, TrackRow[]>());
  const [, setTick] = useState(0);
  const [selected, setSelected] = useState<Set<number>>(new Set());
  const [focus, setFocus] = useState<number | null>(null);
  const anchor = useRef<number | null>(null);
  const cursor = useRef<number | null>(null);
  const searchRef = useRef<HTMLInputElement>(null);
  const tableRef = useRef<HTMLDivElement>(null);
  const bodyRef = useRef<HTMLDivElement>(null);
  const [scrollTop, setScrollTop] = useState(0);
  const [viewH, setViewH] = useState(600);
  const [tableW, setTableW] = useState(1200);
  useFields();

  useEffect(() => {
    api.listCrates().then(setCrates, () => undefined);
    if (props.rootId != null) api.listRoots().then(setRoots, () => undefined);
  }, [v, props.rootId]);

  const eff = useMemo((): RuleSet | null => {
    const qn = Object.values(quick).filter((o): o is QuickOption => !!o).map((o) => o.node);
    const f = q.filters ?? emptyRuleSet();
    const rules = f.rules ?? [];
    const combined: RuleSet = {
      match: "all",
      rules: [...qn, ...(f.match === "any" && rules.length ? [{ kind: "group", match: "any", rules } as RuleNode] : rules)],
      exclude: f.exclude ?? [],
    };
    return cleanRuleSet(combined);
  }, [quick, q.filters]);

  const query = useCallback(
    (offset: number, limit: number): TrackQuery => ({
      text: q.text.trim() || null,
      filters: eff,
      crate_id: props.crateId ?? null,
      root_id: props.rootId ?? null,
      sort: q.sort,
      desc: q.desc,
      offset,
      limit,
    }),
    [q.text, q.sort, q.desc, eff, props.crateId, props.rootId],
  );

  // first page whenever the view, text, filters or sort change
  useEffect(() => {
    let dead = false;
    pages.current = new Map();
    api.search(query(0, PAGE)).then(
      (r) => {
        if (dead) return;
        pages.current.set(0, r.rows);
        setTotal(r.total);
        setError(null);
        setTick((n) => n + 1);
      },
      (e) => {
        if (dead) return;
        setError(e instanceof Error ? e.message : String(e));
        setTotal(0);
      },
    );
    return () => {
      dead = true;
    };
  }, [query, v]);

  const loading = useRef(new Set<number>());
  const rowAt = (i: number): TrackRow | null => {
    const p = Math.floor(i / PAGE);
    const rows = pages.current.get(p);
    if (!rows) {
      if (!loading.current.has(p)) {
        loading.current.add(p);
        api.search(query(p * PAGE, PAGE)).then(
          (r) => {
            pages.current.set(p, r.rows);
            loading.current.delete(p);
            setTick((n) => n + 1);
          },
          () => loading.current.delete(p),
        );
      }
      return null;
    }
    return i % PAGE < rows.length ? rows[i % PAGE] : null;
  };

  useEffect(() => {
    const el = bodyRef.current;
    const t = tableRef.current;
    if (!el || !t) return;
    const ro = new ResizeObserver(() => {
      setViewH(el.clientHeight);
      setTableW(t.clientWidth);
    });
    ro.observe(el);
    ro.observe(t);
    return () => ro.disconnect();
  });

  const allIds = () => call<number[]>("search_ids", { query: query(0, 0) });
  const selectAll = async () => {
    const ids = await allIds();
    setSelected((s) => new Set([...s, ...ids]));
  };
  const invert = async () => {
    const ids = await allIds();
    setSelected((s) => new Set(ids.filter((id) => !s.has(id))));
  };
  const remove = async (ids: number[]) => {
    if (!ids.length) return;
    if (await showRemoveDialog(ids)) {
      setSelected((s) => new Set([...s].filter((x) => !ids.includes(x))));
      if (focus != null && ids.includes(focus)) setFocus(null);
    }
  };

  const keepInView = (to: number) => {
    const el = bodyRef.current;
    if (!el) return;
    const top = to * ROW;
    if (top < el.scrollTop) el.scrollTop = top;
    else if (top + ROW > el.scrollTop + el.clientHeight) el.scrollTop = top + ROW - el.clientHeight;
  };

  const moveTo = (i: number, extend = false) => {
    const n = total ?? 0;
    if (n === 0) return;
    const to = Math.max(0, Math.min(n - 1, i));
    const r = rowAt(to);
    if (!r) return;
    if (extend && anchor.current != null) {
      const a = Math.max(0, Math.min(n - 1, anchor.current));
      const next = new Set<number>();
      for (let k = Math.min(a, to); k <= Math.max(a, to); k++) {
        const x = rowAt(k);
        if (x) next.add(x.id);
      }
      setSelected(next);
      cursor.current = to;
    } else {
      setSelected(new Set([r.id]));
      anchor.current = to;
      cursor.current = to;
    }
    keepInView(to);
  };

  const onKey = (e: React.KeyboardEvent) => {
    const at = cursor.current ?? anchor.current ?? -1;
    const pageRows = Math.max(1, Math.min(100, Math.floor((bodyRef.current?.clientHeight ?? 680) / ROW)));
    const ctl = e.ctrlKey || e.metaKey;
    const k = e.key;
    const run = (f: () => void) => {
      e.preventDefault();
      f();
    };
    if (k === "ArrowDown") return run(() => moveTo(at + 1, e.shiftKey));
    if (k === "ArrowUp") return run(() => moveTo(at - 1, e.shiftKey));
    if (k === "PageDown") return run(() => moveTo(at + pageRows));
    if (k === "PageUp") return run(() => moveTo(at - pageRows));
    if (k === "Home" && !e.altKey) return run(() => moveTo(0, e.shiftKey));
    if (k === "End") return run(() => moveTo((total ?? 1) - 1, e.shiftKey));
    if (ctl && (k === "a" || k === "A")) return run(selectAll);
    if (ctl && (k === "i" || k === "I")) return run(invert);
    if (k === "Escape") return run(() => setSelected(new Set()));
    if (k === "Enter") return run(() => selected.size === 1 && setFocus([...selected][0]));
    if (k === "Delete" || (e.metaKey && k === "Backspace")) return run(() => remove([...selected]));
    if (ctl && (k === "f" || k === "F")) return run(() => searchRef.current?.focus());
  };

  // Ctrl+F from anywhere on the page
  useEffect(() => {
    const f = (e: KeyboardEvent) => {
      if ((e.ctrlKey || e.metaKey) && (e.key === "f" || e.key === "F")) {
        e.preventDefault();
        searchRef.current?.focus();
      }
    };
    window.addEventListener("keydown", f);
    return () => window.removeEventListener("keydown", f);
  }, []);

  const crate = props.crateId != null ? crates.find((c) => c.id === props.crateId) : undefined;
  const root = props.rootId != null ? roots.find((r) => r.id === props.rootId) : undefined;

  const rowMenu = (e: React.MouseEvent, r: TrackRow, i: number) => {
    e.preventDefault();
    let ids = [...selected];
    if (!selected.has(r.id)) {
      setSelected(new Set([r.id]));
      anchor.current = i;
      cursor.current = i;
      ids = [r.id];
    }
    const targets = addableCrates(crates, props.crateId);
    const items: MenuItem[] = [
      ...(ids.length === 1 ? [{ label: "Open details", run: () => setFocus(r.id) }] : []),
      {
        label: `Add ${plural(ids.length, "track")} to a crate…`,
        disabled: !targets.length,
        run: async () => {
          const c = await pick("Add to crate", targets.map((x) => ({ value: x.id, label: x.name })));
          if (c != null) await guard(() => api.crateAdd(c, ids), { done: `Added ${plural(ids.length, "track")} to the crate.`, bump: true });
        },
      },
      { label: "Select all", run: selectAll },
      { label: "Invert selection", run: invert },
      { label: "Write tags to files…", run: () => showWriteDialog(ids) },
      { label: "Analyse online and fix tags", run: () => startOnlineAnalysis(ids) },
      { label: "", divider: true },
      { label: `Remove ${plural(ids.length, "song")} from the library…`, run: () => remove(ids) },
    ];
    openMenu(e.clientX, e.clientY, items);
  };

  if (!scoped && stats && (stats.roots ?? 0) === 0) {
    const name = accounts?.accounts.find((a) => a.id === accounts.current)?.name ?? "DJ";
    return (
      <PageFrame title="Music Library" scroll={false}>
        <EmptyState
          icon={Music}
          title={`Welcome, ${name}`}
          message="Add the folders that hold your music. DJ Assistant reads them to build a searchable catalogue on this computer. It never changes, moves or deletes your files, and never writes to Serato."
          action={<Btn kind="filled" icon={FolderPlus} onClick={addMusicFolders}>Add music folders</Btn>}
        />
      </PageFrame>
    );
  }

  const title = crate?.name ?? root?.label ?? root?.path ?? "Music Library";
  const subtitle = crate
    ? crate.kind === "smart"
      ? `Smart crate · ${crate.rules ? [...crate.rules.rules.map((r) => describeRule(r)), ...(crate.rules.exclude ?? []).map((r) => `not ${describeRule(r)}`)].join(crate.rules.match === "all" ? ", " : " or ") : ""}`
      : "Manual crate — tracks are referenced, never copied or moved."
    : root
      ? `${root.path} · ${root.status === "offline" ? "offline" : "online"}`
      : "Your local DJ music collection for Serato DJ";
  const activeRules = countRules(cleanRuleSet(q.filters)) + Object.values(quick).filter(Boolean).length;
  const filters = q.filters;
  const rules = filters?.rules ?? [];
  const excl = filters?.exclude ?? [];
  const cols = COLS.filter((c) => tableW >= (c.minTable ?? 0));

  const facetButton = (label: string, facet: string) => {
    const active = quick[facet];
    return (
      <Chip
        key={facet}
        label={active ? `${label}: ${active.label}` : label}
        on={!!active}
        onClick={async (e) => {
          const el = e.currentTarget;
          const values = await api.facet(facet).catch(() => [] as [string, number][]);
          openMenuAt(el, [
            ...(active ? [{ label: "Any", run: () => setQuick((x) => ({ ...x, [facet]: null })) }] : []),
            ...values.map(([val, n]) => ({
              label: facet === "decade" ? `${val}s` : val,
              trailing: String(n),
              run: () =>
                setQuick((x) => ({
                  ...x,
                  [facet]: { label: facet === "decade" ? `${val}s` : val, node: facet === "decade" ? cond("decade", "eq", parseInt(val, 10)) : cond(facet, "equals", val) },
                })),
            })),
          ]);
        }}
      />
    );
  };
  const optionsButton = (label: string, k: string, opts: QuickOption[]) => {
    const active = quick[k];
    return (
      <Chip
        key={k}
        label={active ? `${label}: ${active.label}` : label}
        on={!!active}
        onClick={(e) =>
          openMenuAt(e.currentTarget, [
            ...(active ? [{ label: "Any", run: () => setQuick((x) => ({ ...x, [k]: null })) }] : []),
            ...opts.map((o) => ({ label: o.label, run: () => setQuick((x) => ({ ...x, [k]: o })) })),
          ])
        }
      />
    );
  };

  const ids = [...selected];
  const showBulk = selected.size > 1 || (selected.size === 1 && !selected.has(focus ?? -1));
  const first = Math.max(0, Math.floor(scrollTop / ROW) - 5);
  const last = Math.min((total ?? 0) - 1, Math.ceil((scrollTop + viewH) / ROW) + 5);

  const cell = (c: Col, child: React.ReactNode) => (
    <div key={c.id} className="td" style={c.flex ? { flex: `${c.flex} 1 0` } : { width: c.width, flex: "none" }}>
      {child}
    </div>
  );
  const content = (c: Col, r: TrackRow) => {
    const txt = (s: string, color?: string) => <span className="ellipsis" style={color ? { color } : undefined}>{s}</span>;
    switch (c.id) {
      case "title":
        return (
          <>
            {r.media_kind === "video" ? <Film size={15} color="var(--faint)" style={{ flex: "none" }} /> : <Music size={15} color="var(--faint)" style={{ flex: "none" }} />}
            <span style={{ width: 6, flex: "none" }} />
            {txt(r.title ?? r.file_name, r.title == null ? "var(--faint)" : undefined)}
            {r.version ? <span style={{ marginLeft: 6, flex: "none" }}><Pill text={r.version} /></span> : null}
            {r.clean_explicit ? <span style={{ marginLeft: 4, flex: "none" }}><Pill text={r.clean_explicit === "clean" ? "C" : "E"} tip={r.clean_explicit} /></span> : null}
            {r.status !== "ok" ? <span style={{ marginLeft: 4, flex: "none" }}><Pill text={STATUS_LABEL[r.status] ?? r.status} color="var(--warn)" /></span> : null}
          </>
        );
      case "artist":
        return txt(fmtText(r.artist));
      case "genre":
        return txt(fmtText(r.genre), "var(--muted)");
      case "year":
        return txt(fmtText(r.year));
      case "bpm":
        return (
          <>
            {txt(fmtBpm(r.bpm))}
            <Src x={r.bpm_source} />
          </>
        );
      case "key":
        return (
          <span className="row" data-tip={keyHint(r.key) ?? undefined}>
            {txt(keyName(r.key, notation))}
            <Src x={r.key_source} />
          </span>
        );
      case "energy":
        return <EnergyMeter value={r.energy} estimate={r.energy_source === "analysis"} />;
      case "rating":
        return <Stars value={r.rating} />;
      case "time":
        return txt(fmtDuration(r.duration_ms));
      case "format":
        return txt((r.format ?? UNKNOWN).replace("M4A (", "").replace(")", ""));
      case "bitrate":
        if (r.quality === "video") return <Pill text="Video" />;
        if (r.quality === "low_bitrate") return <Pill text={`${r.bitrate_kbps} kbps`} color="var(--warn)" tip="Lossy file under your low-bitrate threshold. Bitrate alone does not prove quality." />;
        if (r.quality === "lossless") return <Pill text="Lossless" color="var(--ok)" />;
        return txt(r.bitrate_kbps == null ? UNKNOWN : `${r.bitrate_kbps} kbps`);
    }
    return null;
  };

  const rowsOut: React.ReactNode[] = [];
  for (let i = first; i <= last; i++) {
    const r = rowAt(i);
    if (!r) continue;
    const sel = selected.has(r.id);
    rowsOut.push(
      <div
        key={r.id}
        className={`tr${sel ? " sel" : i % 2 ? " odd" : ""}`}
        style={{ position: "absolute", top: i * ROW, left: 0, right: 0 }}
        onContextMenu={(e) => rowMenu(e, r, i)}
        onMouseDown={(e) => {
          if (e.button !== 0) return;
          tableRef.current?.focus();
          cursor.current = i;
          if (e.shiftKey && anchor.current != null) {
            e.preventDefault();
            const a = Math.max(0, Math.min((total ?? 1) - 1, anchor.current));
            const next = new Set(selected);
            for (let k = Math.min(a, i); k <= Math.max(a, i); k++) {
              const x = rowAt(k);
              if (x) next.add(x.id);
            }
            setSelected(next);
          } else if (e.ctrlKey || e.metaKey) {
            const next = new Set(selected);
            if (next.has(r.id)) next.delete(r.id);
            else next.add(r.id);
            setSelected(next);
            anchor.current = i;
          } else {
            setSelected(new Set([r.id]));
            anchor.current = i;
            setFocus(r.id);
          }
        }}
        onDoubleClick={() => {
          setFocus(r.id);
          setSelected(new Set([r.id]));
        }}
      >
        {cols.map((c) => cell(c, content(c, r)))}
      </div>,
    );
  }

  return (
    <div style={{ display: "flex", flex: 1, minWidth: 0 }}>
      <PageFrame
        title={title}
        subtitle={subtitle}
        scroll={false}
        actions={crate ? <Btn icon={Pencil} onClick={() => showCrateDialog({ crate })}>Edit crate</Btn> : undefined}
      >
        <TextField
          inputRef={searchRef}
          prefix={Search}
          placeholder="Search your library (title, artist, etc.)"
          value={q.text}
          onChange={(t) => setQ({ ...q, text: t })}
        />
        <div style={{ height: 10 }} />
        <div className="wrap gap8">
          {facetButton("Genre", "genre")}
          {facetButton("Decade", "decade")}
          {optionsButton("Format", "format", formatOptions)}
          {optionsButton("Quality", "quality", qualityOptions)}
          <Btn
            icon={Funnel}
            onClick={async () => {
              const r = await editRules(filters);
              if (r) setQ({ ...q, filters: r });
            }}
          >
            {`More filters${countRules(filters) > 0 ? ` (${countRules(filters)})` : ""}`}
          </Btn>
          {activeRules > 0 ? (
            <Btn
              kind="text"
              onClick={() => {
                setQuick({});
                setQ({ ...q, filters: null });
              }}
            >
              Clear all
            </Btn>
          ) : null}
          {activeRules > 0 && !crate ? (
            <Btn kind="text" icon={Plus} iconSize={16} onClick={() => showCrateDialog({ rules: eff })}>
              Save as smart crate
            </Btn>
          ) : null}
          <span className="faint">{total == null ? "" : plural(total, "track")}</span>
        </div>
        {rules.length || excl.length ? (
          <div className="wrap gap6" style={{ marginTop: 8 }}>
            {rules.map((r, i) => (
              <Chip key={`r${i}`} label={describeRule(r)} onDelete={() => setQ({ ...q, filters: { ...filters!, rules: rules.filter((_, j) => j !== i) } })} />
            ))}
            {excl.map((r, i) => (
              <Chip key={`x${i}`} label={`not ${describeRule(r)}`} onDelete={() => setQ({ ...q, filters: { ...filters!, exclude: excl.filter((_, j) => j !== i) } })} />
            ))}
          </div>
        ) : null}
        {showBulk ? (
          <div style={{ marginTop: 10 }}>
            <BulkBar
              ids={ids}
              crate={crate}
              crates={crates}
              total={total}
              onSelectAll={selectAll}
              onInvert={invert}
              onClear={() => setSelected(new Set())}
              onRemove={() => remove(ids)}
            />
          </div>
        ) : null}
        <div style={{ height: 10 }} />
        <div className="card libtable" ref={tableRef} tabIndex={0} onKeyDown={onKey} style={{ overflow: "hidden" }}>
          <div className="thead">
            {cols.map((c) =>
              cell(
                c,
                <span className="th" onClick={c.sort ? () => setQ({ ...q, sort: c.sort!, desc: q.sort === c.sort ? !q.desc : false }) : undefined}>
                  <span className="ellipsis">{c.label}</span>
                  {q.sort === c.sort ? q.desc ? <ArrowDown size={13} /> : <ArrowUp size={13} /> : null}
                </span>,
              ),
            )}
          </div>
          <div className="tbody" ref={bodyRef} onScroll={(e) => setScrollTop((e.target as HTMLDivElement).scrollTop)}>
            {(total ?? 0) === 0 ? (
              <EmptyState icon={SearchX} title={error ? "Couldn't search" : "No tracks match"} message={error ?? "Unknown values (for example energy you haven't rated yet) never count as a match."} />
            ) : (
              <div style={{ height: (total ?? 0) * ROW, position: "relative" }}>{rowsOut}</div>
            )}
          </div>
        </div>
      </PageFrame>
      {focus != null ? <TrackDetailPane key={focus} id={focus} onClose={() => setFocus(null)} onWrite={(id) => showWriteDialog([id])} /> : null}
    </div>
  );
}

function BulkBar(props: { ids: number[]; crate?: Crate; crates: Crate[]; total: number | null; onSelectAll: () => void; onInvert: () => void; onClear: () => void; onRemove: () => void }) {
  const { ids, crate } = props;
  const act = (f: () => Promise<unknown>, msg: string) => guard(f, { done: msg, bump: true });
  return (
    <div className="card" style={{ padding: "8px 12px" } as CSSProperties}>
      <div className="wrap gap8">
        <span style={{ fontWeight: 700 }}>{plural(ids.length, "track")} selected</span>
        <Btn
          icon={Package}
          iconSize={16}
          onClick={() => {
            const el = document.activeElement as Element;
            openMenuAt(
              el,
              addableCrates(props.crates, crate?.id).map((c) => ({ label: c.name, run: () => act(() => api.crateAdd(c.id, ids), `Added ${plural(ids.length, "track")} to “${c.name}”.`) })),
            );
          }}
        >
          Add to crate
        </Btn>
        <Btn
          onClick={() => {
            const el = document.activeElement as Element;
            openMenuAt(el, [
              ...Array.from({ length: 10 }, (_, k) => 10 - k).map((n) => ({ label: String(n), run: () => act(() => api.updateUserFields(ids, { energy: n }), `Energy set to ${n}.`) })),
              { label: "Clear", run: () => act(() => api.updateUserFields(ids, { energy: null }), "Energy cleared.") },
            ]);
          }}
        >
          Set energy
        </Btn>
        <Btn
          onClick={async () => {
            const tag = await askText({ title: "Add a tag", label: "Tag (e.g. Wedding, Peak time)", ok: "Add" });
            if (tag && tag.trim()) act(() => api.setTags(ids, [tag.trim()]), `Tagged ${plural(ids.length, "track")}.`);
          }}
        >
          Add tag
        </Btn>
        {crate ? (
          <Btn
            onClick={() =>
              act(async () => {
                await api.crateRemove(crate.id, ids);
                props.onClear();
              }, `Removed from “${crate.name}”. Files are untouched.`)
            }
          >
            Remove from crate
          </Btn>
        ) : null}
        <Btn icon={FilePen} onClick={() => showWriteDialog(ids)}>Write tags to files…</Btn>
        <Btn icon={ScanSearch} onClick={() => startOnlineAnalysis(ids)}>Analyse online</Btn>
        <Btn icon={Trash2} onClick={props.onRemove}>Remove…</Btn>
        <Btn kind="text" onClick={props.onSelectAll}>{`Select all ${props.total ?? ""}`}</Btn>
        <Btn kind="text" onClick={props.onInvert}>Invert</Btn>
        <Btn kind="text" onClick={props.onClear}>Clear selection</Btn>
      </div>
    </div>
  );
}
