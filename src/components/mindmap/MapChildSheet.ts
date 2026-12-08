import type { Sheet, Topic, Workbook } from "../../types/aexus";
import { entries, newSheet, newTopic } from "./workbookEditing";

const childMapID = "aexus.margin.childMapID";
const legacyID = "aexus.margin.legacyNodeID";
const detailsKey = "aexus.margin.nodeDetails";

export function childMapOwnerKey(topic: Topic): string {
  const legacy = topic.extras[legacyID];
  return typeof legacy === "string" && legacy ? legacy : topic.id;
}

function updateDetails(topic: Topic, property: string, value: unknown) {
  const details = topic.extras[detailsKey];
  // New standalone topics have no legacy DB row. Do not synthesize partial
  // MindMapNode records that native exporters would try to decode as complete rows.
  if (details && typeof details === "object" && !Array.isArray(details)) {
    topic.extras[detailsKey] = {...details, [property]:value};
  }
}

export function ownedSheets(book: Workbook, topic: Topic): Sheet[] {
  const keys = [topic.id, childMapOwnerKey(topic)];
  return book.sheets.filter(sheet => keys.some(key => key === sheet.extras[childMapID]));
}

export function childSheetPlan(book: Workbook, current: Sheet, ownerID: string) {
  const parent = structuredClone(current);
  const rows = entries(parent);
  const owner = rows.find(row => row.topic.id === ownerID)?.topic;
  if (!owner) throw new Error("Child-map owner no longer exists");
  const existing = ownedSheets(book, owner);
  if (existing.length > 1) throw new Error("More than one child map claims this owner");
  if (existing.length) return {workbook:book, sheetId:existing[0].id, ids:[existing[0].root.id]};

  const key = childMapOwnerKey(owner);
  const child = newSheet(owner.title);
  child.theme = parent.theme;
  child.skeleton = owner.skeleton ?? parent.skeleton;
  child.options = structuredClone(parent.options);
  child.globalFont = parent.globalFont;
  child.numberingStyle = parent.numberingStyle;
  child.allowOverlap = parent.allowOverlap;
  child.showLegend = parent.showLegend;
  child.taperedDefault = parent.taperedDefault;
  child.extras[childMapID] = key;
  // Migration uses a separate synthetic root for the child scope. The original
  // owner keeps its identity, source and styles in the parent sheet.
  child.root = newTopic(owner.title);
  child.root.style = structuredClone(owner.style);
  child.root.link = "xmind:#" + owner.id;
  child.root.children = owner.children;

  const moved = new Set(entries(child).map(row => row.topic.id));
  moved.delete(child.root.id);
  const aliases = new Map<string, string | null>();
  const actual = new Set(rows.map(row => row.topic.id));
  for (const {topic} of rows) {
    for (const alias of [topic.foreignID, topic.extras[legacyID]]) {
      if (typeof alias !== "string" || !alias || actual.has(alias)) continue;
      if (!aliases.has(alias) || aliases.get(alias) === topic.id) aliases.set(alias, topic.id);
      else aliases.set(alias, null);
    }
  }
  function resolve(reference: string) {
    if (actual.has(reference)) return reference;
    const id = aliases.get(reference);
    if (!id) throw new Error("Cannot move an annotation with a missing or ambiguous endpoint");
    return id;
  }
  function projected(references: string[]): string[] | null {
    const ids = references.map(resolve);
    if (!ids.some(id => moved.has(id))) return null;
    if (ids.some(id => id !== ownerID && !moved.has(id))) {
      throw new Error("This branch has an annotation connecting it to another branch. Move or remove that annotation before converting the branch to a child map");
    }
    return ids.map(id => id === ownerID ? child.root.id : id);
  }
  parent.relationships = parent.relationships.filter(link => {
    const ids = projected([link.source, link.target]);
    if (!ids) return true;
    child.relationships.push({...link, source:ids[0], target:ids[1]});
    return false;
  });
  parent.boundaries = parent.boundaries.filter(group => {
    const topics = projected(group.topics);
    if (!topics) return true;
    child.boundaries.push({...group, topics});
    return false;
  });
  parent.summaries = parent.summaries.filter(group => {
    const topics = projected(group.topics);
    if (!topics) return true;
    child.summaries.push({...group, topics});
    return false;
  });
  for (const {topic} of entries(child)) {
    if (topic !== child.root) updateDetails(topic, "childMindMapOwnerID", key);
  }
  updateDetails(owner, "hasChildMindMap", true);
  owner.children = [];
  const sheets = book.sheets.map(sheet => sheet === current ? parent : sheet);
  sheets.push(child);
  return {workbook:{...book,sheets,metadata:{...book.metadata,activeSheetId:child.id}}, sheetId:child.id, ids:[child.root.id]};
}
