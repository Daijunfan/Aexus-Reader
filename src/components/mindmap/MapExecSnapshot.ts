import type { SkeletonKey, Workbook } from "../../types/aexus";

type JsonObject = Record<string, unknown>;
type FieldType = "string" | "boolean" | "number";

const snapshotLimit = 800 * 1024;
const updateLimit = 1024 * 1024;
const encoder = new TextEncoder();
const unpairedSurrogate = /[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?:^|[^\uD800-\uDBFF])[\uDC00-\uDFFF]/;
const fallback = "Use file exec or study exec for this workbook.";

const skeletonNames: Record<SkeletonKey, true> = {
  mindmap: true, clockwise: true, counterclockwise: true, left: true, right: true,
  logic: true, logicLeft: true, bracket: true, bracketLeft: true,
  organization: true, organizationUp: true, tree: true, treeLeft: true,
  timelineHorizontal: true, timelineHorizontalUp: true, timelineHorizontalDown: true,
  timelineVertical: true, fishboneLeft: true, fishboneRight: true,
  matrix: true, matrixColumn: true, treeTable: true, treeTableVertical: true,
};

function fail(reason: string): never {
  throw new Error(reason + ". " + fallback);
}

function checkBytes(text: string, limit: number, name: string) {
  // UTF-16 length is a lower bound on the UTF-8 byte count.
  if (text.length > limit || encoder.encode(text).byteLength > limit) {
    fail(name + " exceeds " + (limit / 1024) + " KiB");
  }
}

// Bound the walk before stringifying a local book. The final check accounts for
// escaping and multibyte characters. The nesting limit also protects Rust serde's
// JSON reader when unknown native fields contain arrays or objects of their own.
function checkJsonTree(value: unknown, limit: number) {
  let remaining = limit;
  function visit(current: unknown, depth: number) {
    if (depth > 120) fail("Workbook JSON is nested too deeply");
    if (typeof current === "number" && !Number.isFinite(current)) fail("Workbook contains a non-finite number");
    remaining -= typeof current === "string" ? current.length + 2 : 1;
    if (remaining < 0) fail("Workbook JSON exceeds " + (limit / 1024) + " KiB");
    if (typeof current === "string" && unpairedSurrogate.test(current)) fail("Workbook text contains an unpaired UTF-16 surrogate");
    if (typeof current === "bigint" || typeof current === "symbol" || typeof current === "function") fail("Workbook contains a non-JSON value");
    if (!current || typeof current !== "object") return;
    if (Array.isArray(current)) {
      for (const item of current) visit(item, depth + 1);
    } else {
      for (const key in current) {
        if (!Object.hasOwn(current, key)) continue;
        const item = (current as JsonObject)[key];
        if (item === undefined) continue;
        if (unpairedSurrogate.test(key)) fail("A workbook field contains an unpaired UTF-16 surrogate");
        remaining -= key.length + 2;
        visit(item, depth + 1);
      }
    }
  }
  visit(value, 0);
}

function object(value: unknown, path: string): JsonObject {
  if (value === null || typeof value !== "object" || Array.isArray(value)) fail(path + " must be an object");
  return value as JsonObject;
}

function list(value: unknown, path: string): unknown[] {
  if (!Array.isArray(value)) fail(path + " must be an array");
  return value;
}

function fields(row: JsonObject, path: string, names: string, type: FieldType, optional = false) {
  for (const key of names.split(" ")) {
    const value = row[key];
    if (optional && value == null) continue;
    if (typeof value !== type || (type === "number" && !Number.isFinite(value))) {
      fail(path + "." + key + " must be a " + type);
    }
  }
}

function stringList(value: unknown, path: string): string[] {
  const items = list(value, path);
  if (!items.every((item): item is string => typeof item === "string")) fail(path + " must contain strings");
  return items;
}

function addID(row: JsonObject, path: string, seen: Set<string>) {
  const id = row.id;
  if (typeof id !== "string" || !id.trim()) fail(path + ".id must be a nonempty string");
  if (seen.has(id)) fail(path + ".id is duplicated");
  seen.add(id);
}

function skeleton(value: unknown, path: string) {
  if (typeof value !== "string" || !Object.hasOwn(skeletonNames, value)) fail(path + " has an unknown skeleton");
}

function point(value: unknown, path: string) {
  if (value != null) fields(object(value, path), path, "x y", "number");
}

function style(value: unknown, path: string) {
  const row = object(value, path);
  fields(row, path, "shape lineStyle", "string");
  fields(row, path, "lineWidth", "number");
  fields(row, path, "handDrawn tapered", "boolean");
  fields(row, path, "fill border textColor fontName borderDash branchDash textAlignment branchColor fontWeight textCase quickStyle", "string", true);
  fields(row, path, "fontSize fillOpacity borderWidth fixedWidth", "number", true);
  fields(row, path, "bold italic underline strikethrough shadow", "boolean", true);
}

function topic(value: unknown, path: string, ids: Set<string>) {
  const row = object(value, path);
  addID(row, path, ids);
  fields(row, path, "title notes", "string");
  fields(row, path, "collapsed", "boolean");
  fields(row, path, "link equation callout sticker foreignID imagePlacement", "string", true);
  if (row.skeleton != null) skeleton(row.skeleton, path + ".skeleton");
  style(row.style, path + ".style");
  object(row.extras, path + ".extras");
  stringList(row.markers, path + ".markers");
  stringList(row.labels, path + ".labels");
  point(row.position, path + ".position");
  point(row.calloutOffset, path + ".calloutOffset");
  if (row.task != null) {
    const taskPath = path + ".task";
    const task = object(row.task, taskPath);
    fields(task, taskPath, "assignee", "string");
    fields(task, taskPath, "start due", "string", true);
    const progress = task.progress;
    if (typeof progress !== "number" || !Number.isInteger(progress) || progress < -2147483648 || progress > 2147483647) {
      fail(taskPath + ".progress must be a 32-bit integer");
    }
  }
  if (row.image != null && typeof row.image !== "string") {
    const image = object(row.image, path + ".image");
    fields(image, path + ".image", "src", "string", true);
    for (const key of ["width", "height"]) {
      const dim = image[key];
      if (dim != null && typeof dim !== "string" && typeof dim !== "number") fail(path + ".image." + key + " must be a length");
    }
  }
  list(row.children, path + ".children").forEach((child, index) => topic(child, path + ".children[" + index + "]", ids));
}

function requireTopic(value: unknown, path: string, ids: Set<string>) {
  if (typeof value !== "string" || !ids.has(value)) fail(path + " must reference a topic in the same sheet");
}

function annotations(sheet: JsonObject, path: string, ids: Set<string>) {
  for (const key of ["relationships", "boundaries", "summaries"]) {
    const seen = new Set<string>();
    list(sheet[key], path + "." + key).forEach((item, index) => {
      const itemPath = path + "." + key + "[" + index + "]";
      const row = object(item, itemPath);
      addID(row, itemPath, seen);
      fields(row, itemPath, "title", "string");
      if (key === "relationships") {
        requireTopic(row.source, itemPath + ".source", ids);
        requireTopic(row.target, itemPath + ".target", ids);
        point(row.control1, itemPath + ".control1");
        point(row.control2, itemPath + ".control2");
        fields(row, itemPath, "lineStyle lineShape lineColor startArrow endArrow", "string", true);
        fields(row, itemPath, "lineWidth", "number", true);
        return;
      }
      stringList(row.topics, itemPath + ".topics").forEach((id, i) => requireTopic(id, itemPath + ".topics[" + i + "]", ids));
      if (key === "summaries") {
        fields(row, itemPath, "braceShape lineColor", "string", true);
        if (row.topicStyle != null) style(row.topicStyle, itemPath + ".topicStyle");
      } else {
        fields(row, itemPath, "lineStyle shape fillColor borderColor", "string", true);
        fields(row, itemPath, "borderWidth", "number", true);
      }
    });
  }
}

// Only inspect the fields that the renderer and typed Rust model consume.
// Flattened native properties, metadata and manifest remain on the original objects.
function checkWorkbook(value: unknown): asserts value is Workbook {
  const book = object(value, "workbook");
  object(book.metadata, "workbook.metadata");
  object(book.manifest, "workbook.manifest");
  const sheets = list(book.sheets, "workbook.sheets");
  if (!sheets.length) fail("The workbook must contain at least one sheet");
  const sheetIDs = new Set<string>();
  sheets.forEach((item, index) => {
    const path = "workbook.sheets[" + index + "]";
    const sheet = object(item, path);
    addID(sheet, path, sheetIDs);
    fields(sheet, path, "title theme", "string");
    fields(sheet, path, "numberingStyle globalFont foreignID", "string", true);
    fields(sheet, path, "allowOverlap showLegend taperedDefault", "boolean");
    skeleton(sheet.skeleton, path + ".skeleton");
    object(sheet.extras, path + ".extras");
    const options = object(sheet.options, path + ".options");
    fields(options, path + ".options", "rainbow autoBalance freePosition compact numbering", "boolean");
    fields(options, path + ".options", "background", "string", true);
    const ids = new Set<string>();
    topic(sheet.root, path + ".root", ids);
    list(sheet.floating, path + ".floating").forEach((node, i) => topic(node, path + ".floating[" + i + "]", ids));
    annotations(sheet, path, ids);
  });
}

const base64Alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
function validBase64(value: string) {
  if (value.length % 4 !== 0 || /[^A-Za-z0-9+/=]/.test(value)) return false;
  const padding = value.indexOf("=");
  if (padding < 0) return true;
  const length = value.length - padding;
  if (length !== 1 && length !== 2) return false;
  if (length === 2 && value[padding + 1] !== "=") return false;
  const last = base64Alphabet.indexOf(value[padding - 1]);
  return last >= 0 && (last & (length === 2 ? 15 : 3)) === 0;
}

function mergeResources(incoming: unknown, previous?: Record<string, string>): Record<string, string> | undefined {
  if (incoming === undefined && previous === undefined) return;
  const merged: Record<string, string> = Object.assign(Object.create(null), previous);
  if (incoming === undefined) return merged;
  const added = object(incoming, "workbook.resources");
  for (const [key, value] of Object.entries(added)) {
    if (key === "content.json" || key === "metadata.json" || key === "manifest.json" ||
        key.includes("\\") || key.includes("\0") || key[1] === ":" ||
        key.split("/").some(part => !part || part === "." || part === "..")) {
      fail("Workbook resource has an invalid or reserved archive path");
    }
    if (typeof value !== "string" || !validBase64(value)) fail("Workbook resource must be standard base64");
    if (Object.hasOwn(merged, key) && merged[key] !== value) fail("A resource already exists with different content: " + key.slice(0, 160));
    merged[key] = value;
  }
  // The XMind writer also emits content.json, metadata.json and manifest.json.
  if (Object.keys(merged).length + 3 > 16_384) fail("Workbook has too many archive entries");
  return merged;
}

export function createMapSnapshot(book: Workbook, activeSheetID: string): { token: string; workbook: Workbook; activeSheetID: string } {
  const { resources: _resources, ...workbook } = book;
  const token = crypto.randomUUID();
  const envelope = { token, workbook, activeSheetID };
  checkJsonTree(envelope, snapshotLimit);
  const serialized = JSON.stringify(envelope);
  checkBytes(serialized, snapshotLimit, "Live map snapshot");
  // Return a detached JSON value, so delayed replies cannot expose later UI edits.
  const detached: typeof envelope = JSON.parse(serialized);
  checkWorkbook(detached.workbook);
  if (!detached.workbook.sheets.some(sheet => sheet.id === activeSheetID)) fail("The active sheet no longer exists");
  return detached;
}

export function validateFileMapUpdate(value: unknown, previous: Workbook): Workbook {
  // The desktop file reader has already parsed the complete JSON into its Workbook model.
  // Keep the same value, depth, ID and resource checks as an inline transaction.
  checkJsonTree(value, Infinity);
  return finishMapUpdate(value, previous);
}

function finishMapUpdate(value: unknown, previous: Workbook): Workbook {
  checkWorkbook(value);
  const resources = mergeResources(value.resources, previous.resources);
  if (resources !== undefined) value.resources = resources;
  return value;
}

export function decodeMapUpdate(raw: string, previous: Workbook): Workbook {
  if (typeof raw !== "string") fail("workbookJSON must be a string");
  checkBytes(raw, updateLimit, "Live map update");
  let value: unknown;
  try { value = JSON.parse(raw); }
  catch { fail("workbookJSON is invalid JSON"); }
  checkJsonTree(value, updateLimit);
  return finishMapUpdate(value, previous);
}
