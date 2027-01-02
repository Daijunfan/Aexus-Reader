import { useMemo } from "react";
import type { Sheet } from "../../types/aexus";
import { layoutResourcesForSheet, topicIndex } from "./MapLayoutResources";
import { countMindMapWords } from "./mindMapWordCount";
import { entries } from "./workbookEditing";

interface ProjectionInput {
  sheet: Sheet | undefined;
  layoutSheet?: Sheet;
  springExpanded: ReadonlySet<string> | null;
  resources?: Record<string, string>;
  selectedIds: readonly string[];
  search: boolean;
  query: string;
  focusBranch: string | null;
  filterIds: ReadonlySet<string> | null;
}

/** Read-only projections share one published sheet and keep the editor's mutation history separate. */
export function useMapWorkspaceProjection({
  sheet, layoutSheet: displaySheet = sheet, springExpanded, resources, selectedIds, search, query, focusBranch, filterIds,
}: ProjectionInput) {
  const rows = useMemo(() => sheet ? entries(sheet) : [], [sheet]);
  const byId = useMemo(() => new Map(rows.map(row => [row.topic.id, row])), [rows]);
  // Dwell unfolds the active preview, including filtered excerpt sheets, while keeping
  // the full workbook topology untouched for cycle and reorder checks.
  const {layoutSheet, indexedTopics} = useMemo(() => {
    if (!sheet) return {layoutSheet: displaySheet, indexedTopics: undefined};
    if (!springExpanded?.size) {
      return {layoutSheet: displaySheet, indexedTopics: topicIndex(sheet)};
    }
    const baseSheet = displaySheet ?? sheet;
    const layoutSheet = structuredClone(baseSheet);
    const clonedTopics = topicIndex(layoutSheet);
    for (const id of springExpanded) {
      const topic = clonedTopics.get(id);
      if (topic) topic.collapsed = false;
    }
    return {
      layoutSheet,
      indexedTopics: displaySheet === sheet ? clonedTopics : topicIndex(sheet),
    };
  }, [sheet, displaySheet, springExpanded]);
  const layoutIndex = displaySheet === sheet ? indexedTopics : undefined;
  const layoutResources = useMemo(
    () => layoutSheet ? layoutResourcesForSheet(layoutSheet, resources, layoutIndex) : undefined,
    [layoutSheet, resources, layoutIndex],
  );
  const selected = byId.get(selectedIds[0])?.topic ?? null;
  const selectedTopics = useMemo(
    () => selectedIds.flatMap(id => {
      const row = byId.get(id);
      return row ? [row.topic] : [];
    }),
    [selectedIds, byId],
  );
  const matches = useMemo(() => {
    if (!search) return [];
    const term = query.trim().toLocaleLowerCase();
    return term ? rows.filter(({ topic }) =>
      [topic.title, topic.notes, ...topic.labels].join(" ").toLocaleLowerCase().includes(term),
    ) : rows;
  }, [rows, search, query]);
  const wordCount = useMemo(() => rows.reduce((sum, { topic }) =>
    sum + countMindMapWords(topic.title) + countMindMapWords(topic.notes), 0), [rows]);
  const visibleIds = useMemo(() => {
    if (!focusBranch) return filterIds;
    const branch = new Set<string>();
    for (const { topic, parent } of rows) {
      if (topic.id === focusBranch || (parent && branch.has(parent.id))) branch.add(topic.id);
    }
    if (!branch.size) return filterIds;
    if (filterIds) for (const id of branch) if (!filterIds.has(id)) branch.delete(id);
    return branch;
  }, [rows, focusBranch, filterIds]);
  const visibleWordCount = useMemo(() => {
    if (!focusBranch || !visibleIds) return wordCount;
    return rows.reduce((sum, { topic }) => visibleIds.has(topic.id) ? sum + countMindMapWords(topic.title) + countMindMapWords(topic.notes) : sum, 0);
  }, [focusBranch, visibleIds, rows, wordCount]);
  return { rows, byId, layoutSheet, indexedTopics, layoutResources, selected, selectedTopics, matches, wordCount, visibleWordCount, visibleIds };
}
