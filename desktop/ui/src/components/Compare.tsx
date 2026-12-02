// Side-by-side listening for two or more copies. Optional loudness matching
// uses the measured integrated loudness to turn the louder copy down, so the
// comparison isn't won by volume. Playback only reads the files.
import { useEffect, useRef, useState } from "react";
import { Pause, Play } from "lucide-react";
import { api, trackUrl } from "../lib/api";
import { bytes, duration } from "../lib/format";
import type { TrackDetail } from "../lib/types";
import { Dialog, Loading, Notice, Switch } from "./ui";

export function gainFor(lufs: (number | null)[], i: number): number {
  const known = lufs.filter((x): x is number => x != null);
  const me = lufs[i];
  if (me == null || known.length < 2) return 1;
  const quietest = Math.min(...known);
  return Math.pow(10, (quietest - me) / 20); // only ever turns down
}

export function Compare({ ids, onClose }: { ids: number[]; onClose: () => void }) {
  const [details, setDetails] = useState<TrackDetail[] | null>(null);
  const [match, setMatch] = useState(true);
  const [playing, setPlaying] = useState<number | null>(null);
  const [pos, setPos] = useState(0);
  const refs = useRef<(HTMLAudioElement | null)[]>([]);

  useEffect(() => { Promise.all(ids.map((id) => api.trackDetail(id))).then(setDetails, () => setDetails([])); }, [ids.join(",")]); // eslint-disable-line react-hooks/exhaustive-deps
  const lufs = (details ?? []).map((d) => d.analysis?.loudness_lufs ?? null);
  useEffect(() => { refs.current.forEach((a, i) => { if (a) a.volume = match ? gainFor(lufs, i) : 1; }); });
  useEffect(() => () => refs.current.forEach((a) => a?.pause()), []);

  const play = (i: number) => {
    // Switch at the same position so the copies can be A/B'd.
    refs.current.forEach((a, j) => { if (a && j !== i) a.pause(); });
    const a = refs.current[i];
    if (!a) return;
    if (playing === i) { a.pause(); setPlaying(null); return; }
    try { a.currentTime = pos; } catch { /* not seekable yet */ }
    a.play().then(() => setPlaying(i), () => setPlaying(null));
  };

  return (
    <Dialog wide title="Compare copies" onClose={onClose}>
      {!details ? <Loading /> : (
        <>
          <Switch checked={match} onChange={setMatch} label="Match loudness" hint={lufs.filter((x) => x != null).length >= 2 ? "The louder copy is turned down to the quietest measured loudness." : "Run analysis on these tracks to measure loudness first."} />
          <div className="grid two" style={{ marginTop: 12 }}>
            {details.map((d, i) => (
              <div key={d.row.id} className="card flat">
                <div className="row"><button className="btn icon" aria-label={playing === i ? "Pause" : `Play copy ${i + 1}`} onClick={() => play(i)}>{playing === i ? <Pause size={15} /> : <Play size={15} />}</button><strong className="grow ellipsis">{String.fromCharCode(65 + i)}. {d.row.artist} – {d.row.title}</strong></div>
                <dl className="kv" style={{ marginTop: 8 }}>
                  <dt>Format</dt><dd>{d.row.format?.toUpperCase()} {d.row.bitrate_kbps ? `${d.row.bitrate_kbps} kbps` : ""} {d.row.lossless ? "(lossless)" : ""}</dd>
                  <dt>Length</dt><dd>{duration(d.row.duration_ms)}</dd>
                  <dt>Size</dt><dd>{bytes(d.row.file_size)}</dd>
                  <dt>Loudness</dt><dd>{lufs[i] != null ? `${lufs[i]!.toFixed(1)} LUFS${match && gainFor(lufs, i) < 0.99 ? ` (turned down ${(-20 * Math.log10(gainFor(lufs, i))).toFixed(1)} dB)` : ""}` : "not measured"}</dd>
                  <dt>Peak</dt><dd>{d.analysis?.peak_dbfs != null ? `${d.analysis.peak_dbfs.toFixed(1)} dBFS${d.analysis.clipped_runs ? `, ${d.analysis.clipped_runs} clipped runs` : ""}` : "—"}</dd>
                  <dt>File</dt><dd className="mono" style={{ fontSize: 12 }}>{d.row.path}</dd>
                </dl>
                <audio ref={(el) => { refs.current[i] = el; }} src={trackUrl(d.row.id)} preload="metadata" onTimeUpdate={(e) => { if (playing === i) setPos(e.currentTarget.currentTime); }} onEnded={() => setPlaying(null)} />
              </div>
            ))}
          </div>
          <Notice>Bitrate and file size are clues, not proof of quality. Trust your ears. Nothing is replaced or deleted from here.</Notice>
        </>
      )}
    </Dialog>
  );
}
