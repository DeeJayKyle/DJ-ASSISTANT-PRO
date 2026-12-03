import { useEffect, useMemo, useState } from "react";
import { ListMusic, Music2, Terminal } from "lucide-react";
import { api } from "../lib/api";
import { go, setPrefs, setState, getState, type Page } from "../lib/store";
import type { Crate, TrackRow } from "../lib/types";

interface Hit { kind: "track" | "crate" | "cmd"; label: string; sub?: string; run: () => void }

const COMMANDS: { label: string; page?: Page; run?: () => void; words: string }[] = [
  { label: "Go to Home", page: "home", words: "home dashboard overview" },
  { label: "Go to Tracks", page: "library", words: "library tracks songs" },
  { label: "Go to Crates", page: "crates", words: "crates playlists smart" },
  { label: "Add a music folder / scan", page: "sources", words: "scan folder drive add root rescan" },
  { label: "Analyse tracks (BPM, key, energy)", page: "analysis", words: "analyse analysis bpm key energy waveform" },
  { label: "Review suggested changes", page: "review", words: "suggestions review approve reject undo" },
  { label: "Find duplicates", page: "duplicates", words: "duplicates copies hash" },
  { label: "Missing tracks: find moved or renamed songs", page: "missing", words: "missing moved renamed relink lost location" },
  { label: "Versions: clean, explicit, remix, extended", page: "versions", words: "versions clean explicit remix extended edit compare" },
  { label: "Crate manager: empty and hidden crates", page: "cratemanager", words: "crate manager empty hidden tidy merge tree serato" },
  { label: "Playlist to crate (Spotify, CSV, M3U)", page: "playlist", words: "playlist spotify csv m3u match missing crate" },
  { label: "Riddims", page: "riddims", words: "riddim dancehall reggae group" },
  { label: "Backup & restore, move library to a new drive", page: "backups", words: "backup restore test safety move migrate drive copy" },
  { label: "New music intake", page: "intake", words: "new music intake downloads inbox import promo" },
  { label: "Tag editor: batch edit track info, cue points", page: "tags", words: "tag editor batch edit genre artist fill find replace cue points loops" },
  { label: "USB & rekordbox: copy crates to a drive", page: "usb", words: "usb rekordbox cdj pioneer drive export copy crates xml" },
  { label: "Low bitrate & upgrades", page: "quality", words: "quality bitrate upgrade spectrum compare" },
  { label: "Library health", page: "health", words: "health missing metadata errors offline" },
  { label: "Build a set", page: "sets", words: "set plan order gig prep" },
  { label: "Discovery", page: "discovery", words: "discover recommendations tracklist gaps" },
  { label: "Serato import & exports", page: "serato", words: "serato rekordbox export m3u csv crate import" },
  { label: "File changes, history & recovery", page: "files", words: "rename move organise tags write undo recovery journal holding" },
  { label: "Import from DJ Assistant 2.x", page: "migrate", words: "migrate import flutter old catalogue" },
  { label: "Settings", page: "settings", words: "settings preferences theme privacy online ai" },
  { label: "Toggle light / dark theme", run: () => setPrefs({ theme: getState().prefs.theme === "light" ? "dark" : "light" }), words: "theme dark light" },
  { label: "Show / hide the assistant", run: () => setPrefs({ sideMode: getState().prefs.sideMode === "hidden" ? "open" : "hidden" }), words: "assistant chat ai panel" },
];

export function Palette({ onClose }: { onClose: () => void }) {
  const [q, setQ] = useState("");
  const [tracks, setTracks] = useState<TrackRow[]>([]);
  const [crates, setCrates] = useState<Crate[]>([]);
  const [sel, setSel] = useState(0);
  useEffect(() => {
    api.listCrates().then(setCrates, () => undefined);
  }, []);
  useEffect(() => {
    if (q.trim().length < 2) {
      setTracks([]);
      return;
    }
    const t = setTimeout(() => api.search({ text: q, limit: 8, offset: 0 }).then((r) => setTracks(r.rows), () => setTracks([])), 120);
    return () => clearTimeout(t);
  }, [q]);
  const hits = useMemo<Hit[]>(() => {
    const ql = q.toLowerCase().trim();
    const cmds = COMMANDS.filter((c) => !ql || c.label.toLowerCase().includes(ql) || c.words.includes(ql)).slice(0, ql ? 6 : 8);
    const out: Hit[] = [];
    for (const t of tracks) out.push({ kind: "track", label: t.title ?? t.file_name, sub: [t.artist, t.genre, t.bpm ? `${Math.round(t.bpm)} BPM` : null].filter(Boolean).join(" · "), run: () => setState({ drawer: t.id }) });
    for (const c of crates.filter((c) => ql && c.name.toLowerCase().includes(ql)).slice(0, 5)) out.push({ kind: "crate", label: c.name, sub: `${c.kind === "smart" ? "Smart crate" : "Crate"} · ${c.track_count} tracks`, run: () => go("crates", c.id) });
    for (const c of cmds) out.push({ kind: "cmd", label: c.label, run: () => (c.page ? go(c.page) : c.run?.()) });
    return out;
  }, [q, tracks, crates]);
  useEffect(() => setSel(0), [hits.length]);
  const run = (h: Hit | undefined) => {
    if (!h) return;
    onClose();
    h.run();
  };
  return (
    <div className="overlay" onMouseDown={(e) => e.target === e.currentTarget && onClose()}>
      <div className="dialog palette" role="dialog" aria-modal="true" aria-label="Search and commands">
        <input
          autoFocus
          className="input"
          placeholder="Search tracks, crates and commands"
          value={q}
          aria-label="Search"
          aria-controls="palette-results"
          aria-activedescendant={`pal-${sel}`}
          onChange={(e) => setQ(e.target.value)}
          onKeyDown={(e) => {
            if (e.key === "Escape") onClose();
            else if (e.key === "ArrowDown") { e.preventDefault(); setSel((s) => Math.min(hits.length - 1, s + 1)); }
            else if (e.key === "ArrowUp") { e.preventDefault(); setSel((s) => Math.max(0, s - 1)); }
            else if (e.key === "Enter") run(hits[sel]);
          }}
        />
        <div className="results" id="palette-results" role="listbox">
          {hits.length === 0 ? <div className="faint" style={{ padding: 12 }}>No matches.</div> : null}
          {hits.map((h, i) => (
            <button key={i} id={`pal-${i}`} role="option" aria-selected={i === sel} onMouseEnter={() => setSel(i)} onClick={() => run(h)}>
              {h.kind === "track" ? <Music2 size={15} /> : h.kind === "crate" ? <ListMusic size={15} /> : <Terminal size={15} />}
              <span className="grow ellipsis">{h.label}</span>
              {h.sub ? <span className="faint ellipsis" style={{ maxWidth: "45%" }}>{h.sub}</span> : null}
            </button>
          ))}
        </div>
      </div>
    </div>
  );
}
