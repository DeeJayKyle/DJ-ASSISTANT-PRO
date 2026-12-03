// Crates → Serato crates (2.x serato_crates_screen.dart): the crates saved in
// Serato DJ, detected from the _Serato_ folder, and changed in place: rename,
// move under another crate, sort, merge, remove missing or single tracks,
// delete. Each change is refused while Serato is open and backed up first.
import { useEffect, useLayoutEffect, useRef, useState } from "react";
import { ChevronDown, ChevronRight, CircleAlert, Disc3, Download, FolderInput, FolderOpen, GitMerge, Music, Pencil, Plus, RefreshCw, ArrowDownUp, Trash2, Unlink, X } from "lucide-react";
import { call, pickFolder } from "../../lib/api";
import { UNKNOWN, bpm as fmtBpm, keyName, plural } from "../../lib/format";
import { guard, setSetting, useVersion } from "../../lib/state";
import { Btn, EmptyState, HintText, IconBtn, PageFrame, Panel, Select, askText, confirm, pick } from "../kit";

interface SCrate {
  name: string;
  label: string;
  depth: number;
  count: number;
  children: number;
}
interface STrack {
  path: string;
  abs: string;
  exists: boolean;
  facts: { id: number; artist: string | null; title: string | null; bpm: number | null; key: string | null; genre: string | null; year: number | null } | null;
}

const SORTS: [string, string][] = [
  ["artist", "Artist"],
  ["title", "Title"],
  ["bpm", "BPM"],
  ["key", "Key (Camelot)"],
  ["genre", "Genre"],
  ["year", "Year"],
  ["energy", "Energy"],
];

const parentOf = (name: string) => {
  const i = name.lastIndexOf("%%");
  return i < 0 ? null : name.slice(0, i);
};
const leaf = (name: string) => name.split("%%").pop() ?? name;
const base = (path: string) => (path.split(/[\\/]/).pop() ?? path).replace(/\.[^.]+$/, "");

export function SeratoCratesScreen() {
  const v = useVersion();
  const [dirs, setDirs] = useState<string[] | null>(null);
  const [dir, setDir] = useState<string | null>(null);
  const [all, setAll] = useState<SCrate[]>([]);
  const [error, setError] = useState<string | null>(null);
  const [open, setOpen] = useState<string | null>(null);
  const [collapsed, setCollapsed] = useState<Set<string>>(new Set());
  const [again, setAgain] = useState(0);
  const ref = useRef<HTMLDivElement>(null);
  const [narrow, setNarrow] = useState(false);
  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    const ro = new ResizeObserver(() => setNarrow(el.clientWidth < 760));
    ro.observe(el);
    return () => ro.disconnect();
  }, [dirs]);

  useEffect(() => {
    call<{ using: string[] }>("serato_dirs_v2").then((d) => setDirs(d.using), () => setDirs([]));
  }, [v, again]);
  const lib = dirs == null ? null : dir != null && dirs.includes(dir) ? dir : dirs[0] ?? null;
  useEffect(() => {
    if (!lib) return;
    call<{ crates: SCrate[] }>("serato_crates", { dir: lib }).then(
      (r) => {
        setAll(r.crates);
        setError(null);
      },
      (e) => {
        setAll([]);
        setError(String((e as Error).message ?? e));
      },
    );
  }, [lib, v, again]);

  const change = async (done: string, cmd: string, args: Record<string, unknown>) => {
    const r = await guard(() => call(cmd, { dir: lib, ...args }), { done, bump: true });
    return r !== undefined;
  };

  const chooseFolder = async () => {
    const d = await pickFolder("Use this _Serato_ folder");
    if (!d) return;
    await setSetting("serato_dir", d);
    setDir(d);
    setOpen(null);
  };

  if (dirs != null && lib == null) {
    return (
      <PageFrame title="Serato crates">
        <Panel>
          <EmptyState
            icon={Disc3}
            title="No _Serato_ folder found"
            message="Serato keeps its crates in a _Serato_ folder in your Music folder or at the top of an external drive."
            action={<Btn kind="filled" icon={FolderOpen} onClick={() => void chooseFolder()}>Choose the _Serato_ folder…</Btn>}
          />
        </Panel>
      </PageFrame>
    );
  }

  const cur = all.find((c) => c.name === open) ?? all[0] ?? null;
  const hidden = (c: SCrate) => {
    const parts = c.name.split("%%");
    for (let i = 1; i < parts.length; i++) if (collapsed.has(parts.slice(0, i).join("%%"))) return true;
    return false;
  };
  const subsOf = (c: SCrate) => all.filter((x) => x.name.startsWith(`${c.name}%%`)).length;

  const rename = async (c: SCrate) => {
    const n = await askText({ title: "Rename crate", label: "Name", initial: c.label, ok: "Rename" });
    if (n == null || !n.trim()) return;
    const p = parentOf(c.name);
    const to = p == null ? n.trim() : `${p}%%${n.trim()}`;
    if (await change(`Renamed to “${n.trim()}”.`, "serato_rename", { name: c.name, label: n.trim() })) setOpen(to);
  };
  const move = async (c: SCrate) => {
    const TOP = "\u0000top";
    const p = await pick<string>(`Move “${c.label}” to…`, [
      { value: TOP, label: "Top level" },
      ...all.filter((x) => x.name !== c.name && !x.name.startsWith(`${c.name}%%`) && x.name !== parentOf(c.name)).map((x) => ({ value: x.name, label: x.label, indent: 14 * x.depth })),
    ]);
    if (p == null) return;
    const parent = p === TOP ? null : p;
    if (await change(`Moved “${c.label}”.`, "serato_move", { name: c.name, parent })) setOpen(parent == null ? c.label : `${parent}%%${c.label}`);
  };
  const sort = async (c: SCrate) => {
    const opts: { value: [string, boolean]; label: string }[] = [];
    for (const [k, l] of SORTS) {
      opts.push({ value: [k, false], label: l });
      if (k === "bpm" || k === "energy" || k === "year") opts.push({ value: [k, true], label: `${l} (high to low)` });
    }
    const p = await pick<[string, boolean]>(`Sort “${c.label}” by…`, opts);
    if (!p) return;
    const label = SORTS.find((s) => s[0] === p[0])![1].toLowerCase();
    await change(`Sorted by ${label}. Serato shows this order when the crate is sorted by #.`, "serato_sort", { name: c.name, by: p[0], descending: p[1] });
  };
  const merge = async (c: SCrate) => {
    const p = await pick<string>(
      `Merge “${c.label}” into…`,
      all.filter((x) => x.name !== c.name).map((x) => ({ value: x.name, label: x.label, indent: 14 * x.depth })),
    );
    if (p == null) return;
    const remove = await confirm({
      title: `Delete “${c.label}” after merging?`,
      message: `Its tracks are added to “${leaf(p)}” either way. Choose Delete to remove “${c.label}” afterwards, or Cancel to keep both.`,
      ok: "Delete",
    });
    if (await change(`Merged into “${leaf(p)}”.`, "serato_merge", { names: [c.name], into: p, remove_sources: remove })) setOpen(p);
  };
  const del = async (c: SCrate) => {
    const subs = subsOf(c);
    const ok = await confirm({
      title: `Delete “${c.label}” from Serato?`,
      message: `The crate file${subs > 0 ? ` and its ${subs} sub-crate(s)` : ""} are deleted from your _Serato_ folder. Your music files are not touched.`,
      ok: "Delete",
      danger: true,
    });
    if (!ok) return;
    if (await change(`Deleted “${c.label}”.`, "serato_delete", { name: c.name })) setOpen(null);
  };
  const newCrate = async () => {
    const n = await askText({ title: "New Serato crate", label: "Name (use %% to place it under another crate)", ok: "Create" });
    if (n == null || !n.trim()) return;
    await change(`Created “${n.trim()}”.`, "serato_new_crate", { name: n.trim(), parent: null });
  };

  const header = (
    <Panel>
      <div className="wrap" style={{ gap: "8px 12px" }}>
        {dirs && dirs.length > 1 ? (
          <div style={{ width: 320 }}>
            <Select
              label="_Serato_ folder"
              value={lib}
              options={dirs.map((d) => ({ value: d as string | null, label: d }))}
              onChange={(d) => {
                setDir(d);
                setOpen(null);
              }}
            />
          </div>
        ) : (
          <span className="muted">{lib}</span>
        )}
        <Btn kind="text" icon={FolderOpen} onClick={() => void chooseFolder()}>Other folder…</Btn>
        <Btn kind="filled" icon={Plus} onClick={() => void newCrate()}>New crate</Btn>
        <Btn icon={RefreshCw} onClick={() => setAgain(again + 1)}>Detect again</Btn>
        <Btn icon={Download} onClick={all.length === 0 ? undefined : () => void guard(() => call("serato_copy_to_smart", { dir: lib }), { done: "Copied to Smart crates, where rules can reshape them.", bump: true })}>
          Copy to Smart crates
        </Btn>
      </div>
    </Panel>
  );

  const list = (
    <Panel title={plural(all.length, "crate")}>
      {all.length === 0 ? (
        <HintText>{error ?? "Serato has no crates here yet."}</HintText>
      ) : (
        all
          .filter((c) => !hidden(c))
          .map((c) => {
            const hasKids = all.some((x) => parentOf(x.name) === c.name);
            return (
              <div key={c.name} className={`tile dense click${c.name === cur?.name ? " selected" : ""}`} style={{ paddingLeft: 14 * c.depth, minHeight: 36 }} onClick={() => setOpen(c.name)}>
                <span className="lead" style={{ minWidth: 24 }}>
                  {hasKids ? (
                    <IconBtn
                      compact
                      size={18}
                      icon={collapsed.has(c.name) ? ChevronRight : ChevronDown}
                      onClick={() => {
                        const n = new Set(collapsed);
                        if (n.has(c.name)) n.delete(c.name);
                        else n.add(c.name);
                        setCollapsed(n);
                      }}
                    />
                  ) : (
                    <Disc3 size={18} />
                  )}
                </span>
                <div className="body ellipsis">{c.label}</div>
                <span className="small faint">{c.count}</span>
              </div>
            );
          })
      )}
    </Panel>
  );

  const detail =
    cur == null || lib == null ? (
      <Panel>
        <HintText>Choose a crate to see and change it.</HintText>
      </Panel>
    ) : (
      <CrateDetail
        key={`${lib}|${cur.name}`}
        dir={lib}
        crate={cur}
        subs={subsOf(cur)}
        version={v}
        onRename={() => void rename(cur)}
        onMove={() => void move(cur)}
        onSort={() => void sort(cur)}
        onMerge={() => void merge(cur)}
        onDelete={() => void del(cur)}
        onRemoveMissing={() => void change("Removed missing tracks.", "serato_remove_missing", { name: cur.name })}
        onRemoveTrack={(p) => void change(`Removed from “${cur.label}”. The file is untouched.`, "serato_remove_tracks", { name: cur.name, paths: [p] })}
      />
    );

  return (
    <PageFrame title="Serato crates" subtitle="The crates saved in Serato DJ. Changes are made in your _Serato_ folder directly, so close Serato first.">
      <div ref={ref}>
        {header}
        <div style={{ height: 12 }} />
        {narrow ? (
          <div className="stack12">
            {list}
            {detail}
          </div>
        ) : (
          <div className="row" style={{ alignItems: "flex-start", gap: 12 }}>
            <div style={{ width: 300, flex: "none" }}>{list}</div>
            <div className="grow">{detail}</div>
          </div>
        )}
      </div>
    </PageFrame>
  );
}

function CrateDetail(props: {
  dir: string;
  crate: SCrate;
  subs: number;
  version: number;
  onRename: () => void;
  onMove: () => void;
  onSort: () => void;
  onMerge: () => void;
  onDelete: () => void;
  onRemoveMissing: () => void;
  onRemoveTrack: (path: string) => void;
}) {
  const { crate } = props;
  const [rows, setRows] = useState<STrack[]>([]);
  useEffect(() => {
    call<STrack[]>("serato_crate_tracks", { dir: props.dir, name: crate.name }).then(setRows, () => setRows([]));
  }, [props.dir, crate.name, crate.count, props.version]);
  const missing = rows.filter((r) => !r.exists).length;
  return (
    <Panel
      title={crate.name.split("%%").join(" › ")}
      subtitle={`${plural(rows.length, "track")}${props.subs > 0 ? ` · ${plural(props.subs, "sub-crate")}` : ""}${missing === 0 ? "" : ` · ${missing} missing`}`}
    >
      <div className="wrap gap8">
        <Btn icon={Pencil} onClick={props.onRename}>Rename</Btn>
        <Btn icon={FolderInput} onClick={props.onMove}>Move</Btn>
        <Btn icon={ArrowDownUp} onClick={rows.length < 2 ? undefined : props.onSort}>Sort</Btn>
        <Btn icon={GitMerge} onClick={props.onMerge}>Merge</Btn>
        {missing > 0 ? <Btn icon={Unlink} onClick={props.onRemoveMissing}>{`Remove ${missing} missing`}</Btn> : null}
        <Btn kind="text" danger icon={Trash2} onClick={props.onDelete}>Delete</Btn>
      </div>
      <div style={{ height: 12 }} />
      {rows.length === 0 ? (
        <HintText>No tracks in this crate.</HintText>
      ) : (
        rows.map((x, i) => {
          const r = x.facts;
          const sub = !x.exists
            ? `File not found: ${x.path}`
            : r == null
              ? "Not in your DJ Assistant library yet"
              : [r.bpm != null ? `${fmtBpm(r.bpm)} BPM` : null, r.key != null ? keyName(r.key) : null, r.genre, r.year != null ? String(r.year) : null].filter(Boolean).join(" · ");
          return (
            <div key={`${x.path}${i}`} className="tile flush dense">
              <span className="lead" style={{ color: x.exists ? "var(--faint)" : "var(--warn)" }}>{x.exists ? <Music size={18} /> : <CircleAlert size={18} />}</span>
              <div className="body">
                <div className="ellipsis">{r == null ? base(x.path) : `${r.artist ?? UNKNOWN} - ${r.title ?? base(x.path)}`}</div>
                <div className="sub ellipsis">{sub}</div>
              </div>
              <IconBtn icon={X} size={18} tip="Remove from this crate" onClick={() => props.onRemoveTrack(x.path)} />
            </div>
          );
        })
      )}
    </Panel>
  );
}
