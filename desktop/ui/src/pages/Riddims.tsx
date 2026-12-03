// Riddims: dancehall and reggae tracks grouped by the riddim they're voiced
// on, from titles, albums, comments and your own confirmations, plus possible
// matches to review. Confirming adds a "Riddim: Name" tag in the catalogue.
import { useState } from "react";
import { Check, Headphones, ListPlus, Music2, Plus, X } from "lucide-react";
import { bpm as fmtBpm, plural } from "../lib/format";
import { bump, fail, go, getState, toast, useStore } from "../lib/store";
import { tools, type RiddimGroup } from "../lib/tools";
import { Compare } from "../components/Compare";
import { Btn, Dialog, Empty, ErrorState, Loading, Notice, useAsync } from "../components/ui";

export function RiddimsPage() {
  const version = useStore((s) => s.version);
  const g = useAsync(() => tools.riddims(), [version]);
  const [compare, setCompare] = useState<number[] | null>(null);
  const [addOpen, setAddOpen] = useState(false);
  const [name, setName] = useState("");
  const selection = useStore((s) => s.selection);

  const review = (ids: number[], riddim: string, d: "confirmed" | "rejected") =>
    tools.riddimReview(ids, riddim, d).then(() => { toast(d === "confirmed" ? `Tagged ${plural(ids.length, "track")} as ${riddim}.` : `Removed from ${riddim}.`); bump(); }, fail);
  const toCrate = (grp: RiddimGroup) =>
    tools.playlistCreateCrate(grp.name, grp.members.map((m) => m.track.id)).then((c) => { toast(`Crate “${grp.name}” created.`, "info", { label: "Open", run: () => go("crates", c.crate_id) }); bump(); }, fail);

  return (
    <div className="page">
      <div className="page-head">
        <div className="grow">
          <h1>Riddims</h1>
          <div className="sub">Dancehall and reggae tracks grouped by riddim. Groups come from titles like “Tune (Diwali Riddim)”, riddim albums, comments and your own confirmations. Possible matches use tempo and audio similarity and always wait for you.</div>
        </div>
        <Btn onClick={() => setAddOpen(true)} disabled={!selection.length} title={selection.length ? "" : "Select tracks in Tracks first"}><Plus size={15} />Tag selected tracks ({selection.length})</Btn>
      </div>
      {g.loading && !g.data ? <Loading /> : g.error ? <ErrorState error={g.error} retry={g.reload} /> : !g.data?.length ? (
        <Empty icon={<Music2 />} title="No riddim groups yet">Riddims show up when two or more tracks name the same riddim in their title, album or comment. You can also select tracks in Tracks and tag them here.</Empty>
      ) : (
        <div className="grid">
          {g.data.map((grp) => (
            <section key={grp.key} className="card">
              <div className="row wrap">
                <strong className="grow">{grp.name}</strong>
                <span className="badge accent">{plural(grp.members.length, "track")}</span>
                <Btn small onClick={() => setCompare(grp.members.slice(0, 4).map((m) => m.track.id))}><Headphones size={13} />Listen</Btn>
                <Btn small onClick={() => toCrate(grp)}><ListPlus size={13} />Make crate</Btn>
              </div>
              <div className="list" style={{ marginTop: 8 }}>{grp.members.map((m) => (
                <div key={m.track.id} className="item">
                  <span className="grow ellipsis">{m.track.artist} – {m.track.title}</span>
                  <span className="faint num">{fmtBpm(m.track.bpm)}</span>
                  <span className={`badge ${m.confirmed ? "ok" : "info"}`}>{m.evidence}</span>
                  {!m.confirmed ? <Btn small variant="ghost" aria-label="Confirm" onClick={() => review([m.track.id], grp.name, "confirmed")}><Check size={13} /></Btn> : null}
                  <Btn small variant="ghost" aria-label="Not this riddim" onClick={() => review([m.track.id], grp.name, "rejected")}><X size={13} /></Btn>
                </div>
              ))}</div>
              {grp.possible.length ? (
                <>
                  <div className="faint" style={{ marginTop: 10 }}>Possible matches, check by ear:</div>
                  <div className="list">{grp.possible.map((p) => (
                    <div key={p.track.id} className="item">
                      <span className="grow ellipsis">{p.track.artist} – {p.track.title}</span>
                      <span className="faint" style={{ fontSize: 12 }}>{p.evidence}</span>
                      <Btn small variant="ghost" onClick={() => setCompare([grp.members[0].track.id, p.track.id])}><Headphones size={13} /></Btn>
                      <Btn small variant="ghost" aria-label="Yes, same riddim" onClick={() => review([p.track.id], grp.name, "confirmed")}><Check size={13} /></Btn>
                      <Btn small variant="ghost" aria-label="No" onClick={() => review([p.track.id], grp.name, "rejected")}><X size={13} /></Btn>
                    </div>
                  ))}</div>
                </>
              ) : null}
            </section>
          ))}
        </div>
      )}
      <Notice>Confirming adds a “Riddim: Name” tag in DJ Assistant only, so you can search and build smart crates with it. Files are not changed.</Notice>
      {addOpen ? (
        <Dialog title={`Tag ${plural(selection.length, "track")} with a riddim`} onClose={() => setAddOpen(false)} foot={<><Btn onClick={() => setAddOpen(false)}>Cancel</Btn><Btn variant="primary" disabled={!name.trim()} onClick={() => review(getState().selection, name, "confirmed").then(() => setAddOpen(false))}>Tag</Btn></>}>
          <input className="input" style={{ width: "100%" }} placeholder="Riddim name, e.g. Diwali" value={name} onChange={(e) => setName(e.target.value)} aria-label="Riddim name" autoFocus />
        </Dialog>
      ) : null}
      {compare ? <Compare ids={compare} onClose={() => setCompare(null)} /> : null}
    </div>
  );
}
