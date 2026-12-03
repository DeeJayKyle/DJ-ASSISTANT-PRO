// The app: the 2.x shell, plus the one-time note after updating from 2.x and
// a page for when the engine cannot be reached.
import { call, isBridge } from "./lib/api";
import { go, useApp } from "./lib/state";
import { Btn, Dialog, EmptyState, openDialog } from "./ui/kit";
import { Shell, startApp } from "./ui/Shell";
import { CircleAlert } from "lucide-react";

interface UpgradeReport {
  ok: boolean;
  seen: boolean;
  accounts: { name: string; tracks?: number; crates?: number; verified?: boolean; error?: string }[];
}

/** Shown once after updating from 2.x: what came over, and that 2.x data was kept. */
export async function showUpgradeNote() {
  const r = await call<UpgradeReport | null>("upgrade_report").catch(() => null);
  if (!r || r.seen) return;
  const done = r.accounts.filter((a) => !a.error);
  const failed = r.accounts.filter((a) => a.error);
  await openDialog<void>((close) => (
    <Dialog title="Updated to DJ Assistant 3" width={560} actions={<Btn kind="filled" onClick={() => close()}>Got it</Btn>}>
      <div className="muted">
        {done.map((a) => `${a.name}: ${(a.tracks ?? 0).toLocaleString()} tracks, ${(a.crates ?? 0).toLocaleString()} crates${a.verified ? "" : " (some counts differ)"}`).join(" · ")}.
        {failed.length ? ` Not brought over: ${failed.map((a) => `${a.name} (${a.error})`).join("; ")}.` : ""} Your ratings, notes, crates, analysis and settings came with them. The 2.x files were only read and are kept as they were.
      </div>
    </Dialog>
  ));
  await call("upgrade_report_seen").catch(() => undefined);
}

export async function boot() {
  // dev/e2e builds only (the bridge is compiled out of releases)
  if (isBridge) (window as unknown as { __djGo: typeof go }).__djGo = go;
  await startApp();
  void showUpgradeNote();
}

export default function App() {
  const error = useApp((s) => s.backendError);
  const ready = useApp((s) => s.settings != null);
  if (error && !ready) {
    return (
      <div className="shell" style={{ display: "flex", alignItems: "center", justifyContent: "center" }}>
        <EmptyState icon={CircleAlert} title="The app's engine could not be reached" message={error} action={<Btn kind="filled" onClick={() => location.reload()}>Try again</Btn>} />
      </div>
    );
  }
  return <Shell />;
}
