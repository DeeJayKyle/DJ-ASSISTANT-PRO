// Crate manager: the whole crate tree with problems flagged, tidy-up actions
// for DJ Assistant crates (remove empty ones, merge, move), and a read-only
// look at Serato's own crates. Crate lists only; music is never touched.
import { useMemo, useState } from "react";
import { Disc3, FolderTree, Merge, Trash2 } from "lucide-react";
import { api, call, isDesktop, pickFolder } from "../lib/api";
import { dateTime, plural } from "../lib/format";
import { bump, fail, go, toast, useStore } from "../lib/store";
import { tools, type CrateNode, type SeratoTree } from "../lib/tools";
import { Btn, Dialog, Empty, ErrorState, Loading, Notice, useAsync } from "../components/ui";

const ISSUE: Record<CrateNode["issues"][number], [string, string]> = {
  empty: ["warn", "empty"],
  all_missing: ["bad", "all tracks missing"],
  some_missing: ["info", "some tracks missing"],
  same_name: ["info", "same name as a neighbour"],
};

export function CrateManagerPage() {
  const version = useStore((s) => s.version);
  const tree = useAsync(() => tools.crateTree(), [version]);
  const [tab, setTab] = useState<"mine" | "serato">("mine");
  const [filter, setFilter] = useState<"all" | "problems">("problems");
  const [sel, setSel] = useState<Set<number>>(new Set());
  const [merge, setMerge] = useState(false);
  const [target, setTarget] = useState<number | null>(null);
  const [delAsk, setDelAsk] = useState(false);

  const nodes = tree.data ?? [];
  const shown = filter === "all" ? nodes : nodes.filter((n) => n.issues.length);
  const emptySel = useMemo(() => nodes.filter((n) => sel.has(n.id) && n.issues.includes("empty")), [nodes, sel]);
  const toggle = (id: number) => setSel((s) => { const n = new Set(s); if (n.has(id)) n.delete(id); else n.add(id); return n; });

  const doDelete = () => tools.crateDeleteEmpty(emptySel.map((n) => n.id)).then((r) => {
    toast(`Removed ${plural(r.deleted.length, "empty crate")}${r.skipped.length ? `; ${r.skipped.length} skipped because they're no longer empty` : ""}.`);
    setSel(new Set()); setDelAsk(false); bump();
  }, fail);
  const doMerge = () => {
    if (target === null) return;
    const sources = [...sel].filter((x) => x !== target);
    tools.crateMerge(target, sources).then((r) => { toast(`Merged ${plural(sources.length, "crate")}; ${plural(r.tracks_added, "track")} added.`); setSel(new Set()); setMerge(false); bump(); }, fail);
  };

  return (
    <div className="page">
      <div className="page-head">
        <div className="grow">
          <h1>Crate manager</h1>
          <div className="sub">Browse every crate, find empty ones, crates with missing tracks and lookalike names, and tidy them up. Only crate lists change: removing or merging a crate never deletes music.</div>
        </div>
      </div>
      <div className="tabs" role="tablist">
        <button role="tab" aria-selected={tab === "mine"} onClick={() => setTab("mine")}>DJ Assistant crates <span className="faint num">{nodes.length}</span></button>
        <button role="tab" aria-selected={tab === "serato"} onClick={() => setTab("serato")}>Serato crates</button>
      </div>
      {tab === "serato" ? <SeratoCrates v={version} /> : tree.loading && !tree.data ? <Loading /> : tree.error ? <ErrorState error={tree.error} retry={tree.reload} /> : (
        <>
          <div className="row wrap" style={{ marginBottom: 12 }}>
            <label className="row"><input type="radio" checked={filter === "problems"} onChange={() => setFilter("problems")} />Only crates with something to look at <span className="faint num">{nodes.filter((n) => n.issues.length).length}</span></label>
            <label className="row"><input type="radio" checked={filter === "all"} onChange={() => setFilter("all")} />Whole tree</label>
            <span className="grow" />
            <Btn disabled={!emptySel.length} onClick={() => setDelAsk(true)}><Trash2 size={15} />Remove {emptySel.length || ""} empty</Btn>
            <Btn disabled={sel.size < 2} onClick={() => { setTarget([...sel][0]); setMerge(true); }}><Merge size={15} />Merge {sel.size >= 2 ? sel.size : ""}</Btn>
          </div>
          {!shown.length ? <Empty icon={<FolderTree />} title={filter === "problems" ? "No crate problems found" : "No crates yet"}>{filter === "problems" ? "No empty crates, missing tracks or lookalike names." : "Create crates from the Crates page."}</Empty> : (
            <div className="card">
              <table className="layers">
                <thead><tr><th /><th>Crate</th><th>Type</th><th className="num">Tracks</th><th className="num">Missing</th><th className="num">Sub-crates</th><th>Notes</th><th /></tr></thead>
                <tbody>{shown.map((n) => (
                  <tr key={n.id}>
                    <td><input type="checkbox" checked={sel.has(n.id)} onChange={() => toggle(n.id)} aria-label={`Select ${n.path}`} /></td>
                    <td className="ellipsis" style={{ maxWidth: 380 }} title={n.path}>{n.path}</td>
                    <td>{n.kind === "smart" ? "smart" : "normal"}</td>
                    <td className="num">{n.tracks}</td>
                    <td className="num">{n.missing || ""}</td>
                    <td className="num">{n.children || ""}</td>
                    <td>{n.issues.map((i) => <span key={i} className={`badge ${ISSUE[i][0]}`} style={{ marginRight: 4 }}>{ISSUE[i][1]}</span>)}</td>
                    <td style={{ whiteSpace: "nowrap" }}><Btn small variant="ghost" onClick={() => go("crates", n.id)}>Open</Btn>{n.missing ? <Btn small variant="ghost" onClick={() => go("missing")}>Find missing</Btn> : null}</td>
                  </tr>
                ))}</tbody>
              </table>
            </div>
          )}
          <Notice>Crates that only hold missing tracks are kept, so relinking the tracks (Missing tracks) brings them back. To move a crate under another, drag it on the Crates page.</Notice>
        </>
      )}
      {delAsk ? (
        <Dialog title={`Remove ${plural(emptySel.length, "empty crate")}?`} onClose={() => setDelAsk(false)} foot={<><Btn onClick={() => setDelAsk(false)}>Cancel</Btn><Btn variant="danger" onClick={doDelete}>Remove</Btn></>}>
          <p>{emptySel.map((n) => n.path).join(", ")}</p>
          <p className="muted">They hold no tracks and no sub-crates. Crates that gained tracks since you ticked them are skipped.</p>
        </Dialog>
      ) : null}
      {merge ? (
        <Dialog title={`Merge ${sel.size} crates`} onClose={() => setMerge(false)} foot={<><Btn onClick={() => setMerge(false)}>Cancel</Btn><Btn variant="primary" disabled={target === null} onClick={doMerge}>Merge</Btn></>}>
          <p>Keep this crate; the others' tracks and sub-crates move into it, then the others are removed:</p>
          <div className="list">{nodes.filter((n) => sel.has(n.id)).map((n) => (
            <label key={n.id} className="item"><input type="radio" checked={target === n.id} disabled={n.kind !== "manual"} onChange={() => setTarget(n.id)} /><span className="grow">{n.path}</span><span className="faint">{plural(n.tracks, "track")}</span></label>
          ))}</div>
          <p className="muted">Smart crates can't be the one you keep, because they fill themselves from rules.</p>
        </Dialog>
      ) : null}
    </div>
  );
}

async function choose(): Promise<string | null> {
  if (isDesktop()) return pickFolder("Choose a _Serato_ folder");
  const p = window.prompt("Choose a _Serato_ folder (type the full path)"); // dev/e2e browser only
  return p?.trim() || null;
}

function SeratoCrates({ v }: { v: number }) {
  const found = useAsync(() => call<{ path: string; crates: number }[]>("serato_detect"), [v]);
  const [path, setPath] = useState<string | null>(null);
  const [tree, setTree] = useState<SeratoTree | null>(null);
  const [show, setShow] = useState<"problems" | "all">("problems");
  const load = (p: string) => { setPath(p); tools.seratoCrateTree(p).then(setTree, fail); };
  const crates = (tree?.crates ?? []).filter((c) => show === "all" || c.empty || c.missing > 0 || c.not_in_order);
  return (
    <>
      <section className="card" style={{ marginBottom: 12 }}>
        <div className="row wrap">
          <Disc3 size={16} />
          <span className="grow">{path ? <span className="mono">{path}</span> : "Choose which Serato library to look at."}</span>
          {(found.data ?? []).map((f) => <Btn key={f.path} small onClick={() => load(f.path)}>{f.path} ({f.crates})</Btn>)}
          <Btn small onClick={async () => { const p = await choose(); if (p) load(p); }}>Choose folder…</Btn>
        </div>
      </section>
      {tree ? (
        <>
          <div className="row wrap" style={{ gap: 8, marginBottom: 8 }}>
            <span className="badge info">{plural(tree.crates.length, "crate")}</span>
            <span className="badge warn">{tree.empty} empty</span>
            <span className="badge bad">{tree.with_missing} with missing files</span>
            {tree.order_file ? <span className="badge info">{tree.not_in_order} not in Serato's crate order</span> : null}
            <span className="faint">{plural(tree.smart_crates, "smart crate")}</span>
            <span className="grow" />
            <label className="row"><input type="checkbox" checked={show === "all"} onChange={(e) => setShow(e.target.checked ? "all" : "problems")} />Show all</label>
          </div>
          <div className="card">
            <table className="layers">
              <thead><tr><th>Crate</th><th className="num">Tracks</th><th className="num">In this library</th><th className="num">Missing files</th><th>Notes</th><th>Changed</th></tr></thead>
              <tbody>{crates.map((c) => (
                <tr key={c.file}>
                  <td style={{ paddingLeft: 8 + c.depth * 16 }}>{c.path}</td>
                  <td className="num">{c.tracks}</td>
                  <td className="num">{c.in_library}</td>
                  <td className="num">{c.missing || ""}</td>
                  <td>{c.empty ? <span className="badge warn">empty</span> : null}{c.not_in_order ? <span className="badge info" style={{ marginLeft: 4 }} title="Not listed in neworder.pref: Serato may hide it or not have listed it yet">possibly hidden</span> : null}</td>
                  <td className="faint">{c.modified ? dateTime(c.modified) : ""}</td>
                </tr>
              ))}</tbody>
            </table>
          </div>
          <Notice>{tree.note} Changing Serato's own crates (rename, move, remove) comes with the backup tools, so a backup is always taken first. Until then, copy them into DJ Assistant from Serato & exports and organise them here.</Notice>
          <Btn style={{ marginTop: 8 }} onClick={() => path && api.seratoImport(path).then(() => { toast("Serato crates copied into DJ Assistant."); bump(); }, fail)}>Copy these crates into DJ Assistant</Btn>
        </>
      ) : null}
    </>
  );
}
