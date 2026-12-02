// Smart-crate rule editor: include rules (all/any), exclusions, ranges.
import { Plus, X } from "lucide-react";
import type { FieldInfo, RuleNode, RuleSet } from "../lib/types";
import { ENUM_VALUES, OPS, describe } from "../lib/rules";

type Cond = Extract<RuleNode, { kind: "condition" }>;
const defaultOp = (f: FieldInfo) => OPS[f.type][0].id;

function ConditionRow({ c, fields, onChange, onRemove, label }: { c: Cond; fields: FieldInfo[]; onChange: (c: Cond) => void; onRemove: () => void; label: string }) {
  const f = fields.find((x) => x.id === c.field) ?? fields[0];
  const ops = OPS[f.type];
  const op = ops.find((o) => o.id === c.op) ?? ops[0];
  const v = c.value;
  const pair = (Array.isArray(v) ? v : [v ?? "", ""]) as unknown[];
  return (
    <div className="rule">
      <select className="input" aria-label={`${label} field`} value={f.id} onChange={(e) => {
        const nf = fields.find((x) => x.id === e.target.value)!;
        onChange({ kind: "condition", field: nf.id, op: defaultOp(nf), value: "" });
      }}>
        {fields.map((x) => <option key={x.id} value={x.id}>{x.label}</option>)}
      </select>
      <select className="input" aria-label={`${label} operator`} value={op.id} onChange={(e) => {
        const no = ops.find((o) => o.id === e.target.value)!;
        onChange({ ...c, op: no.id, value: no.arity === 2 ? pair : no.arity === 1 ? (Array.isArray(v) ? v[0] : v) : null });
      }}>
        {ops.map((o) => <option key={o.id} value={o.id}>{o.label}</option>)}
      </select>
      {op.arity === 0 ? <span /> : op.arity === 2 ? (
        <span className="row" style={{ gap: 6 }}>
          <input className="input" style={{ width: 80 }} inputMode="decimal" aria-label={`${label} minimum`} placeholder="min" value={String(pair[0] ?? "")} onChange={(e) => onChange({ ...c, value: [e.target.value, pair[1] ?? ""] })} />
          <span className="faint">to</span>
          <input className="input" style={{ width: 80 }} inputMode="decimal" aria-label={`${label} maximum`} placeholder="max" value={String(pair[1] ?? "")} onChange={(e) => onChange({ ...c, value: [pair[0] ?? "", e.target.value] })} />
        </span>
      ) : ENUM_VALUES[f.id] ? (
        <select className="input" aria-label={`${label} value`} value={String(v ?? "")} onChange={(e) => onChange({ ...c, value: e.target.value })}>
          <option value="">Choose…</option>
          {ENUM_VALUES[f.id].map((x) => <option key={x.value} value={x.value}>{x.label}</option>)}
        </select>
      ) : (
        <input className="input" aria-label={`${label} value`} inputMode={f.type === "number" ? "decimal" : undefined} value={String(v ?? "")} onChange={(e) => onChange({ ...c, value: e.target.value })} />
      )}
      <button type="button" className="btn ghost icon" onClick={onRemove} aria-label={`Remove ${label}`}><X size={14} /></button>
    </div>
  );
}

function Section({ title, nodes, fields, onChange, kind }: { title: React.ReactNode; nodes: RuleNode[]; fields: FieldInfo[]; onChange: (n: RuleNode[]) => void; kind: "Include" | "Exclude" }) {
  return (
    <div className="rules">
      <div className="row" style={{ gap: 8 }}>{title}</div>
      {nodes.map((n, i) => n.kind === "condition" ? (
        <ConditionRow key={i} label={`${kind} rule ${i + 1}`} c={n} fields={fields}
          onChange={(c) => onChange(nodes.map((x, j) => (j === i ? c : x)))} onRemove={() => onChange(nodes.filter((_, j) => j !== i))} />
      ) : (
        <div className="rule" key={i}>
          <span className="muted" style={{ gridColumn: "1 / 4" }}>{describe(n, fields)}</span>
          <button type="button" className="btn ghost icon" aria-label="Remove group" onClick={() => onChange(nodes.filter((_, j) => j !== i))}><X size={14} /></button>
        </div>
      ))}
      <div><button type="button" className="btn small" onClick={() => onChange([...nodes, { kind: "condition", field: fields[0].id, op: defaultOp(fields[0]), value: "" }])}><Plus size={13} />Add {kind === "Exclude" ? "exclusion" : "rule"}</button></div>
    </div>
  );
}

export function RuleBuilder({ value, onChange, fields }: { value: RuleSet; onChange: (r: RuleSet) => void; fields: FieldInfo[] }) {
  if (!fields.length) return <p className="muted">Loading fields…</p>;
  return (
    <div className="rules" style={{ gap: 18 }}>
      <Section kind="Include" fields={fields} nodes={value.rules} onChange={(rules) => onChange({ ...value, rules })}
        title={<>Match <select className="input" aria-label="Match all or any" value={value.match} onChange={(e) => onChange({ ...value, match: e.target.value as RuleSet["match"] })}><option value="all">all of</option><option value="any">any of</option></select> these rules</>} />
      <Section kind="Exclude" title="Leave out tracks that match any of" fields={fields} nodes={value.exclude ?? []} onChange={(exclude) => onChange({ ...value, exclude })} />
      <p className="faint" style={{ fontSize: 12.5 }}>Unknown values never match. A track without an energy value is not included by “Energy between 6 and 8”.</p>
    </div>
  );
}
