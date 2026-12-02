// Versions: the clean, explicit, remix, extended and other versions of each
// song, grouped apart from true duplicates, with side-by-side listening.
// Read only.
import { useState } from "react";
import { Headphones, Layers } from "lucide-react";
import { bytes, duration } from "../lib/format";
import { go, useStore } from "../lib/store";
import { tools } from "../lib/tools";
import { Compare } from "../components/Compare";
import { Btn, Empty, ErrorState, Loading, Notice, useAsync } from "../components/ui";

export function VersionsPage() {
  const version = useStore((s) => s.version);
  const [q, setQ] = useState("");
  const [applied, setApplied] = useState("");
  const works = useAsync(() => tools.versions(applied), [version, applied]);
  const [compare, setCompare] = useState<number[] | null>(null);
  const [onlyCopies, setOnlyCopies] = useState(false);
  const shown = (works.data ?? []).filter((w) => !onlyCopies || w.has_copies);
  return (
    <div className="page">
      <div className="page-head">
        <div className="grow">
          <h1>Versions</h1>
          <div className="sub">Songs you have in more than one version (original, clean, explicit, remix, extended, edit…). These are kept apart from true duplicates. Versions come from your own labels first, then the title.</div>
        </div>
      </div>
      <div className="row wrap" style={{ marginBottom: 12 }}>
        <input className="input grow" placeholder="Filter by artist or title" value={q} onChange={(e) => setQ(e.target.value)} onKeyDown={(e) => e.key === "Enter" && setApplied(q)} aria-label="Filter versions" />
        <Btn onClick={() => setApplied(q)}>Filter</Btn>
        <label className="row"><input type="checkbox" checked={onlyCopies} onChange={(e) => setOnlyCopies(e.target.checked)} />Only songs where a version has copies</label>
      </div>
      {works.loading && !works.data ? <Loading /> : works.error ? <ErrorState error={works.error} retry={works.reload} /> : !shown.length ? (
        <Empty icon={<Layers />} title="No songs with several versions">Songs appear here when you have two or more versions of the same artist and title.</Empty>
      ) : (
        <div className="grid">
          {shown.slice(0, 300).map((w) => (
            <section key={w.key} className="card">
              <div className="row wrap">
                <strong className="grow">{w.artist} – <span style={{ textTransform: "capitalize" }}>{w.title}</span></strong>
                {w.has_copies ? <Btn small variant="ghost" onClick={() => go("duplicates")}>Some versions have copies: review in Duplicates</Btn> : null}
                <Btn small onClick={() => setCompare(w.versions.map((v) => v.tracks[0].id).slice(0, 4))}><Headphones size={13} />Listen side by side</Btn>
              </div>
              <table className="layers" style={{ marginTop: 8 }}>
                <thead><tr><th>Version</th><th>Clean/explicit</th><th>File</th><th>Format</th><th>Length</th><th>Size</th><th /></tr></thead>
                <tbody>{w.versions.flatMap((v) => v.tracks.map((t, i) => (
                  <tr key={t.id}>
                    <td>{i === 0 ? <><strong>{v.family}</strong>{v.detail ? <span className="faint"> · {v.detail}</span> : null}{v.tracks.length > 1 ? <span className="badge warn" style={{ marginLeft: 6 }}>{v.tracks.length} copies</span> : null}</> : null}</td>
                    <td>{i === 0 ? (v.clean_explicit ?? <span className="faint">unknown</span>) : null}</td>
                    <td className="mono ellipsis" style={{ maxWidth: 360, fontSize: 12 }} title={t.path}>{t.file_name}</td>
                    <td>{t.format?.toUpperCase()} {t.bitrate_kbps ? `${t.bitrate_kbps}k` : ""}</td>
                    <td className="num">{duration(t.duration_ms)}</td>
                    <td className="num">{bytes(t.file_size)}</td>
                    <td><Btn small variant="ghost" onClick={() => go("library", t.id)}>Details</Btn></td>
                  </tr>
                )))}</tbody>
              </table>
            </section>
          ))}
          {shown.length > 300 ? <div className="faint">Showing 300 of {shown.length}. Use the filter to narrow it down.</div> : null}
        </div>
      )}
      <Notice>A wrong version label? Fix it in the track's details (Version, Clean/explicit). Your label always wins over the title.</Notice>
      {compare ? <Compare ids={compare} onClose={() => setCompare(null)} /> : null}
    </div>
  );
}
