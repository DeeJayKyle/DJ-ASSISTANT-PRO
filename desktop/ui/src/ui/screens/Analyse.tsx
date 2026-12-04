// Analysis → Analyse (2.x analyse_screen.dart): one button for BPM and key
// from Serato, energy on this computer, and the online analysers on many
// tracks at once. Their answers and this computer's BPM/key are combined into
// one result per field; agreed results wait for review under Changes and
// disagreements are flagged there. Offline, the online checks are queued.
import { useEffect, useRef, useState, type ReactNode } from "react";
import { CheckCheck, Disc3, Flag, Globe, Square, Tag, WifiOff, Zap, type LucideIcon } from "lucide-react";
import { api, call } from "../../lib/api";
import { dateTime } from "../../lib/format";
import { bump, guard, setSetting, useApp, useVersion } from "../../lib/state";
import type { JobState, OnlineQueue } from "../../lib/types";
import { Btn, HintText, PageFrame, Panel, Progress, Select, Switch, askText } from "../kit";

interface Analyser {
  id: string;
  name: string;
  gives: string;
  key?: "spotify" | "discogs" | "youtube" | "getsongbpm";
}

const ANALYSERS: Analyser[] = [
  { id: "musicbrainz", name: "MusicBrainz", gives: "Original year, album, label and genre tags. Free." },
  { id: "catalogs", name: "Deezer + Apple Music", gives: "Genre, year, album and label. Free, no key. Two votes." },
  { id: "spotify", name: "Spotify", gives: "Release year, album, artist genres. Needs a free developer key.", key: "spotify" },
  { id: "discogs", name: "Discogs", gives: "Style, original year, album and label. Needs a free personal token.", key: "discogs" },
  { id: "youtube", name: "YouTube Music", gives: "Release year, album, label. Free key, about 100 tracks a day.", key: "youtube" },
  { id: "getsongbpm", name: "GetSongBPM", gives: "BPM and key, checked against this computer's analysis. Free key.", key: "getsongbpm" },
];

const SCOPES: Record<string, string> = {
  new: "New and incomplete tracks",
  all: "Every track (check all again)",
  ids: "The tracks you chose",
};

interface Report {
  summary: string;
  finished_at: number | null;
}

export function AnalyseScreen() {
  const v = useVersion();
  const target = useApp((s) => s.analyseTarget);
  const services = useApp((s) => s.services);
  const energyOn = useApp((s) => s.settings?.energy_analysis === true);
  const autoApply = useApp((s) => s.settings?.online_auto_apply === true);
  const [queue, setQueue] = useState<OnlineQueue | null>(null);
  const [scope, setScope] = useState(target ? "ids" : "new");
  const [job, setJob] = useState<JobState | null>(null);
  const [report, setReport] = useState<Report | null>(null);
  const [serato, setSerato] = useState<string[]>([]);
  const was = useRef<string | null>(null);

  useEffect(() => {
    call<Report | null>("analyse_report").then(setReport, () => undefined);
    call<{ using: string[] }>("serato_dirs_v2").then((d) => setSerato(d.using), () => undefined);
    call<OnlineQueue>("online_queue_status").then(setQueue, () => undefined);
  }, [v]);

  useEffect(() => {
    let alive = true;
    const tick = async () => {
      const j = await api.jobStatus("online").catch(() => null);
      if (!alive || !j) return;
      if (was.current != null && j.state !== was.current) void bump();
      was.current = j.state;
      setJob(j);
    };
    void tick();
    const t = setInterval(tick, 500);
    return () => {
      alive = false;
      clearInterval(t);
    };
  }, []);

  const live = job?.state === "running" || job?.state === "paused";
  const svc = (id: string) => services.find((x) => x.id === id);
  const voters =
    ANALYSERS.filter((a) => {
      const x = svc(a.id);
      return x?.enabled === true && (a.key == null || x?.has_key === true);
    }).length + (svc("catalogs")?.enabled === true ? 1 : 0);

  const run = () => {
    void guard(() => call("analyse_start", { scope, ids: scope === "ids" ? target?.ids ?? null : null }), { done: "Analysing…" });
    setJob((j) => (j ? { ...j, state: "running", message: "Working…" } : j));
  };

  const setKey = async (a: Analyser) => {
    const value = await askText({
      title: `${a.name} key`,
      label:
        a.key === "spotify"
          ? "Client ID:Client secret"
          : a.key === "discogs"
            ? "Discogs personal access token"
            : a.key === "getsongbpm"
              ? "GetSongBPM API key"
              : "YouTube Data API key",
      ok: "Save",
    });
    if (value == null) return;
    await guard(
      async () => {
        await api.setSecret(a.key!, value);
        await api.setService(a.id, true);
      },
      { done: `${a.name} is on.`, bump: true },
    );
  };

  const options = [
    { value: "new", label: SCOPES.new },
    { value: "all", label: SCOPES.all },
    ...(target ? [{ value: "ids", label: target.label }] : []),
  ];

  return (
    <PageFrame
      title="Analyse"
      subtitle="BPM and key from Serato and this computer; genre, year, album, label, BPM and key from the online analysers. Everything is combined into one result per field, with how sure it is and which sources agree."
    >
      <div className="stack12">
        <Panel>
          <div className="wrap gap12">
            <div style={{ width: 340 }}>
              <Select label="Work on" value={options.some((o) => o.value === scope) ? scope : "new"} options={options} onChange={setScope} disabled={live} />
            </div>
            <Btn kind="filled" icon={Globe} onClick={live ? undefined : run}>Analyse</Btn>
            {live ? <Btn icon={Square} onClick={() => void api.cancelJob("online")}>Stop</Btn> : null}
          </div>
        </Panel>
        {live && job ? (
          <Panel>
            <div>{job.message ?? "Working…"}</div>
            <div style={{ height: 8 }} />
            <Progress value={job.total > 0 ? job.done / job.total : null} />
            {job.total > 0 ? <div className="small faint" style={{ marginTop: 4 }}>{`${job.done} of ${job.total}`}</div> : null}
          </Panel>
        ) : report ? (
          <Panel>
            <div className="row gap12">
              <Flag size={22} color="var(--accent)" />
              <div className="grow">{report.summary}</div>
              <span className="small faint">{dateTime(report.finished_at)}</span>
            </div>
          </Panel>
        ) : null}
        {queue && queue.queued > 0 ? (
          <Panel>
            <div className="row gap12">
              <WifiOff size={22} color="var(--warn)" />
              <div className="grow">
                {`${queue.queued.toLocaleString()} track(s) wait for their online check. They kept this computer's results and are checked automatically when you're back online.`}
              </div>
              <Btn
                onClick={
                  live
                    ? undefined
                    : () =>
                        void guard(async () => {
                          const r = await call<{ started: boolean; reason?: string }>("online_queue_retry");
                          if (!r.started) throw new Error(r.reason === "offline" ? "Still offline. The checks will run when the connection is back." : r.reason === "busy" ? "Another analysis is running; the queue runs after it." : "Nothing to check right now.");
                        }, { done: "Checking the queued tracks online…", bump: true })
                }
              >
                Check now
              </Btn>
            </div>
          </Panel>
        ) : null}
        <Panel
          title="Analysers"
          subtitle="Every analyser that is on is asked about each track, and its answers are combined with this computer's BPM and key. When most sources agree you get one suggestion with its confidence and sources. When they disagree (a tie, no clear majority, or the audio measured a different BPM or key) nothing is changed and the field is flagged under Changes → Disagree for you to pick. Replacing a value you already have needs at least two sources agreeing."
        >
          <Row icon={Disc3} name="Serato DJ (BPM and key)" gives={serato.length === 0 ? "No _Serato_ folder found. BPM and key tags in the files are used." : `Serato's own analysis from ${serato.join(", ")}`} on onChange={() => undefined} />
          <Row icon={Zap} name="Energy (this computer)" gives="1–10 energy from the audio, for crates and sorting." on={energyOn} onChange={live ? undefined : (x) => void setSetting("energy_analysis", x)} />
          <div className="divider" />
          {ANALYSERS.map((a) => {
            const x = svc(a.id);
            return (
              <Row
                key={a.id}
                icon={Globe}
                name={a.name}
                gives={a.gives}
                on={x?.enabled === true}
                extra={a.key ? <Btn kind="text" onClick={() => void setKey(a)}>{x?.has_key ? "Change key" : "Add key"}</Btn> : null}
                onChange={
                  live
                    ? undefined
                    : (on) => {
                        if (on && a.key && !x?.has_key) {
                          void setKey(a);
                          return;
                        }
                        void guard(() => api.setService(a.id, on), { bump: true });
                      }
                }
              />
            );
          })}
          <Row icon={Tag} name="OneTagger" gives="Beatport, Traxsource, Juno and more. Not available in this version." on={false} />
          <div className="divider" />
          <Row
            icon={CheckCheck}
            name="Apply agreed results automatically"
            gives="Off: every result waits for your review under Changes. On: results all sources agree on are applied straight away (marked automatic, undoable). Disagreements always wait for you."
            on={autoApply}
            onChange={live ? undefined : (x) => void setSetting("online_auto_apply", x)}
          />
          <div style={{ paddingTop: 8 }}>
            <HintText>
              {voters === 0
                ? "Switch on at least one online analyser to fix genre, year and tags."
                : autoApply
                  ? `${voters} vote(s) per track. Agreed results are applied straight away and listed under Changes, where Undo puts the old value back.`
                  : `${voters} vote(s) per track. Results wait for your review under Changes → Waiting; disagreements are under Changes → Disagree.`}
            </HintText>
          </div>
        </Panel>
      </div>
    </PageFrame>
  );
}

function Row(props: { icon: LucideIcon; name: string; gives: string; on: boolean; onChange?: (v: boolean) => void; extra?: ReactNode }) {
  const I = props.icon;
  return (
    <div className="tile flush">
      <span className="lead" style={{ color: props.on ? "var(--accent)" : "var(--faint)" }}>
        <I size={22} />
      </span>
      <div className="body">
        <div>{props.name}</div>
        <div className="sub">{props.gives}</div>
      </div>
      <div className="trail row gap4">
        {props.extra}
        <Switch value={props.on} onChange={props.onChange} label={props.name} />
      </div>
    </div>
  );
}
