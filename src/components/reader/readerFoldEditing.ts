import { api } from "../../api/tauri";
import { FoldEditError } from "../../api/documentFolds";
import type { AexusDocument, PdfReadingFold } from "../../types/aexus";
import type { FoldSnapshot } from "../../types/documentFolds";

export interface ReaderFoldEditSession extends FoldSnapshot { readonly previous?: PdfReadingFold }
export type ReaderFoldChange = { kind: "save"; fold: PdfReadingFold; previous?: PdfReadingFold }
  | { kind: "remove"; previous: PdfReadingFold };

function sameSource(left: AexusDocument, right: AexusDocument): boolean {
  return !right.isTrashed && right.format === "pdf" && left.id === right.id && left.format === right.format
    && left.filePath === right.filePath && left.fileSize === right.fileSize && left.pageCount === right.pageCount
    && JSON.stringify(left.virtualPDF ?? null) === JSON.stringify(right.virtualPDF ?? null);
}
function sameFold(left: PdfReadingFold, right: PdfReadingFold): boolean {
  return left.id === right.id && left.title === right.title && left.collapsed === right.collapsed
    && (left.chapterID ?? null) === (right.chapterID ?? null) && left.bands.length === right.bands.length
    && left.bands.every((band, index) => {
      const other = right.bands[index];
      return band.pageIndex === other.pageIndex && band.from === other.from && band.to === other.to;
    });
}
const stale = (message: string) => new FoldEditError("conflict", message);
function requireCurrent(isCurrent: () => boolean) {
  if (!isCurrent()) throw new DOMException("Reader source changed", "AbortError");
}

/** Capture before opening an editor or applying an immediate action, never to rebase an old draft. */
export async function captureReaderFoldEdit(document: AexusDocument, foldID: string, previous: PdfReadingFold | undefined,
  isCurrent: () => boolean): Promise<ReaderFoldEditSession> {
  requireCurrent(isCurrent);
  const snapshot = await api.getFoldEditSnapshot(document.id, foldID);
  requireCurrent(isCurrent);
  if (snapshot.expected.documentID !== document.id || snapshot.expected.foldID !== foldID || !sameSource(document, snapshot.document))
    throw stale("The PDF source changed. Reload it before adjusting folds.");
  const found = snapshot.document.pdfReadingFolds?.find(fold => fold.id === foldID);
  if (previous) {
    if (snapshot.expected.previousFold === null || !found || !sameFold(previous, found))
      throw stale("This fold changed or was removed. Reopen its current range before editing.");
  } else if (snapshot.expected.previousFold !== null || found) {
    throw stale("This fold identity already exists. Open its saved range before editing.");
  }
  // These three guard strings remain opaque; the document and previous fold share this one capture.
  return { ...snapshot, previous: found };
}

/** Persist exactly one captured intent. The core owns validation, patching and the atomic guard. */
export async function applyReaderFoldEdit(session: ReaderFoldEditSession, fold: PdfReadingFold | null,
  isCurrent: () => boolean): Promise<AexusDocument> {
  requireCurrent(isCurrent);
  if (fold) {
    if (fold.id !== session.expected.foldID || session.previous
      && (fold.chapterID ?? null) !== (session.previous.chapterID ?? null))
      throw stale("A fold edit must retain its captured fold and chapter identity.");
    return api.upsertDocumentFold(session.expected, fold);
  }
  if (!session.previous || session.expected.previousFold === null)
    throw stale("The fold to remove was not present in its captured source.");
  return api.removeDocumentFold(session.expected);
}

/** Immediate actions capture once and immediately consume that same baseline. */
export async function changeReaderFolds(document: AexusDocument, change: ReaderFoldChange,
  isCurrent: () => boolean): Promise<AexusDocument> {
  const id = change.kind === "save" ? change.fold.id : change.previous.id;
  const session = await captureReaderFoldEdit(document, id, change.previous, isCurrent);
  return applyReaderFoldEdit(session, change.kind === "save" ? change.fold : null, isCurrent);
}
