export interface LibrarySelection {
  ids: string[];
  anchorID: string | null;
}

type SelectionChange = "toggle" | "range" | "additiveRange";

export function replaceLibrarySelection(ids: readonly string[]): LibrarySelection {
  return { ids: [...new Set(ids)], anchorID: ids[0] ?? null };
}

/** Matches the native LibrarySelectionRange and document/study selection handlers. */
export function updateLibrarySelection(
  orderedIDs: readonly string[],
  selection: LibrarySelection,
  targetID: string,
  change: SelectionChange,
): LibrarySelection {
  const visibleIDs = new Set(orderedIDs);
  if (!visibleIDs.has(targetID)) return selection;
  const selected = new Set(selection.ids.filter(id => visibleIDs.has(id)));
  let anchorID = selection.anchorID;

  if (change === "toggle") {
    if (!selected.delete(targetID)) {
      selected.add(targetID);
      anchorID = targetID;
    }
  } else {
    // A removed or filtered-out anchor must not extend the next range.
    const rangeAnchor = anchorID !== null && selected.has(anchorID)
      ? anchorID
      : orderedIDs.find(id => selected.has(id)) ?? targetID;
    const targetIndex = orderedIDs.indexOf(targetID);
    const anchorIndex = orderedIDs.indexOf(rangeAnchor);
    const range = orderedIDs.slice(Math.min(anchorIndex, targetIndex), Math.max(anchorIndex, targetIndex) + 1);
    if (change === "range") selected.clear();
    for (const id of range) selected.add(id);
    anchorID = rangeAnchor;
  }

  if (anchorID === null || !selected.has(anchorID)) {
    anchorID = orderedIDs.find(id => selected.has(id)) ?? null;
  }
  return { ids: [...selected], anchorID };
}
