import { useEffect, useImperativeHandle, useMemo, useRef, type Dispatch, type ForwardedRef, type RefObject, type SetStateAction } from "react";
import type { AexusDocument, Excerpt, PageAnnotation, PdfExtendedNote, TocItem } from "../../types/aexus";
import type { InlineNoteEditorProps, PaperNote } from "./NotePaper";
import type { ExcerptDraft } from "./ReaderPage";
import type { ReaderSelectionToken } from "./readerSelection";
import { resolveMarkdownHeadingDestination, type MarkdownHeadingJumpTarget } from "./readerToc";

export interface DocumentReaderPaneHandle {
  jumpToHeading: (target: MarkdownHeadingJumpTarget | TocItem | string) => boolean;
}

export interface ReaderJumpHeadingDetail extends MarkdownHeadingJumpTarget {
  docId?: string;
}

export function useMarkdownHeadingJumpBridge({
  docId,
  format,
  items,
  port,
  jumpToHeading,
  handleRef,
}: {
  docId: string;
  format: AexusDocument["format"];
  items: TocItem[];
  port: RefObject<HTMLDivElement | null>;
  jumpToHeading: (destination: TocItem | string) => boolean;
  handleRef?: ForwardedRef<DocumentReaderPaneHandle>;
}) {
  const latest = useRef({ docId, format, items, port, jumpToHeading });
  latest.current = { docId, format, items, port, jumpToHeading };

  const dispatchTarget = (target: MarkdownHeadingJumpTarget | TocItem | string): boolean => {
    const state = latest.current;
    if (state.format !== "markdown" || !state.port.current?.offsetWidth) return false;
    if (typeof target === "string" || ("id" in target && "title" in target && "pageIndex" in target)) {
      return state.jumpToHeading(target);
    }
    const resolved = resolveMarkdownHeadingDestination(state.items, target, state.port.current);
    if (!resolved) return false;
    return state.jumpToHeading(resolved);
  };

  useImperativeHandle(handleRef, () => ({ jumpToHeading: dispatchTarget }), []);

  useEffect(() => {
    const onJumpHeading = (event: Event) => {
      const detail = (event as CustomEvent<ReaderJumpHeadingDetail | undefined>).detail;
      if (!detail) return;
      if (detail.docId && detail.docId !== latest.current.docId) return;
      if (dispatchTarget(detail)) event.preventDefault();
    };
    window.addEventListener("aexus:reader-jump-heading", onJumpHeading);
    return () => window.removeEventListener("aexus:reader-jump-heading", onJumpHeading);
  }, []);
}

export interface SheetCallbackHandlers {
  page: number;
  onEditNote: (note: PdfExtendedNote) => void;
  onDeleteNote: (note: PdfExtendedNote) => void;
  onDeleteExcerpt: (excerpt: Excerpt) => void;
  onOpenCard: (excerpt: Excerpt) => void;
  onPaperWidth: (width: number) => void;
  onPick: (excerpt: Excerpt) => void;
  onDraft: (draft: ExcerptDraft, token: ReaderSelectionToken) => boolean | void;
  onTextbox: (value: PageAnnotation) => void;
  onInk: (value: PageAnnotation) => void;
  onErase: (id: string) => void;
  onEraseBatch: (ids: string[]) => void;
  onNote: (page: number, anchorY: number, anchorX: number, mode?: "embedded" | "margin") => void;
  onNavigatePage: (pageIndex: number) => void;
  onExpand: (foldId: string) => void;
  onArticleNavigate: (to: number, id?: string) => void;
}

export function useStableSheetCallbacks(handlers: SheetCallbackHandlers) {
  const ref = useRef(handlers);
  ref.current = handlers;
  return useMemo(() => ({
    onEditNote: (note: PdfExtendedNote) => ref.current.onEditNote(note),
    onDeleteNote: (note: PdfExtendedNote) => ref.current.onDeleteNote(note),
    onDeleteExcerpt: (excerpt: Excerpt) => ref.current.onDeleteExcerpt(excerpt),
    onOpenCard: (excerpt: Excerpt) => ref.current.onOpenCard(excerpt),
    onRatio: (_ratio: number, widthPt: number, _heightPt: number, _matrix?: readonly number[], pageIndex?: number) => {
      if (pageIndex === undefined || pageIndex === ref.current.page) ref.current.onPaperWidth(widthPt);
    },
    onPick: (excerpt: Excerpt) => ref.current.onPick(excerpt),
    onDraft: (draft: ExcerptDraft, token: ReaderSelectionToken) => ref.current.onDraft(draft, token),
    onTextbox: (value: PageAnnotation) => ref.current.onTextbox(value),
    onInk: (value: PageAnnotation) => ref.current.onInk(value),
    onErase: (id: string) => ref.current.onErase(id),
    onEraseBatch: (ids: string[]) => ref.current.onEraseBatch(ids),
    onNote: (page: number, anchorY: number, anchorX: number, mode?: "embedded" | "margin") =>
      ref.current.onNote(page, anchorY, anchorX, mode),
    onNavigatePage: (target: number) => ref.current.onNavigatePage(target),
    onExpand: (foldId: string) => ref.current.onExpand(foldId),
    onArticleNavigate: (to: number, id?: string) => ref.current.onArticleNavigate(to, id),
  }), []);
}

export function useInlineNoteEditor({
  note,
  notes,
  busy,
  conflict,
  noteFailed,
  setNote,
  setConflict,
  openSavedNote,
  saveActiveNote,
  closeMarginNote,
  deleteMarginNote,
  saveNoteImage,
  report,
}: {
  note: PaperNote | null;
  notes: readonly PdfExtendedNote[];
  busy: boolean;
  conflict: { id: string; latest?: PdfExtendedNote } | null;
  noteFailed: { current: string | null };
  setNote: Dispatch<SetStateAction<PaperNote | null>>;
  setConflict: Dispatch<SetStateAction<{ id: string; latest?: PdfExtendedNote } | null>>;
  openSavedNote: (value: PaperNote, replace?: boolean) => boolean;
  saveActiveNote: (target?: PdfExtendedNote | null) => void;
  closeMarginNote: () => void;
  deleteMarginNote: (target: PdfExtendedNote) => void;
  saveNoteImage: (dataUrl: string) => Promise<string>;
  report: (reason: unknown) => void;
}): InlineNoteEditorProps | undefined {
  const latest = useRef({ note, conflict, openSavedNote, saveActiveNote, closeMarginNote, deleteMarginNote, saveNoteImage, report });
  latest.current = { note, conflict, openSavedNote, saveActiveNote, closeMarginNote, deleteMarginNote, saveNoteImage, report };
  const noteId = note?.id ?? null;
  const canDelete = noteId !== null && notes.some(n => n.id === noteId);
  return useMemo(() => {
    if (!noteId) return undefined;
    return {
      busy,
      canDelete,
      conflict,
      onUpdate: edit => {
        noteFailed.current = null;
        setNote(current => (current && current.id === noteId ? edit(current) : current));
      },
      onSave: () => latest.current.saveActiveNote(latest.current.note),
      onClose: () => latest.current.closeMarginNote(),
      onDelete: () => { if (latest.current.note) latest.current.deleteMarginNote(latest.current.note); },
      onSaveImage: dataUrl => latest.current.saveNoteImage(dataUrl),
      onError: reason => latest.current.report(reason),
      onResolveConflict: action => {
        const cur = latest.current;
        if (action === "loadLatest" && cur.conflict?.latest) {
          cur.openSavedNote(cur.conflict.latest, true);
          setConflict(null);
        } else if (cur.note) {
          setNote({
            ...cur.note,
            id: crypto.randomUUID(),
            revision: 0,
            sourceExcerptID: null,
            strokes: cur.note.strokes?.map(s => ({ ...s, id: crypto.randomUUID() })),
            blocks: cur.note.blocks.map(b => ({ ...b, id: crypto.randomUUID() })),
          });
          setConflict(null);
        }
      },
    };
  }, [noteId, busy, canDelete, conflict, noteFailed, setNote, setConflict]);
}
