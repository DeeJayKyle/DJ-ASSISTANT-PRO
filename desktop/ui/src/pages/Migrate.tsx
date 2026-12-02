// Import from DJ Assistant 2.x: find → dry run → approve → verify.
// The 2.x data folder is only read; the import goes into a new account.
import { useState } from "react";
import { ArrowRight, CheckCircle2, Database, FileSearch, ShieldCheck } from "lucide-react";
import { call, isDesktop, pickFolder } from "../lib/api";
import { bytes, dateTime, plural } from "../lib/format";
import { boot, fail, toast } from "../lib/store";
import { Btn, Empty, Loading, Notice, useAsync } from "../components/ui";

interface Cat { id: string; name: string; path: string; bytes: number | null; modified: number | null }
interface Dry {
  source: string; source_hash: string; schema: number; integrity: string; problems: string[]; counts: Record<string, number>;
  settings_reset: { setting: string; was: string; now: string; why: string }[]; settings_unmapped: { setting: string; value: string }[];
  pending_queues: Record<string, number>; notes: string[]; already_imported: { account_name: string; at: number } | null;
}
interface Done { account: { id: string; name: string }; verified: boolean; mismatches: { table: string; before: number; after: number | null }[]; backup_of_source: string; rollback: string }

const LABEL: Record<string, string> = { tracks: "Tracks", track_user: "Your edits (ratings, notes…)", track_tags: "Tags", crates: "Crates", crate_tracks: "Crate entries", suggestions: "Suggestions", analysis: "Analysis results", library_roots: "Music folders", settings: "Settings", play_history: "Play history", set_plans: "Saved sets", change_log: "File change log", hidden_tracks: "Hidden tracks", suggestion_decisions: "Review decisions" };

export function MigratePage() {
  const [dir, setDir] = useState<string | null>(null);
  const src = useAsync(() => call<{ dir: string | null; catalogues: Cat[]; history: { account_name: string; at: number; verified: boolean; source_path: string }[] }>("migration_sources", { dir }), [dir]);
  const [dry, setDry] = useState<Dry | null>(null);
  const [name, setName] = useState("From 2.x");
  const [busy, setBusy] = useState(false);
  const [done, setDone] = useState<Done | null>(null);
  const [again, setAgain] = useState(false);

  const runDry = async (c: Cat) => { setBusy(true); setDone(null); try { setDry(await call<Dry>("migration_dry_run", { path: c.path })); setName(c.name === "My library" ? "From 2.x" : `${c.name} (from 2.x)`); } catch (e) { fail(e); } finally { setBusy(false); } };
  const runImport = async () => {
    if (!dry) return;
    setBusy(true);
    try {
      const r = await call<Done>("migration_import", { path: dry.source, name, source_hash: dry.source_hash, approved: true, again });
      setDone(r); setDry(null);
      toast(r.verified ? `Imported and verified into “${r.account.name}”.` : "Imported, but some counts differ. See the report.", r.verified ? "info" : "bad");
      await boot(); src.reload();
    } catch (e) { fail(e); } finally { setBusy(false); }
  };

  return (
    <div className="page">
      <div className="page-head">
        <div className="grow">
          <h1>Import from DJ Assistant 2.x</h1>
          <div className="sub">Brings your catalogue, crates, rules, ratings, tags, notes, corrections and analysis into a new account here. Your 2.x data is only read and keeps working. Nothing is imported until you approve the dry run.</div>
        </div>
      </div>
      <ol className="row wrap" style={{ listStyle: "none", padding: 0, gap: 8, margin: "0 0 14px" }}>
        {["Find", "Dry run", "Approve", "Verify"].map((s, i) => <li key={s} className="chip" aria-current={(i === 0 && !dry && !done) || (i === 1 && busy) || (i === 2 && !!dry) || (i === 3 && !!done) ? "step" : undefined}>{i + 1}. {s}{i < 3 ? <ArrowRight size={12} /> : null}</li>)}
      </ol>
      {done ? (
        <section className="card">
          <div className="card-head">{done.verified ? <CheckCircle2 size={18} color="var(--ok)" /> : null}<h3 className="grow">{done.verified ? "Imported and verified" : "Imported with differences"}</h3></div>
          <p>Your 2.x library is now the account “{done.account.name}”, and it's open.</p>
          {done.mismatches.length ? <Notice kind="bad" title="Counts that differ">{done.mismatches.map((m) => `${m.table}: ${m.before} before, ${m.after ?? "missing"} after`).join("; ")}</Notice> : <Notice>Every table has exactly the same number of rows as the 2.x catalogue.</Notice>}
          <p className="faint" style={{ fontSize: 12.5 }}>Verified copy of what was imported: <span className="mono">{done.backup_of_source}</span></p>
          <p className="muted">{done.rollback}</p>
        </section>
      ) : dry ? (
        <section className="card">
          <div className="card-head"><FileSearch size={16} /><h3 className="grow">Dry run</h3><span className="mono faint ellipsis" style={{ maxWidth: 420 }}>{dry.source}</span></div>
          {dry.problems.length ? <Notice kind="bad" title="Can't import this catalogue">{dry.problems.join(". ")}</Notice> : <Notice title="Ready to import">Integrity check passed, schema {dry.schema}.</Notice>}
          {dry.already_imported ? <Notice kind="warn" title="Already imported">This exact catalogue was imported as “{dry.already_imported.account_name}” on {dateTime(dry.already_imported.at)}. <label className="row"><input type="checkbox" checked={again} onChange={(e) => setAgain(e.target.checked)} />Make a second copy anyway</label></Notice> : null}
          <div className="grid three" style={{ marginTop: 10 }}>
            {Object.entries(dry.counts).filter(([, n]) => n > 0).map(([t, n]) => <div key={t} className="card flat"><div className="faint" style={{ fontSize: 12 }}>{LABEL[t] ?? t}</div><div className="num" style={{ fontSize: 20, fontWeight: 650 }}>{n.toLocaleString()}</div></div>)}
          </div>
          {dry.settings_reset.length ? <><h4>Safety settings that change</h4><div className="list">{dry.settings_reset.map((r) => <div key={r.setting} className="item"><ShieldCheck size={14} /><span className="grow"><strong>{r.setting}</strong>: {r.was} → {r.now}. <span className="faint">{r.why}</span></span></div>)}</div></> : null}
          {dry.settings_unmapped.length ? <><h4>Not carried over</h4><p className="faint" style={{ fontSize: 13 }}>{dry.settings_unmapped.map((u) => u.setting).join(", ")} (settings this version doesn't use)</p></> : null}
          {Object.values(dry.pending_queues).some((n) => n > 0) ? <Notice kind="info">{Object.entries(dry.pending_queues).filter(([, n]) => n).map(([q, n]) => `${plural(n, "queued item")} in ${q.replace(/_/g, " ")}`).join(", ")} will be kept for reference but not applied.</Notice> : null}
          <ul className="muted" style={{ fontSize: 13 }}>{dry.notes.map((n) => <li key={n}>{n}</li>)}</ul>
          <div className="row" style={{ marginTop: 10 }}>
            <label className="row">New account name<input className="input" value={name} onChange={(e) => setName(e.target.value)} aria-label="New account name" /></label>
            <span className="grow" />
            <Btn onClick={() => setDry(null)}>Back</Btn>
            <Btn variant="primary" busy={busy} disabled={!!dry.problems.length || !name.trim() || (!!dry.already_imported && !again)} onClick={runImport}>Approve and import</Btn>
          </div>
        </section>
      ) : (
        <section className="card">
          <div className="card-head"><Database size={16} /><h3 className="grow">2.x catalogues found</h3>
            <Btn small onClick={async () => { const p = isDesktop() ? await pickFolder("Choose the DJ Assistant 2.x data folder") : window.prompt("2.x data folder path"); if (p) setDir(p); }}>Choose folder…</Btn></div>
          <p className="faint mono" style={{ fontSize: 12 }}>{src.data?.dir ?? "No default 2.x data folder on this computer."}</p>
          {src.loading && !src.data ? <Loading lines={2} /> : !src.data?.catalogues.length ? (
            <Empty icon={<Database />} title="No 2.x catalogue found">If DJ Assistant 2.x stored its data elsewhere, choose that folder (it contains accounts.json or catalogue.sqlite3).</Empty>
          ) : (
            <div className="list">{src.data.catalogues.map((c) => (
              <div key={c.path} className="item"><Database size={15} /><div className="grow"><div>{c.name}</div><div className="faint" style={{ fontSize: 12 }}>{bytes(c.bytes)} · changed {dateTime(c.modified)}</div></div><Btn small variant="primary" busy={busy} onClick={() => runDry(c)}>Dry run</Btn></div>
            ))}</div>
          )}
          {src.data?.history.length ? <><h4>Earlier imports</h4><div className="list">{src.data.history.map((h, i) => <div key={i} className="item"><span className="grow">{h.account_name}</span><span className="faint">{dateTime(h.at)}</span><span className={`badge ${h.verified ? "ok" : "warn"}`}>{h.verified ? "verified" : "check"}</span></div>)}</div></> : null}
          <Notice>Close DJ Assistant 2.x before importing, so its catalogue isn't changing during the copy.</Notice>
        </section>
      )}
    </div>
  );
}
