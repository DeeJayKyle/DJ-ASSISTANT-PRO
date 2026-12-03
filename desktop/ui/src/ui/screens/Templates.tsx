// Crates → Templates (2.x crate_templates_screen.dart): the auto-reorganiser.
// Pick levels (Genre → Decade → Energy…), see the tree with its track counts,
// then write it to Serato in one go, every crate sorted harmonically.
import { useEffect, useLayoutEffect, useRef, useState } from "react";
import { BookmarkPlus, Disc3, Filter, FolderClosed, FolderOpen, Plus, Upload, X } from "lucide-react";
import { call } from "../../lib/api";
import { plural } from "../../lib/format";
import { guard, toast, useVersion } from "../../lib/state";
import type { RuleSet } from "../../lib/types";
import { Btn, Chip, IconBtn, PageFrame, Panel, Select, SwitchTile, TextField, confirm } from "../kit";
import { editRules } from "../rules";

interface Level {
  field: string;
  step?: number | null;
}
interface Plan {
  root: string;
  levels: Level[];
  rules?: RuleSet | null;
  include_unknown: boolean;
}
interface TreeCrate {
  name: string;
  label: string;
  depth: number;
  count: number;
}

const fmt = (n: number) => n.toLocaleString();

export function TemplatesScreen() {
  const v = useVersion();
  const [fields, setFields] = useState<{ key: string; label: string }[]>([]);
  const [presets, setPresets] = useState<{ name: string; levels: Level[] }[]>([]);
  const [saved, setSaved] = useState<Record<string, Plan>>({});
  const [root, setRoot] = useState("Auto crates");
  const [levels, setLevels] = useState<Level[] | null>(null);
  const [rules, setRules] = useState<RuleSet | null>(null);
  const [includeUnknown, setIncludeUnknown] = useState(true);
  const [replace, setReplace] = useState(true);
  const [open, setOpen] = useState<Set<string>>(new Set());
  const [tree, setTree] = useState<TreeCrate[]>([]);
  const [problem, setProblem] = useState<string | null>(null);
  const ref = useRef<HTMLDivElement>(null);
  const [narrow, setNarrow] = useState(false);
  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    const ro = new ResizeObserver(() => setNarrow(el.clientWidth < 900));
    ro.observe(el);
    return () => ro.disconnect();
  }, []);

  useEffect(() => {
    call<{ key: string; label: string }[]>("tree_fields").then(setFields, () => undefined);
    call<{ name: string; levels: Level[] }[]>("tree_presets").then((p) => {
      setPresets(p);
      setLevels((l) => l ?? (p[0] ? [...p[0].levels] : [{ field: "genre" }]));
    }, () => undefined);
  }, []);
  useEffect(() => {
    call<Record<string, Plan>>("tree_saved").then(setSaved, () => undefined);
  }, [v]);

  const plan: Plan = { root, levels: levels ?? [], rules, include_unknown: includeUnknown };
  const planKey = JSON.stringify(plan);
  useEffect(() => {
    if (!levels) return;
    let live = true;
    call<TreeCrate[]>("tree_build", { plan }).then(
      (t) => {
        if (!live) return;
        setTree(t);
        setProblem(null);
      },
      (e) => {
        if (!live) return;
        setTree([]);
        setProblem(String((e as Error).message ?? e));
      },
    );
    return () => {
      live = false;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [planKey, v]);

  const load = (p: Plan) => {
    setRoot(p.root);
    setLevels([...p.levels]);
    setRules(p.rules ?? null);
    setIncludeUnknown(p.include_unknown);
    setOpen(new Set());
  };

  const write = async () => {
    const dirs = await call<{ using: string[] }>("serato_dirs_v2").catch(() => ({ using: [] as string[] }));
    const dir = dirs.using[0];
    if (!dir) {
      toast("No _Serato_ folder found. Choose it under Settings.", true);
      return;
    }
    const ok = await confirm({
      title: `Write ${plural(tree.length, "crate")} to Serato?`,
      message: `“${tree[0].label}” and the crates under it are written into ${dir}.${replace ? " Crates already under it that this template no longer makes are deleted." : ""} Serato DJ must be closed. A backup is made first.`,
      ok: "Write to Serato",
    });
    if (!ok) return;
    await guard(
      async () => {
        const r = await call<{ written: number; other_drive: number; removed: number }>("tree_write", { plan, replace, dir });
        toast(`Wrote ${plural(r.written, "crate")} to Serato${r.removed > 0 ? `, removed ${r.removed} old one(s)` : ""}${r.other_drive > 0 ? `; ${r.other_drive} track(s) on another drive left out` : ""}.`);
      },
      { bump: true },
    );
  };

  const lv = levels ?? [];
  const levelRow = (i: number) => {
    const l = lv[i];
    const ranged = l.field === "energy" || l.field === "bpm";
    const steps = l.field === "bpm" ? [2, 4, 5, 10, 20] : [1, 2, 3, 5];
    return (
      <div key={i} className="row" style={{ marginBottom: 8 }}>
        <span className="small faint" style={{ width: 28, flex: "none" }}>{i + 1}</span>
        <div className="grow">
          <Select dense value={l.field} options={fields.map((f) => ({ value: f.key, label: f.label }))} onChange={(f) => setLevels(lv.map((x, j) => (j === i ? { field: f } : x)))} />
        </div>
        {ranged ? (
          <div style={{ width: 92, marginLeft: 8 }}>
            <Select<number>
              dense
              label="Range"
              value={l.step ?? (l.field === "bpm" ? 5 : 2)}
              options={steps.map((n) => ({ value: n, label: String(n) }))}
              onChange={(n) => setLevels(lv.map((x, j) => (j === i ? { field: l.field, step: n } : x)))}
            />
          </div>
        ) : null}
        <IconBtn icon={X} size={18} tip="Remove this level" onClick={lv.length < 2 ? undefined : () => setLevels(lv.filter((_, j) => j !== i))} />
      </div>
    );
  };

  const builder = (
    <Panel title="Template" subtitle="Each level splits the crate above it. Tracks are sorted by Camelot key round the wheel, then BPM.">
      <TextField label="Top crate in Serato" value={root} onChange={setRoot} />
      <div style={{ height: 12 }} />
      <div className="wrap gap8">
        {presets.map((p) => (
          <Chip key={p.name} label={p.name} onClick={() => setLevels([...p.levels])} />
        ))}
      </div>
      <div style={{ height: 12 }} />
      {lv.map((_, i) => levelRow(i))}
      <Btn kind="text" icon={Plus} onClick={lv.length >= 5 ? undefined : () => setLevels([...lv, { field: "key" }])}>Add a level</Btn>
      <div className="divider" />
      <div className="tile flush">
        <span className="lead"><Filter size={22} /></span>
        <div className="body">
          <div>{rules == null ? "Every track" : "Only tracks matching your rules"}</div>
          <div className="sub">Genre, energy, BPM, year, mood, event, key, label… with AND / OR groups.</div>
        </div>
        <div className="trail row">
          {rules != null ? <Btn kind="text" onClick={() => setRules(null)}>Clear</Btn> : null}
          <Btn
            kind="text"
            onClick={async () => {
              const r = await editRules(rules, "Which tracks go in");
              if (r != null) setRules(r);
            }}
          >
            {rules == null ? "Add rules…" : "Edit rules…"}
          </Btn>
        </div>
      </div>
      <SwitchTile title="Crates for missing values" subtitle={'On: tracks with no genre (or year, energy…) go into "No genre". Off: they are left out.'} value={includeUnknown} onChange={setIncludeUnknown} />
      <SwitchTile title="Replace the old tree" subtitle="On: crates under the top crate that this template no longer makes are deleted. Off: they stay." value={replace} onChange={setReplace} />
      <div style={{ height: 8 }} />
      <div className="wrap gap8">
        <Btn kind="filled" icon={Upload} onClick={tree.length === 0 ? undefined : () => void write()}>Write to Serato</Btn>
        <Btn icon={BookmarkPlus} onClick={problem != null ? undefined : () => void guard(() => call("tree_save", { plan }), { done: "Template saved.", bump: true })}>Save template</Btn>
      </div>
      {Object.keys(saved).length ? (
        <>
          <div style={{ height: 12 }} />
          <div className="t-label-small">Saved</div>
          <div style={{ height: 4 }} />
          <div className="wrap gap8">
            {Object.entries(saved).map(([k, p]) => (
              <Chip key={k} label={k} onClick={() => load(p)} onDelete={() => void guard(() => call("tree_delete", { root: k }), { bump: true })} />
            ))}
          </div>
        </>
      ) : null}
    </Panel>
  );

  const parent = (name: string) => name.slice(0, Math.max(0, name.lastIndexOf("%%")));
  const visible = tree.filter((c) => c.depth <= 1 || open.has(parent(c.name)));
  const preview = (
    <Panel
      title="Preview"
      subtitle={problem ?? (tree.length === 0 ? "No tracks match." : `${plural(tree.length, "crate")}, ${plural(tree[0].count, "track")}. Nothing is written until you press Write to Serato.`)}
    >
      {visible.map((c) => {
        const hasKids = tree.some((x) => x.name.startsWith(`${c.name}%%`));
        const I = hasKids ? (open.has(c.name) || c.depth === 0 ? FolderOpen : FolderClosed) : Disc3;
        return (
          <div
            key={c.name}
            className="row click"
            style={{ paddingLeft: c.depth * 18, paddingTop: 6, paddingBottom: 6, cursor: "pointer" }}
            onClick={() => {
              const n = new Set(open);
              if (n.has(c.name)) {
                for (const x of [...n]) if (x === c.name || x.startsWith(`${c.name}%%`)) n.delete(x);
              } else n.add(c.name);
              setOpen(n);
            }}
          >
            <I size={18} color={c.depth === 0 ? "var(--accent)" : "var(--muted)"} />
            <span style={{ width: 8 }} />
            <span className="grow ellipsis">{c.label}</span>
            <span className="small faint">{fmt(c.count)}</span>
          </div>
        );
      })}
    </Panel>
  );

  return (
    <PageFrame title="Crate templates" subtitle="Sort the whole library into nested Serato crates by genre, decade, energy, BPM, key, mood, event or label.">
      <div ref={ref}>
        {narrow ? (
          <div className="stack12">
            {builder}
            {preview}
          </div>
        ) : (
          <div className="row" style={{ alignItems: "flex-start", gap: 12 }}>
            <div style={{ flex: 5, minWidth: 0 }}>{builder}</div>
            <div style={{ flex: 4, minWidth: 0 }}>{preview}</div>
          </div>
        )}
      </div>
    </PageFrame>
  );
}
