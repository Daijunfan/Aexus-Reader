export interface ReaderFoldRect {
  readonly left: number;
  readonly top: number;
  readonly right: number;
  readonly bottom: number;
  readonly width: number;
  readonly height: number;
}
export interface ReaderFoldSourceWindow {
  readonly pageIndex: number;
  readonly element: HTMLElement;
  readonly full: ReaderFoldRect;
  readonly sourceCrop: ReaderFoldRect;
  readonly crop: ReaderFoldRect;
  readonly visible: ReaderFoldRect;
}
export interface ReaderFoldViewport {
  readonly port: HTMLElement;
  readonly bounds: ReaderFoldRect;
  readonly windows: readonly ReaderFoldSourceWindow[];
  readonly blocked: readonly ReaderFoldRect[];
}
export interface ReaderFoldProjectedEdge {
  readonly window: ReaderFoldSourceWindow;
  readonly rect: ReaderFoldRect;
}

const HIT_HEIGHT = 12;
const CROP_TOLERANCE = 0.1;
const NON_SOURCE = ".ar-note-paper-unit, .ar-fold-band";
const clips = (overflow: string) => /^(hidden|clip|auto|scroll)$/.test(overflow);
const rectangle = (left: number, top: number, right: number, bottom: number): ReaderFoldRect =>
  ({ left, top, right, bottom, width: right - left, height: bottom - top });
const usable = (rect: ReaderFoldRect) => rect.width > 0 && rect.height > 0
  && [rect.left, rect.top, rect.right, rect.bottom, rect.width, rect.height].every(Number.isFinite);

function intersection(left: ReaderFoldRect, right: ReaderFoldRect): ReaderFoldRect | null {
  const result = rectangle(Math.max(left.left, right.left), Math.max(left.top, right.top),
    Math.min(left.right, right.right), Math.min(left.bottom, right.bottom));
  return usable(result) ? result : null;
}

function clientBounds(element: HTMLElement): ReaderFoldRect {
  const box = element.getBoundingClientRect();
  const scaleX = element.offsetWidth ? box.width / element.offsetWidth : 1;
  const scaleY = element.offsetHeight ? box.height / element.offsetHeight : 1;
  const left = box.left + element.clientLeft * scaleX, top = box.top + element.clientTop * scaleY;
  return rectangle(left, top, left + element.clientWidth * scaleX, top + element.clientHeight * scaleY);
}

/** Clip a full ReaderPage by its source slice, without treating viewport edges as page boundaries. */
function sourceCrop(element: HTMLElement, port: HTMLElement, full: ReaderFoldRect): ReaderFoldRect | null {
  let result = full;
  for (let node: HTMLElement | null = element; node && node !== port; node = node.parentElement) {
    const style = getComputedStyle(node);
    if (style.display === "none" || style.visibility !== "visible" || style.opacity === "0"
      || node.hidden || node.hasAttribute("inert")) return null;
    const clipX = clips(style.overflowX), clipY = clips(style.overflowY);
    if (!clipX && !clipY) continue;
    const box = clientBounds(node);
    result = rectangle(clipX ? Math.max(result.left, box.left) : result.left,
      clipY ? Math.max(result.top, box.top) : result.top,
      clipX ? Math.min(result.right, box.right) : result.right,
      clipY ? Math.min(result.bottom, box.bottom) : result.bottom);
    if (!usable(result)) return null;
  }
  return result;
}

function wholeSourceCrop(sheet: HTMLElement, full: ReaderFoldRect): ReaderFoldRect | null {
  const fields = sheet.dataset.readerSourceCrop?.split(",");
  if (!fields || fields.length !== 4 || fields.some(value => !value.trim())) return null;
  const values = fields.map(Number);
  if (!values.every(Number.isFinite)) return null;
  const [x, y, width, height] = values;
  // The source region is emitted before note/fold slicing; allow one ULP when recombining its edges.
  if (x < 0 || y < 0 || width <= 0 || height <= 0
    || x + width > 1 + Number.EPSILON || y + height > 1 + Number.EPSILON) return null;
  return rectangle(full.left + x * full.width, full.top + y * full.height,
    full.left + (x + width) * full.width, full.top + (y + height) * full.height);
}

/** All rectangles use client coordinates. A sliced page retains its full, translated source rectangle. */
export function readReaderFoldViewport(port: HTMLElement): ReaderFoldViewport {
  const bounds = clientBounds(port), windows: ReaderFoldSourceWindow[] = [], blocked: ReaderFoldRect[] = [];
  const result: ReaderFoldViewport = { port, bounds, windows, blocked };
  if (!port.isConnected || !usable(bounds) || port.dataset.pdfTransition
    || port.closest("[hidden], [inert]")) return result;
  const portStyle = getComputedStyle(port);
  if (portStyle.display === "none" || portStyle.visibility !== "visible" || portStyle.opacity === "0") return result;
  for (const element of port.querySelectorAll<HTMLElement>(".ar-reader-page[data-page-index][data-pdf-paint-key]")) {
    if (element.closest(".ar-reader-scroll") !== port || element.closest(NON_SOURCE)
      || element.closest("[hidden], [inert]") || element.dataset.tileError) continue;
    const sheet = element.closest<HTMLElement>("[data-reader-sheet]");
    const pageIndex = Number(element.dataset.pageIndex);
    if (!sheet || sheet.dataset.cropState === "loading" || !Number.isSafeInteger(pageIndex) || pageIndex < 0
      || Number(sheet.dataset.readerSheet) !== pageIndex) continue;
    const image = element.querySelector<HTMLImageElement>(":scope > img"), key = element.dataset.pdfPaintKey;
    if (!image || !key || image.dataset.pdfPaintKey !== key || image.dataset.pdfPaintReady !== key
      || !image.complete || image.naturalWidth <= 0 || image.naturalHeight <= 0) continue;
    const full = element.getBoundingClientRect();
    if (!usable(full)) continue;
    const wholeCrop = wholeSourceCrop(sheet, full);
    if (!wholeCrop) continue;
    const crop = sourceCrop(element, port, full), visible = crop && intersection(crop, bounds);
    if (crop && visible) windows.push({ pageIndex, element, full, sourceCrop: wholeCrop, crop, visible });
  }
  for (const element of port.querySelectorAll<HTMLElement>(NON_SOURCE)) {
    if (element.closest(".ar-reader-scroll") !== port || element.closest("[hidden], [inert]")) continue;
    const full = element.getBoundingClientRect();
    if (!usable(full)) continue;
    const crop = sourceCrop(element, port, full), visible = crop && intersection(crop, bounds);
    if (visible) blocked.push(visible);
  }
  return result;
}

function contains(rect: ReaderFoldRect, x: number, y: number): boolean {
  return x >= rect.left && x <= rect.right && y >= rect.top && y <= rect.bottom;
}

/** Nearest source window uses both axes so spreads cannot select the other column by y alone. */
export function readerFoldSourcePosition(viewport: ReaderFoldViewport, x: number, y: number): number | null {
  if (!viewport.port.isConnected || !Number.isFinite(x) || !Number.isFinite(y)
    || viewport.blocked.some(rect => contains(rect, x, y))) return null;
  let nearest: ReaderFoldSourceWindow | null = null, distance = Infinity;
  for (const source of viewport.windows) {
    if (!source.element.isConnected) continue;
    const dx = Math.max(source.crop.left - x, 0, x - source.crop.right);
    const dy = Math.max(source.crop.top - y, 0, y - source.crop.bottom);
    const candidate = dx * dx + dy * dy;
    if (candidate < distance) { nearest = source; distance = candidate; }
  }
  return nearest ? nearest.pageIndex + Math.min(1, Math.max(0, (y - nearest.full.top) / nearest.full.height)) : null;
}

/** A real source edge yields one complete hit strip; the overlay clips it to viewport.bounds. */
export function projectReaderFoldEdge(viewport: ReaderFoldViewport, position: number, start: boolean): ReaderFoldProjectedEdge | null {
  if (!Number.isFinite(position) || !viewport.port.isConnected) return null;
  const pageIndex = start ? Math.floor(position) : Math.ceil(position) - 1;
  let selected: ReaderFoldProjectedEdge | null = null, interior = -Infinity;
  for (const source of viewport.windows) {
    if (source.pageIndex !== pageIndex || !source.element.isConnected) continue;
    const fullY = source.full.top + (position - pageIndex) * source.full.height, crop = source.crop;
    const y = Math.max(source.sourceCrop.top, Math.min(fullY, source.sourceCrop.bottom));
    if (y < crop.top - CROP_TOLERANCE || y > crop.bottom + CROP_TOLERANCE) continue;
    const height = Math.min(HIT_HEIGHT, crop.height);
    const center = Math.min(crop.bottom - height / 2, Math.max(crop.top + height / 2, y));
    const rect = rectangle(crop.left, center - height / 2, crop.right, center + height / 2);
    if (!intersection(rect, viewport.bounds)) continue;
    // At an inserted note's shared source boundary, starts use the lower slice and ends the upper.
    const extent = (start ? crop.bottom - y : y - crop.top) / source.full.height;
    if (extent > interior) { selected = { window: source, rect }; interior = extent; }
  }
  return selected;
}
