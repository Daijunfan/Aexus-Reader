import type { LayoutCallout, LayoutNode } from "../../types/aexus";
import { compareTopicLayers, type Box, type Point } from "./GraphSurfaceGeometry";

const TAIL_HALF_WIDTH = 6;
const TAIL_MARGIN = 13;
const PAINT_PADDING = 2;
const HIT_ZOOM = .24;
const clamp = (value: number, low: number, high: number) => Math.max(low, Math.min(high, value));
const finitePoint = (point: Point) => Number.isFinite(point.x) && Number.isFinite(point.y);
const finiteBox = (box: Box) => finitePoint(box) && Number.isFinite(box.width) && Number.isFinite(box.height);
const sameBox = (first: Box, second: Box) => first.x === second.x && first.y === second.y
  && first.width === second.width && first.height === second.height;

/** Active MapCanvas tail, recomputed from the currently presented owner and body. */
export function calloutTail(owner: Box, body: Box): LayoutCallout["tail"] {
  if (!finiteBox(owner) || !finiteBox(body) || body.width <= 0 || body.height <= 0
    || owner.width < 0 || owner.height < 0) return [];
  if (owner.x <= body.x + body.width && owner.x + owner.width >= body.x
    && owner.y <= body.y + body.height && owner.y + owner.height >= body.y) return [];
  const center = { x: body.x + body.width / 2, y: body.y + body.height / 2 };
  const tip = { x: clamp(center.x, owner.x, owner.x + owner.width), y: clamp(center.y, owner.y, owner.y + owner.height) };
  const dx = tip.x - center.x, dy = tip.y - center.y;
  if (Math.abs(dx) / Math.max(1, body.width) > Math.abs(dy) / Math.max(1, body.height)) {
    const margin = Math.min(TAIL_MARGIN, body.height / 2);
    const y = clamp(tip.y, body.y + margin, body.y + body.height - margin);
    const x = dx < 0 ? body.x + 1 : body.x + body.width - 1;
    return [tip, { x, y: y - TAIL_HALF_WIDTH }, { x, y: y + TAIL_HALF_WIDTH }];
  }
  const margin = Math.min(TAIL_MARGIN, body.width / 2);
  const x = clamp(tip.x, body.x + margin, body.x + body.width - margin);
  const y = dy < 0 ? body.y + 1 : body.y + body.height - 1;
  return [tip, { x: x - TAIL_HALF_WIDTH, y }, { x: x + TAIL_HALF_WIDTH, y }];
}

function paintedBounds(body: Box, tail: readonly Point[]): Box {
  let left = body.x, top = body.y, right = body.x + body.width, bottom = body.y + body.height;
  for (const point of tail) {
    left = Math.min(left, point.x); top = Math.min(top, point.y);
    right = Math.max(right, point.x); bottom = Math.max(bottom, point.y);
  }
  return { x: left - PAINT_PADDING, y: top - PAINT_PADDING,
    width: right - left + 2 * PAINT_PADDING, height: bottom - top + 2 * PAINT_PADDING };
}

/** Project backend placement; this never reruns placement or applies stored offsets. */
export function projectCalloutGeometry(item: LayoutCallout, owner: Box, body: Box): LayoutCallout {
  const left = item.textRect.x - item.body.x, top = item.textRect.y - item.body.y;
  const right = item.body.x + item.body.width - item.textRect.x - item.textRect.width;
  const bottom = item.body.y + item.body.height - item.textRect.y - item.textRect.height;
  const textRect = { x: body.x + left, y: body.y + top,
    width: Math.max(0, body.width - left - right), height: Math.max(0, body.height - top - bottom) };
  const tail = calloutTail(owner, body), bounds = paintedBounds(body, tail);
  if (sameBox(body, item.body) && sameBox(textRect, item.textRect) && sameBox(bounds, item.bounds)
    && tail.length === item.tail.length
    && tail.every((point, index) => point.x === item.tail[index].x && point.y === item.tail[index].y)) return item;
  return { ...item, body: { ...body }, textRect, tail, bounds };
}

function bodyContains(item: LayoutCallout, point: Point): boolean {
  const body = item.body;
  if (!finiteBox(body) || body.width <= 0 || body.height <= 0
    || point.x < body.x || point.x > body.x + body.width || point.y < body.y || point.y > body.y + body.height) return false;
  const radius = Math.min(Math.max(0, Number.isFinite(item.cornerRadius) ? item.cornerRadius : 0), body.width / 2, body.height / 2);
  const dx = point.x - clamp(point.x, body.x + radius, body.x + body.width - radius);
  const dy = point.y - clamp(point.y, body.y + radius, body.y + body.height - radius);
  return dx * dx + dy * dy <= radius * radius;
}

function cross(first: Point, second: Point, point: Point): number {
  return (second.x - first.x) * (point.y - first.y) - (second.y - first.y) * (point.x - first.x);
}

/** The painted rounded body and closed triangular tail, including their edges. */
export function calloutContains(item: LayoutCallout, point: Point): boolean {
  if (!finitePoint(point)) return false;
  if (bodyContains(item, point)) return true;
  if (item.tail.length !== 3 || !item.tail.every(finitePoint)) return false;
  const [tip, first, second] = item.tail;
  if (cross(tip, first, second) === 0) return false;
  const a = cross(tip, first, point), b = cross(first, second, point), c = cross(second, tip, point);
  return a >= 0 && b >= 0 && c >= 0 || a <= 0 && b <= 0 && c <= 0;
}

export interface CalloutHitOptions {
  callouts: readonly LayoutCallout[];
  owners: ReadonlyMap<string, LayoutNode>;
  point: Point;
  zoom: number;
  selectedOwnerIds: ReadonlySet<string>;
  hoverOwnerId: string | null;
  /** The caller owns model currency and entering/retiring frame metadata. */
  isInteractive?:(item: LayoutCallout, owner: LayoutNode) => boolean;
}

/** Native owner paint order: selected, hovered, depth, then later scene rank. */
export function calloutAt(options: CalloutHitOptions): LayoutCallout | null {
  if (!Number.isFinite(options.zoom) || options.zoom <= HIT_ZOOM || !finitePoint(options.point)) return null;
  let found: LayoutCallout | null = null, foundOwner: LayoutNode | undefined;
  for (const item of options.callouts) {
    const owner = options.owners.get(item.topicId);
    if (!owner || options.isInteractive && !options.isInteractive(item, owner) || !calloutContains(item, options.point)) continue;
    if (foundOwner && compareTopicLayers(owner, foundOwner, options.selectedOwnerIds, options.hoverOwnerId) < 0) continue;
    found = item; foundOwner = owner;
  }
  return found;
}
