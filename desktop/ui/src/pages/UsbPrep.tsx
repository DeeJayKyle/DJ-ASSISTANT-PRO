// Prepare crates for a USB drive: each crate becomes a folder with a playlist,
// every copy is verified, and optionally a rekordbox.xml pointing at the
// copies is written. The library is only read. Not yet tested on real
// players, and CDJs still need rekordbox's own Export.
import { useState } from "react";
import { Usb, FolderOpen } from "lucide-react";
import { api, isDesktop, pickFolder } from "../lib/api";
import { bytes, plural } from "../lib/format";
import { fail, toast, useStore } from "../lib/store";
import { tagTools, waitJob } from "../lib/tools";
import type { PackPlan } from "../lib/types";
import { Btn, Empty, Notice, Progress, Switch, useAsync } from "../components/ui";

async function choose(title: string): Promise<string | null> {
  if (isDesktop()) return pickFolder(title);
  const p = window.prompt(`${title} (type the full path)`); // dev/e2e browser only
  return p?.trim() || null;
}

export function UsbPrepPage() {
  const jobs = useStore((s) => s.jobs);
  const crates = useAsync(() => api.listCrates(), []);
  const [chosen, setChosen] = useState<Set<number>>(new Set());
  const [dest, setDest] = useState<string | null>(null);
  const [name, setName] = useState("DJ Assistant USB");
  const [xml, setXml] = useState(true);
  const [tags, setTags] = useState(false);
  const [p, setP] = useState<{ token: string; plan: PackPlan } | null>(null);
  const [busy, setBusy] = useState(false);
  const running = jobs.find((j) => j.kind === "gigpack" && j.state === "running");

  const preview = async () => {
    if (!dest || !chosen.size) return;
    setBusy(true);
    try {
      const layout = await tagTools.usbLayout([...chosen]);
      if (!layout.items.length) { toast("Those crates have no tracks.", "bad"); return; }
      setP(await api.gigpackPreview({}, dest, name, { items: layout.items, playlists: layout.playlists, rekordbox_xml: xml, write_tags: tags }));
    } catch (e) { fail(e); } finally { setBusy(false); }
  };
  const start = () => {
    if (!p) return;
    api.gigpackStart(p.token).then(async () => {
      toast("Copying to the drive. Every copy is checked.");
      const s = await waitJob("gigpack");
      if (s.state === "completed") toast(`Done: ${p.plan.pack_dir}${s.message ? ` (${s.message})` : ""}. Your library wasn't changed.`);
      else toast(`Copy ${s.state}${s.message ? `: ${s.message}` : ""}`, "bad");
      setP(null);
    }, fail);
  };

  return (
    <div className="page">
      <div className="page-head">
        <div className="grow">
          <h1>USB & rekordbox</h1>
          <div className="sub">Copy chosen crates to a USB drive as folders with playlists, and optionally a rekordbox.xml that points at the copies. Your library and Serato are only read.</div>
        </div>
      </div>
      <Notice kind="warn" title="Not yet tested on real players">
        This hasn't been tried on CDJs, XDJs or controllers yet. Serato reads the folders and .m3u8 playlists; cues stored in the files travel with them, but Serato crates don't. For Pioneer players, import rekordbox.xml in rekordbox (Preferences → Advanced → rekordbox xml) and use rekordbox's own Export to the drive. Check everything before a gig.
      </Notice>
      <section className="card" style={{ margin: "12px 0" }}>
        <h3>1. Crates</h3>
        {!crates.data?.length ? <Empty icon={<Usb />} title="No crates yet" /> : (
          <div className="row wrap" style={{ gap: 10 }}>{crates.data.map((c) => (
            <label key={c.id} className="row"><input type="checkbox" checked={chosen.has(c.id)} onChange={() => { setP(null); setChosen((s) => { const n = new Set(s); if (n.has(c.id)) n.delete(c.id); else n.add(c.id); return n; }); }} aria-label={`Include crate ${c.name}`} />{c.name} <span className="faint">({c.track_count})</span></label>
          ))}</div>
        )}
        <p className="faint" style={{ fontSize: 12.5 }}>Crates inside a chosen crate come along. A track in several crates is copied once and listed in each playlist.</p>
        <h3 style={{ marginTop: 14 }}>2. Drive</h3>
        <div className="row wrap">
          <Btn onClick={async () => { const d = await choose("Choose the USB drive or folder"); if (d) { setDest(d); setP(null); } }}><FolderOpen size={15} />{dest ? "Change" : "Choose drive…"}</Btn>
          <span className="mono ellipsis grow" style={{ fontSize: 12 }}>{dest ?? ""}</span>
          <label className="row">Folder name <input className="input" aria-label="Pack name" value={name} onChange={(e) => { setName(e.target.value); setP(null); }} /></label>
        </div>
        <div className="col" style={{ gap: 6, marginTop: 8 }}>
          <Switch checked={xml} onChange={(v) => { setXml(v); setP(null); }} label="Write a rekordbox.xml for the copies" hint="Untested with real players. Points at the drive as it's mounted now." />
          <Switch checked={tags} onChange={(v) => { setTags(v); setP(null); }} label="Write clean tags into the copies" hint="Title, artist, genre, BPM and key from your catalogue, in MP3, FLAC and M4A copies only. Originals are never tagged." />
        </div>
        <Btn variant="primary" style={{ marginTop: 10 }} disabled={!dest || !chosen.size} busy={busy} onClick={preview}>Preview</Btn>
      </section>
      {running ? <div className="card"><strong>Copying {running.done} of {running.total}</strong><Progress value={running.done} max={running.total} label="USB copy progress" /></div> : null}
      {p ? (
        <section className="card">
          <h3>Preview: {plural(p.plan.files.filter((f) => f.available).length, "file")}, {bytes(p.plan.total_bytes)}</h3>
          <div className="mono" style={{ fontSize: 12 }}>{p.plan.pack_dir}</div>
          {p.plan.warnings.map((w) => <Notice key={w} kind="warn">{w}</Notice>)}
          {p.plan.missing ? <Notice kind="bad">{plural(p.plan.missing, "track")} can't be copied (missing or offline); they're listed in missing-and-failed.txt.</Notice> : null}
          <p>{plural(p.plan.playlists.length, "playlist")}: {p.plan.playlists.map((x) => x.name).join(", ")}</p>
          <div style={{ maxHeight: 300, overflow: "auto" }}>
            <table className="layers"><thead><tr><th>Goes to</th><th>Size</th></tr></thead>
              <tbody>{p.plan.files.slice(0, 500).map((f) => <tr key={f.track_id} style={{ opacity: f.available ? 1 : 0.5 }}><td className="mono" style={{ fontSize: 12 }}>{f.rel_path}{f.problem ? ` (${f.problem})` : ""}</td><td className="num">{bytes(f.size)}</td></tr>)}</tbody></table>
          </div>
          <Btn variant="primary" disabled={!p.plan.fits || !!running} onClick={start} style={{ marginTop: 8 }}>Copy to the drive</Btn>
        </section>
      ) : null}
    </div>
  );
}
