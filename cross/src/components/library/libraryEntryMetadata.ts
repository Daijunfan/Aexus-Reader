import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument, CategoryFolder, StudySet } from "../../types/aexus";
import { editDocument } from "../reader/readerPersistence";
import { updateStudy } from "../study/StudyControls";
import type { Entry } from "./LibrarySheet";

export interface LibraryModels {
  documents: readonly AexusDocument[];
  studySets: readonly StudySet[];
  folders: readonly CategoryFolder[];
}
export interface LibraryEntryMetadata { name: string; folderID: string | null }

export function libraryEntryMetadata(entry: Entry, models: LibraryModels): LibraryEntryMetadata | null {
  if (entry.kind === "folder") {
    const folder = models.folders.find(item => item.id === entry.id);
    return folder ? { name: folder.name, folderID: folder.parentID ?? null } : null;
  }
  const item = (entry.kind === "document" ? models.documents : models.studySets)
    .find(item => item.id === entry.id && !item.isTrashed);
  return item ? { name: item.title, folderID: item.folderID ?? null } : null;
}

export async function readLibraryModels(): Promise<LibraryModels> {
  const [documents, studySets, folders] = await Promise.all([
    api.listDocuments(), api.listStudySets(), api.listFolders()
  ]);
  return { documents, studySets, folders };
}

export async function readLibraryEntry(entry: Entry): Promise<LibraryEntryMetadata | null> {
  const models: LibraryModels = { documents: [], studySets: [], folders: [] };
  if (entry.kind === "folder") models.folders = await api.listFolders();
  else if (entry.kind === "document") models.documents = await api.listDocuments();
  else models.studySets = await api.listStudySets();
  return libraryEntryMetadata(entry, models);
}

export function requireLibraryOwner(dbPath: string): void {
  if (useAexusStore.getState().dbPath !== dbPath) throw new Error("The library changed while this operation was pending");
}

// Check ownership again at the queue head, after any older progress or layout write.
export async function renameLibraryEntry(entry: Entry, name: string, dbPath: string): Promise<void> {
  requireLibraryOwner(dbPath);
  if (entry.kind === "folder") await api.renameFolder(entry.id, name);
  else if (entry.kind === "document") await editDocument(entry.id, latest => {
    requireLibraryOwner(dbPath); return { ...latest, title: name };
  });
  else await updateStudy(entry.id, () => { requireLibraryOwner(dbPath); return { title: name }; });
}

export async function moveLibraryEntry(entry: Entry, folderID: string | null, dbPath: string): Promise<void> {
  requireLibraryOwner(dbPath);
  if (entry.kind === "folder") await api.moveFolder(entry.id, folderID);
  else if (entry.kind === "document") await editDocument(entry.id, latest => {
    requireLibraryOwner(dbPath); return { ...latest, folderID };
  });
  else await updateStudy(entry.id, () => { requireLibraryOwner(dbPath); return { folderID }; });
}
