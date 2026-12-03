// Backups & Settings → Settings (2.x settings_screen.dart): appearance,
// library, Serato folder, changes to music files, removed songs, reset and
// delete, updates and about.
import { useEffect, useState, type ReactNode } from "react";
import { BrushCleaning, Check, Disc3, FolderOpen, Keyboard, Package, RotateCcw, SettingsIcon, Trash2, Undo2, type LucideIcon } from "lucide-react";
import { api, call, checkForUpdate, installUpdate, pickFolder } from "../../lib/api";
import { dateTime, plural } from "../../lib/format";
import { getApp, go, guard, setApp, setSetting, toast, useApp, useVersion, userLimit } from "../../lib/state";
import type { ChangeLogEntry } from "../../lib/types";
import { Btn, HintText, PageFrame, Panel, ProgressLine, Segmented, SwitchTile, Tile, confirm } from "../kit";
import { showShortcuts } from "./Shortcuts";

interface FileSync {
  on: boolean;
  queued: number;
  last: { written: number; skipped: number; failed: number; at: number } | null;
}

export function SettingsScreen() {
  const v = useVersion();
  const st = useApp((s) => s.settings);
  const appVersion = useApp((s) => s.appVersion);
  const waiting = useApp((s) => s.update);
  const job = useApp((s) => s.jobs.find((j) => j.kind === "file_sync") ?? null);
  const [serato, setSerato] = useState<string[]>([]);
  const [sync, setSync] = useState<FileSync | null>(null);
  const [log, setLog] = useState<ChangeLogEntry[]>([]);
  const [paths, setPaths] = useState<{ data_dir: string; catalogue: string } | null>(null);
  const [updateMsg, setUpdateMsg] = useState<string | null>(null);

  useEffect(() => {
    call<{ using: string[] }>("serato_dirs_v2").then((d) => setSerato(d.using), () => undefined);
    call<FileSync>("file_sync_status").then(setSync, () => undefined);
    api.changeLog().then(setLog, () => undefined);
    call<{ data_dir: string; catalogue: string }>("data_paths").then(setPaths, () => undefined);
  }, [v]);

  if (!st) return <PageFrame title="Settings">{null}</PageFrame>;
  const rows = userLimit("list_rows");
  const sw = (key: string, title: string, sub?: string) => <SwitchTile title={title} subtitle={sub} value={st[key] === true} onChange={(x) => void setSetting(key, x)} />;
  const choice = (key: string, title: string, opts: [string, string][]) => (
    <div className="wrap" style={{ justifyContent: "space-between", gap: "8px 12px", padding: "6px 0" }}>
      <span>{title}</span>
      <Segmented value={String(st[key])} options={opts.map(([value, label]) => ({ value, label }))} onChange={(x) => void setSetting(key, x)} />
    </div>
  );

  const syncText = [
    sync && sync.queued > 0 ? `${sync.queued} track(s) waiting to be written.` : null,
    sync?.last ? `Last: ${sync.last.written} written, ${sync.last.skipped} already up to date or not writable, ${sync.last.failed} failed · ${dateTime(sync.last.at)}.` : null,
    sync && sync.queued === 0 && !sync.last ? "Nothing written yet." : null,
  ]
    .filter(Boolean)
    .join(" ");

  return (
    <PageFrame title="Settings" subtitle="Everything here is stored on this computer, per account.">
      <div className="stack">
        <Panel title="Appearance">
          {choice("theme", "Theme", [
            ["dark", "Dark"],
            ["light", "Light"],
          ])}
          {choice("key_notation", "Keys", [
            ["camelot", "Camelot (8A)"],
            ["musical", "Musical (Am)"],
          ])}
          {choice("accent", "Accent", [
            ["mint", "Mint"],
            ["cyan", "Cyan"],
            ["violet", "Violet"],
            ["amber", "Amber"],
            ["rose", "Rose"],
          ])}
        </Panel>
        <Panel title="Library">
          {sw(
            "auto_prep",
            "Analyse new songs automatically",
            "After every scan, new songs get their artist and title from the file name if missing, BPM and key from Serato, then genre, year, album and label from the online analysers (majority wins), written into the files.",
          )}
          <Btn
            kind="text"
            icon={Undo2}
            onClick={async () => {
              const ok = await confirm({
                title: "Undo every automatic change?",
                message: "Every value the analysers changed goes back to what it was before, in the catalogue and in the files. Values you have changed since are left as they are.",
                ok: "Undo them",
              });
              if (!ok) return;
              await guard(
                async () => {
                  const r = await call<{ ok: number; failed: number }>("undo_auto");
                  toast(`Undid ${plural(r.ok, "automatic change")}${r.failed === 0 ? "" : `; ${plural(r.failed, "value")} changed since were kept`}.`);
                },
                { bump: true },
              );
            }}
          >
            Undo every automatic change…
          </Btn>
        </Panel>
        <Panel title="Serato" subtitle="Where Serato DJ keeps its crates and library. Used for BPM, key and crates.">
          <div className="muted">{serato.length === 0 ? "No _Serato_ folder found." : `Using: ${serato.join(", ")}`}</div>
          <div style={{ height: 8 }} />
          <div className="wrap gap8">
            <Btn
              icon={FolderOpen}
              onClick={async () => {
                const d = await pickFolder("Use this _Serato_ folder");
                if (d) await setSetting("serato_dir", d);
              }}
            >
              Choose the _Serato_ folder…
            </Btn>
            {st.serato_dir ? <Btn kind="text" onClick={() => void setSetting("serato_dir", "")}>Find it automatically</Btn> : null}
          </div>
        </Panel>
        <Panel title="Changes to music files" subtitle="Fixes are written straight into your original files. No copies are made.">
          {sw(
            "sync_to_files",
            "Write changes into the music files",
            "Title, artist, album, genre, year, label, BPM, key and Grouping (energy and mood, like \"E7 · Uplifting\") go into the file's own tags, and then into Serato's library so Serato shows them without a rescan. The audio is checked bit for bit and Serato's cues and beatgrids are kept. MP3 and FLAC get every field; M4A all but BPM, key and label; WAV, AIFF and Ogg keep their values in DJ Assistant only.",
          )}
          {sw("energy_to_comment", "Also write energy and mood into Comments", 'Off: Comments are left alone (Mixed In Key and many DJs keep "8A - Energy 6" there). On: Comments get the same text as Grouping.')}
          {sw(
            "write_backups",
            "Keep a backup copy before each write",
            "Off: the original file is changed in place and no copy is kept; Undo writes the previous values back. On: a verified copy is kept in the app's data folder and can be restored.",
          )}
          <div style={{ paddingBottom: 12 }}>
            {job?.state === "running" ? <ProgressLine label="Writing to music files…" done={job.done} total={job.total} /> : null}
            <div className="small muted">{syncText}</div>
          </div>
          <div style={{ fontWeight: 700 }}>Change log</div>
          {(rows == null ? log : log.slice(0, rows)).map((c) => (
            <Tile
              key={c.id}
              dense
              flush
              title={<span className="ellipsis">{c.path}</span>}
              subtitle={`${c.action} · ${c.status} · ${dateTime(c.at)}`}
              trailing={c.status === "done" ? <Btn kind="text" onClick={() => void guard(() => api.rollback(c.id), { done: "Restored the original file from its backup.", bump: true })}>Roll back</Btn> : undefined}
            />
          ))}
        </Panel>
        <RemovedSongsPanel />
        <ResetPanel serato={serato} />
        <Panel title="Updates">
          {sw("auto_update", "Check for updates automatically", "When the app starts and every few hours. Sends only the request for the release manifest to GitHub.")}
          {st.auto_update
            ? sw(
                "auto_install_update",
                "Install updates automatically",
                "A new version is downloaded in the background, its signature is checked, and it installs when you close DJ Assistant. Your library, crates and settings are kept.",
              )
            : null}
          <div className="row gap8">
            <span className="grow">{`DJ Assistant ${appVersion}`}</span>
            {waiting ? (
              <Btn kind="filled" icon={RotateCcw} onClick={() => void guard(() => installUpdate())}>{`Restart and update to ${waiting.version}`}</Btn>
            ) : null}
            <Btn
              kind="text"
              onClick={() =>
                void guard(async () => {
                  const u = await checkForUpdate();
                  if (u.available && u.version) setApp({ update: { version: u.version } });
                  setUpdateMsg(u.available ? `Version ${u.version} is available.` : "You're up to date.");
                })
              }
            >
              Check now
            </Btn>
          </div>
          {updateMsg ? <div className="faint">{updateMsg}</div> : null}
        </Panel>
        <Panel title="About">
          <div className="muted selectable" style={{ whiteSpace: "pre-line" }}>
            {`Data folder: ${paths?.data_dir ?? ""}\nCatalogue: ${paths?.catalogue ?? ""}\nNo telemetry. Nothing is sent online unless you turn a service on.`}
          </div>
          <div style={{ height: 8 }} />
          <Btn kind="text" icon={Keyboard} iconSize={16} onClick={() => showShortcuts()}>Keyboard shortcuts (F1)</Btn>
        </Panel>
      </div>
    </PageFrame>
  );
}

function ResetPanel({ serato }: { serato: string[] }) {
  const ask = (title: string, message: string, ok: string) => confirm({ title, message, ok, danger: true });
  const item = (icon: LucideIcon, title: string, sub: string, button: string, run: () => Promise<void>): ReactNode => {
    const I = icon;
    return (
      <Tile
        flush
        leading={<I size={22} color="var(--danger)" />}
        title={title}
        subtitle={<span className="small faint">{sub}</span>}
        trailing={<Btn danger onClick={() => void run()}>{button}</Btn>}
      />
    );
  };
  return (
    <Panel title="Reset and delete" subtitle="Your music files are never deleted by any of these.">
      {item(Package, "Delete all crates in DJ Assistant", "Every crate and crate folder made in the Crate builder.", "Delete crates", async () => {
        if (!(await ask("Delete all crates?", "Every crate in DJ Assistant is deleted. Crates saved in Serato stay until you delete them there (Crates → Serato crates).", "Delete crates"))) return;
        await guard(
          async () => {
            for (const c of getApp().crates) if (c.parent_id == null) await api.deleteCrate(c.id);
            await call("set_setting_v2", { key: "folder_crates", value: [] });
          },
          { done: "All crates deleted.", bump: true },
        );
      })}
      {item(Disc3, "Delete all Serato crates", "Every .crate file in your _Serato_ folder(s). Close Serato first.", "Delete in Serato", async () => {
        if (serato.length === 0) {
          toast("No _Serato_ folder found.", true);
          return;
        }
        if (!(await ask("Delete every Serato crate?", `All crates in ${serato.join(", ")} are deleted. Serato's library and your music stay.`, "Delete Serato crates"))) return;
        await guard(
          async () => {
            let n = 0;
            for (const d of serato) n += (await call<{ deleted: number }>("serato_delete_all", { dir: d })).deleted;
            toast(`Deleted ${plural(n, "Serato crate")}.`);
          },
          { bump: true },
        );
      })}
      {item(SettingsIcon, "Reset settings", "Every setting back to its default; saved API keys are removed.", "Reset settings", async () => {
        if (!(await ask("Reset all settings?", "Every setting goes back to its default and saved API keys are removed. Your library and crates stay.", "Reset settings"))) return;
        await guard(() => call("reset_all_settings"), { done: "Settings reset.", bump: true });
      })}
      {item(BrushCleaning, "Empty this account", "Library list, crates, analysis, change history and settings of this account.", "Empty account", async () => {
        if (!(await ask("Empty this account?", "Everything DJ Assistant stored for this account is deleted. Your music files are not touched; scan your folders again to start over.", "Empty account"))) return;
        await guard(() => call("account_empty"), { done: "The account is empty.", bump: true });
        go("home");
      })}
      {item(Trash2, "Delete all app data", "Every account, crate, setting, API key and backup. DJ Assistant starts as new.", "Delete everything", async () => {
        if (!(await ask("Delete all DJ Assistant data?", "Every account with its library list, crates, analysis, settings, API keys and backups is deleted. This cannot be undone. Your music files and Serato are not touched.", "Delete everything"))) return;
        await guard(
          async () => {
            await call("reset_all_settings");
            await call("wipe_all_data");
          },
          { done: "All app data deleted. DJ Assistant starts fresh.", bump: true },
        );
        go("home");
      })}
    </Panel>
  );
}

interface Hidden {
  path_key: string;
  path: string;
  artist: string | null;
  title: string | null;
}

function RemovedSongsPanel() {
  const v = useVersion();
  const [hidden, setHidden] = useState<Hidden[]>([]);
  useEffect(() => {
    call<Hidden[]>("hidden_songs").then(setHidden, () => undefined);
  }, [v]);
  const shown = hidden.slice(0, 200);
  return (
    <Panel
      title="Removed songs"
      subtitle="Songs you deleted from the library. Their files were left on disk; scans skip them until you bring them back."
      trailing={
        hidden.length ? (
          <Btn kind="text" onClick={() => void guard(() => call("restore_hidden", { keys: hidden.map((h) => h.path_key) }), { done: "All removed songs will come back on the next scan.", bump: true })}>
            Bring all back
          </Btn>
        ) : undefined
      }
    >
      {hidden.length === 0 ? (
        <HintText icon={Check}>Nothing removed.</HintText>
      ) : (
        shown.map((h) => (
          <Tile
            key={h.path_key}
            dense
            flush
            title={[h.artist, h.title].filter((x) => x).join(" — ")}
            subtitle={h.path}
            trailing={<Btn kind="text" onClick={() => void guard(() => call("restore_hidden", { keys: [h.path_key] }), { done: "It will come back on the next scan.", bump: true })}>Bring back</Btn>}
          />
        ))
      )}
    </Panel>
  );
}


