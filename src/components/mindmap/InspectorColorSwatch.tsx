import { Minus } from "lucide-react";

/** Inspector display values use sRGB components and intrinsic alpha in 0…1. */
export interface InspectorDisplayRgba {
  readonly r: number;
  readonly g: number;
  readonly b: number;
  readonly a: number;
}

export type InspectorColorSource = string | InspectorDisplayRgba;

/** Foundation whitespacesAndNewlines includes U+200B and excludes U+FEFF. */
function trimInspector(value: string): string {
  return value.replace(/^[\p{White_Space}\u200B]+|[\p{White_Space}\u200B]+$/gu, "");
}

/** MindMapUI/Theme.swift's editable inspectorHex accepts short RGB/RGBA and CSS rgb()/rgba(). */
function parseInspectorHex(value: string | null | undefined): InspectorDisplayRgba | null {
  if (value == null) return null;
  const trimmed = trimInspector(value);
  const rgbaMatch = /^rgba?\(\s*([\d.]+)\s*[,\s]\s*([\d.]+)\s*[,\s]\s*([\d.]+)(?:\s*[,/]\s*([\d.]+%?))?\s*\)$/i.exec(trimmed);
  if (rgbaMatch) {
    const ch = (raw: string) => Math.min(1, Math.max(0, Number(raw) / 255));
    const rawAlpha = rgbaMatch[4];
    const a = rawAlpha == null ? 1 : rawAlpha.endsWith("%")
      ? Math.min(1, Math.max(0, Number(rawAlpha.slice(0, -1)) / 100))
      : Math.min(1, Math.max(0, Number(rawAlpha)));
    const r = ch(rgbaMatch[1]), g = ch(rgbaMatch[2]), b = ch(rgbaMatch[3]);
    return [r, g, b, a].every(Number.isFinite) ? { r, g, b, a } : null;
  }
  let hex = trimmed.replace(/^#/, "");
  // Swift UInt32 accepts a leading plus or signed zero. Short forms duplicate the sign and fail.
  if ((hex.length === 6 || hex.length === 8) && (hex.startsWith("+") || /^-0+$/.test(hex))) {
    hex = "0" + hex.slice(1);
  }
  if (!/^(?:[\da-f]{3}|[\da-f]{4}|[\da-f]{6}|[\da-f]{8})$/i.test(hex)) return null;
  const expanded = hex.length <= 4 ? [...hex].map(component => component + component).join("") : hex;
  const channel = (offset: number) => Number.parseInt(expanded.slice(offset, offset + 2), 16) / 255;
  return {r:channel(0),g:channel(2),b:channel(4),a:expanded.length === 8 ? channel(6) : 1};
}

/** Invalid explicit colors fall back to the automatic display color, as native does. */
export function resolveInspectorColor(value: string | null | undefined, fallback: InspectorColorSource | null): InspectorDisplayRgba | null {
  return parseInspectorHex(value) ?? (typeof fallback === "string" ? parseInspectorHex(fallback) : fallback);
}

/** Only the browser's RGB picker discards alpha; its preview retains the full color. */
export function inspectorPickerRgb(color: InspectorDisplayRgba): string {
  const byte = (channel: number) => Math.round(Math.min(1, Math.max(0, channel)) * 255).toString(16).padStart(2, "0");
  return ("#" + byte(color.r) + byte(color.g) + byte(color.b)).toUpperCase();
}

/** Compare editable colors by their native normalized RGB/RGBA representation. */
export function inspectorColorIdentity(value: string | null | undefined): string | null {
  if (value == null) return null;
  const color = parseInspectorHex(value);
  if (!color) return trimInspector(value).toUpperCase();
  const rgb = inspectorPickerRgb(color);
  return color.a < .999 ? rgb + Math.round(color.a * 255).toString(16).padStart(2, "0").toUpperCase() : rgb;
}

export function InspectorColorSwatch({color,mixed,pending}: {color:InspectorDisplayRgba | null; mixed:boolean; pending:boolean}) {
  if (mixed) return <span className="mi-color-chip" data-state="mixed" aria-hidden="true"><Minus size={14}/></span>;
  if (!color) return <span className="mi-color-chip" data-state={pending ? "pending" : "error"} aria-hidden="true">
    {pending ? "…" : "!"}
  </span>;
  const state = color.a <= .01 ? "no-fill" : color.a < .99 ? "translucent" : "opaque";
  const paint = `rgba(${color.r * 255}, ${color.g * 255}, ${color.b * 255}, ${color.a})`;
  return <span className="mi-color-chip" data-state={state} aria-hidden="true">
    {state === "no-fill" ?
      <svg className="mi-color-chip-slash" width="44" height="16" viewBox="0 0 44 16" fill="none">
        <path d="M2 14L42 2" stroke="currentColor" strokeWidth="1.25" strokeOpacity=".82" strokeLinecap="round"/>
      </svg> : <span className="mi-color-chip-fill" style={{backgroundColor:paint}}/>}
  </span>;
}
