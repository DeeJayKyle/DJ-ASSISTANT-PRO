// The shared widgets of 2.x (widgets.dart and the Material components as
// theme.dart styles them): page frame, panels, buttons, inputs, switches,
// dialogs, menus, tooltips and the snackbar.
import { createContext, useContext, useEffect, useLayoutEffect, useRef, useState, type CSSProperties, type ReactNode } from "react";
import { ArrowUpRight, Check, ChevronDown, CircleAlert, Minus, X, type LucideIcon } from "lucide-react";
import { useApp } from "../lib/state";

export const CRATE_COLORS: Record<string, string> = {
  red: "#EF5350",
  orange: "#FF9800",
  yellow: "#FFD54F",
  green: "#66BB6A",
  teal: "#26A69A",
  blue: "#42A5F5",
  purple: "#AB47BC",
  pink: "#EC407A",
  grey: "#9E9E9E",
};

// ---- hub scope (a page inside a hub shows the hub's tabs) ----------------
export interface HubScopeValue {
  render: () => ReactNode;
  repeats: (title: string) => boolean;
}
export const HubScope = createContext<HubScopeValue | null>(null);

export function PageFrame(props: { title: string; subtitle?: string | null; actions?: ReactNode; children: ReactNode; scroll?: boolean }) {
  const { title, subtitle, actions, children, scroll = true } = props;
  const hub = useContext(HubScope);
  const ref = useRef<HTMLDivElement>(null);
  const [narrow, setNarrow] = useState(false);
  // 2.x Space.page: 20 below 1280 px of page width, else 32
  const [pad, setPad] = useState(20);
  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    const ro = new ResizeObserver(() => {
      setNarrow(el.clientWidth < 760);
      setPad(el.clientWidth < 1280 ? 20 : 32);
    });
    ro.observe(el);
    return () => ro.disconnect();
  }, []);
  return (
    <div className="page" ref={ref} style={{ "--pad": `${pad}px` } as CSSProperties}>
      <div className={`page-head${narrow ? " narrow" : ""}`}>
        <div className="titles">
          {hub ? hub.render() : <h1 className="t-headline">{title}</h1>}
          {hub && !hub.repeats(title) ? <div className="t-title page-title2">{title}</div> : null}
          {subtitle ? <div className="page-sub">{subtitle}</div> : null}
        </div>
        {actions ? <div className="acts">{actions}</div> : null}
      </div>
      <div className={`page-body ${scroll ? "scroll" : "fill"}`}>{children}</div>
    </div>
  );
}

export function Panel(props: { title?: ReactNode; subtitle?: ReactNode; trailing?: ReactNode; children?: ReactNode; style?: CSSProperties; className?: string }) {
  return (
    <div className={`card panel ${props.className ?? ""}`} style={props.style}>
      {props.title != null ? (
        <div className="panel-head">
          <div>
            <div className="t-title" role="heading">{props.title}</div>
            {props.subtitle != null ? <div className="panel-sub">{props.subtitle}</div> : null}
          </div>
          {props.trailing}
        </div>
      ) : null}
      {props.children}
    </div>
  );
}

/** Cards in equal columns that fill the width; no lone card on the last row. */
export function AutoGrid(props: { minWidth: number; children: ReactNode[]; maxColumns?: number }) {
  const ref = useRef<HTMLDivElement>(null);
  const [cols, setCols] = useState(1);
  const n = props.children.length;
  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    const ro = new ResizeObserver(() => {
      const w = el.clientWidth;
      let c = Math.max(1, Math.min(Math.floor((w + 12) / (props.minWidth + 12)), props.maxColumns ?? 6, Math.max(n, 1)));
      while (c > 2 && n > c && n % c === 1) c--;
      setCols(c);
    });
    ro.observe(el);
    return () => ro.disconnect();
  }, [n, props.minWidth, props.maxColumns]);
  return (
    <div ref={ref} className="autogrid" style={{ gridTemplateColumns: `repeat(${cols}, minmax(0, 1fr))` }}>
      {props.children}
    </div>
  );
}

export function StatTile(props: { label: string; value: string; warn?: boolean }) {
  return (
    <div className="stat" data-tip={`${props.label}: ${props.value}`}>
      <div className="small faint ellipsis">{props.label}</div>
      <div className="v ellipsis" style={props.warn ? { color: "var(--warn)" } : undefined}>{props.value}</div>
    </div>
  );
}

export function EmptyState(props: { icon: LucideIcon; title: string; message?: string; action?: ReactNode }) {
  const I = props.icon;
  return (
    <div className="empty">
      <div className="inner">
        <div className="icon"><I size={28} /></div>
        <div className="t-title-large">{props.title}</div>
        {props.message ? <div className="msg">{props.message}</div> : null}
        {props.action ? <div className="action">{props.action}</div> : null}
      </div>
    </div>
  );
}

export function ErrorBanner(props: { message: string; action?: ReactNode }) {
  return (
    <div className="errorbanner" role="alert">
      <CircleAlert size={18} />
      <div className="grow selectable">{props.message}</div>
      {props.action}
    </div>
  );
}

export function ColorDot({ color, size = 10 }: { color: string | null | undefined; size?: number }) {
  const c = color ? CRATE_COLORS[color] : undefined;
  return <span className="colordot" style={{ width: size, height: size, background: c ?? "transparent", border: c ? undefined : "1px solid var(--faint)" }} />;
}

export function Pill(props: { text: string; color?: string; tip?: string }) {
  return (
    <span className="pill" style={props.color ? ({ "--c": props.color } as CSSProperties) : undefined} data-tip={props.tip}>
      {props.text}
    </span>
  );
}

export function HintText(props: { children: ReactNode; icon?: LucideIcon }) {
  const I = props.icon;
  return (
    <div className="hint">
      {I ? <I size={16} style={{ flex: "none" }} /> : null}
      <div className="grow">{props.children}</div>
    </div>
  );
}

export function Progress({ value, height = 4, color }: { value: number | null; height?: number; color?: string }) {
  return (
    <div className={`progress${value == null ? " indeterminate" : ""}`} style={{ height }} role="progressbar">
      <div style={{ width: `${Math.max(0, Math.min(1, value ?? 0)) * 100}%`, background: color }} />
    </div>
  );
}

export function ProgressLine(props: { label: string; done?: number; total?: number; message?: string | null }) {
  const { done = 0, total = 0 } = props;
  return (
    <div className="progressline">
      <div className="row">
        <div className="grow t-title-small">{props.label}</div>
        {total > 0 ? <div className="faint tabular">{done} / {total}</div> : null}
      </div>
      <div className="bar"><Progress value={total > 0 ? done / total : null} height={6} /></div>
      {props.message ? <div className="small faint" style={{ marginTop: 4 }}>{props.message}</div> : null}
    </div>
  );
}

// ---- buttons ---------------------------------------------------------------
type BtnKind = "filled" | "tonal" | "outlined" | "text";
export function Btn(props: {
  kind?: BtnKind;
  icon?: LucideIcon;
  iconSize?: number;
  children?: ReactNode;
  onClick?: () => void;
  disabled?: boolean;
  danger?: boolean;
  tip?: string;
  big?: boolean;
  style?: CSSProperties;
}) {
  const { kind = "outlined", icon: I } = props;
  return (
    <button
      type="button"
      className={`btn ${kind}${props.danger ? " danger" : ""}${props.big ? " big" : ""}`}
      onClick={props.onClick}
      disabled={props.disabled || !props.onClick}
      data-tip={props.tip}
      style={props.style}
    >
      {I ? <I size={props.iconSize ?? 18} /> : null}
      {props.children}
    </button>
  );
}

export function IconBtn(props: { icon: LucideIcon; tip?: string; onClick?: () => void; disabled?: boolean; size?: number; compact?: boolean; small?: boolean; tonal?: boolean; color?: string; label?: string }) {
  const I = props.icon;
  return (
    <button
      type="button"
      className={`iconbtn${props.compact ? " compact" : ""}${props.small ? " small" : ""}${props.tonal ? " tonal" : ""}`}
      onClick={props.onClick}
      disabled={props.disabled || !props.onClick}
      data-tip={props.tip}
      aria-label={props.label ?? props.tip}
      style={props.color ? { color: props.color } : undefined}
    >
      <I size={props.size ?? 18} />
    </button>
  );
}

/** A hyperlink: coloured text that underlines on hover. */
export function DjLink(props: { label: string; onClick: () => void; hint?: string; color?: string; icon?: LucideIcon }) {
  const I = props.icon;
  return (
    <button type="button" className="djlink" onClick={(e) => { e.stopPropagation(); props.onClick(); }} data-tip={props.hint} style={props.color ? ({ "--c": props.color } as CSSProperties) : undefined}>
      {I ? <I size={16} /> : null}
      <span className="lbl ellipsis">{props.label}</span>
      <ArrowUpRight size={13} className="out" />
    </button>
  );
}

// ---- inputs ------------------------------------------------------------------
export function TextField(props: {
  label?: string;
  value: string;
  onChange: (v: string) => void;
  onSubmit?: (v: string) => void;
  placeholder?: string;
  prefix?: LucideIcon;
  width?: number | string;
  disabled?: boolean;
  autoFocus?: boolean;
  area?: boolean;
  rows?: number;
  type?: string;
  inputRef?: React.Ref<HTMLInputElement>;
  dense?: boolean;
  onKeyDown?: (e: React.KeyboardEvent) => void;
}) {
  const P = props.prefix;
  const cls = `field${props.label ? " labelled" : ""}${P ? " has-prefix" : ""}${props.dense ? " dense" : ""}`;
  return (
    <label className={cls} style={{ width: props.width }}>
      {P ? <span className="prefix"><P size={18} /></span> : null}
      {props.area ? (
        <textarea className="input" rows={props.rows ?? 3} value={props.value} placeholder={props.placeholder} disabled={props.disabled} onChange={(e) => props.onChange(e.target.value)} />
      ) : (
        <input
          ref={props.inputRef}
          className="input"
          type={props.type ?? "text"}
          value={props.value}
          placeholder={props.placeholder}
          disabled={props.disabled}
          autoFocus={props.autoFocus}
          spellCheck={false}
          onChange={(e) => props.onChange(e.target.value)}
          onKeyDown={(e) => {
            props.onKeyDown?.(e);
            if (e.key === "Enter" && props.onSubmit) {
              e.preventDefault();
              props.onSubmit((e.target as HTMLInputElement).value);
            }
          }}
        />
      )}
      {props.label ? <span className="flabel">{props.label}</span> : null}
    </label>
  );
}

export function Select<T extends string | number | null>(props: {
  label?: string;
  value: T;
  options: { value: T; label: string }[];
  onChange: (v: T) => void;
  width?: number | string;
  disabled?: boolean;
  dense?: boolean;
}) {
  const idx = props.options.findIndex((o) => o.value === props.value);
  return (
    <label className={`field${props.label ? " labelled" : ""}${props.dense ? " dense" : ""}`} style={{ width: props.width }}>
      <select className="input" value={idx < 0 ? "" : String(idx)} disabled={props.disabled} onChange={(e) => props.onChange(props.options[Number(e.target.value)].value)}>
        {idx < 0 ? <option value="" disabled /> : null}
        {props.options.map((o, i) => (
          <option key={i} value={String(i)}>{o.label}</option>
        ))}
      </select>
      {props.label ? <span className="flabel">{props.label}</span> : null}
      <span className="caret"><ChevronDown size={18} /></span>
    </label>
  );
}

/** A plain dropdown button (Material DropdownButton): no box, an underline. */
export function PlainSelect<T extends string | number | null>(props: { value: T; options: { value: T; label: string }[]; onChange: (v: T) => void; placeholder?: string }) {
  const idx = props.options.findIndex((o) => o.value === props.value);
  return (
    <select className="plainselect" value={idx < 0 ? "" : String(idx)} onChange={(e) => props.onChange(props.options[Number(e.target.value)].value)}>
      {idx < 0 ? <option value="">{props.placeholder ?? "choose"}</option> : null}
      {props.options.map((o, i) => (
        <option key={i} value={String(i)}>{o.label}</option>
      ))}
    </select>
  );
}

export function Switch(props: { value: boolean; onChange?: (v: boolean) => void; label?: string }) {
  return (
    <button
      type="button"
      role="switch"
      aria-checked={props.value}
      aria-label={props.label}
      className={`switch${props.value ? " on" : ""}`}
      disabled={!props.onChange}
      onClick={(e) => {
        e.stopPropagation();
        props.onChange?.(!props.value);
      }}
    />
  );
}

export function Checkbox(props: { value: boolean | null; onChange?: (v: boolean) => void; label?: string }) {
  const on = props.value === true;
  const mixed = props.value === null;
  return (
    <button
      type="button"
      role="checkbox"
      aria-checked={mixed ? "mixed" : on}
      aria-label={props.label}
      className={`checkbox${on ? " on" : ""}${mixed ? " mixed" : ""}`}
      disabled={!props.onChange}
      onClick={(e) => {
        e.stopPropagation();
        props.onChange?.(!on);
      }}
    >
      {on ? <Check size={14} strokeWidth={3} /> : mixed ? <Minus size={14} strokeWidth={3} /> : null}
    </button>
  );
}

export function Segmented<T extends string>(props: { value: T; options: { value: T; label: string }[]; onChange: (v: T) => void }) {
  return (
    <div className="segmented" role="radiogroup">
      {props.options.map((o) => (
        <button key={o.value} type="button" role="radio" aria-checked={o.value === props.value} className={o.value === props.value ? "on" : ""} onClick={() => props.onChange(o.value)}>
          {o.value === props.value ? <Check size={18} /> : null}
          {o.label}
        </button>
      ))}
    </div>
  );
}

export function Chip(props: { label: string; on?: boolean; onClick?: (e: React.MouseEvent) => void; onDelete?: () => void; tip?: string; icon?: LucideIcon }) {
  const I = props.icon;
  return (
    <span className={`chip${props.on ? " on" : ""}`} onClick={props.onClick} data-tip={props.tip} role={props.onClick ? "button" : undefined}>
      {I ? <I size={16} /> : null}
      {props.label}
      {props.onDelete ? (
        <button type="button" className="del" aria-label="Delete" onClick={(e) => { e.stopPropagation(); props.onDelete!(); }}>
          <X size={14} />
        </button>
      ) : null}
    </span>
  );
}

export function Slider(props: { value: number; min: number; max: number; step: number; onChange: (v: number) => void; width?: number; label?: string }) {
  const v = ((props.value - props.min) / (props.max - props.min)) * 100;
  return (
    <input
      type="range"
      className="slider"
      min={props.min}
      max={props.max}
      step={props.step}
      value={props.value}
      aria-label={props.label}
      style={{ width: props.width ?? 140, "--v": `${v}%` } as CSSProperties}
      onChange={(e) => props.onChange(Number(e.target.value))}
    />
  );
}

/** A Material ListTile. */
export function Tile(props: {
  leading?: ReactNode;
  title: ReactNode;
  subtitle?: ReactNode;
  trailing?: ReactNode;
  onClick?: () => void;
  selected?: boolean;
  flush?: boolean;
  dense?: boolean;
  style?: CSSProperties;
  onContextMenu?: (e: React.MouseEvent) => void;
}) {
  return (
    <div
      className={`tile${props.onClick ? " click" : ""}${props.selected ? " selected" : ""}${props.flush ? " flush" : ""}${props.dense ? " dense" : ""}`}
      onClick={props.onClick}
      onContextMenu={props.onContextMenu}
      style={props.style}
    >
      {props.leading != null ? <span className="lead">{props.leading}</span> : null}
      <div className="body">
        <div className="ellipsis-wrap">{props.title}</div>
        {props.subtitle != null ? <div className="sub">{props.subtitle}</div> : null}
      </div>
      {props.trailing != null ? <div className="trail" onClick={(e) => e.stopPropagation()}>{props.trailing}</div> : null}
    </div>
  );
}

export function SwitchTile(props: { title: string; subtitle?: string; value: boolean; onChange?: (v: boolean) => void }) {
  return (
    <div className="tile flush" style={{ cursor: props.onChange ? "pointer" : undefined }} onClick={() => props.onChange?.(!props.value)}>
      <div className="body">
        <div>{props.title}</div>
        {props.subtitle ? <div className="small faint">{props.subtitle}</div> : null}
      </div>
      <Switch value={props.value} onChange={props.onChange} label={props.title} />
    </div>
  );
}

// ---- dialogs -----------------------------------------------------------------
type DialogEntry = { id: number; node: (close: (v: unknown) => void) => ReactNode; resolve: (v: unknown) => void };
let dialogs: DialogEntry[] = [];
let dialogId = 0;
const dialogListeners = new Set<() => void>();
const notifyDialogs = () => dialogListeners.forEach((l) => l());

/** Opens a dialog; resolves with what it closes with (undefined on Esc). */
export function openDialog<T>(render: (close: (v?: T) => void) => ReactNode): Promise<T | undefined> {
  return new Promise((resolve) => {
    const id = ++dialogId;
    const entry: DialogEntry = {
      id,
      node: render as DialogEntry["node"],
      resolve: (v) => {
        dialogs = dialogs.filter((d) => d.id !== id);
        notifyDialogs();
        resolve(v as T | undefined);
      },
    };
    dialogs = [...dialogs, entry];
    notifyDialogs();
  });
}

export function DialogHost() {
  const [, set] = useState(0);
  useEffect(() => {
    const l = () => set((n) => n + 1);
    dialogListeners.add(l);
    return () => {
      dialogListeners.delete(l);
    };
  }, []);
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape" && dialogs.length && !menuOpen()) {
        e.preventDefault();
        e.stopPropagation();
        dialogs[dialogs.length - 1].resolve(undefined);
      }
    };
    window.addEventListener("keydown", onKey, true);
    return () => window.removeEventListener("keydown", onKey, true);
  }, []);
  return (
    <>
      {dialogs.map((d) => (
        <div key={d.id} className="scrim" onMouseDown={(e) => { if (e.target === e.currentTarget) d.resolve(undefined); }}>
          {d.node(d.resolve)}
        </div>
      ))}
    </>
  );
}

export function anyDialogOpen(): boolean {
  return dialogs.length > 0;
}

/** An AlertDialog: title, content, actions. */
export function Dialog(props: { title?: ReactNode; children?: ReactNode; actions?: ReactNode; width?: number; simple?: boolean }) {
  return (
    <div className={`dialog${props.simple ? " simple" : ""}`} role="dialog" aria-modal="true" style={{ width: props.width }}>
      {props.title != null ? <div className="dtitle">{props.title}</div> : null}
      <div className="dbody">{props.children}</div>
      {props.actions ? <div className="dacts">{props.actions}</div> : null}
    </div>
  );
}

export function confirm(opts: { title: string; message: string; ok?: string; danger?: boolean }): Promise<boolean> {
  return openDialog<boolean>((close) => (
    <Dialog
      title={opts.title}
      actions={
        <>
          <Btn kind="text" onClick={() => close(false)}>Cancel</Btn>
          <Btn kind="filled" danger={opts.danger} onClick={() => close(true)}>{opts.ok ?? "Continue"}</Btn>
        </>
      }
    >
      <div style={{ maxWidth: 480 }}>{opts.message}</div>
    </Dialog>
  )).then((v) => v === true);
}

function AskText(props: { title: string; label: string; initial: string; ok: string; obscure?: boolean; close: (v?: string) => void }) {
  const [v, setV] = useState(props.initial);
  return (
    <Dialog
      title={props.title}
      width={468}
      actions={
        <>
          <Btn kind="text" onClick={() => props.close(undefined)}>Cancel</Btn>
          <Btn kind="filled" onClick={() => props.close(v)}>{props.ok}</Btn>
        </>
      }
    >
      <TextField label={props.label || undefined} value={v} onChange={setV} autoFocus onSubmit={(x) => props.close(x)} type={props.obscure ? "password" : "text"} />
    </Dialog>
  );
}

export function askText(opts: { title: string; label?: string; initial?: string; ok?: string; obscure?: boolean }): Promise<string | undefined> {
  return openDialog<string>((close) => <AskText title={opts.title} label={opts.label ?? ""} initial={opts.initial ?? ""} ok={opts.ok ?? "Save"} obscure={opts.obscure} close={close} />);
}

/** A SimpleDialog: a title and a list of options. */
export function pick<T>(title: string, options: { value: T; label: string; indent?: number }[]): Promise<T | undefined> {
  return openDialog<T>((close) => (
    <Dialog title={title} simple>
      {options.map((o, i) => (
        <button key={i} type="button" className="simpleopt" style={{ paddingLeft: 24 + (o.indent ?? 0) }} onClick={() => close(o.value)}>
          {o.label}
        </button>
      ))}
    </Dialog>
  ));
}

// ---- menus -------------------------------------------------------------------
export interface MenuItem {
  label: string;
  icon?: LucideIcon;
  trailing?: string;
  disabled?: boolean;
  divider?: boolean;
  run?: () => void;
}
let menuState: { x: number; y: number; items: MenuItem[] } | null = null;
const menuListeners = new Set<() => void>();
function setMenu(m: typeof menuState) {
  menuState = m;
  menuListeners.forEach((l) => l());
}
export function menuOpen() {
  return menuState != null;
}
export function openMenu(x: number, y: number, items: MenuItem[]) {
  setMenu({ x, y, items });
}
/** Opens a menu under an element (MenuAnchor). */
export function openMenuAt(el: Element, items: MenuItem[]) {
  const r = el.getBoundingClientRect();
  setMenu({ x: r.left, y: r.bottom + 2, items });
}

export function MenuHost() {
  const [, set] = useState(0);
  const ref = useRef<HTMLDivElement>(null);
  const [pos, setPos] = useState<{ left: number; top: number } | null>(null);
  useEffect(() => {
    const l = () => set((n) => n + 1);
    menuListeners.add(l);
    const close = (e: MouseEvent) => {
      if (menuState && ref.current && !ref.current.contains(e.target as Node)) setMenu(null);
    };
    const key = (e: KeyboardEvent) => {
      if (e.key === "Escape" && menuState) {
        e.preventDefault();
        e.stopPropagation();
        setMenu(null);
      }
    };
    window.addEventListener("mousedown", close, true);
    window.addEventListener("keydown", key, true);
    window.addEventListener("blur", () => setMenu(null));
    return () => {
      menuListeners.delete(l);
      window.removeEventListener("mousedown", close, true);
      window.removeEventListener("keydown", key, true);
    };
  }, []);
  useLayoutEffect(() => {
    if (!menuState || !ref.current) {
      setPos(null);
      return;
    }
    const r = ref.current.getBoundingClientRect();
    const left = Math.min(menuState.x, window.innerWidth - r.width - 8);
    const top = menuState.y + r.height > window.innerHeight - 8 ? Math.max(8, menuState.y - r.height) : menuState.y;
    setPos({ left: Math.max(8, left), top });
    (ref.current.querySelector(".mi:not(:disabled)") as HTMLElement | null)?.focus();
  }, [menuState]); // eslint-disable-line react-hooks/exhaustive-deps
  if (!menuState) return null;
  return (
    <div
      className="menu"
      ref={ref}
      role="menu"
      style={pos ?? { left: menuState.x, top: menuState.y, visibility: "hidden" }}
      onKeyDown={(e) => {
        if (e.key !== "ArrowDown" && e.key !== "ArrowUp") return;
        e.preventDefault();
        const all = Array.from(ref.current?.querySelectorAll<HTMLElement>(".mi:not(:disabled)") ?? []);
        const i = all.indexOf(document.activeElement as HTMLElement);
        all[(i + (e.key === "ArrowDown" ? 1 : -1) + all.length) % all.length]?.focus();
      }}
    >
      {menuState.items.map((m, i) =>
        m.divider ? (
          <div key={i} className="sep" />
        ) : (
          <button
            key={i}
            type="button"
            role="menuitem"
            className="mi"
            disabled={m.disabled || !m.run}
            onClick={() => {
              setMenu(null);
              m.run?.();
            }}
          >
            {m.icon ? <m.icon size={18} /> : null}
            <span className="ellipsis">{m.label}</span>
            {m.trailing ? <span className="trail">{m.trailing}</span> : null}
          </button>
        ),
      )}
    </div>
  );
}

// ---- tooltips (any element with data-tip) ------------------------------------
export function TooltipHost() {
  const [tip, setTip] = useState<{ text: string; x: number; y: number; below: boolean } | null>(null);
  const ref = useRef<HTMLDivElement>(null);
  const [pos, setPos] = useState<{ left: number; top: number } | null>(null);
  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | undefined;
    let cur: Element | null = null;
    const over = (e: MouseEvent) => {
      const el = (e.target as Element | null)?.closest?.("[data-tip]") ?? null;
      if (el === cur) return;
      cur = el;
      clearTimeout(timer);
      setTip(null);
      if (!el) return;
      const text = el.getAttribute("data-tip");
      if (!text) return;
      const wait = Number(el.getAttribute("data-tip-wait") ?? 500);
      timer = setTimeout(() => {
        const r = el.getBoundingClientRect();
        const side = el.getAttribute("data-tip-side");
        if (side === "right") setTip({ text, x: r.right + 8, y: r.top + r.height / 2 - 10, below: true });
        else setTip({ text, x: r.left + r.width / 2, y: side === "above" ? r.top - 4 : r.bottom + 4, below: side !== "above" });
      }, wait);
    };
    const hide = () => {
      clearTimeout(timer);
      cur = null;
      setTip(null);
    };
    document.addEventListener("mouseover", over);
    document.addEventListener("mousedown", hide, true);
    document.addEventListener("wheel", hide, true);
    window.addEventListener("blur", hide);
    return () => {
      document.removeEventListener("mouseover", over);
      document.removeEventListener("mousedown", hide, true);
      document.removeEventListener("wheel", hide, true);
      window.removeEventListener("blur", hide);
    };
  }, []);
  useLayoutEffect(() => {
    if (!tip || !ref.current) {
      setPos(null);
      return;
    }
    const r = ref.current.getBoundingClientRect();
    let left = tip.x - r.width / 2;
    let top = tip.below ? tip.y : tip.y - r.height;
    if (top + r.height > window.innerHeight - 4) top = tip.y - r.height - 32;
    left = Math.max(4, Math.min(left, window.innerWidth - r.width - 4));
    setPos({ left, top: Math.max(4, top) });
  }, [tip]);
  if (!tip) return null;
  return (
    <div ref={ref} className="tooltip" role="tooltip" style={pos ?? { left: tip.x, top: tip.y, visibility: "hidden" }}>
      {tip.text}
    </div>
  );
}

// ---- snackbar ------------------------------------------------------------------
export function SnackHost() {
  const snack = useApp((s) => s.snack);
  if (!snack) return null;
  return (
    <div key={snack.id} className={`snack${snack.error ? " error" : ""}`} role="status" aria-live="polite">
      {snack.text}
    </div>
  );
}
