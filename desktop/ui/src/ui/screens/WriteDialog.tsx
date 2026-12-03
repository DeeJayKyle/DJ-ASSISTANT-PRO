// Opt-in, previewed, backed-up tag writing to music files (2.x write_dialog.dart).
import { useState } from "react";
import { CircleCheck } from "lucide-react";
import { api, call } from "../../lib/api";
import { bump, getApp, toast } from "../../lib/state";
import type { PlannedChange } from "../../lib/types";
import { Btn, Checkbox, Dialog, TextField, openDialog } from "../kit";

const FIELDS: [string, string][] = [
  ["title", "Title"],
  ["artist", "Artist"],
  ["album", "Album"],
  ["genre", "Genre"],
  ["year", "Year"],
  ["bpm", "BPM"],
  ["key", "Key"],
  ["comment", "Comment"],
];

const s = (n: number) => (n === 1 ? "" : "s");

export async function showWriteDialog(ids: number[], opts: { initial?: Record<string, string>; fromCatalogue?: boolean } = {}): Promise<void> {
  const st = getApp().settings;
  if (!(st?.sync_to_files || st?.allow_file_changes)) {
    toast("Writing tags to files is turned off. Turn on “Write tags to music files” or Organise Files mode in Settings → Changes to music files first.", true);
    return;
  }
  await openDialog<void>((close) => <WriteDialog ids={ids} initial={opts.initial ?? {}} fromCatalogue={opts.fromCatalogue ?? false} close={() => close()} />);
}

function WriteDialog(props: { ids: number[]; initial: Record<string, string>; fromCatalogue: boolean; close: () => void }) {
  const { ids, initial, fromCatalogue } = props;
  const [vals, setVals] = useState<Record<string, string>>(() => Object.fromEntries(FIELDS.map(([k]) => [k, initial[k] ?? ""])));
  const [use, setUse] = useState<Record<string, boolean>>(() => Object.fromEntries(FIELDS.map(([k]) => [k, k in initial])));
  const [plan, setPlanState] = useState<PlannedChange[] | null>(null);
  const [token, setToken] = useState("");
  const [err, setErr] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [done, setDone] = useState<[number, number] | null>(null);
  const [chosen, setChosen] = useState<Set<number>>(new Set());
  const [estimates, setEstimates] = useState(false);

  const setPlan = (p: { token: string; plan: PlannedChange[] }) => {
    setToken(p.token);
    setPlanState(p.plan);
    setChosen(new Set(p.plan.map((x, i) => (x.blocked == null ? i : -1)).filter((i) => i >= 0)));
    setErr(null);
  };

  const preview = async () => {
    try {
      if (fromCatalogue) {
        setPlan(await api.fixFilesPreview({ ids }, estimates));
        return;
      }
      const values: Record<string, string | null> = {};
      for (const [k] of FIELDS) if (use[k]) values[k] = vals[k].trim() === "" ? null : vals[k].trim();
      if (!Object.keys(values).length) {
        setErr("Choose at least one field to write.");
        return;
      }
      setPlan(await api.writePreview({ ids }, values));
    } catch (e) {
      setErr(String((e as Error).message ?? e));
    }
  };

  const apply = async () => {
    if (!plan) return;
    setBusy(true);
    try {
      const only = plan.filter((_, i) => chosen.has(i)).map((p) => p.track_id);
      const res = await call<{ track_id: number; status: string; message?: string }[]>("write_apply", { token, approved: true, only });
      const ok = res.filter((r) => r.status === "done").length;
      const failed = res.filter((r) => r.status === "failed");
      if (failed.length) toast(`${failed[0].message ?? "A file could not be written."}`, true);
      void bump();
      setDone([ok, failed.length]);
    } catch (e) {
      setErr(String((e as Error).message ?? e));
    } finally {
      setBusy(false);
    }
  };

  const ready = plan?.filter((p) => p.blocked == null).length ?? 0;
  let body;
  if (done) {
    body = (
      <div className="col" style={{ alignItems: "center", textAlign: "center" }}>
        <CircleCheck size={48} color="var(--ok)" />
        <div style={{ height: 8 }} />
        <div style={{ fontWeight: 700 }}>{`${done[0]} file${s(done[0])} updated`}</div>
        <div style={{ height: 6 }} />
        <div className="faint">Each original was backed up and verified first. You can undo any change in Settings → Change log.</div>
      </div>
    );
  } else if (!plan && fromCatalogue) {
    body = (
      <div className="col">
        <div className="muted">{`${ids.length} track${s(ids.length)}. Each file gets its own catalogue values (your edits and accepted suggestions: title, artist, album, genre, year, BPM, key). Files that already match are left out. The next step shows every change before anything is written.`}</div>
        <div className="tile flush click" onClick={() => setEstimates(!estimates)}>
          <div className="body">
            <div>Also fill missing BPM and key from the audio analysis</div>
            <div className="small faint">Estimates, not facts; only used where the file has none.</div>
          </div>
          <Checkbox value={estimates} onChange={setEstimates} />
        </div>
      </div>
    );
  } else if (!plan) {
    body = (
      <div className="col">
        <div className="card" style={{ background: "color-mix(in srgb, var(--warn) 10%, transparent)", padding: 12, color: "var(--warn)" }}>
          This changes the files on disk. Serato keeps cues, loops and beatgrids inside the file tags — DJ Assistant preserves every tag it isn't asked to change and verifies the audio is untouched. Each file is backed up and verified before writing, nothing is written if the file changed since the preview, and every change can be rolled back.
        </div>
        <div style={{ height: 10 }} />
        <div className="faint">{`${ids.length} track${s(ids.length)} selected. Tick the fields to write; leave a value empty to remove that tag.`}</div>
        <div style={{ height: 8 }} />
        <div className="wrap" style={{ gap: "8px 12px" }}>
          {FIELDS.map(([k, label]) => (
            <div key={k} className="row" style={{ width: 260 }}>
              <Checkbox value={use[k]} onChange={(v) => setUse({ ...use, [k]: v })} />
              <div style={{ flex: 1 }}>
                <TextField label={label} value={vals[k]} disabled={!use[k]} onChange={(v) => setVals({ ...vals, [k]: v })} />
              </div>
            </div>
          ))}
        </div>
      </div>
    );
  } else {
    const all = chosen.size === ready ? true : chosen.size === 0 ? false : null;
    body = (
      <div className="col">
        <div className="faint">{plan.length === 0 ? "Nothing to change — these files already match." : "Exact changes. Nothing has been written yet. Untick any file you want to leave as it is."}</div>
        {ready > 0 ? (
          <div
            className="tile flush click"
            onClick={() => setChosen(chosen.size === ready ? new Set() : new Set(plan.map((p, i) => (p.blocked == null ? i : -1)).filter((i) => i >= 0)))}
          >
            <span className="lead"><Checkbox value={all} /></span>
            <div className="body">{`${chosen.size} of ${ready} files ticked`}</div>
          </div>
        ) : null}
        <div style={{ height: 8 }} />
        {plan.map((p, i) => (
          <div
            key={i}
            className={`tile flush dense${p.blocked == null ? " click" : ""}`}
            onClick={() => {
              if (p.blocked != null) return;
              const n = new Set(chosen);
              if (n.has(i)) n.delete(i);
              else n.add(i);
              setChosen(n);
            }}
          >
            <span className="lead"><Checkbox value={chosen.has(i)} /></span>
            <div className="body">
              <div className="mono small">{p.path}</div>
              {p.blocked != null ? (
                <div className="small" style={{ color: "var(--danger)" }}>{p.blocked}</div>
              ) : (
                <div className="small muted">
                  {Object.entries(p.changes).map(([k, [a, b]]) => (
                    <div key={k}>{`${k}: ${a ?? "∅"} → ${b ?? "(removed)"}`}</div>
                  ))}
                  {p.warnings.map((w, j) => (
                    <div key={`w${j}`} style={{ color: "var(--warn)" }}>{w}</div>
                  ))}
                </div>
              )}
            </div>
          </div>
        ))}
      </div>
    );
  }

  const width = Math.max(320, Math.min(760, window.innerWidth - 64));
  return (
    <Dialog
      title="Write tags to music files"
      width={width + 48}
      actions={
        done ? (
          <Btn kind="filled" onClick={props.close}>Done</Btn>
        ) : plan ? (
          <>
            <Btn kind="text" onClick={() => setPlanState(null)}>Back</Btn>
            <Btn kind="filled" onClick={chosen.size === 0 || busy ? undefined : apply}>{busy ? "Writing…" : `Back up and write ${chosen.size} file${s(chosen.size)}`}</Btn>
          </>
        ) : (
          <>
            <Btn kind="text" onClick={props.close}>Cancel</Btn>
            <Btn kind="filled" onClick={preview}>Preview changes</Btn>
          </>
        )
      }
    >
      <div style={{ maxHeight: "60vh", overflowY: "auto" }}>
        {body}
        {err ? <div style={{ marginTop: 8, color: "var(--danger)" }}>{err}</div> : null}
      </div>
    </Dialog>
  );
}
