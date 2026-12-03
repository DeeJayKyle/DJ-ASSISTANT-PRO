// Virtual Crates (2.x crates_screen.dart): crates built by hand or by rules,
// the new/edit crate dialog, and "Save crates to Serato".
import { useEffect, useState } from "react";
import { Disc3, Plus } from "lucide-react";
import { api, call } from "../../lib/api";
import { plural } from "../../lib/format";
import { emptyRuleSet } from "../../lib/rules";
import { bump, getApp, go, guard, toast, useApp, useVersion } from "../../lib/state";
import type { Crate, Labels, RuleSet } from "../../lib/types";
import { Btn, CRATE_COLORS, Checkbox, ColorDot, Dialog, HintText, Panel, PageFrame, Segmented, Select, TextField, Tile, openDialog } from "../kit";
import { RuleBuilder, cleanRuleSet, loadFields } from "../rules";

export function SmartCratesScreen() {
  const crates = useApp((s) => s.crates);
  const [labels, setLabels] = useState<Labels | null>(null);
  const v = useVersion();
  useEffect(() => {
    api.labels().then(setLabels, () => undefined);
  }, [v]);
  const top = crates.filter((c) => c.parent_id == null);
  return (
    <PageFrame
      title="Virtual Crates"
      subtitle="Crates built by hand or by rules, then saved into Serato. Files are never copied or moved."
      actions={
        <>
          <Btn icon={Disc3} onClick={() => showExportCrates()}>Save to Serato…</Btn>
          <Btn kind="filled" icon={Plus} onClick={() => showCrateDialog({})}>New crate</Btn>
        </>
      }
    >
      <div className="wrap" style={{ gap: 16, alignItems: "flex-start" }}>
        <div style={{ width: 520, maxWidth: "100%" }}>
          <Panel title="Your crates">
            {top.length === 0 ? (
              <div className="faint">No crates yet.</div>
            ) : (
              top.map((c) => {
                const kids = crates.filter((k) => k.parent_id === c.id).length;
                return (
                  <Tile
                    key={c.id}
                    dense
                    leading={<ColorDot color={c.color} />}
                    title={<span style={{ fontWeight: 600 }}>{c.name}</span>}
                    subtitle={c.kind === "smart" ? "smart" : undefined}
                    trailing={<span className="small">{kids > 0 ? plural(kids, "sub-crate") : plural(c.track_count, "track")}</span>}
                    onClick={() => go("crate", { crateId: c.id })}
                  />
                );
              })
            )}
          </Panel>
        </div>
        <div style={{ width: 460, maxWidth: "100%" }}>{labels ? <LabelsPanel labels={labels} /> : null}</div>
      </div>
    </PageFrame>
  );
}

function LabelsPanel({ labels }: { labels: Labels }) {
  const ratings = Object.keys(labels.rating ?? {}).sort((a, b) => b.localeCompare(a));
  return (
    <Panel title="Labels from the cheat sheet">
      {(labels.energy ?? []).map((e, i) => (
        <div key={i}>{`${e.min}–${e.max}  ${e.label} — ${e.hint}`}</div>
      ))}
      <div style={{ height: 10 }} />
      {ratings.map((k) => {
        const n = parseInt(k, 10) || 0;
        return <div key={k}>{`${"★".repeat(n)}${"☆".repeat(Math.max(0, 5 - n))}  ${labels.rating[k]} — ${labels.rating_hint?.[k] ?? ""}`}</div>;
      })}
      <div style={{ height: 10 }} />
      <div className="wrap" style={{ gap: "4px 10px" }}>
        {Object.entries(labels.color ?? {})
          .filter(([, v]) => v != null && `${v}` !== "")
          .map(([k, v]) => (
            <span key={k} className="row gap4">
              <ColorDot color={k} />
              <span>{v}</span>
            </span>
          ))}
      </div>
      <div style={{ height: 8 }} />
      <div className="small faint">Rename these in Settings → Labels.</div>
    </Panel>
  );
}

/** New or edit crate (2.x _CrateDialog). */
export async function showCrateDialog(opts: { crate?: Crate; rules?: RuleSet | null }): Promise<void> {
  await loadFields().catch(() => undefined);
  await openDialog<void>((close) => <CrateDialog crate={opts.crate} rules={opts.rules ?? null} close={() => close()} />);
}

type Kind = "manual" | "smart" | "folder";

function CrateDialog(props: { crate?: Crate; rules: RuleSet | null; close: () => void }) {
  const { crate } = props;
  const crates = getApp().crates;
  const folders = getApp().settings?.folder_crates ?? [];
  const [name, setName] = useState(crate?.name ?? "");
  const [category, setCategory] = useState(crate?.category ?? "");
  const [kind, setKind] = useState<Kind>(crate ? (folders.includes(crate.id) ? "folder" : crate.kind) : props.rules ? "smart" : "manual");
  const [color, setColor] = useState<string | null>(crate?.color ?? null);
  const [parent, setParent] = useState<number | null>(crate?.parent_id ?? null);
  const [rules, setRules] = useState<RuleSet>(crate?.rules ?? props.rules ?? emptyRuleSet());
  const [error, setError] = useState<string | null>(null);
  const [confirmDelete, setConfirmDelete] = useState(false);
  const [total, setTotal] = useState<number | null>(null);

  const clean = cleanRuleSet(rules);
  const hasRules = clean != null && clean.rules.length > 0;
  const cleanKey = JSON.stringify(clean);
  useEffect(() => {
    let live = true;
    if (kind !== "smart" || !hasRules) {
      setTotal(null);
      return;
    }
    api.previewRules(clean!).then(
      (r) => live && (setTotal(r.total), setError(null)),
      (e) => live && setError(String((e as Error).message ?? e)),
    );
    return () => {
      live = false;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [cleanKey, kind]);

  const canSave = name.trim() !== "" && (kind !== "smart" || hasRules);

  const save = async () => {
    const input = {
      name: name.trim(),
      kind: kind === "smart" ? "smart" : "manual",
      color,
      category: category.trim() === "" ? null : category.trim(),
      parent_id: parent,
      rules: kind === "smart" ? clean : null,
    };
    try {
      const c = crate ? await api.updateCrate(crate.id, input) : await api.createCrate(input);
      const isFolder = folders.includes(c.id);
      if ((kind === "folder") !== isFolder) {
        const next = kind === "folder" ? [...folders, c.id] : folders.filter((x) => x !== c.id);
        await call("set_setting_v2", { key: "folder_crates", value: next });
      }
      await bump();
      go("crate", { crateId: c.id });
      props.close();
    } catch (e) {
      setError(String((e as Error).message ?? e));
    }
  };

  const del = async () => {
    const ok = await guard(
      async () => {
        await api.deleteCrate(crate!.id);
        if (folders.includes(crate!.id)) await call("set_setting_v2", { key: "folder_crates", value: folders.filter((x) => x !== crate!.id) });
      },
      { done: "Crate deleted. Tracks and files stay.", bump: true },
    );
    go("crates");
    if (ok !== undefined) props.close();
  };

  return (
    <Dialog
      title={crate ? "Edit crate" : "New crate"}
      width={768}
      actions={
        <>
          {crate ? (
            confirmDelete ? (
              <Btn kind="filled" danger onClick={del}>Yes, delete crate</Btn>
            ) : (
              <Btn kind="text" danger onClick={() => setConfirmDelete(true)}>Delete crate</Btn>
            )
          ) : null}
          <Btn kind="text" onClick={props.close}>Cancel</Btn>
          <Btn kind="filled" onClick={canSave ? save : undefined}>{crate ? "Save changes" : "Create crate"}</Btn>
        </>
      }
    >
      <div style={{ width: 720, maxWidth: "100%", maxHeight: "65vh", overflowY: "auto" }}>
        <div className="wrap" style={{ gap: 12 }}>
          <div style={{ width: 300 }}>
            <TextField label="Name" placeholder="e.g. Afrobeats 2010s peak time" value={name} onChange={setName} autoFocus />
          </div>
          <div style={{ width: 180 }}>
            <Select
              label="Inside folder (optional)"
              value={parent}
              options={[{ value: null, label: "Top level" }, ...crates.filter((c) => c.id !== crate?.id).map((c) => ({ value: c.id as number | null, label: c.name }))]}
              onChange={setParent}
            />
          </div>
          <div style={{ width: 180 }}>
            <TextField label="Category (optional)" value={category} onChange={setCategory} />
          </div>
        </div>
        <div style={{ height: 12 }} />
        {!crate ? (
          <Segmented<Kind>
            value={kind}
            options={[
              { value: "manual", label: "Manual — you add tracks" },
              { value: "smart", label: "Smart — rules pick tracks" },
              { value: "folder", label: "Folder" },
            ]}
            onChange={setKind}
          />
        ) : null}
        <div style={{ height: 12 }} />
        <div className="row">
          <span className="faint">Colour</span>
          <span style={{ width: 8 }} />
          {[null, ...Object.keys(CRATE_COLORS)].map((c) => (
            <button
              key={c ?? "none"}
              type="button"
              className="swatch"
              onClick={() => setColor(c)}
              style={{ margin: 3, padding: 2, borderRadius: "50%", border: `2px solid ${color === c ? "var(--accent)" : "transparent"}`, background: "none", display: "inline-flex", cursor: "pointer" }}
              aria-label={c ?? "No colour"}
            >
              <ColorDot color={c} size={16} />
            </button>
          ))}
        </div>
        {kind === "smart" ? (
          <>
            <div style={{ height: 12 }} />
            <RuleBuilder initial={rules} onChange={setRules} />
            {total != null ? <div className="accent">{`${plural(total, "track")} match now. The crate updates itself as your library changes.`}</div> : null}
          </>
        ) : null}
        {error ? <div style={{ color: "var(--danger)" }}>{error}</div> : null}
      </div>
    </Dialog>
  );
}

/** Saves crates into Serato (replacing Serato crates of the same name). */
export async function showExportCrates(): Promise<void> {
  const folders = getApp().settings?.folder_crates ?? [];
  const crates = getApp().crates.filter((c) => !folders.includes(c.id));
  const dirs = await call<{ using: string[] }>("serato_dirs_v2").catch(() => ({ using: [] as string[] }));
  const dir = dirs.using[0] ?? null;
  await openDialog<void>((close) => <ExportCrates crates={crates} dir={dir} close={() => close()} />);
}

function ExportCrates(props: { crates: Crate[]; dir: string | null; close: () => void }) {
  const [picked, setPicked] = useState<Set<number>>(() => new Set(props.crates.map((c) => c.id)));
  const save = async () => {
    const r = await guard(() => call<{ written: unknown[]; note: string }>("serato_save_virtual", { crate_ids: [...picked] }), { bump: true });
    if (r) {
      toast(`Saved ${r.written.length} crate(s) to Serato. ${r.note}`);
      props.close();
    }
  };
  return (
    <Dialog
      title="Save crates to Serato"
      width={568}
      actions={
        <>
          <Btn kind="text" onClick={props.close}>Cancel</Btn>
          <Btn kind="filled" onClick={props.dir == null || picked.size === 0 ? undefined : save}>Save to Serato</Btn>
        </>
      }
    >
      <div style={{ maxHeight: "60vh", overflowY: "auto" }}>
        <HintText>
          {props.dir == null
            ? "No _Serato_ folder was found. Choose one on Crates → Serato crates."
            : `Each crate is saved into ${props.dir}. A Serato crate with the same name is replaced. Close Serato first.`}
        </HintText>
        <div style={{ height: 8 }} />
        {props.crates.map((c) => (
          <div
            key={c.id}
            className="tile flush dense click"
            onClick={() => {
              const n = new Set(picked);
              if (n.has(c.id)) n.delete(c.id);
              else n.add(c.id);
              setPicked(n);
            }}
          >
            <div className="body">
              <div>{c.name}</div>
              <div className="sub">{plural(c.track_count, "track")}</div>
            </div>
            <Checkbox value={picked.has(c.id)} />
          </div>
        ))}
      </div>
    </Dialog>
  );
}
