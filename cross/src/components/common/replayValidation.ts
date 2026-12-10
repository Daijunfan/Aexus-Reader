/** Stateless preflight shared by the workbook host and its mounted map editor. */

export type ReplayStep = Record<string,unknown>;

export function isObject(value: unknown): value is ReplayStep {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

export function readReplaySteps(raw: unknown, limit: number): ReplayStep[] {
  const value: unknown = typeof raw === "string" ? JSON.parse(raw) : raw;
  const list = Array.isArray(value) ? value : isObject(value) && (value.version === undefined || value.version === 1) ? value.steps : undefined;
  if (!Array.isArray(list) || !list.length || list.length > limit || !list.every(isObject)) throw new Error("Invalid or oversized replay step list");
  return list as ReplayStep[];
}

export function validateFields(object: ReplayStep, fields: readonly string[]) {
  for (const key of Object.keys(object)) if (!fields.includes(key)) throw new Error("Unexpected replay field: " + key);
}

export function equal(a: unknown, b: unknown): boolean {
  if (a === b || Object.is(a,b)) return true;
  if (Array.isArray(a) || Array.isArray(b)) return Array.isArray(a) && Array.isArray(b) && a.length === b.length && a.every((v,i)=>equal(v,b[i]));
  if (!isObject(a) || !isObject(b)) return false;
  const fields = Object.keys(a);
  return fields.length === Object.keys(b).length && fields.every(key=>Object.hasOwn(b,key) && equal(a[key],b[key]));
}

const metadata = ["action", "label", "remember", "rememberPoint", "expect", "expectRevisionDelta"];
const integers = ["topicCount", "visibleTopicCount", "relationshipCount", "boundaryCount", "summaryCount", "floatingCount", "selectionCount", "childCount"];
const booleans = ["editing", "canUndo", "canRedo", "marked", "annotationsValid", "idsUnique", "floating", "collapsed", "visible", "selected"];
const numbers = ["zoom", "zoomMin", "zoomMax", "imageAspect", "tolerance"];
const references = ["topic", "parent", "sameSubtreeAs", "disjointFrom"];
const arrays = ["selection", "children", "boundaryStyles", "boundaryStylesWithin"];
const topicFields = ["title", "childCount", "imageSize", "imageAspect", "parent", "floating", "collapsed", "visible", "selected", "children", "pointFrom", "annotationsWithin", "boundaryStylesWithin", "sameSubtreeAs", "disjointFrom"];
const expectations = [...integers, ...booleans, ...numbers, ...references, ...arrays, "title", "editorText", "pointFrom", "imageSize", "delta", "annotationsWithin"];
const pointFields = ["topic", "point", "relative"];
const dragFields = ["topic", "target", "delta", "targetOffset", "targetEdge", "destination", "to", "relative", "modifiers"];
const actionFields: Record<string, readonly string[]> = {
  "save-workbook": ["path"], "motion-begin": [], "motion-end": [], "motion-change": ["property", "value", "topic"],
  "motion-tick": ["time", "draw"], "motion-sample": ["time", "path", "scale"],
  assert: expectations, remember: ["topic"], click: [...pointFields, "count", "modifiers"],
  key: ["key", "phase", "modifiers"], type: ["text"], mark: ["text"], unmark: [], hover: [...pointFields, "modifiers", "damage", "damageRectCount"],
  drag: dragFields, "drag-hold": dragFields, "pointer-up": [], magnify: [...pointFields, "amount", "assertAnchor", "modifiers"],
  "resize-image": ["topic", "corner", "factor", "cancel"],
  scroll: [...pointFields, "dx", "dy", "precise", "modifiers"], "commit-input": ["result"], "undo-editor-before-refresh": ["completion"],
};
const nativeKeys = "tab return enter space delete forward-delete escape left right down up f2 a b c l z v ] 0 x / = + -".split(" ");
const modifierNames = ["cmd", "command", "ctrl", "control", "shift", "opt", "option"];

function fail(reason: string): never { throw new Error(reason); }
function has(row: object, key: string) { return Object.prototype.hasOwnProperty.call(row, key); }
function string(value: unknown, key: string, allowEmpty = false) {
  if (typeof value !== "string" || (!allowEmpty && !value.trim())) fail("Expected " + (allowEmpty ? "a string" : "a nonempty string") + " for " + key);
  return value;
}
function finite(value: unknown): value is number { return typeof value === "number" && Number.isFinite(value); }
function pair(value: unknown, key: string) {
  if (!Array.isArray(value) || value.length !== 2 || !value.every(finite)) fail("Expected two finite coordinates for " + key);
  return value as [number, number];
}
function modifiers(value: unknown) {
  if (value === undefined) return [];
  const raw = typeof value === "string" ? value.split(",").map(s => s.trim()).filter(Boolean) : value;
  if (!Array.isArray(raw)) fail("Invalid modifiers");
  return raw.map(token => {
    const name = string(token, "modifier").toLowerCase();
    if (!modifierNames.includes(name)) fail("Unsupported modifier " + name);
    return name;
  });
}

function checkExpect(raw: unknown, points: Set<string>) {
  if (!isObject(raw) || !Object.keys(raw).length) fail("Expected a nonempty assertion object");
  validateFields(raw, expectations);
  for (const [key, value] of Object.entries(raw)) {
    if (integers.includes(key)) {
      if (!Number.isSafeInteger(value)) fail("Invalid integer assertion " + key);
    } else if (booleans.includes(key)) {
      if (typeof value !== "boolean") fail("Invalid Boolean assertion " + key);
    } else if (numbers.includes(key)) {
      if (!finite(value)) fail("Invalid numeric assertion " + key);
    } else if (arrays.includes(key)) {
      if (!Array.isArray(value) || !value.every(v => typeof v === "string")) fail("Invalid string array " + key);
      if (key.startsWith("boundaryStyles") && value.some(v => !["solid", "dashed", "dotted"].includes(v))) fail("Invalid boundary style");
    } else if (key === "annotationsWithin") {
      if (!isObject(value) || !Object.keys(value).length) fail("Missing annotation membership counts");
      validateFields(value, ["relationships", "boundaries", "summaries"]);
      for (const count of Object.values(value)) if (!Number.isSafeInteger(count) || Number(count) < 0) fail("Invalid annotation membership count");
    } else if (key === "imageSize" || key === "delta") {
      pair(value, key);
    } else {
      string(value, key, key === "title" || key === "editorText");
    }
  }
  if (topicFields.some(key => has(raw, key)) && !has(raw, "topic")) fail("A topic-specific assertion requires topic");
  if (has(raw, "delta") || has(raw, "tolerance")) {
    if (!has(raw, "pointFrom")) fail("Coordinate assertion requires pointFrom");
  }
  if (typeof raw.pointFrom === "string" && !points.has(raw.pointFrom)) fail("No previously remembered point named " + raw.pointFrom);
}

function checkAction(step: ReplayStep, action: string) {
  if (!has(actionFields, action)) fail("Unknown canvas action " + action);
  validateFields(step, [...metadata, ...actionFields[action]]);
  if (has(step, "label")) string(step.label, "label", true);
  if (has(step, "expectRevisionDelta") && !Number.isSafeInteger(step.expectRevisionDelta)) fail("Expected an integer revision delta");
  modifiers(step.modifiers);
  if (action === "assert") return;
  if (action.startsWith("motion-") || action === "pointer-up") {
    validateFields(step, ["action", "label", "expect", "expectRevisionDelta", ...actionFields[action]]);
  }
  if (action === "save-workbook" || action === "motion-sample") {
    const path = string(step.path, "path");
    if (action === "motion-sample" && !path.toLowerCase().endsWith(".png")) fail("Motion sampling requires a PNG destination");
  }
  if (action === "motion-tick" || action === "motion-sample") {
    if (!finite(step.time) || step.time < 0 || step.time > 60) fail("Motion time must lie in [0,60]");
    if (has(step, "draw") && typeof step.draw !== "boolean") fail("Motion draw must be Boolean");
    if (has(step, "scale") && ![1,2,3].includes(Number(step.scale))) fail("Motion capture scale must be 1, 2 or 3");
    if (has(step, "scale") && typeof step.scale !== "number") fail("Motion scale must be an integer");
  }
  if (action === "motion-change") {
    const property = string(step.property, "property");
    if (property === "compact" || property === "auto-balance") {
      if (typeof step.value !== "boolean") fail("Motion layout option requires a Boolean");
    } else if (["skeleton", "branch-skeleton", "focus", "filter"].includes(property)) {
      string(step.value, "value", property === "filter");
      if (property === "branch-skeleton") string(step.topic, "topic");
    } else fail("Unsupported motion property " + property);
  }
  for (const key of ["topic", "destination", "target"]) if (has(step, key)) string(step[key], key);
  if (action === "type" || action === "mark") string(step.text, "text", true);
  if (action === "key") {
    const key = string(step.key, "key").toLowerCase();
    if (!nativeKeys.includes(key)) fail("Unknown replay key " + key);
    if (has(step, "phase") && !["both", "down", "up"].includes(string(step.phase, "phase"))) fail("Invalid key phase");
  }
  for (const key of ["point", "relative", "to", "delta", "targetOffset"]) if (has(step, key)) {
    const coordinates = pair(step[key], key);
    if (key === "relative" && coordinates.some(n => n < 0 || n > 1)) fail("Relative coordinates must lie in [0,1]");
    if ((key === "point" || key === "to") && coordinates.some(n => n < 0)) fail("Canvas coordinates must be nonnegative");
  }
  for (const key of ["dx", "dy", "amount"]) if (has(step, key) && !finite(step[key])) fail("Expected a finite " + key);
  for (const key of ["precise", "assertAnchor"]) if (has(step, key) && typeof step[key] !== "boolean") fail("Expected a Boolean " + key);
  if (action === "click" && has(step, "count") && (step.count !== 1 && (step.count !== 2 || typeof step.topic !== "string"))) fail("Double click requires a topic");
  if (action === "hover") {
    if (pointFields.filter(key => has(step, key)).length !== 1) fail("Hover requires exactly one location");
    if (has(step, "damage") && !["unchanged","localized","full"].includes(string(step.damage, "damage"))) fail("Unknown hover damage expectation");
    if (has(step, "damageRectCount") && (!Number.isSafeInteger(step.damageRectCount) || Number(step.damageRectCount) < 0 || !step.damage || step.damage === "unchanged")) fail("Damage count requires a changed region and a nonnegative integer");
  }
  if (action === "resize-image") {
    string(step.topic, "topic");
    if (has(step, "factor") && (!finite(step.factor) || step.factor < 0.1 || step.factor > 4)) fail("Image resize factor must be within 0.1–4");
    if (has(step, "corner") && !["top-left", "top-right", "bottom-left", "bottom-right"].includes(string(step.corner, "corner"))) fail("Invalid image corner");
    if (has(step, "cancel") && typeof step.cancel !== "boolean") fail("Image resize cancel must be Boolean");
  }
  if (action === "drag" || action === "drag-hold") {
    string(step.topic, "topic");
    if (has(step, "targetEdge") && !["top", "bottom", "left", "right"].includes(string(step.targetEdge, "targetEdge"))) fail("Invalid drag target edge");
  }
  if (action === "commit-input" && !["committed", "composition-refused"].includes(string(step.result, "result"))) fail("Invalid commit-input result");
  if (action === "undo-editor-before-refresh" && !["tab", "focus-loss"].includes(string(step.completion, "completion"))) fail("Invalid editor completion");
}

export function validateCanvasSteps(steps: ReplayStep[]) {
  if (!Array.isArray(steps) || !steps.length || steps.length > 1000) fail("Canvas replay requires 1–1000 steps");
  const points = new Set<string>();
  let held = false;
  let motionTime: number | null = null;
  for (const [index, step] of steps.entries()) {
    try {
      if (!isObject(step)) fail("Invalid canvas step");
      const action = string(step.action, "action");
      checkAction(step, action);
      if (action === "motion-begin") {
        if (held || motionTime !== null) fail("Motion sampling requires a fresh session and released pointer");
        motionTime = 0;
      } else if (action.startsWith("motion-")) {
        if (motionTime === null) fail("Motion sampling requires motion-begin");
        if (action === "motion-end") {
          if (held) fail("Release the pointer before ending motion sampling");
          motionTime = null;
        } else if (typeof step.time === "number") {
          if (step.time < motionTime) fail("Motion time must be nondecreasing");
          motionTime = step.time;
        }
      }
      if (held && ["click", "drag", "drag-hold"].includes(action)) fail("Release the held pointer before another pointer action");
      if (action === "pointer-up" && !held) fail("There is no held pointer");
      if (action === "drag-hold") held = true;
      if (action === "pointer-up") held = false;
      if (action === "assert") checkExpect(directedAssertions(step), points);
      if (has(step, "remember")) string(step.remember, "remember");
      if (has(step, "rememberPoint")) points.add(string(step.rememberPoint, "rememberPoint"));
      if (has(step, "expect")) checkExpect(step.expect, points);
    } catch (error) {
      throw new Error("Canvas replay step " + (index + 1) + ": " + (error instanceof Error ? error.message : String(error)));
    }
  }
  if (held) fail("Replay would leave a pointer held");
}

export function directedAssertions(step: ReplayStep) {
  return Object.fromEntries(Object.entries(step).filter(([key]) => !metadata.includes(key)));
}

const booleanFields = new Set(["home","result","failure","routerHandled","windowShouldClose","liveOK","dirty","canUndo","canRedo","editing","minimap","focused","unchangedDocument","unchangedSelection","nativeChrome","homeVisible","homeHittable","windowAlive"]);
const stringFields = new Set(["mode","selectedTitle","selectedParent","focus","filePath","active","liveMode","liveMessage","query","sameCanvas"]);
export function validateExpect(expect: unknown, allowed: readonly string[]) {
  if (!isObject(expect) || !Object.keys(expect).length) throw new Error("Expected a non-empty set of assertions");
  for (const [key,value] of Object.entries(expect)) {
    if (!allowed.includes(key)) throw new Error("Unknown assertion: " + key);
    if (booleanFields.has(key) && typeof value !== "boolean") throw new Error("Expected a Boolean for " + key);
    if (stringFields.has(key) && typeof value !== "string") throw new Error("Expected a string for " + key);
    if (["topicCount","revisionDelta","documentCount","sheetIndex"].includes(key) && !Number.isSafeInteger(value)) throw new Error("Expected an integer for " + key);
    if (key === "zoom" && (typeof value !== "number" || !Number.isFinite(value))) throw new Error("Expected a finite zoom value");
    if (["selection","visible","absent","preserved","missing"].includes(key) && (!Array.isArray(value) || value.some(x=>typeof x !== "string" || !x))) throw new Error("Expected a list of names for " + key);
    if (key === "geometry") {
      if (!isObject(value) || !Object.keys(value).length) throw new Error("Expected named geometry");
      for (const dims of Object.values(value)) {
        if (!isObject(dims) || !Object.keys(dims).length || !Object.entries(dims).every(([dim,n])=>["x","y","width","height"].includes(dim) && typeof n === "number" && Number.isFinite(n))) throw new Error("Expected measured geometry dimensions");
      }
    }
  }
}

const workspaceRoutes = new Set([
  "assert","map","show-map","outline","show-outline","code","show-code","pitch","show-pitch",
  "zen","show-zen","tasks","show-tasks","close-mode","marker","markers","inspector","find",
  "insert","details","notes","boundary-style","boundary-details","minimap","zoom-in","zoom-out",
  "zoom-reset","focus","fit","child","sibling","undo","redo","escape","outline-edit-commit","outline-save-json",
]);
const assertions = [
  "mode","selection","selectedTitle","selectedParent","topicCount","revisionDelta","canUndo","canRedo",
  "editing","dirty","minimap","focused","focus","zoom","visible","absent","geometry",
  "unchangedDocument","unchangedSelection","routerHandled",
];

export function validateWorkspaceSteps(steps: ReplayStep[]) {
  if (!steps.length || steps.length > 200) throw new Error("Expected 1–200 workspace steps");
  for (const [index,step] of steps.entries()) {
    try {
      const action = step.action;
      if (typeof action !== "string" || !workspaceRoutes.has(action)) throw new Error("Unknown workspace action");
      const outline = action === "outline-edit-commit" || action === "outline-save-json";
      validateFields(step,["action","label","expect",...(outline ? ["text"] : []),...(action === "escape" ? ["responderFallback"] : [])]);
      if (step.label !== undefined && typeof step.label !== "string") throw new Error("Expected a text label");
      if (outline && (typeof step.text !== "string" || !step.text.trim() || step.text.length > 4096)) throw new Error("Expected 1–4096 UTF-16 units of nonblank Outline text");
      if (step.responderFallback !== undefined && typeof step.responderFallback !== "boolean") throw new Error("Expected a Boolean responderFallback");
      if (step.expect !== undefined || action === "assert") {
        validateExpect(step.expect,assertions);
        if (isObject(step.expect)) {
          for (const key of ["visible", "absent"]) {
            const names = step.expect[key];
            if (Array.isArray(names) && !names.length) throw new Error("Visibility assertions require at least one name");
          }
        }
        if (action !== "escape" && isObject(step.expect) && Object.hasOwn(step.expect,"routerHandled")) throw new Error("routerHandled requires Escape");
      }
    } catch (error) { throw new Error("Workspace step " + (index + 1) + ": " + String(error)); }
  }
}
