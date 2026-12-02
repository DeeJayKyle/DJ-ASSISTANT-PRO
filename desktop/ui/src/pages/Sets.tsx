// Set prep: plan a set from an energy curve, with the reason for every pick,
// alternatives you can swap in, and a transition check. Your picks win.
import { useState } from "react";
import { ListOrdered, Lock, Save, Sparkles, Trash2 } from "lucide-react";
import { api } from "../lib/api";
import { bpm as fmtBpm, duration, plural } from "../lib/format";
import { bump, fail, go, toast, useStore } from "../lib/store";
import type { SetParams, SetPlan } from "../lib/types";
import { Btn, Empty, KeyChip, Loading, Notice, useAsync } from "../components/ui";

const CURVES: [string, string][] = [["warmup", "Warm-up"], ["peak", "Build to peak"], ["wave", "Waves"], ["flat", "Steady"], ["cooldown", "Cool-down"]];

export function SetsPage() {
  const version = useStore((s) => s.version);
  const saved = useAsync(() => api.listSets(), [version]);
  const crates = useAsync(() => api.listCrates(), [version]);
  const genres = useAsync(() => api.facet("genre"), []);
  const [p, setP] = useState<SetParams>({ duration_min: 60, genres: [], must_play: [], exclude: [], exclude_tags: [], clean_only: false, curve: "peak", harmonic: true, crate_id: null });
  const [plan, setPlan] = useState<SetPlan | null>(null);
  const [name, setName] = useState("New set");
  const [id, setId] = useState<number | null>(null);
  const [busy, setBusy] = useState(false);

  const build = () => { setBusy(true); api.planSet(p).then((r) => setPlan(r), fail).finally(() => setBusy(false)); };
  const swap = (i: number, alt: number) => {
    if (!plan) return;
    const slot = plan.slots[i], a = slot.alternatives[alt];
    const slots = plan.slots.map((s, j) => j !== i ? s : { ...s, track_id: a.track_id, track: a.track, energy: a.energy, bpm: a.bpm, key: a.key, reasons: ["You chose this instead.", ...a.reasons], alternatives: [{ track_id: s.track_id, track: s.track, energy: s.energy, bpm: s.bpm, key: s.key, score: 0, reasons: ["Original pick"] }, ...s.alternatives.filter((_, k) => k !== alt)] });
    setPlan({ ...plan, slots });
    api.reviewSet(slots.map((s) => s.track_id)).then((rev) => setPlan((pl) => pl && { ...pl, slots: pl.slots.map((s, j) => ({ ...s, transition: j === 0 ? [] : rev.find((r) => r.to === s.track_id)?.notes ?? s.transition })) }), () => undefined);
  };

  return (
    <div className="page">
      <div className="page-head">
        <div className="grow"><h1>Set prep</h1><div className="sub">A starting point, not an autopilot: every pick shows why it was chosen, and you can lock in, swap or remove anything.</div></div>
      </div>
      <div className="grid two" style={{ alignItems: "start", gridTemplateColumns: "minmax(280px, 340px) 1fr" }}>
        <section className="card">
          <label className="col">Length (minutes)<input className="input" inputMode="numeric" aria-label="Set length in minutes" value={p.duration_min} onChange={(e) => setP({ ...p, duration_min: Math.max(5, Number(e.target.value) || 60) })} /></label>
          <label className="col" style={{ marginTop: 8 }}>Energy shape<select className="input" aria-label="Energy shape" value={p.curve} onChange={(e) => setP({ ...p, curve: e.target.value })}>{CURVES.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select></label>
          <label className="col" style={{ marginTop: 8 }}>From crate<select className="input" aria-label="From crate" value={p.crate_id ?? ""} onChange={(e) => setP({ ...p, crate_id: e.target.value ? Number(e.target.value) : null })}><option value="">Whole library</option>{(crates.data ?? []).map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
          <div className="row" style={{ marginTop: 8, gap: 6 }}>
            <label className="col grow">BPM from<input className="input" inputMode="decimal" aria-label="BPM from" value={p.bpm_min ?? ""} onChange={(e) => setP({ ...p, bpm_min: e.target.value ? Number(e.target.value) : null })} /></label>
            <label className="col grow">to<input className="input" inputMode="decimal" aria-label="BPM to" value={p.bpm_max ?? ""} onChange={(e) => setP({ ...p, bpm_max: e.target.value ? Number(e.target.value) : null })} /></label>
          </div>
          <div style={{ marginTop: 8 }}>Genres
            <div className="row wrap" style={{ gap: 4, maxHeight: 120, overflow: "auto", marginTop: 4 }}>{(genres.data ?? []).slice(0, 40).map(([g]) => <button key={g} className="chip" aria-pressed={p.genres.includes(g)} onClick={() => setP({ ...p, genres: p.genres.includes(g) ? p.genres.filter((x) => x !== g) : [...p.genres, g] })}>{g}</button>)}</div>
          </div>
          <label className="row" style={{ marginTop: 8 }}><input type="checkbox" checked={!!p.harmonic} onChange={(e) => setP({ ...p, harmonic: e.target.checked })} />Prefer harmonic key changes</label>
          <label className="row"><input type="checkbox" checked={p.clean_only} onChange={(e) => setP({ ...p, clean_only: e.target.checked })} />Clean versions only</label>
          <Btn variant="primary" busy={busy} style={{ marginTop: 10, width: "100%" }} onClick={build}><Sparkles size={15} />Plan set</Btn>
          {saved.data?.length ? (
            <>
              <h4 style={{ marginTop: 16 }}>Saved sets</h4>
              <div className="list">{saved.data.map((s) => <div key={s.id} className="item"><button className="btn ghost small grow" style={{ textAlign: "left" }} onClick={() => api.getSet(s.id).then((r) => { setPlan(r); setName(r.name); setId(r.id); }, fail)}>{s.name}</button><span className="faint num">{s.count}</span><Btn small icon variant="ghost" aria-label={`Delete ${s.name}`} onClick={() => api.deleteSet(s.id).then(bump, fail)}><Trash2 size={13} /></Btn></div>)}</div>
            </>
          ) : null}
        </section>
        <section>
          {busy && !plan ? <Loading /> : !plan ? <Empty icon={<ListOrdered />} title="No set yet">Choose a length and shape, then plan. Tracks need BPM and energy (run Analysis) to be placed well.</Empty> : (
            <div className="card">
              <div className="row wrap" style={{ marginBottom: 8 }}>
                <input className="input" value={name} onChange={(e) => setName(e.target.value)} aria-label="Set name" />
                <span className="faint grow">{plural(plan.slots.length, "track")}{plan.planned_ms ? ` · ${duration(plan.planned_ms)}` : ""}</span>
                <Btn small onClick={() => api.saveSet(id, name, plan).then((r) => { setId(r.id); toast("Set saved."); bump(); }, fail)}><Save size={13} />Save</Btn>
                <Btn small disabled={id == null} onClick={() => api.setToCrate(id!, name).then((c) => { toast(`Made crate “${c.name}”.`); bump(); }, fail)}>Make crate</Btn>
              </div>
              {plan.warnings?.length ? <Notice kind="warn">{plan.warnings.join(" ")}</Notice> : null}
              <div className="list">{plan.slots.map((s, i) => (
                <div key={i} className="item" style={{ alignItems: "flex-start" }}>
                  <span className="faint num" style={{ width: 22 }}>{i + 1}</span>
                  <div className="grow" style={{ minWidth: 0 }}>
                    <div className="row" style={{ gap: 8 }}>{s.must_play ? <Lock size={12} aria-label="Must play" /> : null}<button className="btn ghost small ellipsis" onClick={() => go("library", s.track_id)}>{s.track}</button>
                      <span className="faint num">{fmtBpm(s.bpm)}</span><KeyChip k={s.key} /><span className="faint">E{s.energy ?? "?"} → {s.target_energy}</span></div>
                    <div className="faint" style={{ fontSize: 12.5 }}>{s.reasons.join(" ")}</div>
                    {s.transition.length ? <div style={{ fontSize: 12.5, color: "var(--warn)" }}>{s.transition.join(" ")}</div> : null}
                  </div>
                  {s.alternatives.length ? <select className="input" style={{ maxWidth: 200 }} aria-label={`Swap track ${i + 1}`} value="" onChange={(e) => e.target.value && swap(i, Number(e.target.value))}><option value="">Swap…</option>{s.alternatives.slice(0, 6).map((a, k) => <option key={k} value={k}>{a.track} ({a.reasons[0] ?? ""})</option>)}</select> : null}
                  <Btn small icon variant="ghost" aria-label={`Remove track ${i + 1}`} onClick={() => setPlan({ ...plan, slots: plan.slots.filter((_, j) => j !== i) })}><Trash2 size={13} /></Btn>
                </div>
              ))}</div>
              {plan.emergency.length ? <><h4>Backup tracks</h4><div className="row wrap" style={{ gap: 6 }}>{plan.emergency.slice(0, 8).map((e) => <span key={e.track_id} className="chip">{e.track}</span>)}</div></> : null}
            </div>
          )}
        </section>
      </div>
    </div>
  );
}
