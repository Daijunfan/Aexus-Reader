import { useInspectorText } from "./InspectorStrings";
import { useText } from "../../store/i18n";
import { useEffect, useLayoutEffect, useRef, useState, type ReactNode } from "react";
import { Check, ChevronDown, RotateCcw, X } from "lucide-react";
import { AxSelect, type AxSelectOption } from "../common/AxSelect";
import { InspectorColorSwatch, inspectorPickerRgb, resolveInspectorColor, type InspectorColorSource } from "./InspectorColorSwatch";

const STANDARD_SWATCHES = [
  "#17171C", "#4B5563", "#94A3B8", "#E5E7EB", "#FFFFFF",
  "#E64733", "#F59E0A", "#FACC15", "#22C55E", "#14B8A6",
  "#3B82F6", "#6366F1", "#A855F7", "#EC4899",
];

export function Section({ title, trailing, children }: { title: string; trailing?: ReactNode; children: ReactNode }) {
  const tr = useInspectorText();
  return <section className="mi-group">
    <div className="mi-group-head"><h3>{tr(title)}</h3>{trailing}</div>
    {children}
  </section>;
}

export function Row({ title, children }: { title: string; children: ReactNode }) {
  const tr = useInspectorText();
  return <div className="mi-row"><span>{tr(title)}</span>{children}</div>;
}

export function Toggle({ label, checked, onChange, disabled = false, mixed = false }: {
  label: string; checked: boolean; disabled?: boolean; mixed?: boolean; onChange: (value: boolean) => void;
}) {
  const tr = useInspectorText(), input = useRef<HTMLInputElement>(null);
  useLayoutEffect(() => { if (input.current) input.current.indeterminate = mixed; }, [mixed, checked]);
  return <label className="mi-toggle" data-checked={checked || undefined} data-mixed={mixed || undefined} data-disabled={disabled || undefined}>
    <span className="mi-checkbox-box">
      <input ref={input} type="checkbox" checked={checked} disabled={disabled}
        aria-checked={mixed ? "mixed" : checked} onChange={event => onChange(event.currentTarget.checked)} />
      {mixed ? <span className="mi-checkbox-dash"/> : checked ? <Check size={10} strokeWidth={2.4}/> : null}
    </span>
    <span>{tr(label)}</span>
  </label>;
}

export type Options = ReadonlyArray<readonly [string, string]>;

export function Menu({ label, value, options, onChange, mixed = false, className }: {
  label: string; value: string | number | null | undefined; options: Options; mixed?: boolean; onChange: (value: string) => void; className?: string;
}) {
  const tr = useInspectorText();
  const key = mixed ? "__aexus_mixed__" : value == null ? "" : String(value);
  const selectOptions: AxSelectOption[] = [];
  if (mixed) selectOptions.push({ value: key, label: tr("混合"), disabled: true });
  else if (!options.some(([id]) => id === key)) selectOptions.push({ value: key, label: key || tr("自动") });
  for (const [id, name] of options) selectOptions.push({ value: id, label: tr(name) });
  return (
    <AxSelect
      size="sm"
      className={"mi-menu-select" + (className ? " " + className : "")}
      aria-label={tr(label)}
      value={key}
      options={selectOptions}
      onChange={onChange}
    />
  );
}

function normalizeHexInput(raw: string): string | null {
  const clean = raw.trim().replace(/^#/, "");
  if (/^[0-9a-f]{3}$/i.test(clean)) {
    return "#" + [...clean].map(c => c + c).join("").toUpperCase();
  }
  if (/^[0-9a-f]{6}$/i.test(clean) || /^[0-9a-f]{8}$/i.test(clean)) {
    return "#" + clean.toUpperCase();
  }
  return null;
}

export function ColorRow({ title, value, fallback, fallbackStatus, onChange, mixed = false, canReset = value != null, paletteSwatches }: {
  title: string; value: string | null | undefined; fallback: InspectorColorSource | null;
  fallbackStatus?: "pending" | "error"; mixed?: boolean; canReset?: boolean; onChange: (color: string | null) => void;
  paletteSwatches?: readonly string[];
}) {
  const tr = useInspectorText(), t = useText();
  const color = resolveInspectorColor(value, fallback);
  const pending = !mixed && !color && fallbackStatus === "pending";
  const detail = mixed ? tr("混合") : color ? "" : pending
    ? t("正在加载自动颜色", "Loading automatic color")
    : t("自动颜色暂不可用", "Automatic color unavailable");
  const label = detail ? tr(title) + " · " + detail : tr(title);
  const rgb = color ? inspectorPickerRgb(color) : "#000000";

  const [open, setOpen] = useState(false);
  const [hexDraft, setHexDraft] = useState(rgb);
  const containerRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    if (!open) setHexDraft(rgb);
  }, [rgb, open]);

  useEffect(() => {
    if (!open) return;
    const onPointerDown = (e: PointerEvent) => {
      if (containerRef.current && !containerRef.current.contains(e.target as Node)) {
        setOpen(false);
      }
    };
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.defaultPrevented || document.querySelector('dialog[open],[aria-modal="true"]')) return;
      if (!e.isComposing && e.keyCode !== 229 && e.key === "Escape") { e.stopPropagation(); setOpen(false); }
    };
    document.addEventListener("pointerdown", onPointerDown, true);
    document.addEventListener("keydown", onKeyDown, true);
    return () => {
      document.removeEventListener("pointerdown", onPointerDown, true);
      document.removeEventListener("keydown", onKeyDown, true);
    };
  }, [open]);

  const swatches = (() => {
    const merged: string[] = [];
    const seen = new Set<string>();
    for (const raw of [...(paletteSwatches ?? []), ...STANDARD_SWATCHES]) {
      const norm = normalizeHexInput(raw);
      if (norm && !seen.has(norm)) {
        seen.add(norm);
        merged.push(norm);
      }
      if (merged.length >= 21) break;
    }
    return merged;
  })();

  const applyHex = () => {
    const parsed = normalizeHexInput(hexDraft);
    if (parsed) {
      onChange(parsed);
      setOpen(false);
    }
  };

  return <div className="mi-color-row-wrap" ref={containerRef}>
    <Row title={title}><span className="mi-swatch">
      <button type="button" className="mi-color-input" aria-label={label} aria-expanded={open} aria-busy={pending || undefined} title={label}
        onClick={() => setOpen(v => !v)}>
        <InspectorColorSwatch color={color} mixed={mixed} pending={pending}/>
        <ChevronDown size={12} strokeWidth={1.45} aria-hidden="true"/>
      </button>
      <button type="button" className="mi-color-reset" aria-label={tr("重置") + " " + tr(title)} title={tr("重置") + " " + tr(title)} disabled={!canReset} onClick={() => { onChange(null); setOpen(false); }}>
        <RotateCcw size={14} strokeWidth={1.5}/>
      </button>
    </span></Row>
    {open && <div className="mi-color-pop" role="dialog" aria-label={tr(title)}>
      <div className="mi-color-pop-head">
        <strong>{tr(title)}</strong>
        <button type="button" className="mi-color-pop-close" aria-label={t("关闭","Close")} onClick={() => setOpen(false)}><X size={12}/></button>
      </div>
      <button type="button" className="mi-color-auto" aria-pressed={value == null && !mixed} onClick={() => { onChange(null); setOpen(false); }}>
        <span>{tr("自动")}</span>
        {value == null && !mixed && <Check size={12} strokeWidth={2.2}/>}
      </button>
      <div className="mi-color-grid">
        {swatches.map(hex => {
          const active = value != null && value.toUpperCase() === hex;
          return <button key={hex} type="button" className="mi-color-dot" title={hex} aria-label={hex} aria-pressed={active}
            style={{ background: hex }} onClick={() => { onChange(hex); setOpen(false); }}/>;
        })}
      </div>
      <div className="mi-color-hex">
        <input type="text" aria-label="Hex" value={hexDraft} onChange={e => setHexDraft(e.currentTarget.value)}
          onKeyDown={e => { if (!e.nativeEvent.isComposing && e.nativeEvent.keyCode !== 229 && e.key === "Enter") { e.preventDefault(); applyHex(); } }}/>
        <button type="button" onClick={applyHex}>{t("应用","Apply")}</button>
        <label className="mi-color-custom" title={t("自定义颜色","Custom color")}>
          <span style={{ background: rgb }}/>
          <input type="color" aria-label={t("自定义颜色","Custom color")} value={rgb} onChange={e => { setHexDraft(e.currentTarget.value.toUpperCase()); onChange(e.currentTarget.value); }}/>
        </label>
      </div>
    </div>}
  </div>;
}

export function TextField({ label, value, onCommit, multiline = false, required = false, placeholder }: {
  label: string; value: string; onCommit: (next: string) => void; multiline?: boolean; required?: boolean; placeholder?: string;
}) {
  const tr = useInspectorText();
  const [draft, setDraft] = useState(value);
  const [editing, setEditing] = useState(false);
  const [isComposing, setComposing] = useState(false);
  const composing = useRef(false);
  const blurPending = useRef(false);
  const cancelled = useRef(false);
  useEffect(() => { if (!editing) setDraft(value); }, [value, editing]);
  function finish(input: HTMLInputElement | HTMLTextAreaElement) {
    blurPending.current = false;
    const next = input.value;
    setEditing(false);
    if (!cancelled.current && (!required || next.trim()) && next !== value) onCommit(next);
    else setDraft(value);
  }
  const shared = {
    "aria-label": tr(label), "data-composing": isComposing ? "true" : undefined,
    placeholder: placeholder ? tr(placeholder) : undefined,
    value: draft, onFocus: () => { blurPending.current = false; cancelled.current = false; setEditing(true); },
    onChange: (event: React.ChangeEvent<HTMLInputElement | HTMLTextAreaElement>) => setDraft(event.currentTarget.value),
    onCompositionStart: () => { composing.current = true; setComposing(true); },
    onCompositionEnd: (event: React.CompositionEvent<HTMLInputElement | HTMLTextAreaElement>) => {
      composing.current = false; setComposing(false); setDraft(event.currentTarget.value);
      if (blurPending.current) finish(event.currentTarget);
    },
    onBlur: (event: React.FocusEvent<HTMLInputElement | HTMLTextAreaElement>) => {
      blurPending.current = composing.current;
      // WebView2 can send compositionend after blur. Keep the native input alive
      // without taking focus back from the next control.
      if (!composing.current) finish(event.currentTarget);
    },
    onKeyDown: (event: React.KeyboardEvent<HTMLInputElement | HTMLTextAreaElement>) => {
      if (composing.current || event.nativeEvent.isComposing || event.keyCode === 229) { event.stopPropagation(); return; }
      if (event.key === "Escape") { cancelled.current = true; event.preventDefault(); event.stopPropagation(); event.currentTarget.blur(); }
      if (event.key === "Enter" && (!multiline || event.ctrlKey || event.metaKey)) {
        event.preventDefault(); event.stopPropagation(); event.currentTarget.blur();
      }
    },
  };
  return <label className="mi-field" data-workbook-editing={editing&&(draft!==value||isComposing)?"true":undefined}><span>{tr(label)}</span>{multiline ? <textarea rows={3} {...shared}/> : <input type="text" {...shared}/>}</label>;
}

const shapePaths = {
  rounded: ["圆角矩形","M8 3H27Q31 3 31 7V15Q31 19 27 19H8Q4 19 4 15V7Q4 3 8 3Z"],
  rectangle: ["矩形","M4 3H31V19H4Z"],
  ellipse: ["椭圆","M4 11a13.5 8 0 1 0 27 0a13.5 8 0 1 0-27 0Z"],
  diamond: ["菱形","M17.5 3L31 11 17.5 19 4 11Z"],
  pill: ["胶囊","M12 3H23a8 8 0 0 1 0 16H12a8 8 0 0 1 0-16Z"],
  parallelogram: ["平行四边形","M8.48 3H31L26.52 19H4Z"],
  hexagon: ["六边形","M8.48 3H26.52L31 11 26.52 19H8.48L4 11Z"],
  cloud: ["云朵","M8.05 18Q1 18 7.51 10Q9.94 -1 17.5 5Q23.44 -1 26.68 10Q34 17 27.22 18Z"],
  bracket: ["大括号","M9 3H4V19H9M26 3H31V19H26"],
  callout: ["标注","M4 3H31V15H17.5L12.5 19V15H4Z"],
  underline: ["下划线","M4 19H31M11.5 9H23.5M14.5 13H20.5"],
  none: ["无边框","M11.5 9H23.5M14.5 13H20.5"],
} as const;

export function ShapeGrid({ shape, onChange }: { shape: string; onChange: (id: string) => void }) {
  const tr = useInspectorText();
  return <div className="mi-shapes">{Object.entries(shapePaths).map(([id, [name, path]]) =>
    <button key={id} aria-label={tr(name)} title={tr(name)} aria-pressed={shape === id} onClick={() => onChange(id)}>
      <svg aria-hidden="true" width="35" height="22" viewBox="0 0 35 22" fill="none" stroke="currentColor" strokeWidth="1.45" strokeLinecap="round" strokeLinejoin="round"><path d={path}/></svg>
    </button>)}</div>;
}
