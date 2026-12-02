// The assistant sidebar: open by default, resizable (drag or arrow keys),
// hideable and expandable to full width. Works offline with the built-in
// helper; an AI model is used only when the DJ has switched one on. AI actions
// appear as cards and run only when approved; none of them can change files.
import { useEffect, useRef, useState } from "react";
import { Bot, Check, ChevronsLeftRight, EyeOff, Minimize2, Send, ShieldCheck, Trash2, X } from "lucide-react";
import { api } from "../lib/api";
import { getState, go, setPrefs, showInLibrary, useStore, type Page } from "../lib/store";
import type { AiStatus, AiTurn, AssistantReply, RuleSet } from "../lib/types";
import { Btn } from "./ui";

interface Msg { who: "me" | "bot"; text: string; reply?: AssistantReply; turn?: AiTurn }

const VIEW: Record<string, Page> = {
  library: "library", crates: "crates", crate: "crates", duplicates: "duplicates", activity: "sources", health: "health", "health-fix": "health",
  "set-studio": "sets", discovery: "discovery", suggestions: "review", settings: "settings", gig: "sets", "gig-pack": "serato",
};

const STARTERS = ["house tracks 120 to 126 bpm in 8A", "tracks missing a key", "low bitrate tracks", "plan a 60 minute set building energy", "/help"];

export function Assistant() {
  const mode = useStore((s) => s.prefs.sideMode);
  const width = useStore((s) => s.prefs.sideWidth);
  const [msgs, setMsgs] = useState<Msg[]>([{ who: "bot", text: "Hi! Ask me to find tracks, build a crate or plan a set. I work offline; an AI model is optional (Settings → Assistant). I can never change your music files." }]);
  const [input, setInput] = useState("");
  const [busy, setBusy] = useState(false);
  const [ai, setAi] = useState<AiStatus | null>(null);
  const [conv, setConv] = useState<string | null>(null);
  const log = useRef<HTMLDivElement>(null);
  useEffect(() => {
    api.aiStatus().then(setAi, () => setAi(null));
  }, [mode]);
  useEffect(() => {
    log.current?.scrollTo({ top: log.current.scrollHeight });
  }, [msgs]);
  if (mode === "hidden") return <aside className="side hidden" aria-hidden />;

  const runUi = (t: AiTurn) => {
    for (const a of t.ui_actions) {
      if (a.type === "show_tracks") showInLibrary({ text: (a.text as string) ?? null, filters: (a.filters as RuleSet) ?? null, label: (a.label as string) ?? "Assistant results" });
      else if (a.type === "open_view") {
        const p = VIEW[String(a.view)];
        if (p) go(p, a.view === "crate" ? (a.crate_id as number) : null);
      }
    }
  };
  const send = async (q: string) => {
    q = q.trim();
    if (!q || busy) return;
    setInput("");
    setMsgs((m) => [...m, { who: "me", text: q }]);
    setBusy(true);
    try {
      if (ai?.ready && !q.startsWith("/")) {
        const t = await api.aiChat(q, conv);
        setConv(t.conversation_id);
        runUi(t);
        setMsgs((m) => [...m, { who: "bot", text: t.text, turn: t }]);
      } else {
        const r = await api.assistant(q);
        setMsgs((m) => [...m, { who: "bot", text: r.reply, reply: r }]);
        if (r.action === "navigate" && r.target && VIEW[r.target]) go(VIEW[r.target]);
      }
    } catch (e) {
      setMsgs((m) => [...m, { who: "bot", text: `Sorry, that didn't work: ${e instanceof Error ? e.message : e}` }]);
    } finally {
      setBusy(false);
    }
  };
  const decide = async (t: AiTurn, decisions: Record<string, boolean>) => {
    setBusy(true);
    try {
      const n = await api.aiConfirm(t.conversation_id, decisions);
      runUi(n);
      setMsgs((m) => [...m.map((x) => (x.turn === t ? { ...x, turn: { ...t, pending: [] } } : x)), { who: "bot", text: n.text, turn: n }]);
    } catch (e) {
      setMsgs((m) => [...m, { who: "bot", text: `Couldn't run that: ${e instanceof Error ? e.message : e}` }]);
    } finally {
      setBusy(false);
    }
  };

  const startDrag = (e: React.PointerEvent) => {
    const x0 = e.clientX, w0 = getState().prefs.sideWidth;
    const move = (ev: PointerEvent) => setPrefs({ sideWidth: w0 + (x0 - ev.clientX) });
    const up = () => {
      window.removeEventListener("pointermove", move);
      window.removeEventListener("pointerup", up);
    };
    window.addEventListener("pointermove", move);
    window.addEventListener("pointerup", up);
  };

  return (
    <aside className={`side ${mode === "full" ? "full" : ""}`} aria-label="Assistant" style={{ width: mode === "full" ? undefined : width }}>
      {mode !== "full" ? (
        <div
          className="resizer"
          role="separator"
          aria-orientation="vertical"
          aria-label="Resize assistant"
          aria-valuenow={width}
          aria-valuemin={280}
          aria-valuemax={900}
          tabIndex={0}
          onPointerDown={startDrag}
          onKeyDown={(e) => {
            if (e.key === "ArrowLeft") setPrefs({ sideWidth: width + 24 });
            if (e.key === "ArrowRight") setPrefs({ sideWidth: width - 24 });
          }}
        />
      ) : null}
      <div className="chat">
        <div className="head">
          <Bot size={16} />
          <strong className="grow">Assistant</strong>
          <span className={`badge ${ai?.ready ? "accent" : ""}`} title={ai?.ready ? ai.sends : "The built-in helper runs on this computer and sends nothing."}>{ai?.ready ? ai.label : "Offline helper"}</span>
          <Btn icon small variant="ghost" aria-label="Clear conversation" title="Clear" onClick={() => { setMsgs(msgs.slice(0, 1)); if (conv) api.aiReset(conv).catch(() => undefined); setConv(null); }}><Trash2 size={14} /></Btn>
          <Btn icon small variant="ghost" aria-label={mode === "full" ? "Restore width" : "Full width (Ctrl+Shift+J)"} title={mode === "full" ? "Restore" : "Full width"} onClick={() => setPrefs({ sideMode: mode === "full" ? "open" : "full" })}>{mode === "full" ? <Minimize2 size={14} /> : <ChevronsLeftRight size={14} />}</Btn>
          <Btn icon small variant="ghost" aria-label="Hide assistant (Ctrl+J)" title="Hide (Ctrl+J)" onClick={() => setPrefs({ sideMode: "hidden" })}><EyeOff size={14} /></Btn>
        </div>
        <div className="log" ref={log} aria-live="polite">
          {msgs.map((m, i) => (
            <div key={i} className={`msg ${m.who}`}>
              {m.text}
              {m.reply && m.reply.action === "search" && (m.reply.filters || m.reply.text) ? (
                <div className="row wrap" style={{ marginTop: 8 }}>
                  {m.reply.understood.map((u) => <span key={u} className="badge">{u}</span>)}
                  <Btn small variant="primary" onClick={() => showInLibrary({ text: m.reply!.text, filters: m.reply!.filters, label: m.text })}>Show {m.reply.total ?? ""} in library</Btn>
                </div>
              ) : null}
              {m.turn?.pending.length ? (
                <div className="col" style={{ marginTop: 8 }}>
                  {m.turn.pending.map((p) => (
                    <div key={p.id} className="card flat col" style={{ gap: 6 }}>
                      <div className="row"><ShieldCheck size={14} /><strong>Needs your approval</strong></div>
                      <div>{p.summary}</div>
                      <div className="row">
                        <Btn small variant="primary" disabled={busy} onClick={() => decide(m.turn!, { [p.id]: true })}><Check size={13} />Run</Btn>
                        <Btn small disabled={busy} onClick={() => decide(m.turn!, { [p.id]: false })}><X size={13} />Skip</Btn>
                      </div>
                    </div>
                  ))}
                </div>
              ) : null}
              {m.turn?.done.length ? <div className="faint" style={{ fontSize: 12, marginTop: 6 }}>{m.turn.done.map((d) => `${d.ok ? "✓" : "✗"} ${d.summary}`).join(" · ")}</div> : null}
            </div>
          ))}
          {busy ? <div className="msg bot faint">Thinking…</div> : null}
          {msgs.length === 1 ? (
            <div className="row wrap">
              {STARTERS.map((s) => <button key={s} className="chip" onClick={() => send(s)}>{s}</button>)}
            </div>
          ) : null}
        </div>
        <form onSubmit={(e) => { e.preventDefault(); send(input); }}>
          <input className="input grow" placeholder={ai?.ready ? "Ask anything, or / for commands" : "Find tracks, crates, sets… or /help"} value={input} onChange={(e) => setInput(e.target.value)} aria-label="Message the assistant" />
          <Btn type="submit" icon variant="primary" aria-label="Send" disabled={busy || !input.trim()}><Send size={15} /></Btn>
        </form>
      </div>
    </aside>
  );
}
