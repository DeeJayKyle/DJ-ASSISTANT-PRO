// Playlist to crate: match a Spotify playlist, a pasted list, a CSV or an M3U
// against the music you own, create a crate from the matches and show what's
// missing (with store links). Matching is offline except for the Spotify link.
import { useMemo, useState } from "react";
import { Copy, ExternalLink, ListPlus, ListChecks } from "lucide-react";
import { api, openUrl } from "../lib/api";
import { plural } from "../lib/format";
import { bump, fail, go, toast } from "../lib/store";
import { tools, type PlaylistMatch } from "../lib/tools";
import { Btn, Notice } from "../components/ui";

const FORMAT = { text: "pasted list", csv: "CSV", m3u: "M3U playlist", spotify: "Spotify playlist" } as const;

export function PlaylistPage() {
  const [text, setText] = useState("");
  const [link, setLink] = useState("");
  const [r, setR] = useState<PlaylistMatch | null>(null);
  const [ticked, setTicked] = useState<Set<number>>(new Set());
  const [name, setName] = useState("");
  const [busy, setBusy] = useState(false);

  const take = (m: PlaylistMatch) => {
    setR(m);
    setTicked(new Set(m.lines.filter((l) => l.status === "owned").map((l) => l.line)));
    if (m.playlist_name && !name) setName(m.playlist_name);
  };
  const lineKey = (l: PlaylistMatch["lines"][number], i: number) => l.line ?? 100000 + i;
  const run = async (f: () => Promise<PlaylistMatch>) => { setBusy(true); try { const m = await f(); m.lines.forEach((l, i) => { if (l.line == null) l.line = 100000 + i; }); take(m); } catch (e) { fail(e); } finally { setBusy(false); } };
  const ids = useMemo(() => (r?.lines ?? []).filter((l) => ticked.has(l.line) && l.track_id).map((l) => l.track_id!), [r, ticked]);
  const missing = (r?.lines ?? []).filter((l) => l.status === "missing");
  const create = () => tools.playlistCreateCrate(name.trim() || "New playlist", ids).then((c) => {
    toast(`Crate “${name.trim() || "New playlist"}” created with ${plural(c.added, "track")}.`, "info", { label: "Open", run: () => go("crates", c.crate_id) });
    bump();
  }, fail);
  const copyMissing = () => navigator.clipboard.writeText(missing.map((l) => l.text).join("\n")).then(() => toast(`Copied ${plural(missing.length, "missing track")}.`), fail);

  return (
    <div className="page">
      <div className="page-head">
        <div className="grow">
          <h1>Playlist to crate</h1>
          <div className="sub">Match a playlist against the music you already own, make a crate from the matches and see what's missing. Different versions (remix, clean, extended) are never counted as the same track.</div>
        </div>
      </div>
      <div className="grid two" style={{ alignItems: "start" }}>
        <section className="card">
          <h3>Spotify playlist</h3>
          <div className="row">
            <input className="input grow" placeholder="https://open.spotify.com/playlist/…" value={link} onChange={(e) => setLink(e.target.value)} aria-label="Spotify playlist link" />
            <Btn busy={busy} disabled={!link.trim()} onClick={() => run(() => tools.playlistSpotify(link))}>Fetch</Btn>
          </div>
          <p className="faint" style={{ fontSize: 12.5 }}>Uses your Spotify app keys from Settings → Online services and only sends the playlist link. Spotify lets apps read public playlists made by people, not its own editorial or personalised mixes; for those, export a CSV (for example with Exportify) and paste it below.</p>
          <h3 style={{ marginTop: 16 }}>Or paste a list, CSV or M3U</h3>
          <textarea className="input" rows={12} style={{ width: "100%" }} aria-label="Playlist text" value={text} onChange={(e) => setText(e.target.value)} placeholder={"Artist – Title (one per line)\nor a CSV with Track Name and Artist columns\nor the contents of an .m3u file"} />
          <div className="row" style={{ marginTop: 8 }}>
            <Btn variant="primary" busy={busy} disabled={!text.trim()} onClick={() => run(() => tools.playlistMatch(text))}><ListChecks size={15} />Match</Btn>
          </div>
        </section>
        {r ? (
          <section className="card">
            <div className="row wrap" style={{ gap: 8 }}>
              <span className="faint">Read as {FORMAT[r.format]}{r.playlist_name ? ` “${r.playlist_name}”` : ""}:</span>
              <span className="badge ok">{r.owned} owned</span><span className="badge info">{r.possibly_owned} maybe</span><span className="badge warn">{r.missing} missing</span>{r.unknown ? <span className="badge">{r.unknown} unreadable</span> : null}
            </div>
            <div className="row" style={{ marginTop: 10 }}>
              <input className="input grow" placeholder="Crate name" value={name} onChange={(e) => setName(e.target.value)} aria-label="Crate name" />
              <Btn variant="primary" disabled={!ids.length} onClick={create}><ListPlus size={15} />Create crate ({ids.length})</Btn>
            </div>
            <div className="list" style={{ marginTop: 8, maxHeight: 520, overflow: "auto" }}>{r.lines.map((l, i) => (
              <div key={lineKey(l, i)} className="item">
                {l.track_id ? <input type="checkbox" checked={ticked.has(l.line)} onChange={() => setTicked((s) => { const n = new Set(s); if (n.has(l.line)) n.delete(l.line); else n.add(l.line); return n; })} aria-label={`Include ${l.text}`} /> : <span style={{ width: 13 }} />}
                <span className={`dot ${l.status === "owned" ? "ok" : l.status === "missing" ? "warn" : "info"}`} />
                <span className="grow col" style={{ minWidth: 0 }}>
                  <span className="ellipsis">{l.text}</span>
                  {l.match && l.status !== "owned" ? <span className="faint ellipsis" style={{ fontSize: 12 }}>You have: {l.match}{l.note ? ` · ${l.note}` : ""}</span> : null}
                </span>
                {l.track_id ? <Btn small variant="ghost" onClick={() => go("library", l.track_id!)}>Open</Btn> : l.status === "missing" && l.artist && l.title ? <Btn small variant="ghost" onClick={() => api.storeLinks(l.artist!, l.title!).then((s) => s[0] && openUrl(s[0].url), fail)}><ExternalLink size={13} />Find</Btn> : null}
              </div>
            ))}</div>
            {missing.length ? <Btn small style={{ marginTop: 8 }} onClick={copyMissing}><Copy size={13} />Copy missing list</Btn> : null}
            <Notice>“Maybe” matches are a different version or a looser artist match; tick them only if they're the track you want. Creating the crate changes DJ Assistant only, not Serato or your files.</Notice>
          </section>
        ) : null}
      </div>
    </div>
  );
}
