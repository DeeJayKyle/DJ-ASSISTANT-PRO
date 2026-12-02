// Discovery: offline tools first (tracklist check, overplayed tracks, crate
// gaps), then opt-in online sources. Online results are untrusted text shown
// for you to judge; nothing is downloaded or added automatically.
import { useState } from "react";
import { Compass, ExternalLink, ListChecks, Repeat, Search } from "lucide-react";
import { api, openUrl } from "../lib/api";
import { plural } from "../lib/format";
import { bump, fail, go, toast, useStore } from "../lib/store";
import type { TracklistMatch } from "../lib/types";
import { Btn, Empty, Loading, Notice, useAsync } from "../components/ui";

export function DiscoveryPage() {
  const version = useStore((s) => s.version);
  const [tab, setTab] = useState<"tracklist" | "overplayed" | "gaps" | "online">("tracklist");
  return (
    <div className="page">
      <div className="page-head"><div className="grow"><h1>Discovery</h1><div className="sub">Find what you already own, what you play too often, and what's missing. Online sources are optional and only used when switched on in Settings.</div></div></div>
      <div className="tabs" role="tablist">
        {([["tracklist", "Check a tracklist"], ["overplayed", "Played a lot"], ["gaps", "Crate gaps"], ["online", "New releases"]] as const).map(([t, l]) => <button key={t} role="tab" aria-selected={tab === t} onClick={() => setTab(t)}>{l}</button>)}
      </div>
      {tab === "tracklist" ? <Tracklist /> : tab === "overplayed" ? <Overplayed v={version} /> : tab === "gaps" ? <Gaps v={version} /> : <OnlineItems v={version} />}
    </div>
  );
}

function Tracklist() {
  const [text, setText] = useState("");
  const [r, setR] = useState<TracklistMatch | null>(null);
  return (
    <div className="grid two" style={{ alignItems: "start" }}>
      <section className="card">
        <p className="muted">Paste a tracklist (one “Artist – Title” per line) to see what you already have. Runs offline.</p>
        <textarea className="input" rows={14} style={{ width: "100%" }} aria-label="Tracklist" value={text} onChange={(e) => setText(e.target.value)} placeholder={"Artist – Title\nArtist – Title"} />
        <Btn variant="primary" disabled={!text.trim()} onClick={() => api.matchTracklist(text).then(setR, fail)} style={{ marginTop: 8 }}><ListChecks size={15} />Check</Btn>
      </section>
      {r ? (
        <section className="card">
          <div className="row" style={{ gap: 8 }}><span className="badge ok">{r.owned} owned</span><span className="badge info">{r.possibly_owned} maybe</span><span className="badge warn">{r.missing} missing</span></div>
          <div className="list" style={{ marginTop: 8 }}>{r.lines.map((l) => (
            <div key={l.line} className="item"><span className={`dot ${l.status === "owned" ? "ok" : l.status === "missing" ? "warn" : "info"}`} /><span className="grow ellipsis">{l.text}</span>
              {l.track_id ? <Btn small variant="ghost" onClick={() => go("library", l.track_id!)}>Open</Btn> : l.status === "missing" && l.artist && l.title ? <Btn small variant="ghost" onClick={() => api.storeLinks(l.artist!, l.title!).then((s) => s[0] && openUrl(s[0].url), fail)}><ExternalLink size={13} />Find</Btn> : null}</div>
          ))}</div>
          <p className="faint" style={{ fontSize: 12.5 }}>{r.note}</p>
        </section>
      ) : null}
    </div>
  );
}

function Overplayed({ v }: { v: number }) {
  const o = useAsync(() => api.overplayed(), [v]);
  if (o.loading && !o.data) return <Loading />;
  if (!o.data?.length) return <Empty icon={<Repeat />} title="Nothing overplayed">Import your Serato history (Serato & exports) to see tracks you play a lot, with fresh alternatives.</Empty>;
  return <div className="grid">{o.data.map((x) => (
    <section key={x.track_id} className="card"><div className="row"><strong className="grow">{x.track}</strong><span className="badge warn">{plural(x.plays, "play")}</span></div>
      <div className="list">{x.alternatives.map((a) => <div key={a.track_id} className="item"><button className="btn ghost small grow" style={{ textAlign: "left" }} onClick={() => go("library", a.track_id)}>{a.track}</button><span className="faint">{plural(a.plays, "play")}</span></div>)}</div></section>
  ))}</div>;
}

function Gaps({ v }: { v: number }) {
  const crates = useAsync(() => api.listCrates(), [v]);
  const [id, setId] = useState<number | null>(null);
  const gaps = useAsync(() => (id ? api.crateGaps(id) : Promise.resolve(null)), [id]);
  const fit = useAsync(() => (id ? api.crateFit(id) : Promise.resolve(null)), [id]);
  return (
    <section className="card">
      <select className="input" aria-label="Crate" value={id ?? ""} onChange={(e) => setId(e.target.value ? Number(e.target.value) : null)}><option value="">Choose a crate…</option>{(crates.data ?? []).map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select>
      {gaps.data ? (
        <div className="grid two" style={{ marginTop: 12 }}>
          <div><h4>Could also fit (from your library)</h4><div className="list">{(fit.data ?? []).slice(0, 15).map((r) => <div key={r.track_id} className="item"><div className="grow"><button className="btn ghost small" onClick={() => go("library", r.track_id)}>{r.track}</button><div className="faint" style={{ fontSize: 12 }}>{r.reasons.join(" · ")}</div></div><Btn small onClick={() => api.crateAdd(id!, [r.track_id]).then(() => { toast("Added."); bump(); }, fail)}>Add</Btn></div>)}</div></div>
          <div><h4>Gaps</h4>{gaps.data.missing_bpm || gaps.data.missing_energy ? <Notice kind="info">{gaps.data.missing_bpm} without BPM, {gaps.data.missing_energy} without energy.</Notice> : null}
            <div className="list">{gaps.data.artists.slice(0, 10).map((a) => <div key={a.artist} className="item"><span className="grow">{a.artist}</span><span className="faint">{a.reason}</span></div>)}</div></div>
        </div>
      ) : id ? <Loading lines={3} /> : null}
    </section>
  );
}

function OnlineItems({ v }: { v: number }) {
  const services = useAsync(() => api.services(), [v]);
  const items = useAsync(() => api.discoveryItems("new"), [v]);
  const lastfm = services.data?.find((s) => s.id === "lastfm");
  if (!lastfm?.enabled) return <Empty icon={<Compass />} title="Online discovery is off" action={<Btn onClick={() => go("settings")}>Open Settings</Btn>}>Switch on Last.fm in Settings → Online services to get similar artists and new releases. It sends only the artist and track names you choose.</Empty>;
  return (
    <section className="card">
      <div className="row"><span className="grow muted">Suggestions from online sources. Treat them as leads to check.</span><Btn small onClick={() => api.refreshReleases().then(() => { toast("Checking in the background."); bump(); }, fail)}><Search size={13} />Refresh</Btn></div>
      {items.loading && !items.data ? <Loading /> : <div className="list">{(items.data ?? []).map((d) => (
        <div key={d.id} className="item"><div className="grow"><div>{d.artist} – {d.title}</div><div className="faint" style={{ fontSize: 12 }}>{d.reason} · {d.source}{d.ownership !== "missing" ? ` · ${d.ownership.replace("_", " ")}` : ""}</div></div>
          {d.url?.startsWith("https://") ? <Btn small variant="ghost" onClick={() => openUrl(d.url!)}><ExternalLink size={13} /></Btn> : null}
          <Btn small onClick={() => api.discoveryStatus(d.id, "wishlist").then(bump, fail)}>Wishlist</Btn><Btn small variant="ghost" onClick={() => api.discoveryStatus(d.id, "dismissed").then(bump, fail)}>Dismiss</Btn></div>
      ))}</div>}
    </section>
  );
}
