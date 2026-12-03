// Library Health cards and the fixer (2.x library_tools.dart HealthScreen,
// HealthFix).
import { useEffect, useRef, useState } from "react";
import { ArrowLeft } from "lucide-react";
import { api, call } from "../../lib/api";
import { UNKNOWN, plural } from "../../lib/format";
import { getApp, go, guard, setQuery, toast, useVersion, userLimit } from "../../lib/state";
import type { FixList, Health } from "../../lib/types";
import { AutoGrid, Btn, Checkbox, Chip, PageFrame, Panel, TextField, Tile } from "../kit";
import { PreviewPlayer } from "./TrackDetail";

const fmt = (n: number) => n.toLocaleString();

export function HealthScreen(props: { fix: string | null }) {
  const v = useVersion();
  const [fix, setFix] = useState<string | null>(props.fix);
  const [h, setH] = useState<Health | null>(null);
  useEffect(() => {
    api.health().then(setH, () => undefined);
  }, [v]);
  if (fix != null) return <HealthFix category={fix} onBack={() => setFix(null)} />;
  const items = h?.items ?? [];
  const errors = h?.recent_errors ?? [];
  const rows = userLimit("list_rows");
  return (
    <PageFrame title="Library Health" subtitle="What needs attention. Every card opens the matching tracks; fixes go to the catalogue unless you choose to write tags.">
      <AutoGrid minWidth={300}>
        {items.map((it) => (
          <div key={it.id} className="card" style={{ padding: 14 }}>
            <div className="row">
              <div className="grow" style={{ fontWeight: 700 }}>{it.label}</div>
              <span style={{ fontSize: 22, fontWeight: 700, color: it.count > 0 ? "var(--warn)" : "var(--ok)" }}>{fmt(it.count)}</span>
            </div>
            <div style={{ height: 4 }} />
            <div className="small faint">{it.explanation}</div>
            <div style={{ height: 8 }} />
            <div className="wrap gap6">
              <Btn
                kind="text"
                onClick={
                  it.count === 0
                    ? undefined
                    : () => {
                        setQuery({ text: "", filters: it.filters, sort: null, desc: false, label: it.label });
                        go("library");
                      }
                }
              >
                Show tracks
              </Btn>
              {it.fix_fields.length > 0 && it.count > 0 ? <Btn kind="tonal" onClick={() => setFix(it.id)}>Fix…</Btn> : null}
            </div>
          </div>
        ))}
      </AutoGrid>
      {errors.length ? (
        <>
          <div style={{ height: 16 }} />
          <Panel title="Last scan problems">
            {(rows == null ? errors : errors.slice(0, rows)).map((e, i) => (
              <Tile key={i} dense title={<span className="ellipsis">{e.path}</span>} subtitle={e.message} />
            ))}
          </Panel>
        </>
      ) : null}
    </PageFrame>
  );
}

function validate(field: string, v: string): string | null {
  if (field === "year") {
    const y = Number.parseInt(v, 10);
    if (!Number.isFinite(y) || String(y) !== v.trim() || y < 1900 || y > 2100) return "Year must be between 1900 and 2100";
  }
  if (field === "bpm") {
    const b = Number(v);
    if (!Number.isFinite(b) || b < 40 || b > 300) return "BPM must be between 40 and 300";
  }
  return null;
}
const value = (field: string, v: string): unknown => (field === "year" ? Number.parseInt(v, 10) : field === "bpm" ? Number(v) : v);

/** Fills in missing values with local evidence (2.x HealthFix). */
function HealthFix(props: { category: string; onBack: () => void }) {
  const v = useVersion();
  const [offset, setOffset] = useState(0);
  const [data, setData] = useState<FixList | null>(null);
  const [selected, setSelected] = useState<Set<number>>(new Set());
  const [edits, setEdits] = useState<Record<string, string>>({});
  const [bulk, setBulk] = useState<Record<string, string>>({});
  const top = useRef<HTMLDivElement>(null);
  useEffect(() => {
    api.healthFixList(props.category, 100, offset).then(setData, (e) => toast(String((e as Error).message ?? e), true));
  }, [props.category, offset, v]);

  const label = data?.label ?? "";
  const fields = data?.fields ?? [];
  const total = data?.total ?? 0;
  const rows = data?.rows ?? [];
  const sync = getApp().settings?.sync_to_files === true;
  const ed = (id: number, f: string) => edits[`${id}|${f}`] ?? "";
  const setEd = (id: number, f: string, x: string) => setEdits((e) => ({ ...e, [`${id}|${f}`]: x }));

  const save = (ids: number[], f: string, x: string) => {
    const err = validate(f, x);
    if (err) return toast(err, true);
    void guard(() => api.updateUserFields(ids, { [f]: value(f, x) }), { done: `Saved ${plural(ids.length, "track")} to your catalogue.`, bump: true });
  };

  return (
    <PageFrame
      title={label}
      subtitle={
        sync
          ? "Fill in what's missing. Values are saved to DJ Assistant and written into the music files (backed up first; Settings → Changes to music files)."
          : "Fill in what's missing. Values are saved to DJ Assistant's catalogue only — your music files and Serato are not changed."
      }
      actions={
        <>
          <Btn kind="text" icon={ArrowLeft} onClick={props.onBack}>Back to Library health</Btn>
          <Btn
            onClick={() =>
              void guard(
                async () => {
                  const r = await api.generateSuggestions();
                  toast(`Checked file names, folders and spellings: ${r.created} new suggestion(s).`);
                },
                { bump: true },
              )
            }
          >
            Find suggestions
          </Btn>
          <Btn onClick={() => void guard(() => call("analyse_start", { scope: "ids", ids: rows.map((r) => r.track.id) }), { done: "Asking every online analyser about these tracks." })}>Look up online</Btn>
        </>
      }
    >
      <div ref={top} className="faint">{`${plural(total, "track")} · tip: select tracks to set one value on all of them (for example a whole album's year).`}</div>
      {selected.size ? (
        <div className="card" style={{ padding: 10, marginTop: 8 }}>
          <div className="wrap gap8">
            <span>{`${selected.size} selected`}</span>
            {fields.map((f) => (
              <TextField
                key={f}
                width={220}
                label={`Set ${f} on all`}
                value={bulk[f] ?? ""}
                onChange={(x) => setBulk({ ...bulk, [f]: x })}
                onSubmit={(x) => (x.trim() === "" ? toast("Type a value to apply.", true) : save([...selected], f, x.trim()))}
              />
            ))}
          </div>
        </div>
      ) : null}
      <div style={{ height: 8 }} />
      {rows.map((r) => (
        <div key={r.track.id} className="card" style={{ padding: 10, marginBottom: 8 }}>
          <div className="row" style={{ alignItems: "flex-start", gap: 8 }}>
            <Checkbox
              value={selected.has(r.track.id)}
              onChange={(on) => {
                const n = new Set(selected);
                if (on) n.add(r.track.id);
                else n.delete(r.track.id);
                setSelected(n);
              }}
            />
            <div style={{ width: 200, flex: "none" }}>
              <PreviewPlayer id={r.track.id} durationMs={r.track.duration_ms} />
            </div>
            <div className="grow">
              <div style={{ fontWeight: 600 }}>{r.track.title ?? r.track.file_name}</div>
              <div className="small faint">{`${r.track.artist ?? UNKNOWN} · ${r.folder}`}</div>
              <div style={{ height: 6 }} />
              <div className="wrap" style={{ gap: "8px 10px", alignItems: "flex-start" }}>
                {fields.map((f) => (
                  <div key={f} style={{ width: 240 }}>
                    <TextField
                      label={f}
                      value={ed(r.track.id, f)}
                      onChange={(x) => setEd(r.track.id, f, x)}
                      onSubmit={(x) => (x.trim() === "" ? toast("Nothing to save — type a value or pick a suggestion first.", true) : save([r.track.id], f, x.trim()))}
                    />
                    <div className="wrap gap4" style={{ marginTop: 4 }}>
                      {r.hints
                        .filter((h) => h.field === f)
                        .slice(0, 3)
                        .map((h, i) => (
                          <Chip key={i} label={h.value} tip={`${h.source}: ${h.evidence}`} onClick={() => setEd(r.track.id, f, h.value)} />
                        ))}
                    </div>
                  </div>
                ))}
              </div>
            </div>
            <Btn
              kind="tonal"
              onClick={() => {
                const vals: Record<string, string> = {};
                for (const f of fields) if (ed(r.track.id, f).trim()) vals[f] = ed(r.track.id, f).trim();
                if (!Object.keys(vals).length) return toast("Nothing to save — type a value or pick a suggestion first.", true);
                for (const [k, x] of Object.entries(vals)) {
                  const err = validate(k, x);
                  if (err) return toast(err, true);
                }
                void guard(() => api.updateUserFields([r.track.id], Object.fromEntries(Object.entries(vals).map(([k, x]) => [k, value(k, x)]))), { done: "Saved to your catalogue.", bump: true });
              }}
            >
              Save
            </Btn>
          </div>
        </div>
      ))}
      <div className="row" style={{ justifyContent: "flex-end" }}>
        <Btn kind="text" onClick={offset === 0 ? undefined : () => setOffset(offset - 100)}>Previous</Btn>
        <Btn kind="text" onClick={offset + 100 >= total ? undefined : () => setOffset(offset + 100)}>Next</Btn>
      </div>
    </PageFrame>
  );
}
