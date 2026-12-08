import type { Sheet, SkeletonKey, Workbook } from "../../types/aexus";
import { entries, fixedBoundaryRect, newSheet, newTopic, removeBranches, type Entry } from "./workbookEditing";
import { canMergeSources, mergeSources } from "./SourceMerge";
import { childSheetPlan, ownedSheets } from "./MapChildSheet";

const commands = [
  "child", "sibling", "parent", "rename", "delete", "sheet", "sheet-add", "callout",
  "relationship", "boundary", "summary", "skeleton", "map-skeleton", "branch-skeleton",
  "theme", "merge-sources", "child-map",
] as const;
export type MapActionName = typeof commands[number];
export function isMapActionName(value: string): value is MapActionName {
  return commands.some(command => command === value);
}
export interface MapActionResult {
  workbook: Workbook;
  sheetId: string;
  ids: string[];
}
type Active = {sheetId:string; ids:readonly string[]};
type Args = Readonly<Record<string, string>>;
type Theme = {id:string; nameZh:string; nameEn:string};

const skeletons: Record<SkeletonKey, true> = {
  mindmap:true, clockwise:true, counterclockwise:true, left:true, right:true, logic:true,
  logicLeft:true, bracket:true, bracketLeft:true, organization:true, organizationUp:true,
  tree:true, treeLeft:true, timelineHorizontal:true, timelineHorizontalUp:true,
  timelineHorizontalDown:true, timelineVertical:true, fishboneLeft:true, fishboneRight:true,
  matrix:true, matrixColumn:true, treeTable:true, treeTableVertical:true,
};

const parameters: Record<MapActionName, readonly string[]> = {
  child:["value"], sibling:["value"], parent:[], rename:["value"], delete:["topics"],
  sheet:["value"], "sheet-add":["value"], callout:["value"], relationship:["source","target","title"],
  boundary:["topics"], summary:["topics"], skeleton:["value"], "branch-skeleton":["value"],
  "map-skeleton":["value"], theme:["value"], "merge-sources":["topics"], "child-map":["value"],
};

function required(value: string | undefined, label: string): string {
  if (typeof value !== "string" || !value.trim()) throw new Error(label + " required");
  return value;
}

function resolve(sheet: Sheet, rows: Entry[], selector: string) {
  const query = required(selector, "Topic selector").trim();
  if (query === "root") return sheet.root.id;
  const key = query.toLowerCase();
  const aliases = (r:Entry) => [r.topic.id,r.topic.foreignID,r.topic.extras["aexus.margin.legacyNodeID"]]
    .filter((v):v is string => typeof v === "string" && v !== "");
  let found = rows.filter(row => aliases(row).some(value => value.toLowerCase() === key));
  if (!found.length) found = rows.filter(row => row.topic.title === query);
  if (!found.length) found = rows.filter(row => aliases(row).some(value => value.toLowerCase().startsWith(key)));
  if (found.length !== 1) throw new Error(found.length ? "Topic selector is ambiguous" : "Topic not found in the active sheet");
  return found[0].topic.id;
}

function readSelection(raw: string | undefined, sheet: Sheet, rows: Entry[], active: Active) {
  let ids: readonly string[] = active.ids;
  if (raw !== undefined) {
    let list: unknown;
    try { list = JSON.parse(raw); }
    catch { throw new Error("topics must be a JSON array of topic selectors"); }
    if (!Array.isArray(list) || !list.every((v):v is string => typeof v === "string" && !!v.trim())) {
      throw new Error("topics must be a JSON array of nonempty topic selectors");
    }
    ids = list.map(selector => resolve(sheet, rows, selector));
  }
  const selected = new Set(ids);
  if (selected.size !== ids.length) throw new Error("Duplicate selection in live map action");
  const existing = new Set(rows.map(row => row.topic.id));
  for (const id of ids) if (!existing.has(id)) throw new Error("A selected topic no longer exists");
  return [...ids];
}

function newLiveSheet(title: string) {
  const sheet = newSheet(title);
  sheet.skeleton = "mindmap";
  sheet.taperedDefault = true;
  sheet.options.freePosition = true;
  sheet.root.title = "Central Topic";
  sheet.root.style.fontSize = 28;
  sheet.root.children = Array.from({length:4}, (_, index) => {
    const child = newTopic("Main Topic " + (index + 1));
    child.style.fontSize = 18;
    return child;
  });
  return sheet;
}

/** Plan one native action without mutating the caller's workbook. Returning the
 * original book means the host should only publish selection and navigation. */
export function planMapAction(book: Workbook, active: Active, command: MapActionName, args: Args, themes?: readonly Theme[]): MapActionResult {
  if (!isMapActionName(command)) throw new Error("Unsupported live map action");
  for (const key of Object.keys(args)) {
    if (!parameters[command].includes(key) && key !== "context") throw new Error("Unexpected argument for " + command + ": " + key);
  }
  const current = book.sheets.find(sheet => sheet.id === active.sheetId);
  if (!current) throw new Error("The active sheet no longer exists");
  if (command === "sheet") {
    const index = required(args.value, "Zero-based sheet index").trim();
    if (!/^\d+$/.test(index) || !Number.isSafeInteger(Number(index)) || Number(index) >= book.sheets.length) {
      throw new Error("Valid zero-based sheet index required");
    }
    const sheet = book.sheets[Number(index)];
    return {workbook:book,sheetId:sheet.id,ids:[sheet.root.id]};
  }
  if (command === "sheet-add") {
    const sheet = newLiveSheet(required(args.value ?? "Sheet " + (book.sheets.length + 1), "Sheet title"));
    return {workbook:{...book, sheets:[...book.sheets,sheet], metadata:{...book.metadata,activeSheetId:sheet.id}}, sheetId:sheet.id, ids:[sheet.root.id]};
  }

  const rows = entries(current);
  const ids = readSelection(args.topics, current, rows, active);
  const primaryID = () => {
    if (!ids.length) throw new Error("Select a topic first");
    return ids[0];
  };
  if (command === "child-map") {
    return childSheetPlan(book, current, args.value === undefined ? primaryID() : resolve(current, rows, args.value));
  }
  // Only the active sheet will be edited. Keep large resources and unrelated sheets shared.
  const sheet = structuredClone(current);
  const all = entries(sheet);
  const index = new Map(all.map(row => [row.topic.id, row]));
  const primary = () => index.get(primaryID())!;
  const keep = new Set(ids);
  const ordered = all.filter(row => keep.has(row.topic.id)).map(row => row.topic.id);
  let selection = ids;
  let changed = true;
  function reveal(row: Entry | undefined) {
    for (let parent = row?.parent; parent; parent = index.get(parent.id)?.parent ?? null) parent.collapsed = false;
  }
  switch (command) {
    case "child":
    case "sibling": {
      const anchor = index.get(ids[0] ?? sheet.root.id)!;
      const node = newTopic(args.value ?? (command === "child" ? "Subtopic" : "Topic"));
      if (command === "child" || anchor.topic === sheet.root) {
        anchor.topic.children.push(node);
        anchor.topic.collapsed = false;
      } else {
        const siblings = anchor.parent?.children ?? sheet.floating;
        siblings.splice(siblings.indexOf(anchor.topic) + 1, 0, node);
      }
      reveal(anchor);
      selection = [node.id];
      break;
    }
    case "parent": {
      const row = primary();
      if (row.topic === sheet.root) throw new Error("The central topic cannot be wrapped in a parent");
      const wrapper = newTopic("Parent Topic");
      wrapper.position = row.topic.position;
      row.topic.position = null;
      const siblings = row.parent?.children ?? sheet.floating;
      siblings.splice(siblings.indexOf(row.topic), 1, wrapper);
      wrapper.children.push(row.topic);
      reveal(row);
      selection = [wrapper.id];
      break;
    }
    case "rename": {
      const title = required(args.value, "Title");
      const topic = primary().topic;
      changed = topic.title !== title;
      topic.title = title;
      break;
    }
    case "delete": {
      if (!ids.some(id => id !== sheet.root.id)) throw new Error("Select a noncentral topic to delete");
      const removed = new Set<string>();
      for (const row of all) {
        if (row.topic !== sheet.root && (keep.has(row.topic.id) || (row.parent && removed.has(row.parent.id)))) {
          removed.add(row.topic.id);
          if (ownedSheets(book,row.topic).length) throw new Error("This branch owns a child-map sheet; deleting it would orphan that sheet");
        }
      }
      // Imported annotations may still contain unique legacy or foreign IDs.
      const aliases = new Map<string, string | null>();
      for (const {topic} of all) {
        for (const alias of [topic.foreignID, topic.extras["aexus.margin.legacyNodeID"]]) {
          if (typeof alias !== "string" || !alias || index.has(alias)) continue;
          if (!aliases.has(alias) || aliases.get(alias) === topic.id) aliases.set(alias, topic.id);
          else aliases.set(alias, null);
        }
      }
      const gone = (id:string) => removed.has(aliases.get(id) ?? id);
      removeBranches(sheet, ids);
      sheet.relationships = sheet.relationships.filter(rel => !gone(rel.source) && !gone(rel.target));
      for (const group of [...sheet.boundaries,...sheet.summaries]) group.topics = group.topics.filter(id => !gone(id));
      sheet.boundaries = sheet.boundaries.filter(group => group.topics.length||!!fixedBoundaryRect(group));
      sheet.summaries = sheet.summaries.filter(group => group.topics.length);
      selection = [sheet.root.id];
      break;
    }
    case "callout": {
      const topic = primary().topic;
      const text = args.value ?? "Callout";
      changed = topic.callout !== text;
      topic.callout = text;
      break;
    }
    case "relationship": {
      let source: string, target: string;
      const explicit = args.source !== undefined || args.target !== undefined;
      if (explicit) {
        source = resolve(sheet, all, required(args.source, "Relationship source"));
        target = resolve(sheet, all, required(args.target, "Relationship target"));
      } else {
        if (args.title !== undefined) throw new Error("A relationship title requires explicit source and target");
        if (!ordered.length) throw new Error("Select one noncentral topic or two topics for a relationship");
        [source,target] = ordered.length > 1 ? [ordered[0],ordered[1]] : [sheet.root.id,ordered[0]];
      }
      if (source === target) throw new Error("Relationship endpoints must be different topics");
      if (!explicit && sheet.relationships.some(r => (r.source === source && r.target === target) || (r.source === target && r.target === source))) {
        throw new Error("The selected topics already have a relationship");
      }
      sheet.relationships.push({id:crypto.randomUUID(),source,target,title:args.title ?? ""});
      break;
    }
    case "boundary":
    case "summary": {
      if (!ordered.length) throw new Error("Select at least one topic for " + command);
      const entry = {id:crypto.randomUUID(),topics:ordered,title:command === "summary" ? "Summary" : ""};
      if (command === "summary") sheet.summaries.push(entry);
      else sheet.boundaries.push(entry);
      break;
    }
    case "map-skeleton":
    case "branch-skeleton":
    case "skeleton": {
      const value = required(args.value, "Skeleton");
      const inherit = command === "branch-skeleton" && value === "inherit";
      if (!inherit && !Object.hasOwn(skeletons,value)) throw new Error("Unknown skeleton");
      const skeleton = value as SkeletonKey;
      if (command === "map-skeleton" || (command === "skeleton" && (!ids.length || keep.has(sheet.root.id)))) {
        changed = sheet.skeleton !== skeleton || sheet.root.skeleton != null;
        sheet.skeleton = skeleton;
        sheet.root.skeleton = null;
      } else {
        const branches = ordered.filter(id => id !== sheet.root.id);
        if (!branches.length) throw new Error("Select at least one noncentral branch");
        const next = inherit ? null : skeleton;
        changed = branches.some(id => (index.get(id)!.topic.skeleton ?? null) !== next);
        for (const id of branches) index.get(id)!.topic.skeleton = next;
      }
      break;
    }
    case "theme": {
      const name = required(args.value, "Theme").trim().toLowerCase();
      if (!themes?.length) throw new Error("The native theme catalog has not loaded");
      const theme = themes.find(item => [item.id,item.nameZh,item.nameEn].some(s => s.trim().toLowerCase() === name));
      if (!theme) throw new Error("Unknown theme");
      changed = sheet.theme !== theme.id || sheet.options.background != null;
      sheet.theme = theme.id;
      sheet.options.background = null;
      break;
    }
    case "merge-sources": {
      if (!canMergeSources(sheet, ids)) throw new Error("Select at least two cards with distinct sources");
      if (ids.slice(1).some(id => ownedSheets(book,index.get(id)!.topic).length)) {
        throw new Error("A selected source owns a child-map sheet; merging it would orphan that sheet");
      }
      const merged = mergeSources(sheet, ids);
      if (!merged) throw new Error("The selected source cards could not be merged");
      selection = [merged];
      break;
    }
  }
  const workbook = changed ? {...book,sheets:book.sheets.map(original => original === current ? sheet : original)} : book;
  return {workbook,sheetId:sheet.id,ids:selection};
}
