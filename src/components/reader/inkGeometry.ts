import type { CodablePoint } from "../../types/aexus";

type Point = CodablePoint;

/** The reader's native Catmull–Rom interpolation, expressed in page coordinates. */
function controls(points: readonly Point[], index: number) {
  const p1 = points[index], p2 = points[index + 1];
  const p0 = points[index - 1] ?? p1, p3 = points[index + 2] ?? p2;
  return [p1, { x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6 },
    { x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6 }, p2] as const;
}

export function smoothInkPath(points: readonly Point[], closed = false): string {
  if (!points.length) return "";
  const coordinate = (p: Point) => (p.x * 1000) + " " + (p.y * 1000);
  let path = "M" + coordinate(points[0]);
  if (points.length === 2) path += "L" + coordinate(points[1]);
  else for (let i = 0; i < points.length - 1; i++) {
    const [, c1, c2, end] = controls(points, i);
    path += "C" + coordinate(c1) + " " + coordinate(c2) + " " + coordinate(end);
  }
  return path + (closed ? "Z" : "");
}

/** Sample the visible curve, so the eraser follows rendered ink rather than its control polygon. */
export function inkHitPolyline(points: readonly Point[], width: number, height: number): readonly Point[] {
  if (points.length < 3) return points;
  const result: Point[] = [points[0]];
  for (let i = 0; i < points.length - 1; i++) {
    const [p0, p1, p2, p3] = controls(points, i);
    const length = Math.hypot((p1.x - p0.x) * width, (p1.y - p0.y) * height)
      + Math.hypot((p2.x - p1.x) * width, (p2.y - p1.y) * height)
      + Math.hypot((p3.x - p2.x) * width, (p3.y - p2.y) * height);
    const steps = Math.max(2, Math.ceil(length / 4));
    for (let j = 1; j <= steps; j++) {
      const t = j / steps, u = 1 - t;
      result.push({ x: u ** 3 * p0.x + 3 * u * u * t * p1.x + 3 * u * t * t * p2.x + t ** 3 * p3.x,
        y: u ** 3 * p0.y + 3 * u * u * t * p1.y + 3 * u * t * t * p2.y + t ** 3 * p3.y });
    }
  }
  return result;
}
