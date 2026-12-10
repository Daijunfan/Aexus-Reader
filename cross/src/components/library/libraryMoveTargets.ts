import type { CategoryFolder } from "../../types/aexus";

export interface FolderChoice { folder: CategoryFolder; depth: number; path: string }
const folderOrder = new Intl.Collator(undefined, { numeric: true, sensitivity: "base" });

export function moveFolderChoices(folders: readonly CategoryFolder[], movingIDs: ReadonlySet<string>): FolderChoice[] {
  const children = new Map<string | null, CategoryFolder[]>();
  for (const folder of folders) {
    const parent = folder.parentID ?? null;
    const siblings = children.get(parent);
    if (siblings) siblings.push(folder); else children.set(parent, [folder]);
  }
  for (const siblings of children.values()) siblings.sort((a, b) =>
    a.sortOrder - b.sortOrder || folderOrder.compare(a.name, b.name) || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
  const excluded = new Set<string>();
  const descendants = [...movingIDs];
  while (descendants.length) {
    const id = descendants.pop()!;
    if (excluded.has(id)) continue;
    excluded.add(id);
    descendants.push(...(children.get(id) ?? []).map(folder => folder.id));
  }
  const choices: FolderChoice[] = [];
  const visited = new Set<string>();
  const pending = [...(children.get(null) ?? [])].reverse().map(folder => ({ folder, depth: 0, path: folder.name }));
  while (pending.length) {
    const choice = pending.pop()!;
    if (excluded.has(choice.folder.id) || visited.has(choice.folder.id)) continue;
    visited.add(choice.folder.id);
    choices.push(choice);
    for (const folder of [...(children.get(choice.folder.id) ?? [])].reverse()) {
      pending.push({ folder, depth: choice.depth + 1, path: choice.path + " / " + folder.name });
    }
  }
  return choices;
}

const searchText = (text: string) => text.normalize("NFD").replace(/\p{M}/gu, "").toLocaleLowerCase();
export const matchesFolderSearch = (text: string, query: string) => searchText(text).includes(searchText(query));

export function filterFolderChoices(choices: readonly FolderChoice[], query: string): readonly FolderChoice[] {
  if (!query) return choices;
  const matched = new Set(choices.filter(choice => matchesFolderSearch(choice.path, query)).map(choice => choice.folder.id));
  for (let index = choices.length - 1; index >= 0; index--) {
    const choice = choices[index];
    if (matched.has(choice.folder.id) && choice.folder.parentID) matched.add(choice.folder.parentID);
  }
  return choices.filter(choice => matched.has(choice.folder.id));
}
