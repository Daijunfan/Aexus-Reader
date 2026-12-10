import type { Sheet, SheetLayout } from "../../types/aexus";

// MapCanvas accepts RGB or RGBA, optionally without a leading #. Only the
// literal #FFF and #FFFFFF in the stored option request the ordinary paper.
export function canvasHex(value: string): string | undefined {
  const raw = value.trim().replace(/^#/, "");
  if (!/^(?:[\da-f]{3,4}|[\da-f]{6}|[\da-f]{8})$/i.test(raw)) return undefined;
  return "#" + (raw.length <= 4 ? [...raw].map(channel => channel + channel).join("") : raw);
}

interface LayoutHostColors {
  hostPaper?: string;
  hostInk?: string;
}

function layoutHostColors(styles: CSSStyleDeclaration): LayoutHostColors {
  if (styles.getPropertyValue("--mm-host-surface").trim() !== "1") return {};
  const hostPaper = canvasHex(styles.getPropertyValue("--mindmap-bg"));
  const hostInk = canvasHex(styles.getPropertyValue("--primary-text"));
  return hostPaper && hostInk ? {hostPaper, hostInk} : {};
}

export function readLayoutHostColors(element: HTMLElement | null): LayoutHostColors {
  const view = element?.ownerDocument.defaultView;
  return element && view ? layoutHostColors(view.getComputedStyle(element)) : {};
}

function isDarkPaper(color: string, fallback: boolean): boolean {
  const hex = canvasHex(color);
  if (hex) {
    const channel = (start: number) => parseInt(hex.slice(start, start + 2), 16) / 255;
    return .2126 * channel(1) + .7152 * channel(3) + .0722 * channel(5) < .4;
  }
  // Computed CSS tokens can also contain rgb() or rgba().
  const rgb = /^rgba?\(\s*([\d.]+%?)[,\s]+([\d.]+%?)[,\s]+([\d.]+%?)(?:\s*[,/].*)?\s*\)$/i.exec(color);
  if (!rgb) return fallback;
  const channel = (index: number) => parseFloat(rgb[index]) / (rgb[index].endsWith("%") ? 100 : 255);
  return .2126 * channel(1) + .7152 * channel(2) + .0722 * channel(3) < .4;
}

export function resolveCalloutPalette(layout: SheetLayout | null) {
  return {calloutFill:layout?.canvasPalette?.calloutFill??"#FFF6E5",calloutText:layout?.canvasPalette?.calloutText??"#25334D"};
}

export function resolveCanvasPaint(sheet: Sheet, layout: SheetLayout | null, styles: CSSStyleDeclaration, hostDark: boolean) {
  const palette = layout?.canvasPalette;
  const background = sheet.options.background?.trim().toUpperCase() ?? "";
  const custom = background !== "" && background !== "#FFF" && background !== "#FFFFFF";
  const adaptiveFallback = hostDark && !custom;
  const palettePaper = palette?.paper ?? (custom ? canvasHex(background) : undefined) ?? (adaptiveFallback ? "#1B1C20" : "#F8F9FC");
  const paletteInk = palette?.ink ?? (adaptiveFallback ? "#ECEEF2" : "#25334D");
  const host: LayoutHostColors = (palette?.usesHostPaper ?? !custom) ? layoutHostColors(styles) : {};
  const paper = host.hostPaper ?? palettePaper;
  const ink = host.hostInk ?? paletteInk;
  return { paper, ink, dark: isDarkPaper(paper, hostDark),
    ...resolveCalloutPalette(layout) };
}

/** MindMapCodec.Export.Ink resolves every explicit export color to RGBA.
 * Export builds an independent scene, so white remains an explicit color and
 * transparent output never changes the workbook or its on-screen paper. */
function exportInk(value: string): string {
  const raw = value.trim().replaceAll("#", "");
  const hex = raw.length === 3 || raw.length === 4 ? [...raw].map(c => c + c).join("") : raw;
  const digits = hex.replace(/^0+/, "");
  const valid = /^[\da-f]*$/i.test(digits) && digits.length <= 16;
  const bits = valid && digits ? BigInt("0x" + digits) : 0n;
  const rgba = hex.length === 8 ? bits : (bits << 8n) | 255n;
  const clear = value.toLowerCase() === "transparent" || value.toLowerCase() === "none";
  const channels = clear ? rgba & 0xffffff00n : rgba & 0xffffffffn;
  return "#" + channels.toString(16).padStart(8, "0");
}

export function exportLayoutSheet(sheet: Sheet): Sheet {
  const background = sheet.options.background;
  if (background == null) return sheet;
  return { ...sheet, options: { ...sheet.options, background: exportInk(background) } };
}

export function resolveExportPaint(sheet: Sheet, layout: SheetLayout) {
  const palette = layout.canvasPalette;
  const background = sheet.options.background;
  const paper = background == null ? palette?.paper ?? "#F8F9FC" : exportInk(background);
  return { paper, ink: palette?.ink ?? "#25334D", dark: isDarkPaper(paper, false),
    ...resolveCalloutPalette(layout) };
}
