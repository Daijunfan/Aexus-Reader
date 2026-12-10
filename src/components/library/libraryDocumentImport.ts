import { open } from "@tauri-apps/plugin-dialog";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument } from "../../types/aexus";
import { invalidateDocumentCovers } from "./ShelfItem";
import { moveLibraryEntry, requireLibraryOwner } from "./libraryEntryMetadata";

export const libraryPackageExtensions = ["xmind", "opkg", "marginpkg", "marginnotes", "json", "opml", "xml"];
export const libraryDocumentExtensions = ["pdf", "epub", "md", "markdown", "txt", "html", "htm", "rtf", "csv", "docx", "doc", "pptx", "ppt", "xlsx", "xls", "png", "jpg", "jpeg", "webp", "gif", "bmp", "tif", "tiff", "heic", "mp4", "mov", "m4v", "mp3", "m4a", "wav", "ogg", "webm"];

const foldSearch = (value: string) => value.normalize("NFD").replace(/\p{M}/gu, "").toLocaleLowerCase();
const fileName = (path: string) => path.replace(/[\\/]+$/, "").split(/[\\/]/).pop() ?? path;

export function filterLibraryDocuments(documents: readonly AexusDocument[], query: string): readonly AexusDocument[] {
  const needle = foldSearch(query.trim());
  return needle ? documents.filter(document => [document.title, fileName(document.filePath), ...document.tags]
    .some(value => foldSearch(value).includes(needle))) : documents;
}

export interface LibraryDialogImportResult {
  documents: AexusDocument[];
  importedCount: number;
  warnings: string[];
}

export interface LibraryDialogImportReceipt {
  documentIDs: readonly string[];
  importedCount: number;
  warnings: readonly string[];
}

interface LibraryDialogImportOwner {
  ownerDB: string;
  isCurrent: () => boolean;
  t: (zh: string, en: string) => string;
}

export class LibraryDialogImportRefreshError extends Error {
  readonly receipt: LibraryDialogImportReceipt;
  constructor(receipt: LibraryDialogImportReceipt, message: string) {
    super(message);
    this.name = "LibraryDialogImportRefreshError";
    this.receipt = receipt;
  }
}

/** Retry only the read after committed imports; draft links use the refreshed active records. */
export async function refreshLibraryDialogImport(
  receipt: LibraryDialogImportReceipt, { ownerDB, isCurrent, t }: LibraryDialogImportOwner
): Promise<LibraryDialogImportResult | null> {
  if (useAexusStore.getState().dbPath !== ownerDB) return null;
  try {
    await useAexusStore.getState().refreshLibrary();
  } catch (failure) {
    if (!isCurrent() || useAexusStore.getState().dbPath !== ownerDB) return null;
    const detail = failure instanceof Error ? failure.message : String(failure);
    throw new LibraryDialogImportRefreshError(receipt, [
      t("已导入 " + receipt.importedCount + " 项，但书库刷新失败。请重试刷新；已完成的导入不会重复执行。",
        receipt.importedCount + " items were imported, but the library could not refresh. Retry refresh to keep the completed imports without importing them again."),
      ...receipt.warnings, detail
    ].join("\n"));
  }
  if (!isCurrent() || useAexusStore.getState().dbPath !== ownerDB) return null;
  const ids = new Set(receipt.documentIDs);
  return {
    documents: useAexusStore.getState().documents.filter(document => ids.has(document.id) && !document.isTrashed),
    importedCount: receipt.importedCount, warnings: [...receipt.warnings]
  };
}

/** Import real records without changing the route or committing draft associations. */
export async function importLibraryDialogDocuments({ folderID, ownerDB, isCurrent, t }: LibraryDialogImportOwner & {
  folderID: string | null;
}): Promise<LibraryDialogImportResult | null> {
  requireLibraryOwner(ownerDB);
  const initial = useAexusStore.getState();
  const category = initial.route.kind === "library" && initial.route.section !== "trash" ? initial.activeTag : null;
  const picked = await open({
    title: t("导入文档、电子书或学习集项目包", "Import documents, ebooks, or study packages"),
    multiple: true,
    filters: [{ name: t("支持的文件", "Supported files"), extensions: [...libraryDocumentExtensions, ...libraryPackageExtensions] }]
  });
  if (!picked || !isCurrent()) return null;
  requireLibraryOwner(ownerDB);
  const paths = Array.isArray(picked) ? picked : [picked];
  const documentIDs = new Set<string>();
  const covers = new Set<string>();
  const warnings: string[] = [];
  let importedCount = 0;
  for (const path of paths) {
    if (!isCurrent()) break;
    requireLibraryOwner(ownerDB);
    const name = fileName(path), extension = name.split(".").pop()?.toLowerCase() ?? "";
    try {
      const imported = libraryPackageExtensions.includes(extension) || !libraryDocumentExtensions.includes(extension)
        ? await api.importNotebookFile(path)
        : { kind: "document" as const, value: await api.importDocument(path, folderID) };
      importedCount++;
      if (imported.kind === "document") { documentIDs.add(imported.value.id); covers.add(imported.value.id); }
      else for (const id of imported.value.documentIDs) covers.add(id);
      if (!isCurrent()) break;
      requireLibraryOwner(ownerDB);
      if (folderID !== null && imported.value.folderID !== folderID) {
        await moveLibraryEntry({ kind: imported.kind, id: imported.value.id }, folderID, ownerDB);
      }
      if (!isCurrent()) break;
      requireLibraryOwner(ownerDB);
      if (category) await api.applyLibraryCategoryAssignments(imported.kind, [imported.value.id], { [category]: true });
    } catch (failure) {
      if (useAexusStore.getState().dbPath !== ownerDB) break;
      warnings.push(name + " · " + (failure instanceof Error ? failure.message : String(failure)));
    }
  }
  if (useAexusStore.getState().dbPath !== ownerDB) return null;
  if (importedCount) {
    invalidateDocumentCovers(covers);
    return refreshLibraryDialogImport({ documentIDs: [...documentIDs], importedCount, warnings }, { ownerDB, isCurrent, t });
  }
  return isCurrent() ? { documents: [], importedCount, warnings } : null;
}
