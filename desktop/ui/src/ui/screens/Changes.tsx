// Analysis → Changes (2.x SuggestionsScreen): every change the analysers
// made, with every source's vote, undoable one by one or in batches; and the
// few findings that wait for a decision.
import { useEffect, useState } from "react";
import { Pencil, Undo2, WandSparkles, X } from "lucide-react";
import { api, call } from "../../lib/api";
import { plural } from "../../lib/format";
import { guard, toast, useApp, useVersion, userLimit } from "../../lib/state";
import type { Suggestion } from "../../lib/types";
import { Btn, Checkbox, EmptyState, IconBtn, PageFrame, Pill, PlainSelect, Segmented, Slider, askText } from "../kit";

type Status = "accepted" | "pending" | "rejected";
const fmt = (n: number) => n.toLocaleString();

export function ChangesScreen() {
  const v = useVersion();
  useApp((s) => s.pending);
  const [status, setStatus] = useState<Status>("accepted");
  const [field, setField] = useState<string | null>(null);
  const [source, setSource] = useState<string | null>(null);
  const [min, setMin] = useState(0.85);
  const [selected, setSelected] = useState<Set<number>>(new Set());
  const [all, setAll] = useState<Suggestion[]>([]);
  const [counts, setCounts] = useState<Record<string, number>>({});
  const [by, setBy] = useState<Record<string, string>>({});

  useEffect(() => {
    let live = true;
    (async () => {
      const [list, c] = await Promise.all([api.suggestions(status), api.suggestionCounts()]);
      const lim = userLimit("suggestions_shown");
      const shown = lim == null ? list : list.slice(0, lim);
      if (!live) return;
      setAll(shown);
      setCounts(c);
      if (status === "accepted" && shown.length) {
        const b = await call<Record<string, string>>("suggestions_decided_by", { ids: shown.map((x) => x.id) }).catch(() => ({}));
        if (live) setBy(b);
      } else setBy({});
    })().catch(() => undefined);
    return () => {
      live = false;
    };
  }, [status, v]);

  const list = all.filter((x) => (field == null || x.field === field) && (source == null || x.source === source));
  const fields = [...new Set(all.map((x) => x.field))].sort();
  const sources = [...new Set(all.map((x) => x.source))].sort();
  const sel = new Set([...selected].filter((id) => list.some((x) => x.id === id)));
  const allSelected = list.length > 0 && sel.size === list.length;

  const show = (s: Status) => {
    setStatus(s);
    setSelected(new Set());
  };

  const batch = async (what: string, action: string) => {
    const r = await guard(() => call<{ ok: number; failed: number }>("suggestions_many", { action, ids: [...sel] }), { bump: true });
    if (!r) return;
    setSelected(new Set());
    toast(`${what} ${plural(r.ok, "suggestion")}${r.failed === 0 ? "" : `; ${plural(r.failed, "was", "were")} left as they are (changed since, or not valid)`}.`, r.ok === 0 && r.failed > 0);
  };

  const toggle = (id: number) => {
    const n = new Set(sel);
    if (n.has(id)) n.delete(id);
    else n.add(id);
    setSelected(n);
  };

  return (
    <PageFrame title="Changes" subtitle="Every change the analysers made to your tracks, with the sources that agreed. Undo puts the old value back, in the files too.">
      <div className="wrap gap8">
        <Segmented<Status>
          value={status}
          options={(
            [
              ["accepted", "Applied"],
              ["pending", "Waiting"],
              ["rejected", "Not applied"],
            ] as [Status, string][]
          ).map(([k, label]) => ({ value: k, label: `${label} (${fmt(counts[k] ?? 0)})` }))}
          onChange={show}
        />
        <Filter label="Field" value={field} options={fields} onChange={setField} />
        <Filter label="Source" value={source} options={sources} onChange={setSource} />
      </div>
      <div style={{ height: 10 }} />
      {list.length ? (
        <div className="wrap gap8">
          <Checkbox value={allSelected ? true : sel.size === 0 ? false : null} onChange={() => setSelected(allSelected ? new Set() : new Set(list.map((x) => x.id)))} label="Select all shown" />
          <span className="muted">{sel.size === 0 ? `Select all ${fmt(list.length)} shown` : `${fmt(sel.size)} of ${fmt(list.length)} selected`}</span>
          {status === "pending" ? (
            <>
              <Btn kind="filled" onClick={sel.size ? () => void batch("Approved", "accept") : undefined}>Approve selected</Btn>
              <Btn onClick={sel.size ? () => void batch("Rejected", "reject") : undefined}>Reject selected</Btn>
              <Btn kind="text" onClick={() => setSelected(new Set(list.filter((x) => (x.confidence ?? 0) >= min).map((x) => x.id)))}>{`Select ≥ ${Math.round(min * 100)}%`}</Btn>
              <Slider value={min} min={0.5} max={1} step={0.05} width={140} onChange={setMin} label={`${Math.round(min * 100)}%`} />
            </>
          ) : null}
          {status === "accepted" ? <Btn icon={Undo2} onClick={sel.size ? () => void batch("Undid", "undo") : undefined}>Undo selected</Btn> : null}
          {status === "rejected" ? <Btn onClick={sel.size ? () => void batch("Moved back", "back") : undefined}>Back to review</Btn> : null}
        </div>
      ) : null}
      <div style={{ height: 6 }} />
      {list.length === 0 ? (
        <EmptyState icon={WandSparkles} title={status === "pending" ? "Nothing waiting" : "No changes yet"} message="Press Analyse to look your tracks up online. Every change it makes is listed here." />
      ) : null}
      {list.map((x) => {
        const who = by[String(x.id)];
        return (
          <div key={x.id} className="card" style={{ marginBottom: 6 }}>
            <div className="tile">
              <span className="lead">
                <Checkbox value={sel.has(x.id)} onChange={() => toggle(x.id)} label={`Select ${x.field} for ${x.track}`} />
              </span>
              <div className="body">
                <div className="ellipsis">{x.track}</div>
                <div className="sub">
                  <div className="ellipsis">
                    <b>{`${x.field}: `}</b>
                    <span className="faint">{x.current_value ?? "(empty)"}</span>
                    {"  →  "}
                    {x.suggested_value}
                  </div>
                  <div className="small faint">{`${x.source} · ${Math.round((x.confidence ?? 0) * 100)}% confident${x.evidence ? ` · ${x.evidence}` : ""}`}</div>
                </div>
              </div>
              <div className="trail row gap4">
                {status === "pending" ? (
                  <>
                    <IconBtn
                      icon={Pencil}
                      tip="Edit and accept"
                      onClick={async () => {
                        const val = await askText({ title: "Accept with a change", label: x.field, initial: x.suggested_value, ok: "Accept" });
                        if (val != null) await guard(() => call("suggestion_accept_v2", { id: x.id, value: val }), { bump: true });
                      }}
                    />
                    <Btn kind="tonal" onClick={() => void guard(() => call("suggestion_accept_v2", { id: x.id, value: null }), { bump: true })}>Accept</Btn>
                    <IconBtn icon={X} tip="Reject" onClick={() => void guard(() => api.rejectSuggestion(x.id), { bump: true })} />
                  </>
                ) : status === "accepted" ? (
                  <>
                    <Pill
                      text={who === "auto" ? "automatic" : who === "you" ? "by you" : "earlier"}
                      color={who === "auto" ? "var(--warn)" : undefined}
                      tip={who == null ? "Accepted before DJ Assistant kept the previous value; edit the track to change it." : undefined}
                    />
                    <Btn kind="text" onClick={who == null ? undefined : () => void guard(() => call("suggestion_undo", { id: x.id }), { done: "Restored the previous value.", bump: true })}>Undo</Btn>
                  </>
                ) : (
                  <Btn kind="text" onClick={() => void guard(() => call("suggestion_back", { id: x.id }), { bump: true })}>Back to review</Btn>
                )}
              </div>
            </div>
          </div>
        );
      })}
    </PageFrame>
  );
}

function Filter(props: { label: string; value: string | null; options: string[]; onChange: (v: string | null) => void }) {
  return (
    <PlainSelect<string | null>
      value={props.value != null && props.options.includes(props.value) ? props.value : null}
      options={[{ value: null, label: `${props.label}: all` }, ...props.options.map((o) => ({ value: o as string | null, label: `${props.label}: ${o}` }))]}
      onChange={props.onChange}
    />
  );
}
