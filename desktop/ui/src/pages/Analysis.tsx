// Analysis: BPM, key, energy, loudness, waveform, cues (Rust, in-process)
// and spectrum checks (Python worker). Results are labelled estimates with
// confidence; values you type always win.
import { Cpu, Pause, Play, Square, Waves } from "lucide-react";
import { api, call } from "../lib/api";
import { plural } from "../lib/format";
import { bump, fail, refreshWorker, toast, useStore } from "../lib/store";
import type { JobState } from "../lib/types";
import { Btn, Notice, Progress, useAsync } from "../components/ui";

export function AnalysisPage() {
  const version = useStore((s) => s.version);
  const jobs = useStore((s) => s.jobs);
  const worker = useStore((s) => s.worker);
  const sum = useAsync(() => api.analysisSummary(), [version]);
  const analysis = jobs.find((j) => j.kind === "analysis");
  const spectrum = jobs.find((j) => j.kind === "spectrum");
  const spectrumOk = worker?.available && worker.features.some((f) => f.id === "spectrum" && f.available);

  return (
    <div className="page">
      <div className="page-head">
        <div className="grow">
          <h1>Analysis</h1>
          <div className="sub">Reads audio to estimate BPM (with half/double-time checks), key, energy, loudness, peaks and clipping, intro/outro and cue points, plus a waveform. Files are only read. Estimates are labelled with how sure they are, and anything you set yourself takes priority.</div>
        </div>
      </div>
      <div className="grid two">
        <section className="card">
          <div className="card-head"><Waves size={16} /><h3 className="grow">Track analysis</h3></div>
          <div className="row" style={{ gap: 24, flexWrap: "wrap" }}>
            <Big n={sum.data?.analysed} label="analysed" />
            <Big n={sum.data?.pending} label="waiting" />
            <Big n={sum.data?.errors} label="couldn't be read" tone={sum.data?.errors ? "bad" : undefined} />
          </div>
          {sum.data ? <div className="faint" style={{ fontSize: 12.5, marginTop: 6 }}>Method {sum.data.method}, version {sum.data.version}. Tracks are re-analysed only when the file changes or the method improves.</div> : null}
          <JobBox job={analysis} kind="analysis" />
          <div className="row" style={{ marginTop: 12 }}>
            <Btn variant="primary" disabled={running(analysis)} onClick={() => api.startAnalysis().then((r) => toast(r.paused_for_gig ? "Analysis queued; it waits while Gig Mode is on." : "Analysing in the background. You can keep working."), fail)}><Play size={15} />Analyse new and changed</Btn>
            <Btn disabled={running(analysis)} onClick={() => api.startAnalysis(undefined, true).then(() => toast("Re-analysing everything."), fail)}>Re-analyse all</Btn>
          </div>
        </section>
        <section className="card">
          <div className="card-head"><Cpu size={16} /><h3 className="grow">Spectrum check</h3><span className={`badge ${spectrumOk ? "ok" : "warn"}`}>{spectrumOk ? "ready" : "unavailable"}</span></div>
          <p className="muted" style={{ fontSize: 13.5 }}>Looks for a frequency cut-off that suggests a file was made from a lower-quality source. It is a clue, not proof: some masters roll off high frequencies on purpose. Lossless files are skipped unless you include them.</p>
          {!spectrumOk ? <Notice kind="warn" title="The analysis worker isn't available">{worker?.reason ?? "Checking…"}. Everything else in the app works without it. <Btn small onClick={() => refreshWorker()}>Check again</Btn></Notice> : null}
          <JobBox job={spectrum} kind="spectrum" />
          <div className="row" style={{ marginTop: 12 }}>
            <Btn variant="primary" disabled={!spectrumOk || running(spectrum)} onClick={() => call("start_spectrum", {}).then(() => toast("Checking spectra in the background."), fail)}><Play size={15} />Check lossy files</Btn>
            <Btn disabled={!spectrumOk || running(spectrum)} onClick={() => call("start_spectrum", { include_lossless: true }).then(() => toast("Checking all files, including lossless."), fail)}>Include lossless</Btn>
          </div>
        </section>
      </div>
    </div>
  );
}

const running = (j?: JobState) => !!j && (j.state === "running" || j.state === "paused");

function Big({ n, label, tone }: { n?: number; label: string; tone?: string }) {
  return <div><div className="big num" style={{ color: tone ? `var(--${tone})` : undefined }}>{n == null ? "…" : n.toLocaleString()}</div><div className="muted">{label}</div></div>;
}

export function JobBox({ job, kind }: { job?: JobState; kind: string }) {
  if (!job || job.state === "idle") return null;
  if (!running(job)) {
    return <Notice kind={job.state === "failed" ? "bad" : undefined} title={`Last run ${job.state}`}>{plural(job.done, "file")} done{job.errors ? `, ${job.errors} couldn't be read` : ""}.{job.message ? ` ${job.message}` : ""}</Notice>;
  }
  return (
    <div className="card flat" style={{ marginTop: 10 }}>
      <div className="row"><strong className="grow">{job.state === "paused" ? "Paused" : "Working…"} {job.done.toLocaleString()} / {job.total.toLocaleString()}</strong>
        <Btn small onClick={() => api.pauseJob(kind, job.state !== "paused").then(bump, fail)}>{job.state === "paused" ? <><Play size={13} />Resume</> : <><Pause size={13} />Pause</>}</Btn>
        <Btn small variant="ghost" onClick={() => api.cancelJob(kind).then(bump, fail)}><Square size={13} />Stop</Btn>
      </div>
      <Progress value={job.done} max={job.total || null} label={`${kind} progress`} />
      {job.errors ? <div className="faint" style={{ fontSize: 12.5 }}>{job.errors} couldn't be read so far</div> : null}
    </div>
  );
}
