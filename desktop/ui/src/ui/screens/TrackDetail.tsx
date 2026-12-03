// The right-hand detail pane for one track (2.x track_detail.dart), and the
// preview player.
import { useEffect, useRef, useState } from "react";
import { FolderOpen, Gauge, Pause, Play, X } from "lucide-react";
import { api, call, reveal, trackUrl } from "../../lib/api";
import { UNKNOWN, bpm as fmtBpm, bytes as fmtBytes, duration as fmtDuration, keyName, text as fmtText } from "../../lib/format";
import { getApp, guard, useApp, useVersion } from "../../lib/state";
import type { Suggestion, TrackDetail } from "../../lib/types";
import { Btn, CRATE_COLORS, Chip, ColorDot, IconBtn, Select, TextField } from "../kit";
import { EnergyMeter, Stars } from "./Library";

/** Preview a file (track detail, health fixes). Files are only read. */
export function PreviewPlayer(props: { id: number; durationMs: number | null; label?: string }) {
  const audio = useRef<HTMLAudioElement | null>(null);
  const [playing, setPlaying] = useState(false);
  const [pos, setPos] = useState(0);
  const [err, setErr] = useState<string | null>(null);
  useEffect(() => () => audio.current?.pause(), []);
  const toggle = () => {
    if (!audio.current) {
      const a = new Audio(trackUrl(props.id));
      a.ontimeupdate = () => setPos(a.duration ? a.currentTime / a.duration : 0);
      a.onended = () => setPlaying(false);
      a.onerror = () => {
        setErr("Can't play this file here.");
        setPlaying(false);
      };
      audio.current = a;
    }
    const a = audio.current;
    if (a.paused) {
      a.play().then(() => setPlaying(true), () => setErr("Can't play this file here."));
    } else {
      a.pause();
      setPlaying(false);
    }
  };
  const len = props.durationMs ?? 0;
  return (
    <div className="row gap8">
      <IconBtn tonal icon={playing ? Pause : Play} tip={playing ? `Pause${props.label ? ` ${props.label}` : ""}` : props.label ? `Play ${props.label}` : "Play preview"} onClick={toggle} />
      <input
        type="range"
        className="slider grow"
        min={0}
        max={1}
        step={0.001}
        value={pos}
        disabled={!audio.current}
        style={{ "--v": `${pos * 100}%` } as React.CSSProperties}
        onChange={(e) => {
          const a = audio.current;
          if (!a || !a.duration) return;
          const v = Number(e.target.value);
          a.currentTime = v * a.duration;
          setPos(v);
        }}
      />
      <span className="small" style={{ color: err ? "var(--warn)" : "var(--faint)", whiteSpace: "nowrap" }}>
        {err ?? `${fmtDuration(Math.round(pos * len))} / ${fmtDuration(len)}`}
      </span>
    </div>
  );
}

/** The analysis waveform (0–255 peaks) with cue markers. */
function Waveform(props: { peaks: number[]; cues: { ms: number }[]; durationMs: number | null }) {
  const ref = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    const c = ref.current;
    if (!c) return;
    const w = c.clientWidth, h = c.clientHeight;
    const dpr = window.devicePixelRatio || 1;
    c.width = w * dpr;
    c.height = h * dpr;
    const g = c.getContext("2d")!;
    g.scale(dpr, dpr);
    const css = getComputedStyle(document.documentElement);
    g.strokeStyle = css.getPropertyValue("--accent").trim();
    g.globalAlpha = 0.8;
    g.lineWidth = 1;
    const mid = h / 2, step = w / Math.max(1, props.peaks.length);
    g.beginPath();
    props.peaks.forEach((p, i) => {
      const y = (p / 255) * mid;
      g.moveTo(i * step, mid - y);
      g.lineTo(i * step, mid + y);
    });
    g.stroke();
    g.globalAlpha = 1;
    if (props.durationMs) {
      g.strokeStyle = css.getPropertyValue("--warn").trim();
      for (const cue of props.cues) {
        const x = (cue.ms / props.durationMs) * w;
        g.beginPath();
        g.moveTo(x, 0);
        g.lineTo(x, h);
        g.stroke();
      }
    }
  }, [props.peaks, props.cues, props.durationMs]);
  return <canvas ref={ref} className="wave" />;
}

interface Markers {
  cues: { kind: string; slot: number; start_ms: number; end_ms: number | null; color: string; name: string }[];
  loops: { kind: string; slot: number; start_ms: number; end_ms: number | null; color: string; name: string }[];
  beatgrid: { position_s: number; beats_to_next: number | null; bpm: number | null }[];
  grid_bpm: number | null;
}

/** 83450 ms → "1:23.4". */
function cueTime(ms: number): string {
  const tenths = Math.floor(ms / 100);
  const m = Math.floor(tenths / 600), sec = (tenths % 600) / 10;
  return `${m}:${sec.toFixed(1).padStart(4, "0")}`;
}

const FORM_KEYS = ["genre", "year", "bpm", "key", "mood", "event", "notes", "version_label"] as const;

export function TrackDetailPane(props: { id: number; onClose: () => void; onWrite?: (id: number) => void }) {
  const v = useVersion();
  const notation = useApp((s) => s.settings?.key_notation ?? "camelot");
  const [d, setD] = useState<TrackDetail | null>(null);
  const [err, setErr] = useState<string | null>(null);
  const [markers, setMarkers] = useState<Markers | null>(null);
  const [sugg, setSugg] = useState<Suggestion[]>([]);
  const [form, setForm] = useState<Record<string, string>>({});
  const [clean, setClean] = useState("");
  const [tag, setTag] = useState("");
  useEffect(() => {
    api.trackDetail(props.id).then(
      (x) => {
        setD(x);
        const mine = x.mine as Record<string, unknown>;
        setForm(Object.fromEntries(FORM_KEYS.map((k) => [k, mine[k] == null ? "" : String(mine[k])])));
        setClean(mine.clean_explicit ? String(mine.clean_explicit) : "");
      },
      (e) => setErr(String(e instanceof Error ? e.message : e)),
    );
    api.suggestions("pending", props.id).then(setSugg, () => setSugg([]));
  }, [props.id, v]);
  useEffect(() => {
    call<Markers>("serato_markers", { id: props.id }).then(setMarkers, () => setMarkers(null));
  }, [props.id]);
  if (err) return <div className="card detailpane">{err}</div>;
  if (!d) return <div className="card detailpane" />;
  const row = d.row;
  const file = d.file as Record<string, unknown>;
  const mine = d.mine as Record<string, unknown>;
  const a = d.analysis as unknown as Record<string, unknown> | null;
  const patch = (p: Record<string, unknown>, done?: string) => guard(() => api.updateUserFields([props.id], p), { done, bump: true });
  const section = (title: string, kids: React.ReactNode) => (
    <div className="section">
      <div className="stitle">{title}</div>
      {kids}
    </div>
  );
  const kv = (k: string, val: React.ReactNode) => (
    <div className="kv">
      <span className="k">{k}</span>
      <span className="v">{val}</span>
    </div>
  );
  const field = (k: string, label: string, fileVal: unknown, area = false) => (
    <TextField key={k} width={area ? 360 : 170} label={label} area={area} value={form[k] ?? ""} placeholder={fileVal != null && fileVal !== "" ? `File: ${fileVal}` : "Unknown"} onChange={(x) => setForm((f) => ({ ...f, [k]: x }))} />
  );
  const sync = getApp().settings?.sync_to_files === true;
  const grid = markers && markers.beatgrid.length ? markers : null;
  const serCues = markers ? [...markers.cues, ...markers.loops] : [];
  const aCues = ((a?.cues as { label: string; ms: number }[] | undefined) ?? []);
  const dur = (a?.duration_ms as number | undefined) ?? row.duration_ms;
  return (
    <div className="card detailpane">
      <div className="row" style={{ alignItems: "flex-start" }}>
        <div className="grow">
          <div className="t-title" style={{ fontWeight: 700 }}>{row.title ?? row.file_name}</div>
          <div className="muted">{fmtText(row.artist)}</div>
        </div>
        <IconBtn icon={X} tip="Close details" onClick={props.onClose} />
      </div>
      <div style={{ height: 8 }} />
      <PreviewPlayer id={row.id} durationMs={row.duration_ms} />
      {d.read_error ? <div className="warn" style={{ paddingTop: 10 }}>Could not read this file: {d.read_error}. The file was not changed.</div> : null}
      {a && a.status === "ok"
        ? section(
            "Analysis (estimates)",
            <>
              <div style={{ height: 64 }}>
                <Waveform peaks={(a.waveform as number[] | undefined) ?? []} cues={aCues} durationMs={dur ?? null} />
              </div>
              {kv(
                "BPM",
                <span className="wrap">
                  {`${fmtBpm(a.bpm as number | null)}${a.bpm_alt != null ? ` (or ${fmtBpm(a.bpm_alt as number)})` : ""}  `}
                  <span className="faint small">&nbsp;conf. {Math.round(((a.bpm_confidence as number) ?? 0) * 100)}%</span>
                  {a.bpm != null ? <Btn kind="text" onClick={() => patch({ bpm: a.bpm })}>Use</Btn> : null}
                </span>,
              )}
              {kv(
                "Key",
                <span className="wrap">
                  {keyName((a.camelot as string | null) ?? (a.key as string | null), notation)}
                  {a.camelot != null ? <Btn kind="text" onClick={() => patch({ key: a.camelot })}>Use</Btn> : null}
                </span>,
              )}
              {grid
                ? kv(
                    "Beatgrid",
                    `${fmtBpm(grid.grid_bpm ?? grid.beatgrid[grid.beatgrid.length - 1]?.bpm ?? null)} BPM · ${grid.beatgrid.length <= 1 ? "steady" : `${grid.beatgrid.length - 1} tempo changes`} · first beat ${grid.beatgrid[0].position_s.toFixed(2)} s · from Serato`,
                  )
                : null}
              {serCues.length
                ? kv(
                    "Serato cues",
                    <span className="wrap gap4">
                      {serCues.map((c, i) => (
                        <span key={i} className="chip" style={{ height: 26, cursor: "default" }}>
                          <span className="colordot" style={{ width: 12, height: 12, background: c.color }} />
                          {`${c.kind === "loop" ? "Loop" : "Cue"} ${c.slot} · ${cueTime(c.start_ms)}${c.end_ms == null ? "" : `–${cueTime(c.end_ms)}`}${c.name ? ` · ${c.name}` : ""}`}
                        </span>
                      ))}
                    </span>,
                  )
                : null}
              {kv(
                "Energy",
                <span className="wrap">
                  {`${fmtText(a.energy)}/10`}
                  {a.energy != null ? <Btn kind="text" onClick={() => patch({ energy: a.energy })}>Use</Btn> : null}
                </span>,
              )}
              {kv("Loudness", `${a.loudness_lufs != null ? `${(a.loudness_lufs as number).toFixed(1)} LUFS` : UNKNOWN} · peak ${a.peak_dbfs ?? UNKNOWN} dBFS`)}
              {kv(
                "Intro / outro",
                `${fmtDuration(((a.intro_end_ms as number | null) ?? 0) - ((a.silence_start_ms as number | null) ?? 0))} / ${a.outro_start_ms != null && dur != null ? fmtDuration(dur - (a.outro_start_ms as number)) : UNKNOWN}`,
              )}
              {kv("Cue ideas", aCues.map((c) => `${c.label} ${fmtDuration(c.ms)}`).join(" · ") || UNKNOWN)}
              {((a.warnings as string[] | undefined) ?? []).map((w, i) => (
                <div key={i} className="warn small">{w}</div>
              ))}
              <div className="faint small">
                Estimates from {String(a.method)} v{String(a.version)}. They can be wrong (half/double tempo, modal keys) — your values always win. Serato's own beatgrid and BPM are read from the file when it has them, never changed.
              </div>
            </>,
          )
        : section(
            "Analysis",
            <>
              <div className="faint">{a?.status === "error" ? `Could not analyse: ${a.error}` : "Not analysed yet."}</div>
              <div style={{ marginTop: 6 }}>
                <Btn icon={Gauge} iconSize={16} onClick={() => guard(() => api.startAnalysis([props.id], true), { done: "Analysing in the background…" })}>Analyse this track</Btn>
              </div>
            </>,
          )}
      {sugg.length
        ? section(
            `Suggestions (${sugg.length})`,
            sugg.map((x) => (
              <div key={x.id} className="tile dense flush">
                <div className="body">
                  <div>{`${x.field}: ${x.current_value ?? "∅"} → ${x.suggested_value}`}</div>
                  <div className="caption faint">{`${x.source} · ${Math.round((x.confidence ?? 0) * 100)}% · ${x.evidence ?? ""}`}</div>
                </div>
                <div className="trail">
                  <Btn kind="text" onClick={() => guard(() => call("suggestion_accept_v2", { id: x.id }), { bump: true })}>Accept</Btn>
                  <IconBtn icon={X} size={16} tip="Reject" onClick={() => guard(() => api.rejectSuggestion(x.id), { bump: true })} />
                </div>
              </div>
            )),
          )
        : null}
      {section(
        "Energy and rating (your catalogue)",
        <>
          <div className="row gap10">
            <EnergyMeter big value={mine.energy as number | null} onChange={(x) => patch({ energy: x })} />
            <span className="faint">{mine.energy != null ? `${mine.energy}/10` : "Not rated"}</span>
          </div>
          <div className="row" style={{ marginTop: 8 }}>
            <span className="faint" style={{ width: 60 }}>Rating</span>
            <Stars value={mine.rating as number | null} onChange={(x) => patch({ rating: x })} />
          </div>
          <div className="row" style={{ marginTop: 8 }}>
            <span className="faint" style={{ width: 60 }}>Colour</span>
            {[null, ...Object.keys(CRATE_COLORS)].map((c) => (
              <button key={c ?? "none"} type="button" className={`swatch${mine.color === c ? " on" : ""}`} onClick={() => patch({ color: c })}>
                <ColorDot color={c} size={14} />
              </button>
            ))}
          </div>
        </>,
      )}
      {section(
        "Tags",
        <>
          <div className="wrap gap6">
            {row.tags.map((t) => (
              <Chip key={t} label={t} onDelete={() => guard(() => api.setTags([props.id], [], [t]), { bump: true })} />
            ))}
          </div>
          <div style={{ height: 6 }} />
          <TextField
            value={tag}
            placeholder="Add a tag (e.g. Wedding, Peak time)"
            onChange={setTag}
            onSubmit={(x) => {
              if (!x.trim()) return;
              guard(() => api.setTags([props.id], [x.trim()]), { bump: true });
              setTag("");
            }}
          />
        </>,
      )}
      {section(
        "My catalogue values",
        <>
          <div className="faint small">
            {sync
              ? "These override what the app shows and filters on, and are written into the music file (backed up first; Settings → Changes to music files)."
              : "These override what the app shows and filters on. They are stored only in DJ Assistant and are never written to the music file or to Serato."}
          </div>
          <div style={{ height: 8 }} />
          <div className="wrap gap10">
            {field("genre", "Genre", file.genre)}
            {field("year", "Year", file.year)}
            {field("bpm", "BPM", file.bpm)}
            {field("key", "Key", file.key)}
            {field("mood", "Mood", null)}
            {field("event", "Event", null)}
            {field("version_label", "Version label", file.version_hint)}
            <Select
              width={170}
              label="Clean / explicit"
              value={clean}
              options={[
                { value: "", label: file.clean_hint != null ? `From title: ${file.clean_hint}` : "Unknown" },
                { value: "clean", label: "Clean" },
                { value: "explicit", label: "Explicit" },
              ]}
              onChange={setClean}
            />
            {field("notes", "Notes", null, true)}
          </div>
          <div className="wrap gap8" style={{ marginTop: 10 }}>
            <Btn
              kind="filled"
              onClick={() => {
                const txt = (k: string) => (form[k]?.trim() ? form[k].trim() : null);
                patch(
                  {
                    ...Object.fromEntries(["genre", "key", "mood", "event", "notes", "version_label"].map((k) => [k, txt(k)])),
                    year: txt("year") == null ? null : parseInt(txt("year")!, 10),
                    bpm: txt("bpm") == null ? null : parseFloat(txt("bpm")!),
                    clean_explicit: clean || null,
                  },
                  sync ? "Saved to your catalogue and queued for the music file." : "Saved to your catalogue. The music file was not changed.",
                );
              }}
            >
              Save to catalogue
            </Btn>
            {props.onWrite ? <Btn onClick={() => props.onWrite!(props.id)}>Write tags to file…</Btn> : null}
          </div>
        </>,
      )}
      {section(
        "File",
        <>
          {kv("File", <span className="selectable">{row.file_name}</span>)}
          {kv("Format", `${fmtText(row.format)}${row.bitrate_kbps != null ? ` · ${row.bitrate_kbps} kbps` : ""}`)}
          {kv("Size", fmtBytes(row.file_size))}
          {kv("Length", fmtDuration(row.duration_ms))}
          {kv("Crates", d.crates.map((c) => c[1]).join(", ") || UNKNOWN)}
          {kv("Plays", String(d.plays ?? 0))}
          <Btn kind="text" icon={FolderOpen} iconSize={16} onClick={() => reveal(row.path)}>Show in folder</Btn>
        </>,
      )}
    </div>
  );
}
