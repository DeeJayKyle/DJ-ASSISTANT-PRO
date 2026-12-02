// Settings: appearance, library, safety, online services, AI, accounts.
// Online services and AI are off until switched on; each says what it sends.
// Keys go to Windows Credential Manager, never into the catalogue or logs.
import { useState } from "react";
import { Cpu, Globe, KeyRound, Palette, Shield, Sparkles, Users } from "lucide-react";
import { api, checkForUpdate, installUpdate, isDesktop, type UpdateInfo } from "../lib/api";
import { ACCENTS, type UiPrefs } from "../lib/prefs";
import { bump, fail, refreshCore, refreshWorker, setPrefs, toast, useStore, boot } from "../lib/store";
import type { Service } from "../lib/types";
import { Btn, Dialog, Loading, Notice, Switch, useAsync } from "../components/ui";

type Tab = "appearance" | "library" | "safety" | "online" | "ai" | "accounts" | "about";

export function SettingsPage() {
  const [tab, setTab] = useState<Tab>("appearance");
  const TABS: [Tab, string, React.ReactNode][] = [["appearance", "Appearance", <Palette size={14} />], ["library", "Library", <Cpu size={14} />], ["safety", "Safety", <Shield size={14} />], ["online", "Online services", <Globe size={14} />], ["ai", "AI assistant", <Sparkles size={14} />], ["accounts", "Accounts", <Users size={14} />], ["about", "About", null]];
  return (
    <div className="page">
      <div className="page-head"><div className="grow"><h1>Settings</h1><div className="sub">Saved per account. Shortcuts: press F1 for the list.</div></div></div>
      <div className="tabs" role="tablist">{TABS.map(([t, l, i]) => <button key={t} role="tab" aria-selected={tab === t} onClick={() => setTab(t)}><span className="row" style={{ gap: 6 }}>{i}{l}</span></button>)}</div>
      {tab === "appearance" ? <Appearance /> : tab === "library" ? <Library /> : tab === "safety" ? <Safety /> : tab === "online" ? <Online /> : tab === "ai" ? <Ai /> : tab === "accounts" ? <Accounts /> : <About />}
    </div>
  );
}

function Seg<T extends string>({ label, value, options, onChange }: { label: string; value: T; options: [T, string][]; onChange: (v: T) => void }) {
  return (
    <div className="row wrap" style={{ marginBottom: 12 }}>
      <span style={{ width: 160 }}>{label}</span>
      <div className="row" role="radiogroup" aria-label={label} style={{ gap: 4 }}>{options.map(([v, l]) => <button key={v} role="radio" aria-checked={value === v} className="chip" onClick={() => onChange(v)}>{l}</button>)}</div>
    </div>
  );
}

function Appearance() {
  const p = useStore((s) => s.prefs);
  const set = (patch: Partial<UiPrefs>) => setPrefs(patch);
  return (
    <section className="card">
      <Seg label="Theme" value={p.theme} options={[["dark", "Dark"], ["light", "Light"], ["system", "Match Windows"]]} onChange={(theme) => set({ theme })} />
      <div className="row wrap" style={{ marginBottom: 12 }}>
        <span style={{ width: 160 }}>Accent colour</span>
        <div className="row" role="radiogroup" aria-label="Accent colour">
          {ACCENTS.map((a) => <button key={a.id} role="radio" aria-checked={p.accent === a.value} aria-label={a.label} title={a.label} onClick={() => set({ accent: a.value })} style={{ width: 26, height: 26, borderRadius: 99, background: a.value, border: p.accent === a.value ? "3px solid var(--text)" : "2px solid transparent", cursor: "pointer" }} />)}
          <label className="row faint" style={{ gap: 6 }}>Custom<input type="color" value={p.accent} onChange={(e) => set({ accent: e.target.value })} aria-label="Custom accent colour" /></label>
        </div>
      </div>
      <Seg label="Density" value={p.density} options={[["compact", "Compact"], ["normal", "Normal"], ["comfy", "Comfortable"]]} onChange={(density) => set({ density })} />
      <Seg label="Motion" value={p.motion} options={[["full", "Full"], ["reduced", "Reduced"]]} onChange={(motion) => { set({ motion }); api.setSetting("motion", motion).catch(() => undefined); }} />
      <Seg label="Key notation" value={p.keyNotation} options={[["camelot", "Camelot (8A)"], ["musical", "Musical (Am)"]]} onChange={(keyNotation) => { set({ keyNotation }); api.setSetting("key_notation", keyNotation).then(bump, fail); }} />
      <Seg label="Assistant panel" value={p.sideMode} options={[["open", "Open"], ["hidden", "Hidden"], ["full", "Full width"]]} onChange={(sideMode) => set({ sideMode })} />
      <Seg label="Navigation" value={p.navCollapsed ? "c" : "e"} options={[["e", "Labels"], ["c", "Icons only"]]} onChange={(v) => set({ navCollapsed: v === "c" })} />
      <p className="faint" style={{ fontSize: 12.5 }}>Windows' “reduce animations” setting is always respected. Layout, columns and panel sizes are saved automatically.</p>
    </section>
  );
}

function Library() {
  const s = useStore((x) => x.settings);
  const worker = useStore((x) => x.worker);
  const [kbps, setKbps] = useState<string>("");
  if (!s) return <Loading />;
  return (
    <div className="grid two" style={{ alignItems: "start" }}>
      <section className="card">
        <h3>Quality</h3>
        <label className="row">Flag lossy files below<input className="input num" style={{ width: 80 }} inputMode="numeric" aria-label="Low bitrate threshold" placeholder={String(s.low_bitrate_kbps)} value={kbps} onChange={(e) => setKbps(e.target.value)} />kbps
          <Btn small disabled={!kbps} onClick={() => api.setSetting("low_bitrate_kbps", Number(kbps)).then(() => { toast("Saved."); setKbps(""); refreshCore(); bump(); }, fail)}>Save</Btn></label>
        <p className="faint" style={{ fontSize: 12.5 }}>Default 128. Lossless files and unknown bitrates are never flagged.</p>
        <Switch checked={s.scan_video} onChange={(v) => api.setSetting("scan_video", v).then(refreshCore, fail)} label="Include music videos" hint="Video files in your folders are listed alongside audio." />
        <Switch checked={s.watch_enabled} onChange={(v) => api.setSetting("watch_enabled", v).then(refreshCore, fail)} label="Watch folders for new music" hint="New files are noticed while the app runs. Nothing is moved." />
        <Switch checked={s.learning_enabled} onChange={(v) => api.setSetting("learning_enabled", v).then(refreshCore, fail)} label="Learn from what I play and rate" hint="Stays on this computer. Used to rank suggestions." />
      </section>
      <section className="card">
        <div className="card-head"><Cpu size={16} /><h3 className="grow">Analysis worker</h3><span className={`badge ${worker?.available ? "ok" : "warn"}`}>{worker?.available ? "ready" : "unavailable"}</span></div>
        {worker && !worker.available ? <Notice kind="warn">{worker.reason}. Spectrum checks and deep tag reads are paused; everything else works.</Notice> : null}
        <div className="list">{(worker?.features ?? []).map((f) => <div key={f.id} className="item"><span className={`dot ${f.available ? "ok" : "warn"}`} /><span className="grow">{f.name}</span><span className="faint" style={{ fontSize: 12 }}>{f.note}</span></div>)}</div>
        <Btn small onClick={() => refreshWorker()}>Check again</Btn>
      </section>
    </div>
  );
}

function Safety() {
  const s = useStore((x) => x.settings);
  const [confirm, setConfirm] = useState(false);
  if (!s) return <Loading />;
  return (
    <section className="card">
      <Switch checked={s.allow_file_changes} onChange={(v) => v ? setConfirm(true) : api.setSetting("allow_file_changes", false).then(refreshCore, fail)} label="Allow file changes" hint="Off by default. When on, Files can write tags, rename and move files after you approve an exact preview. Everything is backed up, verified, journalled and can be undone." />
      <div className="list" style={{ marginTop: 10 }}>
        <div className="item"><span className="grow">Serato database, crates, history and settings</span><span className="badge ok">never written</span></div>
        <div className="item"><span className="grow">Serato cues, loops and beatgrids inside files</span><span className="badge ok">preserved and verified on every tag write</span></div>
        <div className="item"><span className="grow">Deleting music</span><span className="badge ok">only via the holding area, which you empty yourself</span></div>
        <div className="item"><span className="grow">AI assistant</span><span className="badge ok">can't change files, Serato or these settings</span></div>
      </div>
      {confirm ? (
        <Dialog title="Allow file changes?" onClose={() => setConfirm(false)} foot={<><Btn onClick={() => setConfirm(false)}>Keep read-only</Btn><Btn variant="primary" onClick={() => api.setSetting("allow_file_changes", true).then(() => { setConfirm(false); refreshCore(); }, fail)}>Allow, with previews</Btn></>}>
          <p>Nothing changes by itself: every change still shows an exact preview and needs your approval.</p>
          <Notice kind="warn">Moving or renaming files breaks Serato's links to them. Close Serato before applying changes.</Notice>
        </Dialog>
      ) : null}
    </section>
  );
}

function Online() {
  const v = useStore((s) => s.version);
  const list = useAsync(() => api.services(), [v]);
  const [keys, setKeys] = useState<Record<string, string>>({});
  if (list.loading && !list.data) return <Loading />;
  return (
    <div className="grid">
      <Notice title="Everything works offline">Online lookups are optional and off until you switch them on. Results come back as suggestions for you to review; nothing is changed automatically. Content from the internet is treated as untrusted text.</Notice>
      {(list.data ?? []).filter((s) => s.id !== "anthropic").map((s: Service) => (
        <section key={s.id} className="card">
          <Switch checked={s.enabled} onChange={(on) => api.setService(s.id, on).then(bump, fail)} label={s.name} hint={s.provides} />
          <p className="faint" style={{ fontSize: 12.5, margin: "6px 0 0" }}><strong>Sends:</strong> {s.sends}</p>
          {s.needs_key ? (
            <form className="row wrap" style={{ marginTop: 8 }} onSubmit={(e) => { e.preventDefault(); api.setSecret(s.id, (keys[s.id] ?? "").trim()).then(() => { toast("Saved to Windows Credential Manager."); setKeys({ ...keys, [s.id]: "" }); bump(); }, fail); }}>
              <KeyRound size={14} />
              <input className="input" type="password" autoComplete="off" placeholder={s.has_key ? "Key saved — enter a new one to replace" : s.id === "spotify" ? "ClientID:ClientSecret" : "API key"} aria-label={`${s.name} key`} value={keys[s.id] ?? ""} onChange={(e) => setKeys({ ...keys, [s.id]: e.target.value })} style={{ width: 300 }} />
              <Btn small type="submit" disabled={!(keys[s.id] ?? "").trim()}>Save key</Btn>
              {s.has_key ? <Btn small variant="ghost" type="button" onClick={() => api.deleteSecret(s.id).then(bump, fail)}>Remove key</Btn> : null}
            </form>
          ) : null}
        </section>
      ))}
    </div>
  );
}

function Ai() {
  const v = useStore((s) => s.version);
  const st = useAsync(() => api.aiStatus(), [v]);
  const [key, setKey] = useState("");
  if (st.loading && !st.data) return <Loading />;
  const s = st.data!;
  const secretName = s.provider === "claude" ? "anthropic" : `ai_${s.provider}`;
  const svc = s.services.find((x) => x.id === s.provider);
  return (
    <section className="card">
      <p className="muted">The assistant panel works offline for searching and navigating. An AI service is optional: it answers questions and proposes actions, which always appear as cards you approve. It can't change files, Serato or safety settings.</p>
      <label className="row" style={{ marginBottom: 10 }}>AI service
        <select className="input" value={s.provider} aria-label="AI service" onChange={(e) => api.setSetting("ai_provider", e.target.value).then(bump, fail)}>
          <option value="off">Off (offline helper only)</option>
          <option value="claude">Claude (Anthropic)</option>
          <option value="local">Local model on this computer</option>
          {s.services.map((x) => <option key={x.id} value={x.id}>{x.label}{x.free ? " (free tier)" : ""}</option>)}
        </select>
      </label>
      {s.provider !== "off" ? <Notice kind="info" title="What is sent">{s.sends}</Notice> : null}
      {s.provider === "claude" ? (
        <label className="row" style={{ marginBottom: 10 }}>Model<select className="input" value={s.model} aria-label="Claude model" onChange={(e) => api.setSetting("ai_model", e.target.value).then(bump, fail)}>{s.claude_models.map((m) => <option key={m.id} value={m.id}>{m.label}</option>)}</select></label>
      ) : null}
      {s.provider !== "off" && s.provider !== "local" ? (
        <form className="row wrap" onSubmit={(e) => { e.preventDefault(); api.setSecret(secretName, key.trim()).then(() => { toast("Saved to Windows Credential Manager."); setKey(""); bump(); }, fail); }}>
          <KeyRound size={14} /><input className="input" type="password" autoComplete="off" style={{ width: 320 }} aria-label="API key" placeholder={(svc?.has_key ?? s.has_key) ? "Key saved — enter a new one to replace" : "API key"} value={key} onChange={(e) => setKey(e.target.value)} />
          <Btn small type="submit" disabled={!key.trim()}>Save key</Btn>
          {(svc?.has_key ?? s.has_key) ? <Btn small variant="ghost" type="button" onClick={() => api.deleteSecret(secretName).then(bump, fail)}>Remove key</Btn> : null}
        </form>
      ) : null}
      {s.provider === "local" ? <p className="muted">Uses an Ollama-compatible server at {s.local_url}. Nothing leaves this computer. DJ Assistant doesn't install or download models for you.</p> : null}
      <p style={{ marginTop: 10 }}><span className={`badge ${s.ready ? "ok" : "warn"}`}>{s.ready ? "ready" : "not ready"}</span> {s.reason}</p>
    </section>
  );
}

function Accounts() {
  const [nonce, setNonce] = useState(0);
  const a = useAsync(() => api.accounts(), [nonce]);
  const [name, setName] = useState("");
  const [del, setDel] = useState<string | null>(null);
  const after = async () => { setNonce((n) => n + 1); await boot(); };
  if (a.loading && !a.data) return <Loading />;
  return (
    <section className="card">
      <p className="muted">Each account has its own catalogue, crates and settings on this computer. There's no sign-in.</p>
      <div className="list">{a.data!.accounts.map((x) => (
        <div key={x.id} className="item"><span className="dot" style={{ background: x.color }} /><span className="grow">{x.name}</span>
          {a.data!.current === x.id ? <span className="badge ok">open</span> : <Btn small onClick={() => api.accountSwitch(x.id).then(after, fail)}>Open</Btn>}
          <Btn small variant="ghost" onClick={() => setDel(x.id)}>Remove…</Btn></div>
      ))}</div>
      <form className="row" style={{ marginTop: 10 }} onSubmit={(e) => { e.preventDefault(); api.accountCreate(name.trim()).then(() => { setName(""); after(); }, fail); }}>
        <input className="input" value={name} onChange={(e) => setName(e.target.value)} placeholder="New account name" aria-label="New account name" /><Btn small type="submit" disabled={!name.trim()}>Create</Btn>
      </form>
      {del ? (
        <Dialog title="Remove this account?" onClose={() => setDel(null)} foot={<><Btn onClick={() => setDel(null)}>Keep it</Btn><Btn variant="danger" onClick={() => api.accountDelete(del).then((r) => { toast(r.kept_backups ? `Removed. Tag-write backups were kept in ${r.kept_backups}.` : "Account removed."); setDel(null); after(); }, fail)}>Remove account</Btn></>}>
          <p>This removes the account's catalogue (crates, ratings, notes, analysis) from DJ Assistant. Your music files and Serato data are not touched. An account imported from 2.x can be imported again.</p>
        </Dialog>
      ) : null}
    </section>
  );
}

function About() {
  const info = useAsync(() => api.appInfo(), []);
  const [upd, setUpd] = useState<UpdateInfo | null>(null);
  const [busy, setBusy] = useState<"check" | "install" | null>(null);
  const check = () => { setBusy("check"); checkForUpdate().then(setUpd, fail).finally(() => setBusy(null)); };
  const install = () => { setBusy("install"); installUpdate().catch((e) => { fail(e); setBusy(null); }); };
  return (
    <section className="card">
      <dl className="kv">
        <dt>Version</dt><dd>{info.data?.version ?? "…"}</dd>
        <dt>Catalogue</dt><dd className="mono" style={{ fontSize: 12 }}>{info.data?.db_path}</dd>
        <dt>Updates</dt><dd>
          <div>Checked only when you ask. Updates are signed with the same key as DJ Assistant 2.x, and installing one keeps your library and settings.</div>
          {isDesktop() ? <div className="row" style={{ gap: 8, marginTop: 6 }}>
            <Btn small busy={busy === "check"} onClick={check}>Check for updates</Btn>
            {upd ? (upd.available ? <><span>Version {upd.version} is available.</span><Btn small variant="primary" busy={busy === "install"} onClick={install}>Install and restart</Btn></> : <span className="faint">You have the latest version.</span>) : null}
          </div> : null}
          {upd?.available && upd.notes ? <p className="faint" style={{ fontSize: 12.5, whiteSpace: "pre-wrap" }}>{upd.notes.slice(0, 1200)}</p> : null}
        </dd>
        <dt>Licences</dt><dd>See THIRD_PARTY_NOTICES in the install folder.</dd>
      </dl>
    </section>
  );
}
