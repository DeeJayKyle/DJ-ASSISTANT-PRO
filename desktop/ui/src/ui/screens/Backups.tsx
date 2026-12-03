// Backups & Settings → Backups (2.x backups_screen.dart): the ZIPs of
// Serato's crates and library taken before every change, with Restore.
import { useEffect, useState } from "react";
import { Archive, FolderOpen } from "lucide-react";
import { call, reveal } from "../../lib/api";
import { bytes, dateTime } from "../../lib/format";
import { guard, useVersion } from "../../lib/state";
import { Btn, EmptyState, PageFrame, Panel, Tile, confirm } from "../kit";

interface Backup {
  file: string;
  at: number;
  bytes: number;
  source: string;
  reason: string;
}

export function BackupsScreen() {
  const v = useVersion();
  const [all, setAll] = useState<Backup[]>([]);
  const [dir, setDir] = useState<string | null>(null);
  useEffect(() => {
    call<Backup[]>("serato_backups").then(setAll, () => undefined);
    call<{ backups: string }>("data_paths").then((p) => setDir(p.backups), () => undefined);
  }, [v]);

  const restore = async (b: Backup) => {
    const ok = await confirm({
      title: "Restore this backup?",
      message: `Every crate in ${b.source} is replaced by the ones saved on ${dateTime(b.at)}, and Serato's library goes back to that moment. What is there now is backed up first, so this can be undone.`,
      ok: "Restore",
      danger: true,
    });
    if (!ok) return;
    await guard(() => call("serato_restore", { file: b.file, label: dateTime(b.at) }), { done: "Restored. Start Serato DJ to see it.", bump: true });
  };

  return (
    <PageFrame
      title="Serato backups"
      subtitle="Before every change to Serato's crates or library, a ZIP of _Serato_/Subcrates and database V2 is saved here. The newest 20 are kept."
      actions={
        <>
          <Btn icon={FolderOpen} onClick={dir ? () => void reveal(dir) : undefined}>Open folder</Btn>
          <Btn kind="filled" icon={Archive} onClick={() => void guard(() => call("serato_backup_now"), { done: "Backed up.", bump: true })}>Back up now</Btn>
        </>
      }
    >
      {all.length === 0 ? (
        <EmptyState icon={Archive} title="No backups yet" message="One is made automatically the first time the app changes Serato's crates or library." />
      ) : (
        <Panel>
          {all.map((b) => (
            <Tile
              key={b.file}
              flush
              leading={<Archive size={22} color="var(--accent)" />}
              title={<span className="ellipsis">{b.reason ? b.reason.replaceAll("%%", " › ") : "Backup"}</span>}
              subtitle={<span className="small faint ellipsis">{`${dateTime(b.at)} · ${bytes(b.bytes)} · ${b.source}`}</span>}
              trailing={<Btn kind="text" onClick={() => void restore(b)}>Restore</Btn>}
            />
          ))}
        </Panel>
      )}
    </PageFrame>
  );
}
