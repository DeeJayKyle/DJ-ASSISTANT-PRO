import { useEffect, useLayoutEffect, useRef, useState, type ReactNode } from "react";
import { AlertTriangle, Info, Loader2, ShieldAlert, X } from "lucide-react";
import { keyName } from "../lib/format";

export function Btn(p: React.ButtonHTMLAttributes<HTMLButtonElement> & { variant?: "primary" | "danger" | "ghost"; small?: boolean; icon?: boolean; busy?: boolean }) {
  const { variant, small, icon, busy, className, children, ...rest } = p;
  const cls = ["btn", variant, small && "small", icon && "icon", className].filter(Boolean).join(" ");
  return (
    <button type="button" {...rest} className={cls} disabled={rest.disabled || busy} aria-busy={busy || undefined}>
      {busy ? <Loader2 size={14} className="spin" /> : null}
      {children}
    </button>
  );
}

export function Switch(p: { checked: boolean; onChange: (v: boolean) => void; label: ReactNode; hint?: ReactNode; disabled?: boolean; id?: string }) {
  return (
    <label className="switch" style={{ alignItems: p.hint ? "flex-start" : "center" }}>
      <input type="checkbox" role="switch" id={p.id} checked={p.checked} disabled={p.disabled} onChange={(e) => p.onChange(e.target.checked)} />
      <span className="col" style={{ gap: 2 }}>
        <span>{p.label}</span>
        {p.hint ? <span className="faint" style={{ fontSize: 12.5 }}>{p.hint}</span> : null}
      </span>
    </label>
  );
}

export function Notice(p: { kind?: "warn" | "bad" | "info"; children: ReactNode; title?: ReactNode }) {
  const Icon = p.kind === "bad" ? ShieldAlert : p.kind === "warn" ? AlertTriangle : Info;
  return (
    <div className={`notice ${p.kind ?? ""}`} role={p.kind === "bad" ? "alert" : "note"}>
      <Icon size={16} />
      <div className="col" style={{ gap: 2 }}>
        {p.title ? <strong>{p.title}</strong> : null}
        <div>{p.children}</div>
      </div>
    </div>
  );
}

export function Progress(p: { value?: number | null; max?: number | null; label?: string }) {
  const indet = p.value == null || !p.max;
  const pct = indet ? 0 : Math.min(100, (100 * (p.value ?? 0)) / (p.max || 1));
  return (
    <div className={`progress ${indet ? "indet" : ""}`} role="progressbar" aria-label={p.label} aria-valuenow={indet ? undefined : Math.round(pct)} aria-valuemin={0} aria-valuemax={100}>
      <i style={{ width: `${pct}%` }} />
    </div>
  );
}

export function Empty(p: { icon: ReactNode; title: string; children?: ReactNode; action?: ReactNode }) {
  return (
    <div className="state">
      <div className="icon">{p.icon}</div>
      <h3>{p.title}</h3>
      {p.children ? <div className="muted" style={{ maxWidth: 520 }}>{p.children}</div> : null}
      {p.action}
    </div>
  );
}

export function ErrorState(p: { error: string; retry?: () => void }) {
  return (
    <div className="state error" role="alert">
      <div className="icon"><AlertTriangle /></div>
      <h3>Something went wrong</h3>
      <div className="muted" style={{ maxWidth: 560 }}>{p.error}</div>
      {p.retry ? <Btn onClick={p.retry}>Try again</Btn> : null}
    </div>
  );
}

export function Loading(p: { lines?: number }) {
  return (
    <div className="col" aria-busy="true" aria-label="Loading">
      {Array.from({ length: p.lines ?? 4 }, (_, i) => (
        <div key={i} className="skeleton" style={{ height: 18, width: `${90 - i * 12}%` }} />
      ))}
    </div>
  );
}

export function Dialog(p: { title: ReactNode; onClose: () => void; children: ReactNode; foot?: ReactNode; wide?: boolean; label?: string }) {
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const prev = document.activeElement as HTMLElement | null;
    const first = ref.current?.querySelector<HTMLElement>("input, select, textarea, button:not([data-close])");
    (first ?? ref.current)?.focus();
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") {
        e.stopPropagation();
        p.onClose();
      }
      if (e.key === "Tab" && ref.current) {
        const f = Array.from(ref.current.querySelectorAll<HTMLElement>("button, input, select, textarea, [tabindex]:not([tabindex='-1'])")).filter((x) => !x.hasAttribute("disabled"));
        if (!f.length) return;
        if (e.shiftKey && document.activeElement === f[0]) {
          e.preventDefault();
          f[f.length - 1].focus();
        } else if (!e.shiftKey && document.activeElement === f[f.length - 1]) {
          e.preventDefault();
          f[0].focus();
        }
      }
    };
    window.addEventListener("keydown", onKey, true);
    return () => {
      window.removeEventListener("keydown", onKey, true);
      prev?.focus?.();
    };
  }, []); // eslint-disable-line react-hooks/exhaustive-deps
  return (
    <div className="overlay" onMouseDown={(e) => e.target === e.currentTarget && p.onClose()}>
      <div className={`dialog ${p.wide ? "wide" : ""}`} role="dialog" aria-modal="true" aria-label={p.label ?? (typeof p.title === "string" ? p.title : undefined)} ref={ref} tabIndex={-1}>
        <div className="head">
          <h2 className="grow">{p.title}</h2>
          <Btn icon variant="ghost" aria-label="Close" data-close onClick={p.onClose}><X size={16} /></Btn>
        </div>
        <div className="body">{p.children}</div>
        {p.foot ? <div className="foot">{p.foot}</div> : null}
      </div>
    </div>
  );
}

export interface MenuItem { label: string; onClick?: () => void; hint?: string; danger?: boolean; disabled?: boolean; sep?: boolean; icon?: ReactNode }

export function ContextMenu(p: { x: number; y: number; items: MenuItem[]; onClose: () => void }) {
  const ref = useRef<HTMLDivElement>(null);
  const [pos, setPos] = useState({ x: p.x, y: p.y });
  useLayoutEffect(() => {
    const r = ref.current?.getBoundingClientRect();
    if (!r) return;
    setPos({ x: Math.min(p.x, window.innerWidth - r.width - 8), y: Math.min(p.y, window.innerHeight - r.height - 8) });
    ref.current?.querySelector<HTMLButtonElement>("button:not(:disabled)")?.focus();
  }, [p.x, p.y]);
  useEffect(() => {
    const close = () => p.onClose();
    const key = (e: KeyboardEvent) => {
      if (e.key === "Escape") p.onClose();
      if (e.key === "ArrowDown" || e.key === "ArrowUp") {
        e.preventDefault();
        const b = Array.from(ref.current?.querySelectorAll<HTMLButtonElement>("button:not(:disabled)") ?? []);
        const i = b.indexOf(document.activeElement as HTMLButtonElement);
        b[(i + (e.key === "ArrowDown" ? 1 : b.length - 1)) % b.length]?.focus();
      }
    };
    window.addEventListener("mousedown", close);
    window.addEventListener("keydown", key);
    window.addEventListener("blur", close);
    return () => {
      window.removeEventListener("mousedown", close);
      window.removeEventListener("keydown", key);
      window.removeEventListener("blur", close);
    };
  }, [p]);
  return (
    <div className="menu" role="menu" ref={ref} style={{ left: pos.x, top: pos.y }} onMouseDown={(e) => e.stopPropagation()}>
      {p.items.map((it, i) =>
        it.sep ? (
          <div key={i} className="sep" role="separator" />
        ) : (
          <button key={i} role="menuitem" disabled={it.disabled} style={it.danger ? { color: "var(--bad)" } : undefined} onClick={() => { p.onClose(); it.onClick?.(); }}>
            {it.icon}
            {it.label}
            {it.hint ? <span className="hint">{it.hint}</span> : null}
          </button>
        ),
      )}
    </div>
  );
}

// ---- music widgets ---------------------------------------------------------
const WHEEL = ["#7cf2c8", "#9cf08a", "#d6ec7a", "#ffd97a", "#ffb37a", "#ff8f8f", "#ff8fc8", "#e09bff", "#b4a6ff", "#8fb7ff", "#7ad6ff", "#76f0e8"];
export function keyColour(camelot: string | null): string | undefined {
  const m = camelot?.match(/^(\d{1,2})([AB])$/i);
  if (!m) return undefined;
  return WHEEL[(Number(m[1]) - 1) % 12];
}
export function KeyChip(p: { k: string | null; est?: boolean }) {
  if (!p.k) return <span className="faint">—</span>;
  const c = keyColour(p.k);
  return (
    <span className="key" style={{ background: c ?? "var(--panel-3)", color: c ? "#0b0d10" : "var(--text-2)" }} title={p.est ? "Estimated by analysis" : undefined}>
      {keyName(p.k)}
    </span>
  );
}
export function Energy(p: { v: number | null }) {
  if (p.v == null) return <span className="faint">—</span>;
  return (
    <span className="energy" aria-label={`Energy ${p.v} of 10`} title={`Energy ${p.v}/10`}>
      {Array.from({ length: 10 }, (_, i) => (
        <i key={i} className={i < (p.v ?? 0) ? "on" : ""} style={{ height: 4 + i }} />
      ))}
    </span>
  );
}
export function Stars(p: { v: number | null; onChange?: (v: number) => void }) {
  const v = p.v ?? 0;
  if (!p.onChange) return <span className="stars" aria-label={`${v} stars`}>{"★".repeat(v)}<span className="off">{"★".repeat(5 - v)}</span></span>;
  return (
    <span className="stars" role="radiogroup" aria-label="Rating">
      {[1, 2, 3, 4, 5].map((n) => (
        <button key={n} type="button" role="radio" aria-checked={v === n} aria-label={`${n} star${n > 1 ? "s" : ""}`} className="btn ghost small icon" style={{ color: n <= v ? "var(--warn)" : "var(--line-2)", width: 22 }} onClick={() => p.onChange?.(v === n ? 0 : n)}>
          ★
        </button>
      ))}
    </span>
  );
}

export function Waveform(p: { data: number[]; cues?: { ms: number; label: string }[]; duration?: number | null; position?: number }) {
  const ref = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    const c = ref.current;
    if (!c) return;
    const dpr = window.devicePixelRatio || 1;
    const w = c.clientWidth, h = c.clientHeight;
    c.width = w * dpr;
    c.height = h * dpr;
    const g = c.getContext("2d");
    if (!g) return;
    g.scale(dpr, dpr);
    const css = getComputedStyle(document.documentElement);
    const accent = css.getPropertyValue("--accent").trim() || "#2ee6b8";
    const n = p.data.length || 1;
    const max = Math.max(1, ...p.data);
    g.fillStyle = accent;
    for (let x = 0; x < w; x++) {
      const v = p.data[Math.floor((x / w) * n)] ?? 0;
      const a = (v / max) * (h / 2 - 2);
      g.globalAlpha = p.position != null && x / w > p.position ? 0.35 : 0.9;
      g.fillRect(x, h / 2 - a, 1, a * 2 || 1);
    }
    g.globalAlpha = 1;
    if (p.duration && p.cues) {
      g.fillStyle = css.getPropertyValue("--warn").trim();
      for (const cue of p.cues) {
        const x = (cue.ms / p.duration) * w;
        g.fillRect(x, 0, 2, h);
      }
    }
  }, [p.data, p.cues, p.duration, p.position]);
  return <canvas ref={ref} className="waveform" role="img" aria-label="Waveform" />;
}

export function useAsync<T>(fn: () => Promise<T>, deps: unknown[]): { data: T | null; error: string | null; loading: boolean; reload: () => void } {
  const [s, set] = useState<{ data: T | null; error: string | null; loading: boolean }>({ data: null, error: null, loading: true });
  const [n, setN] = useState(0);
  useEffect(() => {
    let live = true;
    set((o) => ({ ...o, loading: true }));
    fn().then(
      (data) => live && set({ data, error: null, loading: false }),
      (e) => live && set({ data: null, error: e instanceof Error ? e.message : String(e), loading: false }),
    );
    return () => {
      live = false;
    };
  }, [...deps, n]); // eslint-disable-line react-hooks/exhaustive-deps
  return { ...s, reload: () => setN((x) => x + 1) };
}
