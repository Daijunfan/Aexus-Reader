import { useMemo } from "react";
import type { Sheet } from "../../types/aexus";
import { layoutResourcesForSheet, topicIndex } from "./MapLayoutResources";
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
  // Dwell only unfolds the preview. Filtered trees already expose their retained
  // paths and must keep the full workbook topology for cycle and reorder checks.
  const {layoutSheet, indexedTopics} = useMemo(() => {
    if (!sheet || !springExpanded || displaySheet !== sheet) {
      return {layoutSheet: displaySheet, indexedTopics: sheet && topicIndex(sheet)};
    }
    const layoutSheet = structuredClone(sheet);
    const indexedTopics = topicIndex(layoutSheet);
    for (const id of springExpanded) {
      const topic = indexedTopics.get(id);
      if (topic) topic.collapsed = false;
    }
    return {layoutSheet, indexedTopics};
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
  // WorkspaceProjections.swift counts whitespace-delimited title and note tokens.
  const wordCount = useMemo(() => rows.reduce((sum, { topic }) =>
    sum + (topic.title.trim().match(/\S+/gu)?.length ?? 0)
      + (topic.notes.match(/\S+/gu)?.length ?? 0), 0), [rows]);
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
  return { rows, byId, layoutSheet, indexedTopics, layoutResources, selected, selectedTopics, matches, wordCount, visibleIds };
}
