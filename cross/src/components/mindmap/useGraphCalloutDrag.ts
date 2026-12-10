import { useCallback, useLayoutEffect, useMemo, useRef, useState } from "react";
import type { LayoutCallout, LayoutNode, Sheet, SheetLayout, Topic } from "../../types/aexus";
import type { Point } from "./GraphSurfaceGeometry";
import { annotationVisible } from "./GraphAnnotationHit";
import { entries } from "./workbookEditing";

export interface GraphCalloutDragPreview {
  sheetID: string;
  topicId: string;
  pointerId: number;
  /** Absolute world center, so a default nil offset never becomes a zero baseline. */
  center: Point;
  moved: boolean;
}
export interface GraphCalloutDragCommit { sheetID: string; topicId: string; offset: Point }
export interface GraphCalloutDragOptions {
  sheet: Sheet;
  layout: SheetLayout | null;
  topics?: ReadonlyMap<string, Topic>;
  readOnly: boolean;
  /** Include current canvas ownership and the current IME composition guard. */
  canAct(): boolean;
  /** Read the annotation controller's synchronous ref after pointerdown selection. */
  selectedCallout(): string | null;
  presentedLayout?(): SheetLayout | null;
  /** One synchronous Workbook/history transaction, only after matching pointerup. */
  commit?: (change: GraphCalloutDragCommit) => void;
}
export interface GraphCalloutPointer { pointerId: number; screen: Point; point: Point }
export interface BeginGraphCalloutPointer extends GraphCalloutPointer { topicId: string }
interface TopicLocation { parentID: string | null; isRoot: boolean; visible: boolean }
interface CalloutSnapshot {
  parentID: string | null;
  isRoot: boolean;
  position: Point | null;
  offset: Point | null;
}
interface DragSession {
  sheetID: string;
  source: CalloutSnapshot;
  startScreen: Point;
  startPoint: Point;
  startCenter: Point;
  preview: GraphCalloutDragPreview;
}
type CurrentOptions = GraphCalloutDragOptions & {
  topics: ReadonlyMap<string, Topic>;
  locations: ReadonlyMap<string, TopicLocation>;
  nodes: ReadonlyMap<string, LayoutNode>;
  callouts: ReadonlyMap<string, LayoutCallout>;
};
const SCREEN_THRESHOLD = 3;
const WORLD_THRESHOLD = 1;
const MAX_OFFSET = 4000;
const finitePoint = (point: Point) => Number.isFinite(point.x) && Number.isFinite(point.y);
const copyPoint = (point: Point | null | undefined): Point | null => point ? { x: point.x, y: point.y } : null;
function samePoint(value: Point | null | undefined, expected: Point | null): boolean {
  return expected === null ? value == null : !!value && value.x === expected.x && value.y === expected.y;
}

function available(session: DragSession, owner: CurrentOptions): boolean {
  const id = session.preview.topicId;
  if (owner.readOnly || !owner.commit || !owner.canAct() || owner.sheet.id !== session.sheetID
    || owner.selectedCallout() !== id || owner.layout?.sheetId !== owner.sheet.id) return false;
  const topic = owner.topics.get(id), location = owner.locations.get(id);
  const node = owner.nodes.get(id), callout = owner.callouts.get(id);
  // An annotation label may commit just before this pointerdown. Text/style-only
  // edits keep the drag; removal, movement, reparenting or a new stored offset do not.
  return !!topic?.callout?.trim() && !!location?.visible && location.parentID === session.source.parentID
    && location.isRoot === session.source.isRoot && samePoint(topic.position, session.source.position)
    && samePoint(topic.calloutOffset, session.source.offset)
    && !!node && annotationVisible(node) && !!callout && annotationVisible(callout);
}

/** Transient world geometry only; cancellation never writes to the Workbook. */
export function useGraphCalloutDrag(options: GraphCalloutDragOptions) {
  const model = useMemo(() => {
    const rows = entries(options.sheet), locations = new Map<string, TopicLocation>();
    for (const { topic, parent } of rows) locations.set(topic.id, {
      parentID: parent?.id ?? null,
      isRoot: topic.id === options.sheet.root.id,
      visible: !parent || !!locations.get(parent.id)?.visible && !parent.collapsed,
    });
    return { topics: options.topics ?? new Map(rows.map(row => [row.topic.id, row.topic])), locations };
  }, [options.sheet, options.topics]);
  const frame = useMemo(() => ({
    nodes: new Map(options.layout?.nodes.map(node => [node.id, node])),
    callouts: new Map((options.layout?.callouts ?? []).map(item => [item.topicId, item])),
  }), [options.layout?.nodes, options.layout?.callouts]);
  const current = useRef<CurrentOptions>({ ...options, ...model, ...frame });
  current.current = { ...options, ...model, ...frame };
  const session = useRef<DragSession | null>(null);
  const [preview, setPreview] = useState<GraphCalloutDragPreview | null>(null);
  const publish = useCallback((value: DragSession | null) => {
    session.current = value; setPreview(value?.preview ?? null);
  }, []);

  useLayoutEffect(() => {
    const active = session.current;
    if (active && !available(active, current.current)) publish(null);
  });
  useLayoutEffect(() => () => { session.current = null; }, []);

  const cancel = useCallback((pointerId?: number): boolean => {
    const active = session.current;
    if (!active || pointerId !== undefined && active.preview.pointerId !== pointerId) return false;
    publish(null); return true;
  }, [publish]);

  const begin = useCallback((input: BeginGraphCalloutPointer): boolean => {
    const owner = current.current;
    if (owner.readOnly || !owner.commit || !owner.canAct() || !Number.isFinite(input.pointerId)
      || !finitePoint(input.screen) || !finitePoint(input.point)) return false;
    if (session.current) {
      if (available(session.current, owner)) return false;
      publish(null);
    }
    const layout = owner.presentedLayout ? owner.presentedLayout() : owner.layout;
    const topic = owner.topics.get(input.topicId), location = owner.locations.get(input.topicId);
    const item = layout?.callouts?.find(value => value.topicId === input.topicId);
    const node = layout?.nodes.find(value => value.id === input.topicId);
    if (layout?.sheetId !== owner.sheet.id || !topic || !location || !item || !node
      || !annotationVisible(item) || !annotationVisible(node)) return false;
    const center = { x: item.body.x + item.body.width / 2, y: item.body.y + item.body.height / 2 };
    if (!finitePoint(center) || item.body.width <= 0 || item.body.height <= 0) return false;
    const next: DragSession = {
      sheetID: owner.sheet.id,
      source: { parentID: location.parentID, isRoot: location.isRoot,
        position: copyPoint(topic.position), offset: copyPoint(topic.calloutOffset) },
      startScreen: { ...input.screen }, startPoint: { ...input.point }, startCenter: center,
      preview: { sheetID: owner.sheet.id, topicId: input.topicId, pointerId: input.pointerId, center, moved: false },
    };
    if (!available(next, owner)) return false;
    publish(next); return true;
  }, [publish]);

  const move = useCallback((input: GraphCalloutPointer): boolean => {
    const active = session.current, owner = current.current;
    if (!active || active.preview.pointerId !== input.pointerId) return false;
    if (!available(active, owner) || !finitePoint(input.screen) || !finitePoint(input.point)) {
      publish(null); return false;
    }
    const previous = active.preview;
    const moved = previous.moved || Math.hypot(input.screen.x - active.startScreen.x, input.screen.y - active.startScreen.y) > SCREEN_THRESHOLD;
    if (!moved) return true;
    const center = { x: active.startCenter.x + input.point.x - active.startPoint.x,
      y: active.startCenter.y + input.point.y - active.startPoint.y };
    if (!finitePoint(center)) { publish(null); return false; }
    if (previous.moved && center.x === previous.center.x && center.y === previous.center.y) return true;
    publish({ ...active, preview: { ...previous, center, moved: true } }); return true;
  }, [publish]);

  const end = useCallback((pointerId: number): boolean => {
    const active = session.current, owner = current.current;
    if (!active || active.preview.pointerId !== pointerId) return false;
    const permitted = available(active, owner);
    // Revoke before owner callbacks; repeated pointerup/reentrant changes cannot commit twice.
    publish(null);
    if (!permitted) return false;
    const value = active.preview;
    if (!value.moved || Math.hypot(value.center.x - active.startCenter.x, value.center.y - active.startCenter.y) <= WORLD_THRESHOLD) return true;
    const layout = owner.presentedLayout ? owner.presentedLayout() : owner.layout;
    const node = layout?.sheetId === owner.sheet.id ? layout.nodes.find(item => item.id === value.topicId) : undefined;
    if (!node || !annotationVisible(node)) return true;
    const offset = { x: value.center.x - node.x - node.width / 2, y: value.center.y - node.y - node.height / 2 };
    if (!finitePoint(offset)) return true;
    // The Core layout contract clamps manual offsets to this same finite world range.
    offset.x = Math.max(-MAX_OFFSET, Math.min(MAX_OFFSET, offset.x));
    offset.y = Math.max(-MAX_OFFSET, Math.min(MAX_OFFSET, offset.y));
    if (samePoint(offset, active.source.offset)) return true;
    owner.commit?.({ sheetID: owner.sheet.id, topicId: value.topicId, offset });
    return true;
  }, [publish]);

  const readCurrent = useCallback(() => {
    const active = session.current;
    return active && available(active, current.current) ? active.preview : null;
  }, []);
  return { preview, begin, move, end, cancel, current: readCurrent };
}
