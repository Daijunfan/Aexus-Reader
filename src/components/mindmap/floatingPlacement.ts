import type { LayoutNode } from "../../types/aexus";
import type { Point } from "./GraphSurfaceGeometry";

const DEFAULT_FLOATING_WIDTH = 148;
const DEFAULT_FLOATING_HEIGHT = 42;
const DEFAULT_MARGIN = 20;
const STEP_X = 96;
const STEP_Y = 60;
const MAX_RINGS = 12;

function overlapsAny(
  center: Point,
  nodes: readonly LayoutNode[],
  width: number,
  height: number,
  margin: number,
): boolean {
  const left = center.x - width / 2 - margin;
  const top = center.y - height / 2 - margin;
  const right = center.x + width / 2 + margin;
  const bottom = center.y + height / 2 + margin;
  for (const node of nodes) {
    if (left < node.x + node.width && right > node.x && top < node.y + node.height && bottom > node.y) {
      return true;
    }
  }
  return false;
}

/**
 * Find the nearest unoccupied canvas position for a new floating topic so toolbar
 * insertion never covers an existing node.
 */
export function findClearFloatingPosition(
  preferred: Point,
  nodes: readonly LayoutNode[] | null | undefined,
  size = { width: DEFAULT_FLOATING_WIDTH, height: DEFAULT_FLOATING_HEIGHT },
  margin = DEFAULT_MARGIN,
): Point {
  if (!nodes?.length) return preferred;
  const { width, height } = size;
  if (!overlapsAny(preferred, nodes, width, height, margin)) return preferred;

  for (let ring = 1; ring <= MAX_RINGS; ring++) {
    const candidates: Point[] = [];
    for (let dx = -ring; dx <= ring; dx++) {
      for (let dy = -ring; dy <= ring; dy++) {
        if (Math.abs(dx) !== ring && Math.abs(dy) !== ring) continue;
        candidates.push({ x: preferred.x + dx * STEP_X, y: preferred.y + dy * STEP_Y });
      }
    }
    candidates.sort((a, b) => {
      const da = (a.x - preferred.x) ** 2 + (a.y - preferred.y) ** 2;
      const db = (b.x - preferred.x) ** 2 + (b.y - preferred.y) ** 2;
      return da - db;
    });
    for (const candidate of candidates) {
      if (!overlapsAny(candidate, nodes, width, height, margin)) return candidate;
    }
  }

  let maxX = preferred.x;
  for (const node of nodes) maxX = Math.max(maxX, node.x + node.width);
  return { x: maxX + width / 2 + margin * 2, y: preferred.y };
}
