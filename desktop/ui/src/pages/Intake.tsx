// New music intake: review new tracks in a folder (downloads, promos), copy
// the ones you tick into a library folder using a folder pattern, and add
// them to a crate. Originals are only read.
import { useState } from "react";
import { Inbox, FolderOpen } from "lucide-react";
import { api, isDesktop, pickFolder } from "../lib/api";
import { bytes, bpm as fmtBpm, plural } from "../lib/format";
import { bump, fail, go, toast, useStore } from "../lib/store";
import { fileTools, waitJob, type IntakeArgs, type IntakeItem } from "../lib/tools";
import { Btn, Empty, Notice, Progress, useAsync } from "../components/ui";

async function choose(title: string): Promise<string | null> {
  if (isDesktop()) return pickFolder(title);
  const p = window.prompt(`${title} (type the full path)`); // dev/e2e browser only
  return p?.trim() || null;
}

export function IntakePage() {
  const version = useStore((s) => s.version);
  const settings = useStore((s) => s.settings);
  const jobs = useStore((s) => s.jobs);
  const roots = useAsync(() => api.listRoots(), [version]);
  const [source, setSource] = useState<string | null>(null);
  const [rootId, setRootId] = useState<number | null>(null);
  const [template, setTemplate] = useState("Inbox/{genre}");
  const [crateName, setCrateName] = useState("New music");
  const [items, setItems] = useState<IntakeItem[] | null>(null);
  const [ticked, setTicked] = useState<Set<string>>(new Set());
  const on = !!settings?.allow_file_changes;
  const running = jobs.find((j) => j.kind === "intake" && j.state === "running");
  const root = rootId ?? roots.data?.[0]?.id ?? null;
  const args = (): IntakeArgs | null => (source && root !== null ? { source, root_id: root, template, crate_name: crateName || null } : null);

  const review = () => {
    const a = args();
    if (!a) return;
    fileTools.intakePlan(a).then((p) => { setItems(p.items); setTicked(new Set(p.items.filter((i) => i.status === "ready").map((i) => i.from))); }, fail);
  };
  const start = () => {
    const a = args();
    if (!a) return;
    fileTools.intakeStart(a, [...ticked]).then(async () => {
      toast("Copying the new tracks. Every copy is checked.");
      const s = await waitJob("intake");
      const r = s.result as { copied: number; added: number; crate_id: number | null } | null;
      if (s.state === "completed" && r) toast(`Added ${plural(r.added, "track")}${crateName ? ` to “${crateName}”` : ""}. The originals were left where they were.`, "info", r.crate_id ? { label: "Open crate", run: () => go("crates", r.crate_id!) } : undefined);
      else toast(`Intake ${s.state}${s.message ? `: ${s.message}` : ""}`, "bad");
      setItems(null);
      bump();
    }, fail);
  };

  return (
    <div className="page">
      <div className="page-head">
        <div className="grow">
          <h1>New music</h1>
          <div className="sub">Review new tracks from a folder such as Downloads, copy the ones you want into your library using a folder pattern, and add them to a crate. Tracks you already own are flagged. The originals are only read.</div>
        </div>
      </div>
      {!on ? <Notice kind="warn">Adding files to a library folder needs “Allow file changes” in Settings. You can still review a folder now.</Notice> : null}
      <section className="card" style={{ marginBottom: 12 }}>
        <div className="row wrap">
          <Btn onClick={async () => { const p = await choose("Choose the folder with new music"); if (p) { setSource(p); setItems(null); } }}><FolderOpen size={15} />{source ? "Change folder" : "Choose folder with new music…"}</Btn>
          <span className="mono grow ellipsis" style={{ fontSize: 12 }}>{source ?? ""}</span>
        </div>
        <div className="row wrap" style={{ marginTop: 8 }}>
          <label className="row">Into <select className="input" value={root ?? ""} onChange={(e) => { setRootId(Number(e.target.value)); setItems(null); }} aria-label="Library folder">{(roots.data ?? []).map((r) => <option key={r.id} value={r.id}>{r.path}</option>)}</select></label>
          <label className="row">Folder pattern <input className="input" value={template} onChange={(e) => { setTemplate(e.target.value); setItems(null); }} aria-label="Folder pattern" /></label>
          <label className="row">Crate <input className="input" value={crateName} onChange={(e) => setCrateName(e.target.value)} aria-label="Crate name" /></label>
          <Btn variant="primary" disabled={!source || root === null} onClick={review}>Review</Btn>
        </div>
        <p className="faint" style={{ fontSize: 12.5 }}>Pattern fields: {"{artist} {genre} {album} {year} {label}"}. Missing values become “Unknown …”.</p>
      </section>
      {running ? <div className="card"><strong>Copying {running.done} of {running.total}</strong><Progress value={running.done} max={running.total} label="Intake progress" /></div> : null}
      {items ? (!items.length ? <Empty icon={<Inbox />} title="No music files in that folder" /> : (
        <section className="card">
          <div className="row wrap" style={{ gap: 8 }}>
            <span className="badge ok">{items.filter((i) => i.status === "ready").length} new</span>
            <span className="badge info">{items.filter((i) => i.status === "owned").length} already owned</span>
            <span className="badge warn">{items.filter((i) => i.status === "blocked").length} blocked</span>
            <span className="grow" />
            <Btn variant="primary" disabled={!on || !ticked.size || !!running} onClick={start}>Copy {ticked.size} into the library</Btn>
          </div>
          <table className="layers" style={{ marginTop: 8 }}>
            <thead><tr><th /><th>Track</th><th>Genre</th><th>BPM</th><th>Size</th><th>Goes to</th></tr></thead>
            <tbody>{items.map((i) => (
              <tr key={i.from} style={{ opacity: i.status === "ready" ? 1 : 0.6 }}>
                <td><input type="checkbox" disabled={i.status !== "ready"} checked={ticked.has(i.from)} onChange={() => setTicked((s) => { const n = new Set(s); if (n.has(i.from)) n.delete(i.from); else n.add(i.from); return n; })} aria-label={`Include ${i.from}`} /></td>
                <td>{i.artist ?? "—"} – {i.title ?? i.from.split(/[\\/]/).pop()}{i.note ? <div className="faint" style={{ fontSize: 12 }}>{i.note}</div> : null}</td>
                <td>{i.genre ?? ""}</td>
                <td className="num">{fmtBpm(i.bpm)}</td>
                <td className="num">{bytes(i.size)}</td>
                <td className="mono ellipsis" style={{ maxWidth: 340, fontSize: 12 }} title={i.to}>{i.status === "owned" && i.owned_track_id ? <Btn small variant="ghost" onClick={() => go("library", i.owned_track_id!)}>You have this</Btn> : i.to}</td>
              </tr>
            ))}</tbody>
          </table>
          <Notice>Copies are checked byte for byte and never overwrite a file. After copying, the library folder is scanned and the new tracks go into the crate.</Notice>
        </section>
      )) : null}
    </div>
  );
}
