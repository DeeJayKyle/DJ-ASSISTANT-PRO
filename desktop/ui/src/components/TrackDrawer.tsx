// Track details: the three layers side by side (what the file says, what you
// chose, what analysis estimated), with your values always winning.
import { useEffect, useState } from "react";
import { FolderOpen, Music2, Pause, Play, X } from "lucide-react";
import { api, artUrl, call, reveal, trackUrl } from "../lib/api";
import { bpm as fmtBpm, bytes, dateTime, duration, keyName, text } from "../lib/format";
import { bump, fail, toast } from "../lib/store";
import type { TrackDetail } from "../lib/types";
import { Btn, Energy, ErrorState, KeyChip, Loading, Notice, Stars, Waveform, useAsync } from "./ui";

export const COLOURS: [string, string][] = [["red", "#ff5c5c"], ["orange", "#ff9f43"], ["yellow", "#feca57"], ["green", "#3ddc84"], ["teal", "#2ee6b8"], ["blue", "#5f9cff"], ["purple", "#a78bfa"], ["pink", "#ff6bcb"], ["grey", "#9aa3b2"]];

interface Spectrum { status: string; current: boolean; error: string | null; result: null | { cutoff_hz: number; cliff_db: number; confidence: number; reading: string; note: string; decoder: string } }

export function TrackDrawer({ id, onClose }: { id: number; onClose: () => void }) {
  const { data, error, loading, reload } = useAsync(() => api.trackDetail(id), [id]);
  const spectrum = useAsync(() => call<Spectrum | null>("spectrum_result", { id }), [id]);
  const [playing, setPlaying] = useState(false);
  const [audio] = useState(() => new Audio());
  const [pos, setPos] = useState(0);
  useEffect(() => {
    const t = () => setPos(audio.duration ? audio.currentTime / audio.duration : 0);
    audio.addEventListener("timeupdate", t);
    audio.addEventListener("ended", () => setPlaying(false));
    return () => {
      audio.pause();
      audio.removeAttribute("src");
      audio.removeEventListener("timeupdate", t);
    };
  }, [audio]);
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => e.key === "Escape" && onClose();
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [onClose]);

  const save = async (patch: Record<string, unknown>) => {
    try {
      await api.updateUserFields([id], patch);
      reload();
      bump();
    } catch (e) {
      fail(e);
    }
  };
  const toggle = () => {
    if (playing) {
      audio.pause();
      setPlaying(false);
    } else {
      if (!audio.src) audio.src = trackUrl(id);
      audio.play().then(() => setPlaying(true), (e) => toast(`Can't play this file here: ${e.message ?? e}`, "bad"));
    }
  };

  return (
    <aside className="drawer" role="complementary" aria-label="Track details">
      {loading && !data ? <div className="body"><Loading lines={8} /></div> : null}
      {error ? <ErrorState error={error} retry={reload} /> : null}
      {data ? <Body d={data} save={save} spectrum={spectrum.data} onClose={onClose} toggle={toggle} playing={playing} pos={pos} reloadTags={reload} /> : null}
    </aside>
  );
}

function Cover({ id }: { id: number }) {
  const [ok, setOk] = useState(true);
  return ok ? <img className="cover" src={artUrl(id)} alt="Cover art" onError={() => setOk(false)} /> : <div className="cover"><Music2 /></div>;
}

function Body({ d, save, spectrum, onClose, toggle, playing, pos, reloadTags }: { d: TrackDetail; save: (p: Record<string, unknown>) => void; spectrum: Spectrum | null; onClose: () => void; toggle: () => void; playing: boolean; pos: number; reloadTags: () => void }) {
  const r = d.row;
  const a = d.analysis;
  const mine = d.mine as Record<string, unknown>;
  const file = d.file as Record<string, unknown>;
  const [notes, setNotes] = useState(String(mine.notes ?? ""));
  const [tag, setTag] = useState("");
  const layers: { label: string; field: string; file: unknown; mine: unknown; est?: unknown; fmt?: (v: unknown) => string }[] = [
    { label: "Title", field: "title", file: file.title, mine: mine.title },
    { label: "Artist", field: "artist", file: file.artist, mine: mine.artist },
    { label: "Album", field: "album", file: file.album, mine: mine.album },
    { label: "Genre", field: "genre", file: file.genre, mine: mine.genre },
    { label: "Year", field: "year", file: file.year, mine: mine.year },
    { label: "BPM", field: "bpm", file: file.bpm, mine: mine.bpm, est: a?.bpm, fmt: (v) => fmtBpm(v as number) },
    { label: "Key", field: "key", file: file.key, mine: mine.key, est: a?.camelot, fmt: (v) => keyName(v as string) },
    { label: "Energy", field: "energy", file: null, mine: mine.energy, est: a?.energy },
    { label: "Label", field: "record_label", file: file.label, mine: mine.record_label },
  ];
  const [editing, setEditing] = useState<string | null>(null);
  const commit = (field: string, v: string, cur: unknown) => {
    setEditing(null);
    if (v === (cur == null ? "" : String(cur))) return;
    const num = ["year", "bpm", "energy"].includes(field);
    if (num && v.trim() !== "" && !Number.isFinite(Number(v))) return toast("Please enter a number", "bad");
    save({ [field]: v.trim() === "" ? null : num ? Number(v) : v.trim() });
  };
  return (
    <>
      <div className="head">
        <Cover id={r.id} />
        <div className="grow col" style={{ gap: 4, minWidth: 0 }}>
          <h2 className="ellipsis" title={r.title ?? r.file_name}>{r.title ?? r.file_name}</h2>
          <div className="muted ellipsis">{r.artist ?? "Unknown artist"}{r.album ? ` · ${r.album}` : ""}</div>
          <div className="row wrap" style={{ marginTop: 4 }}>
            <KeyChip k={r.key} est={r.key_source === "analysis"} />
            <span className="badge num">{fmtBpm(r.bpm)} BPM{r.bpm_source === "analysis" ? " (est.)" : ""}</span>
            <Energy v={r.energy} />
            <span className="badge">{duration(r.duration_ms)}</span>
          </div>
          <div className="row" style={{ marginTop: 6 }}>
            <Btn small onClick={toggle} aria-label={playing ? "Pause preview" : "Play preview"}>{playing ? <Pause size={14} /> : <Play size={14} />}{playing ? "Pause" : "Preview"}</Btn>
            <Btn small variant="ghost" onClick={() => reveal(r.path)} title="Show in Explorer"><FolderOpen size={14} />Show file</Btn>
          </div>
        </div>
        <Btn icon variant="ghost" aria-label="Close details" onClick={onClose}><X size={16} /></Btn>
      </div>
      <div className="body">
        {r.status !== "ok" ? <Notice kind={r.status === "offline" ? "info" : "warn"} title={r.status === "offline" ? "Drive offline" : "File problem"}>{r.status === "offline" ? "This track's drive is not connected. It stays in your catalogue and comes back when the drive does." : d.read_error ?? "The file could not be read."}</Notice> : null}
        {a?.waveform?.length ? <Waveform data={a.waveform} cues={a.cues} duration={a.duration_ms} position={playing || pos ? pos : undefined} /> : null}
        <section>
          <h4>Values</h4>
          <table className="layers" style={{ marginTop: 6 }}>
            <thead><tr><th>Field</th><th>In the file</th><th>Your value</th><th>Estimate</th></tr></thead>
            <tbody>
              {layers.map((l) => {
                const f = l.fmt ?? text;
                const winner = l.mine != null && l.mine !== "" ? "mine" : l.file != null && l.file !== "" ? "file" : "est";
                return (
                  <tr key={l.field}>
                    <td className="faint">{l.label}</td>
                    <td className={winner === "file" ? "win" : ""}>{l.file == null ? <span className="faint">—</span> : f(l.file)}</td>
                    <td className={winner === "mine" ? "win" : ""}>
                      {editing === l.field ? (
                        <input autoFocus className="input" style={{ height: 26, width: "100%" }} defaultValue={l.mine == null ? "" : String(l.mine)} aria-label={`Your ${l.label}`}
                          onBlur={(e) => commit(l.field, e.target.value, l.mine)}
                          onKeyDown={(e) => { if (e.key === "Enter") (e.target as HTMLInputElement).blur(); if (e.key === "Escape") { e.stopPropagation(); setEditing(null); } }} />
                      ) : (
                        <button className="btn ghost small" onClick={() => setEditing(l.field)} aria-label={`Edit your ${l.label}`}>{l.mine == null || l.mine === "" ? <span className="faint">set…</span> : f(l.mine)}</button>
                      )}
                    </td>
                    <td className={winner === "est" && l.est != null ? "win" : ""}>{l.est == null ? <span className="faint">—</span> : <>{f(l.est)}<span className="est">est</span></>}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
          <p className="faint" style={{ fontSize: 12, marginTop: 6 }}>Bold is what the app uses. Your values always win and are kept in DJ Assistant only; the file is not changed.</p>
        </section>
        <section className="col">
          <h4>Your notes</h4>
          <div className="row"><span className="faint" style={{ width: 70 }}>Rating</span><Stars v={(mine.rating as number) ?? null} onChange={(v) => save({ rating: v || null })} /></div>
          <div className="row"><span className="faint" style={{ width: 70 }}>Colour</span>
            {COLOURS.map(([n, c]) => <button key={n} className="btn small icon ghost" aria-label={`Colour ${n}`} aria-pressed={mine.color === n} onClick={() => save({ color: mine.color === n ? null : n })}><span style={{ width: 14, height: 14, borderRadius: 4, background: c, outline: mine.color === n ? "2px solid var(--text)" : "none" }} /></button>)}
          </div>
          <div className="row"><span className="faint" style={{ width: 70 }}>Mood</span><input className="input grow" defaultValue={String(mine.mood ?? "")} onBlur={(e) => e.target.value !== (mine.mood ?? "") && save({ mood: e.target.value || null })} aria-label="Mood" /></div>
          <div className="row"><span className="faint" style={{ width: 70 }}>Event</span><input className="input grow" defaultValue={String(mine.event ?? "")} placeholder="Wedding, Club, Lounge…" onBlur={(e) => e.target.value !== (mine.event ?? "") && save({ event: e.target.value || null })} aria-label="Event" /></div>
          <textarea className="input" rows={3} placeholder="Notes" value={notes} onChange={(e) => setNotes(e.target.value)} onBlur={() => notes !== (mine.notes ?? "") && save({ notes: notes || null })} aria-label="Notes" />
          <div className="row wrap">
            {r.tags.map((t) => <span key={t} className="chip on">{t}<button className="btn ghost small icon" aria-label={`Remove tag ${t}`} onClick={() => api.setTags([r.id], [], [t]).then(reloadTags, fail)}><X size={12} /></button></span>)}
            <form onSubmit={(e) => { e.preventDefault(); if (tag.trim()) api.setTags([r.id], [tag.trim()]).then(() => { setTag(""); reloadTags(); bump(); }, fail); }}>
              <input className="input" style={{ height: 26, width: 140 }} placeholder="Add tag" value={tag} onChange={(e) => setTag(e.target.value)} aria-label="Add tag" />
            </form>
          </div>
        </section>
        {a ? (
          <section>
            <h4>Analysis (estimates)</h4>
            {a.status === "error" ? <Notice kind="warn">{a.error}</Notice> : (
              <dl className="kv" style={{ marginTop: 6 }}>
                <dt>BPM</dt><dd>{fmtBpm(a.bpm)}{a.bpm_alt ? <span className="faint"> (or {fmtBpm(a.bpm_alt)})</span> : null} <Conf v={a.bpm_confidence} />{a.tempo_stable === false ? <span className="badge warn">tempo drifts</span> : null}</dd>
                <dt>Key</dt><dd>{a.camelot ? keyName(a.camelot) : "—"} <Conf v={a.key_confidence} /></dd>
                <dt>Loudness</dt><dd>{a.loudness_lufs != null ? `${a.loudness_lufs.toFixed(1)} LUFS` : "—"}{a.peak_dbfs != null ? ` · peak ${a.peak_dbfs.toFixed(1)} dBFS` : ""}</dd>
                <dt>Clipping</dt><dd>{a.clipped_runs ? <span className="badge warn">{a.clipped_runs} clipped runs</span> : "None found"}</dd>
                <dt>Intro / outro</dt><dd>{a.intro_end_ms != null ? `${duration(a.intro_end_ms)} intro` : "—"}{a.outro_start_ms != null ? ` · outro from ${duration(a.outro_start_ms)}` : ""}</dd>
                <dt>Cue ideas</dt><dd>{a.cues.length ? a.cues.map((c) => `${c.label} ${duration(c.ms)}`).join(" · ") : "—"}</dd>
                <dt>Method</dt><dd className="faint">{a.method} v{a.version} · {dateTime(a.analysed_at)}</dd>
              </dl>
            )}
            {a.warnings.length ? <ul className="faint" style={{ fontSize: 12.5, margin: "6px 0 0", paddingLeft: 18 }}>{a.warnings.map((w) => <li key={w}>{w}</li>)}</ul> : null}
          </section>
        ) : <Notice>Not analysed yet. Analysis estimates BPM, key, energy and loudness from the audio; your values always take priority.</Notice>}
        {spectrum?.result ? (
          <section>
            <h4>Frequency clue</h4>
            <p style={{ marginTop: 6 }}>Content up to about <strong>{(spectrum.result.cutoff_hz / 1000).toFixed(1)} kHz</strong>{spectrum.result.cliff_db > 15 ? `, then a sharp ${Math.round(spectrum.result.cliff_db)} dB drop` : ""}.</p>
            <p className="faint" style={{ fontSize: 12.5 }}>{spectrum.result.note}{spectrum.current ? "" : " The file changed since this was measured."}</p>
          </section>
        ) : null}
        <SeratoMarkers id={d.row.id} />
        <section>
          <h4>File</h4>
          <dl className="kv" style={{ marginTop: 6 }}>
            <dt>Format</dt><dd>{text(d.technical.format)} {d.technical.lossless ? <span className="badge ok">lossless</span> : null}</dd>
            <dt>Bitrate</dt><dd>{d.technical.bitrate_kbps ? `${d.technical.bitrate_kbps} kbps` : "Unknown"}{r.quality === "low_bitrate" ? <span className="badge warn" style={{ marginLeft: 6 }}>below your threshold (a clue, not proof)</span> : null}</dd>
            <dt>Sample rate</dt><dd>{d.technical.sample_rate ? `${d.technical.sample_rate} Hz` : "—"}{d.technical.bit_depth ? ` · ${d.technical.bit_depth}-bit` : ""}</dd>
            <dt>Size</dt><dd>{bytes(d.technical.file_size as number)}</dd>
            <dt>Path</dt><dd className="mono" style={{ fontSize: 12 }}>{r.path}</dd>
            <dt>Crates</dt><dd>{d.crates.length ? d.crates.map((c) => c[1]).join(", ") : "—"}</dd>
            <dt>Played</dt><dd>{d.plays} times (imported history)</dd>
          </dl>
        </section>
      </div>
    </>
  );
}

function Conf({ v }: { v: number | null }) {
  if (v == null) return null;
  const pct = Math.round(v * 100);
  return <span className={`badge ${pct >= 75 ? "ok" : pct >= 45 ? "" : "warn"}`} title="How sure the analysis is">{pct}% sure</span>;
}

interface SMark { kind: string; slot: number; start_ms: number; end_ms: number | null; color: string; name: string; locked: boolean }
/** Serato's hot cues, loops and beatgrid, read from the file's tags (never written). */
function SeratoMarkers({ id }: { id: number }) {
  const m = useAsync(() => call<{ cues: SMark[]; loops: SMark[]; color: string | null; grid_bpm: number | null; beatgrid: unknown[] }>("serato_markers", { id }).catch(() => null), [id]);
  const x = m.data;
  if (!x || (!x.cues.length && !x.loops.length && !x.beatgrid.length)) return null;
  const t = (ms: number) => `${Math.floor(ms / 60000)}:${String(Math.floor((ms % 60000) / 1000)).padStart(2, "0")}.${String(Math.floor((ms % 1000) / 100))}`;
  return (
    <section>
      <h4>Serato cues & beatgrid <span className="badge ok" style={{ marginLeft: 6 }}>read-only</span></h4>
      <div className="list">
        {[...x.cues, ...x.loops].map((c) => (
          <div key={c.kind + c.slot} className="item" style={{ fontSize: 13 }}>
            <span className="dot" style={{ background: c.color }} />
            <span style={{ width: 54 }}>{c.kind === "loop" ? `Loop ${c.slot}` : `Cue ${c.slot}`}</span>
            <span className="num">{t(c.start_ms)}{c.end_ms != null ? ` – ${t(c.end_ms)}` : ""}</span>
            <span className="grow faint ellipsis">{c.name}{c.locked ? " (locked)" : ""}</span>
          </div>
        ))}
      </div>
      {x.beatgrid.length ? <p className="faint" style={{ fontSize: 12.5 }}>Beatgrid with {x.beatgrid.length} marker{x.beatgrid.length === 1 ? "" : "s"}{x.grid_bpm ? `, ${x.grid_bpm.toFixed(2)} BPM` : ""}. Kept exactly as Serato wrote it.</p> : null}
    </section>
  );
}
