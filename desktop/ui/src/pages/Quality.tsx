// Quality & upgrades: low-bitrate files (default below 128 kbps, never
// flagging lossless or unknown bitrates), spectrum clues from the worker,
// and links to legitimate stores for a better copy. Bitrate is a clue only.
import { useState } from "react";
import { ExternalLink, Gauge, Headphones } from "lucide-react";
import { api, call, openUrl } from "../lib/api";

import { go, useStore } from "../lib/store";
import { TrackTable } from "../components/TrackTable";
import { Compare } from "../components/Compare";
import { Btn, Dialog, Empty, Loading, Notice, useAsync, type MenuItem } from "../components/ui";

interface SpecRow { track_id: number; artist: string | null; title: string | null; format: string | null; bitrate_kbps: number | null; cutoff_hz: number | null; reading: string; confidence: number | null; note: string; current: boolean }

export function QualityPage() {
  const settings = useStore((s) => s.settings);
  const version = useStore((s) => s.version);
  const [tab, setTab] = useState<"low" | "spectrum">("low");
  const [sort, setSort] = useState<string | null>("bitrate");
  const [desc, setDesc] = useState(false);
  const [links, setLinks] = useState<{ artist: string; title: string } | null>(null);
  const [compare, setCompare] = useState<number[] | null>(null);
  const [reading, setReading] = useState("low_cutoff");
  const spec = useAsync(() => call<{ rows: SpecRow[]; counts: Record<string, number> }>("spectrum_list", { reading: reading || null }), [reading, version]);
  const threshold = settings?.low_bitrate_kbps ?? 128;

  const menu = (ids: number[]): MenuItem[] => [
    { label: "Find a better copy…", disabled: ids.length !== 1, onClick: () => api.trackDetail(ids[0]).then((d) => setLinks({ artist: d.row.artist ?? "", title: d.row.title ?? "" })) },
    { label: "Compare side by side", disabled: ids.length < 2 || ids.length > 4, onClick: () => setCompare(ids) },
  ];

  return (
    <div className="page" style={{ display: "flex", flexDirection: "column" }}>
      <div className="page-head">
        <div className="grow">
          <h1>Quality & upgrades</h1>
          <div className="sub">Files below {threshold} kbps are listed (change this in Settings). Lossless files and files with an unknown bitrate are never flagged. Bitrate and spectrum readings are clues to check by ear, not proof.</div>
        </div>
      </div>
      <div className="tabs" role="tablist">
        <button role="tab" aria-selected={tab === "low"} onClick={() => setTab("low")}>Low bitrate</button>
        <button role="tab" aria-selected={tab === "spectrum"} onClick={() => setTab("spectrum")}>Spectrum clues {spec.data?.counts?.low_cutoff ? <span className="faint num">{spec.data.counts.low_cutoff}</span> : null}</button>
      </div>
      {tab === "low" ? (
        <TrackTable label="Low-bitrate tracks" query={{ filters: { match: "all", rules: [{ kind: "condition", field: "quality", op: "equals", value: "low_bitrate" }] } }} sort={sort} desc={desc} onSort={(s, d) => { setSort(s); setDesc(d); }} onOpen={(id) => go("library", id)} menu={menu} />
      ) : (
        <>
          <div className="row" style={{ marginBottom: 10 }}>
            <select className="input" aria-label="Reading" value={reading} onChange={(e) => setReading(e.target.value)}>
              <option value="low_cutoff">Early cut-off (below 16.5 kHz)</option><option value="cutoff">Cut-off below the top of the range</option><option value="full_band">Full band</option><option value="">All checked</option>
            </select>
            <span className="grow" />
            <Btn onClick={() => go("analysis")}><Gauge size={15} />Run spectrum check</Btn>
          </div>
          {spec.loading && !spec.data ? <Loading /> : !spec.data?.rows.length ? (
            <Empty icon={<Gauge />} title="No spectrum results here">Run the spectrum check from Analysis. It needs the analysis worker.</Empty>
          ) : (
            <div className="card" style={{ padding: 0, overflow: "auto" }}>
              <table className="layers">
                <thead><tr><th>Track</th><th>Format</th><th>Content up to</th><th>Sure</th><th>Reading</th><th /></tr></thead>
                <tbody>{spec.data.rows.map((r) => (
                  <tr key={r.track_id}>
                    <td><button className="btn ghost small" onClick={() => go("library", r.track_id)}>{r.artist} – {r.title}</button></td>
                    <td>{r.format?.toUpperCase()} {r.bitrate_kbps ? `${r.bitrate_kbps}k` : ""}</td>
                    <td className="num">{r.cutoff_hz != null ? `${(r.cutoff_hz / 1000).toFixed(1)} kHz` : "—"}</td>
                    <td className="num">{r.confidence != null ? `${Math.round(r.confidence * 100)}%` : ""}</td>
                    <td className="faint" style={{ maxWidth: 360 }}>{r.note}{r.current ? "" : " (file changed since; re-check)"}</td>
                    <td><Btn small onClick={() => setLinks({ artist: r.artist ?? "", title: r.title ?? "" })}>Better copy</Btn></td>
                  </tr>
                ))}</tbody>
              </table>
            </div>
          )}
        </>
      )}
      <div className="row" style={{ marginTop: 10 }}><Headphones size={14} /><span className="faint">Select 2–4 tracks and right-click to compare them side by side with matched loudness.</span></div>
      {links ? <StoreLinks {...links} onClose={() => setLinks(null)} /> : null}
      {compare ? <Compare ids={compare} onClose={() => setCompare(null)} /> : null}
    </div>
  );
}

function StoreLinks({ artist, title, onClose }: { artist: string; title: string; onClose: () => void }) {
  const l = useAsync(() => api.storeLinks(artist, title), [artist, title]);
  return (
    <Dialog title={`Find a better copy of ${artist} – ${title}`} onClose={onClose}>
      <p className="muted">These open a search on legitimate stores in your browser. DJ Assistant sends nothing until you click one, and never downloads or replaces files.</p>
      {l.loading ? <Loading lines={3} /> : <div className="list">{(l.data ?? []).map((s) => <div key={s.url} className="item"><span className="grow">{s.store}</span><Btn small onClick={() => openUrl(s.url)}><ExternalLink size={13} />Open</Btn></div>)}</div>}
      <Notice>After buying a better copy, add it to a music folder and rescan. Use Duplicates to compare and Files to retire the old copy safely.</Notice>
    </Dialog>
  );
}
