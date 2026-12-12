import { useLayoutEffect, useMemo, useRef } from "react";
import type { Sheet } from "../../types/aexus";
import { projectFilteredSheet } from "./GraphFilteredSheet";
import { useMapFilter } from "./MapFilter";
import { entries } from "./workbookEditing";
import { matchingTopics } from "./StudyExcerptNavigation";

/** A complete, same-study catalog snapshot owned by the Study excerpt picker. */
export interface StudyExcerptFilterState {
  readonly studySetID: string;
  readonly active: boolean;
  readonly matchingExcerptIDs: readonly string[];
  readonly virtualGroupByExcerptID: Readonly<Record<string, string>>;
  readonly disable: () => void;
}

function sameMembers(a: ReadonlySet<string> | null, b: ReadonlySet<string> | null) {
  if (a === b) return true;
  if (!a || !b || a.size !== b.size) return false;
  for (const id of a) if (!b.has(id)) return false;
  return true;
}

interface Display {
  sheet: Sheet | undefined;
  raw: ReadonlySet<string> | null;
  retained: ReadonlySet<string> | null;
}

interface FilterOwner {
  sheet: Sheet | undefined;
  studyID: string | undefined;
  picker: StudyExcerptFilterState | undefined;
  panelOpen: boolean;
  ownsRoute(): boolean;
  editingTopic(): {sheetID: string; topicID: string} | null;
  selection(): {sheetId: string; ids: string[]};
  select(ids: string[], sheet: Sheet): void;
}

/** The modern host and the independent filter panel never combine criteria. */
export function useStudyExcerptFilter(owner: FilterOwner) {
  const {sheet, studyID, panelOpen, picker} = owner;
  const host = studyID && picker?.studySetID === studyID && picker.active ? picker : null;
  const mapFilter = useMapFilter(sheet, studyID, panelOpen, host?.disable);
  const accepted = useRef<Display | null>(null);
  const ids = host?.matchingExcerptIDs, groups = host?.virtualGroupByExcerptID;
  const candidate = useMemo(() => sheet && ids && groups ? matchingTopics(sheet, ids, groups) : null,
    [sheet, ids, groups]);
  const last = accepted.current;
  const raw = last && last.sheet?.id === sheet?.id && sameMembers(last.raw, candidate) ? last.raw : candidate;
  const filter = raw ?? mapFilter.ids;
  const display = useMemo<Display>(() => {
    if (!sheet || !filter) return {sheet, raw, retained:null};
    const projected = projectFilteredSheet(sheet, filter);
    // Surface applies another strict filter. Pass ancestors and the root, even with zero raw hits.
    const retained = raw ? new Set(entries(projected).map(row => row.topic.id)) : filter;
    return {sheet:projected, raw, retained};
  }, [sheet, raw, filter]);

  // Keep the live textarea mounted until the picker has actually disabled its filter.
  const editing = host ? owner.editingTopic() : null;
  const blocked = !!editing && editing.sheetID === sheet?.id && !display.retained?.has(editing.topicID);
  const shown = blocked && last && last.sheet?.id === sheet?.id ? last : display;
  // Delayed reload and reveal callbacks must consult the last committed picker, not their old render.
  const latest = useRef({host, sheet, display});
  useLayoutEffect(() => {
    latest.current = {host, sheet, display};
    if (!owner.ownsRoute()) return;
    if (host && mapFilter.active) mapFilter.disable();
    if (blocked) { host?.disable(); return; }
    const previous = accepted.current;
    accepted.current = display;
    if (!sheet || !filter || (previous?.sheet?.id === sheet.id && (previous.raw ?? previous.retained) === filter)) return;
    const current = owner.selection();
    if (current.sheetId !== sheet.id) return;
    const selected = current.ids.filter(id => filter.has(id));
    if (!selected.length && current.ids.length) selected.push(sheet.root.id);
    if (selected.length !== current.ids.length || selected.some((id, i) => id !== current.ids[i])) {
      owner.select(selected, sheet);
    }
  });

  function disableForTarget(id: string, target: Sheet, intent: "reveal" | "edit") {
    const {host, sheet, display} = latest.current;
    if (!host || host.studySetID !== studyID || !owner.ownsRoute()) return false;
    const matches = target === sheet && display.raw ? display.raw :
      matchingTopics(target, host.matchingExcerptIDs, host.virtualGroupByExcerptID);
    if (matches.has(id)) return true;
    if (intent === "edit") {
      if (target === sheet ? display.retained?.has(id) :
        entries(projectFilteredSheet(target, matches)).some(row => row.topic.id === id)) return true;
    }
    host.disable();
    return false;
  }
  return {mapFilter, host, display:shown, disableForTarget};
}
