// Rule filters (2.x rules_ui.dart): the rule builder, the "More filters"
// dialog, and the quick Format / Quality options.
import { useEffect, useState } from "react";
import { CircleMinus, Plus, X } from "lucide-react";
import { api } from "../lib/api";
import { ENUM_VALUES, OPS, cond, emptyRuleSet, cleanRuleSet as cleanWith } from "../lib/rules";
import type { FieldInfo, RuleNode, RuleSet } from "../lib/types";
import { Btn, Dialog, IconBtn, PlainSelect, Segmented, TextField, openDialog } from "./kit";

let fieldCache: FieldInfo[] = [];
let loading: Promise<FieldInfo[]> | null = null;
export function loadFields(): Promise<FieldInfo[]> {
  if (fieldCache.length) return Promise.resolve(fieldCache);
  loading ??= api.ruleFields().then((f) => (fieldCache = f));
  return loading;
}
export function useFields(): FieldInfo[] {
  const [f, setF] = useState(fieldCache);
  useEffect(() => {
    if (!fieldCache.length) loadFields().then(setF, () => undefined);
  }, []);
  return f;
}

const MEDIA = [
  { value: "audio", label: "Audio" },
  { value: "video", label: "Video" },
];
const enumOf = (field: string) => (field === "media" ? MEDIA : ENUM_VALUES[field]);

const num = (v: unknown) => (typeof v === "number" && Number.isInteger(v) ? String(v) : String(v));

export function describeRule(node: RuleNode, fields: FieldInfo[] = fieldCache): string {
  if (node.kind === "group") return `(${node.rules.map((r) => describeRule(r, fields)).join(node.match === "all" ? " and " : " or ")})`;
  const f = fields.find((x) => x.id === node.field);
  const label = f?.label ?? node.field;
  const op = f ? OPS[f.type].find((o) => o.id === node.op) : undefined;
  if (!op || op.arity === 0) return `${label} ${op?.label ?? node.op}`;
  const v = node.value;
  if (op.arity === 2 && Array.isArray(v) && v.length === 2) return `${label} ${num(v[0])}–${num(v[1])}`;
  const e = enumOf(node.field)?.find((x) => x.value === v);
  return `${label} ${op.label} ${e?.label ?? num(v)}`;
}

export function countRules(rs: RuleSet | null | undefined): number {
  return rs ? rs.rules.length + (rs.exclude?.length ?? 0) : 0;
}

export function cleanRuleSet(rs: RuleSet | null | undefined): RuleSet | null {
  return cleanWith(rs, fieldCache.length ? fieldCache : []);
}

export interface QuickOption {
  label: string;
  node: RuleNode;
}

export const formatOptions: QuickOption[] = [
  ...["MP3", "FLAC", "WAV", "AIFF", "M4A (AAC)", "M4A (ALAC)", "Ogg Vorbis", "Opus"].map((f) => ({ label: f, node: cond("format", "equals", f) })),
  { label: "All video", node: cond("media", "equals", "video") },
  { label: "Audio only", node: cond("media", "equals", "audio") },
  ...["MP4", "MOV", "MKV", "WebM", "AVI"].map((f) => ({ label: `${f} video`, node: cond("format", "equals", f) })),
];

export const qualityOptions: QuickOption[] = [
  { label: "Low bitrate", node: cond("quality", "equals", "low_bitrate") },
  { label: "Lossy", node: cond("quality", "equals", "lossy") },
  { label: "Lossless", node: cond("quality", "equals", "lossless") },
  { label: "Unknown", node: cond("quality", "equals", "unknown") },
  { label: "Video (HD 720p+)", node: { kind: "group", match: "all", rules: [cond("media", "equals", "video"), cond("video_height", "gte", 720)] } },
  { label: "Video (below 720p)", node: { kind: "group", match: "all", rules: [cond("media", "equals", "video"), cond("video_height", "lt", 720)] } },
];

type Cond = { kind: "condition"; field: string; op: string; value?: unknown };

/** Edits a rule set: match all/any, conditions and exclusions. */
export function RuleBuilder(props: { initial: RuleSet; onChange: (v: RuleSet) => void }) {
  const fields = useFields();
  const [match, setMatch] = useState(props.initial.match ?? "all");
  const [rules, setRules] = useState<RuleNode[]>(() => props.initial.rules.map((n) => ({ ...n })));
  const [exclude, setExclude] = useState<RuleNode[]>(() => (props.initial.exclude ?? []).map((n) => ({ ...n })));
  const emit = (m = match, r = rules, x = exclude) => props.onChange({ match: m, rules: r, exclude: x } as RuleSet);

  const row = (list: RuleNode[], setList: (v: RuleNode[]) => void, isExcl: boolean, i: number) => {
    const n = list[i];
    const update = (next: RuleNode | null) => {
      const copy = [...list];
      if (next) copy[i] = next;
      else copy.splice(i, 1);
      setList(copy);
      if (isExcl) emit(match, rules, copy);
      else emit(match, copy, exclude);
    };
    if (n.kind === "group") {
      return (
        <div key={i} className="tile dense flush">
          <div className="body on-text">{describeRule(n, fields)}</div>
          <IconBtn icon={X} tip="Remove" onClick={() => update(null)} />
        </div>
      );
    }
    const c = n as Cond;
    const f = fields.find((x) => x.id === c.field) ?? fields[0];
    if (!f) return null;
    const ops = OPS[f.type];
    const op = ops.find((o) => o.id === c.op) ?? ops[0];
    const valueBox = (idx: number) => {
      const cur = op.arity === 2 ? (Array.isArray(c.value) && c.value.length === 2 ? c.value[idx] : null) : c.value;
      const ev = enumOf(f.id);
      if (ev && op.arity === 1) {
        return (
          <PlainSelect<string | null>
            value={ev.some((e) => e.value === cur) ? (cur as string) : null}
            placeholder="choose"
            options={ev.map((e) => ({ value: e.value, label: e.label }))}
            onChange={(v) => update({ ...c, value: v })}
          />
        );
      }
      return (
        <TextField
          dense
          width={op.arity === 2 ? 80 : 180}
          value={cur == null ? "" : String(cur)}
          onChange={(v) => {
            if (op.arity === 2) {
              const pair: unknown[] = Array.isArray(c.value) && c.value.length === 2 ? [...c.value] : ["", ""];
              pair[idx] = v;
              update({ ...c, value: pair });
            } else update({ ...c, value: v });
          }}
        />
      );
    };
    return (
      <div key={i} className="wrap gap8" style={{ padding: "4px 0" }}>
        <PlainSelect
          value={f.id}
          options={fields.map((x) => ({ value: x.id, label: x.label }))}
          onChange={(v) => {
            const nf = fields.find((x) => x.id === v)!;
            update({ kind: "condition", field: v, op: OPS[nf.type][0].id, value: null } as RuleNode);
          }}
        />
        <PlainSelect value={op.id} options={ops.map((o) => ({ value: o.id, label: o.label }))} onChange={(v) => update({ ...c, op: v, value: null } as RuleNode)} />
        {op.arity >= 1 ? valueBox(0) : null}
        {op.arity === 2 ? (
          <>
            <span className="on-text">and</span>
            {valueBox(1)}
          </>
        ) : null}
        <IconBtn icon={X} tip="Remove" onClick={() => update(null)} />
      </div>
    );
  };

  return (
    <div className="on-text">
      <div className="row gap8">
        <span>Match</span>
        <Segmented
          value={match}
          options={[
            { value: "all", label: "all" },
            { value: "any", label: "any" },
          ]}
          onChange={(m) => {
            setMatch(m);
            emit(m);
          }}
        />
        <span>of these</span>
      </div>
      <div style={{ height: 8 }} />
      {rules.map((_, i) => row(rules, setRules, false, i))}
      <Btn
        kind="text"
        icon={Plus}
        onClick={() => {
          const r = [...rules, cond("genre", "contains", "")];
          setRules(r);
          emit(match, r);
        }}
      >
        Add condition
      </Btn>
      <div style={{ height: 8 }} />
      <div className="faint">Leave out tracks where…</div>
      {exclude.map((_, i) => row(exclude, setExclude, true, i))}
      <Btn
        kind="text"
        icon={CircleMinus}
        onClick={() => {
          const x = [...exclude, cond("version", "contains", "")];
          setExclude(x);
          emit(match, rules, x);
        }}
      >
        Add exclusion
      </Btn>
    </div>
  );
}

/** Opens the rule builder in a dialog; resolves with the cleaned rule set. */
export async function editRules(initial: RuleSet | null, title = "More filters"): Promise<RuleSet | null> {
  await loadFields().catch(() => undefined);
  let draft: RuleSet = initial ?? emptyRuleSet();
  const ok = await openDialog<boolean>((close) => (
    <Dialog
      title={title}
      width={728}
      actions={
        <>
          <Btn kind="text" onClick={() => close(false)}>Cancel</Btn>
          <Btn kind="filled" onClick={() => close(true)}>Apply</Btn>
        </>
      }
    >
      <div style={{ width: 680 }}>
        <RuleBuilder initial={draft} onChange={(v) => (draft = v)} />
      </div>
    </Dialog>
  ));
  return ok ? cleanRuleSet(draft) ?? emptyRuleSet() : null;
}
