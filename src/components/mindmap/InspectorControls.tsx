import { useInspectorText } from "./InspectorStrings";
import { useText } from "../../store/i18n";
import { useEffect, useLayoutEffect, useRef, useState, type ReactNode } from "react";
import { ChevronDown, RotateCcw } from "lucide-react";
import { InspectorColorSwatch, inspectorPickerRgb, resolveInspectorColor, type InspectorColorSource } from "./InspectorColorSwatch";

export function Section({ title, children }: { title: string; children: ReactNode }) {
  const tr = useInspectorText();
  return <section className="mi-group"><h3>{tr(title)}</h3>{children}</section>;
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
  return <label className="mi-toggle"><input ref={input} type="checkbox" checked={checked} disabled={disabled}
    aria-checked={mixed ? "mixed" : checked} onChange={event => onChange(event.currentTarget.checked)} />{tr(label)}</label>;
}

export type Options = ReadonlyArray<readonly [string, string]>;

export function Menu({ label, value, options, onChange, mixed = false }: {
  label: string; value: string | number | null | undefined; options: Options; mixed?: boolean; onChange: (value: string) => void;
}) {
  const tr = useInspectorText();
  const key = mixed ? "__aexus_mixed__" : value == null ? "" : String(value);
  return <span className="mi-menu-select"><select aria-label={tr(label)} value={key} onChange={event => onChange(event.currentTarget.value)}>
    {mixed ? <option value={key} disabled>{tr("混合")}</option> : !options.some(([id]) => id === key) && <option value={key}>{key || tr("自动")}</option>}
    {options.map(([id, name]) => <option key={id} value={id}>{tr(name)}</option>)}
  </select><ChevronDown size={12} strokeWidth={1.45} aria-hidden="true"/></span>;
}

export function ColorRow({ title, value, fallback, fallbackStatus, onChange, mixed = false, canReset = value != null }: {
  title: string; value: string | null | undefined; fallback: InspectorColorSource | null;
  fallbackStatus?: "pending" | "error"; mixed?: boolean; canReset?: boolean; onChange: (color: string | null) => void;
}) {
  const tr = useInspectorText(), t = useText();
  const color = resolveInspectorColor(value, fallback);
  const pending = !mixed && !color && fallbackStatus === "pending";
  const detail = mixed ? tr("混合") : color ? "" : pending
    ? t("正在加载自动颜色", "Loading automatic color")
    : t("自动颜色暂不可用", "Automatic color unavailable");
  const label = detail ? tr(title) + " · " + detail : tr(title);
  // The browser requires a valid RGB seed even when the automatic swatch has no result.
  const rgb = color ? inspectorPickerRgb(color) : "#000000";
  return <Row title={title}><span className="mi-swatch">
    <span className="mi-color-input"><InspectorColorSwatch color={color} mixed={mixed} pending={pending}/><ChevronDown size={12} strokeWidth={1.45} aria-hidden="true"/>
      <input type="color" aria-label={label} aria-busy={pending || undefined} title={label} value={rgb} onChange={event => onChange(event.currentTarget.value)} />
    </span>
    <button aria-label={tr("重置") + " " + tr(title)} title={tr("重置") + " " + tr(title)} disabled={!canReset} onClick={() => onChange(null)}><RotateCcw size={16} strokeWidth={1.45}/></button>
  </span></Row>;
}

export function TextField({ label, value, onCommit, multiline = false, required = false }: {
  label: string; value: string; onCommit: (next: string) => void; multiline?: boolean; required?: boolean;
}) {
  const tr = useInspectorText();
  const [draft, setDraft] = useState(value);
  const [editing, setEditing] = useState(false);
  const [isComposing, setComposing] = useState(false);
  const composing = useRef(false);
  const cancelled = useRef(false);
  useEffect(() => { if (!editing) setDraft(value); }, [value, editing]);
  const shared = {
    "aria-label": tr(label), "data-composing": isComposing ? "true" : undefined,
    value: draft, onFocus: () => { cancelled.current = false; setEditing(true); },
    onChange: (event: React.ChangeEvent<HTMLInputElement | HTMLTextAreaElement>) => setDraft(event.currentTarget.value),
    onCompositionStart: () => { composing.current = true; setComposing(true); },
    onCompositionEnd: (event: React.CompositionEvent<HTMLInputElement | HTMLTextAreaElement>) => {
      composing.current = false; setComposing(false); setDraft(event.currentTarget.value);
    },
    onBlur: (event: React.FocusEvent<HTMLInputElement | HTMLTextAreaElement>) => {
      const input = event.currentTarget;
      if (composing.current) {
        queueMicrotask(() => { if (composing.current && input.isConnected) input.focus({ preventScroll: true }); });
        return;
      }
      const next = input.value;
      setEditing(false);
      if (!cancelled.current && (!required || next.trim()) && next !== value) onCommit(next);
      else setDraft(value);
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
  bracket: ["括号","M9 3H4V19H9M26 3H31V19H26"],
  callout: ["对话框","M4 3H31V15H17.5L12.5 19V15H4Z"],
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
