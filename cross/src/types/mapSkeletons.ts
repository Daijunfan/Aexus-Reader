import { SKELETON_KEYS } from "../../contracts/ui.generated";

export type SkeletonKey = typeof SKELETON_KEYS[number];

export const skeletonEnglish = {
  mindmap: "Mind map", clockwise: "Clockwise", counterclockwise: "Counterclockwise",
  left: "Left map", right: "Right map", logic: "Right logic", logicLeft: "Left logic",
  bracket: "Right bracket", bracketLeft: "Left bracket", organization: "Organization",
  organizationUp: "Upward organization", tree: "Right tree", treeLeft: "Left tree",
  timelineHorizontal: "Horizontal timeline", timelineHorizontalUp: "Upper timeline",
  timelineHorizontalDown: "Lower timeline", timelineVertical: "Vertical timeline",
  fishboneLeft: "Left fishbone", fishboneRight: "Right fishbone", matrix: "Row matrix",
  matrixColumn: "Column matrix", treeTable: "Tree table", treeTableVertical: "Vertical tree table",
} as const satisfies Record<SkeletonKey, string>;

export interface SkeletonDescriptor {
  key: SkeletonKey;
  title: string;
  supportsTapered: boolean;
}

export function isSkeletonKey(value: unknown): value is SkeletonKey {
  return typeof value === "string" && SKELETON_KEYS.some(key => key === value);
}

/** Check the Rust catalog once at the IPC boundary; never guess an unknown structure. */
export function validateSkeletonCatalog(value: unknown): SkeletonDescriptor[] {
  if (!Array.isArray(value)) throw new Error("Invalid mind-map structure catalog");
  const seen = new Set<SkeletonKey>();
  const catalog = value.map((entry: unknown): SkeletonDescriptor => {
    if (typeof entry !== "object" || entry === null ||
        !("key" in entry) || !isSkeletonKey(entry.key) ||
        !("title" in entry) || typeof entry.title !== "string" || !entry.title.trim() ||
        !("supportsTapered" in entry) || typeof entry.supportsTapered !== "boolean") {
      throw new Error("Unknown or invalid mind-map structure descriptor");
    }
    if (seen.has(entry.key)) throw new Error("Duplicate mind-map structure: " + entry.key);
    seen.add(entry.key);
    return { key: entry.key, title: entry.title, supportsTapered: entry.supportsTapered };
  });
  const missing = SKELETON_KEYS.filter(key => !seen.has(key));
  if (missing.length) throw new Error("Missing mind-map structures: " + missing.join(", "));
  return catalog;
}
