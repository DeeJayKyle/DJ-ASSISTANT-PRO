// Serato & exports. Serato's library, crates and history are only ever read.
// New crates are exported only to a folder you choose, never overwriting.
import { useState } from "react";
import { Database, Disc3, Download, FileText, FolderSearch, History, ListMusic } from "lucide-react";
import { api, call, isDesktop, pickFile, pickFolder, pickSave } from "../lib/api";
import { dateTime, plural } from "../lib/format";
import { bump, fail, go, toast, useStore } from "../lib/store";
import { Btn, Dialog, Loading, Notice, useAsync } from "../components/ui";

interface Found { path: string; has_database: boolean; crates: number; modified: number | null }
interface Diff { track_id: number; artist: string | null; title: string | null; serato: { bpm: number | null; key: string | null; genre: string | null }; catalogue: { bpm: number | null; key: string | null; genre: string | null } }

async function choose(title: string): Promise<string | null> {
  if (isDesktop()) return pickFolder(title);
  const p = window.prompt(`${title} (type the full path)`); // dev/e2e browser only
  return p?.trim() || null;
}

export function SeratoPage() {
  const version = useStore((s) => s.version);
  const found = useAsync(() => call<Found[]>("serato_detect"), [version]);
  const sum = useAsync(() => call<{ tracks: number; matched: number; imported_at: number | null }>("serato_summary"), [version]);
  const diffs = useAsync(() => call<Diff[]>("serato_differences", { limit: 300 }), [version]);
  const [busy, setBusy] = useState<string | null>(null);
  const [report, setReport] = useState<{ title: string; lines: string[] } | null>(null);
  const [exportTo, setExportTo] = useState<"serato" | null>(null);

  const run = async (key: string, f: () => Promise<void>) => { setBusy(key); try { await f(); } catch (e) { fail(e); } finally { setBusy(null); } };
  const importLib = (path: string) => run("lib" + path, async () => {
    const r = await call<{ tracks: number; matched: number; unmatched: number; missing_in_serato: number; note: string; unmatched_examples: string[] }>("serato_import_library", { path });
    setReport({ title: "Serato library read", lines: [`${r.tracks.toLocaleString()} tracks in Serato, ${r.matched.toLocaleString()} matched to your catalogue, ${r.unmatched.toLocaleString()} not found here.`, `${r.missing_in_serato} marked missing by Serato.`, r.note, ...r.unmatched_examples.slice(0, 5).map((x) => `Not found: ${x}`)] });
    bump();
  });
  const importCrates = (path: string) => run("crates" + path, async () => {
    const r = await api.seratoImport(path);
    setReport({ title: "Serato crates copied", lines: [`${plural(r.crates.length, "crate")} copied into DJ Assistant as your own crates.`, ...r.crates.slice(0, 12).map((c) => `${c.crate}: ${c.matched}/${c.tracks} matched`), r.note] });
    bump();
  });

  return (
    <div className="page">
      <div className="page-head">
        <div className="grow">
          <h1>Serato & exports</h1>
          <div className="sub">DJ Assistant reads Serato's library, crates, cue points, loops and beatgrids. It never changes Serato's database, crates, history or settings. Moving or renaming files outside Serato breaks its links to them.</div>
        </div>
      </div>
      <div className="grid two" style={{ alignItems: "start" }}>
        <section className="card">
          <div className="card-head"><FolderSearch size={16} /><h3 className="grow">Serato folders found</h3><Btn small onClick={async () => { const p = await choose("Choose a _Serato_ folder"); if (p) { importLib(p); } }}>Choose folder…</Btn></div>
          {found.loading && !found.data ? <Loading lines={2} /> : !found.data?.length ? <p className="muted">No _Serato_ folder found in your Music folder or at the top of your library drives. Choose one manually.</p> : (
            <div className="list">{found.data.map((f) => (
              <div key={f.path} className="item" style={{ flexWrap: "wrap" }}>
                <Disc3 size={16} />
                <div className="grow" style={{ minWidth: 0 }}><div className="mono ellipsis" style={{ fontSize: 12.5 }} title={f.path}>{f.path}</div><div className="faint" style={{ fontSize: 12 }}>{f.has_database ? "library" : "no library file"} · {plural(f.crates, "crate")}{f.modified ? ` · changed ${dateTime(f.modified)}` : ""}</div></div>
                <Btn small disabled={!f.has_database} busy={busy === "lib" + f.path} onClick={() => importLib(f.path)}><Database size={13} />Read library</Btn>
                <Btn small disabled={!f.crates} busy={busy === "crates" + f.path} onClick={() => importCrates(f.path)}><ListMusic size={13} />Copy crates</Btn>
              </div>
            ))}</div>
          )}
          <Notice>Reading is safe while Serato is open. Copied crates become ordinary DJ Assistant crates; edit them freely without touching Serato.</Notice>
        </section>
        <section className="card">
          <div className="card-head"><Database size={16} /><h3 className="grow">What Serato knows</h3></div>
          {sum.data?.tracks ? <p>{sum.data.tracks.toLocaleString()} Serato tracks read, {sum.data.matched.toLocaleString()} matched. Last read {dateTime(sum.data.imported_at)}.</p> : <p className="muted">Read a Serato library to compare its BPM, key and genre with your catalogue.</p>}
          {diffs.data?.length ? (
            <div style={{ maxHeight: 300, overflow: "auto" }}>
              <table className="layers"><thead><tr><th>Track</th><th>Serato</th><th>DJ Assistant</th></tr></thead>
                <tbody>{diffs.data.map((d) => (
                  <tr key={d.track_id}><td><button className="btn ghost small" onClick={() => go("library", d.track_id)}>{d.artist} – {d.title}</button></td>
                    <td>{fmt(d.serato)}</td><td>{fmt(d.catalogue)}</td></tr>
                ))}</tbody></table>
            </div>
          ) : sum.data?.tracks ? <p className="muted">No differences in BPM, key or genre.</p> : null}
          <p className="faint" style={{ fontSize: 12.5 }}>Cue points, loops and beatgrids for a track are shown in its details panel.</p>
        </section>
        <section className="card">
          <div className="card-head"><Download size={16} /><h3 className="grow">Export crates</h3></div>
          <div className="list">
            <div className="item"><span className="grow">Serato crates<div className="faint" style={{ fontSize: 12 }}>New .crate files in a _Serato_ folder you choose. Existing crates are never overwritten; a name clash gets “(DJ Assistant)”.</div></span><Btn small onClick={() => setExportTo("serato")}>Export…</Btn></div>
            <div className="item"><span className="grow">rekordbox XML<div className="faint" style={{ fontSize: 12 }}>A collection file to import in rekordbox (File → Import). Cues are not included.</div></span>
              <Btn small onClick={async () => { const p = await pickSave("Save rekordbox XML", "DJ Assistant.xml", ["xml"]); if (p) api.exportRekordbox(p, null).then((r) => setReport({ title: "rekordbox XML written", lines: [`${r.tracks} tracks, ${r.playlists} playlists`, r.file, r.note] }), fail); }}>Export…</Btn></div>
            <div className="item"><span className="grow">Folders of copies<div className="faint" style={{ fontSize: 12 }}>Copies each crate's files into a new folder (for USB sticks). Originals are untouched.</div></span>
              <Btn small onClick={async () => { const p = await choose("Choose an empty destination folder"); if (p) api.exportCrateFolders(p, null).then(() => toast("Copying in the background."), fail); }}>Export…</Btn></div>
          </div>
        </section>
        <section className="card">
          <div className="card-head"><History size={16} /><h3 className="grow">Play history</h3></div>
          <p className="muted" style={{ fontSize: 13.5 }}>Import Serato's history export (History → Export → CSV). Used for “played recently” and set suggestions.</p>
          <Btn small onClick={async () => { const p = await pickFile("Choose a Serato history CSV", ["csv"]); if (p) api.historyImport({ path: p }).then((r) => toast(`Imported history: ${r.matched} matched, ${r.unmatched} not in your library.`), fail); }}><FileText size={13} />Import CSV…</Btn>
        </section>
      </div>
      {exportTo ? <ExportSerato onClose={() => setExportTo(null)} onDone={(lines) => setReport({ title: "Serato crates exported", lines })} /> : null}
      {report ? <Dialog title={report.title} onClose={() => setReport(null)}><div className="list">{report.lines.filter(Boolean).map((l, i) => <div key={i} className="item">{l}</div>)}</div></Dialog> : null}
    </div>
  );
}

const fmt = (x: { bpm: number | null; key: string | null; genre: string | null }) => [x.bpm != null ? `${x.bpm.toFixed(1)} BPM` : null, x.key, x.genre].filter(Boolean).join(" · ");

function ExportSerato({ onClose, onDone }: { onClose: () => void; onDone: (lines: string[]) => void }) {
  const crates = useAsync(() => api.listCrates(), []);
  const [sel, setSel] = useState<Set<number>>(new Set());
  const [dir, setDir] = useState<string | null>(null);
  return (
    <Dialog wide title="Export crates to Serato" onClose={onClose} foot={<><Btn onClick={onClose}>Cancel</Btn><Btn variant="primary" disabled={!dir || !sel.size} onClick={() => api.exportSerato(dir!, [...sel]).then((r) => { onDone([`${plural(r.written.length, "crate file")} written to ${dir}\\Subcrates`, ...r.written.map((w) => `${w.file} (${w.tracks} tracks)`), r.skipped_other_drive ? `${r.skipped_other_drive} tracks on other drives left out` : "", r.note]); onClose(); }, fail)}>Export {plural(sel.size, "crate")}</Btn></>}>
      <div className="row"><Btn onClick={async () => setDir(await choose("Choose the _Serato_ folder to add crates to"))}>Choose _Serato_ folder…</Btn><span className="mono faint ellipsis">{dir ?? "none chosen"}</span></div>
      <Notice kind="warn">Close Serato first so it picks up the new crates. Only new crate files are added; Serato's database and existing crates are not changed.</Notice>
      {crates.loading ? <Loading lines={3} /> : <div className="list" style={{ maxHeight: 300, overflow: "auto" }}>{(crates.data ?? []).map((c) => <label key={c.id} className="item"><input type="checkbox" checked={sel.has(c.id)} onChange={(e) => { const n = new Set(sel); if (e.target.checked) n.add(c.id); else n.delete(c.id); setSel(n); }} /><span className="grow">{c.name}</span><span className="faint num">{c.track_count}</span></label>)}</div>}
    </Dialog>
  );
}
