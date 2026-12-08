import { invoke } from "@tauri-apps/api/core";
import type {
  AexusDocument,
  BackupManifest,
  BackupScheduleConfig,
  BootstrapState,
  CategoryFolder,
  CodableRect,
  Excerpt,
  Flashcard,
  LibraryStats,
  LibraryCategory,
  MediaTimeRange,
  MindMapTemplateInfo,
  ImportedNotebookPackage,
  NotebookExportRequest,
  NotebookVersionInfo,
  PageAnnotation,
  ParsedEpub,
  PdfExportRequest,
  PdfExportSummary,
  PdfExtendedNote,
  PdfRenderedTile,
  PdfTextSpan,
  ReviewSchedulePreview,
  ReviewStats,
  SearchHit,
  Sheet,
  SheetLayout,
  StudySet,
  ThemePreset,
  VirtualPdfLayout,
  Workbook,
} from "../types/aexus";

export type FlashcardTextPatch = Partial<Pick<Flashcard,
  "frontTitle" | "frontPrompt" | "backContent" | "clozeMarkup" | "tags" | "isStarred"
>>;

export interface WorkbookLifecycleSample {
  processID: number;
  residentBytes: number;
  rssMetric: string;
  windowLabel: string;
  pixelWidth: number;
  pixelHeight: number;
  committed: boolean;
}

export interface MenuContext {
  route: "library" | "document" | "study" | "review" | "workbook";
  hasMap: boolean;
  hasDocument: boolean;
  editing: boolean;
  modal: boolean;
}

export const api = {
  setMenuContext: (context: MenuContext) => invoke<void>("set_menu_context", { ...context }),
  bootstrap: () => invoke<BootstrapState>("get_bootstrap_state"),
  hostWindowMode: () => invoke<{ headless: boolean; mindWorkbookPath?: string }>("get_host_window_mode"),
  libraryStats: () => invoke<LibraryStats>("get_library_stats"),
  importQuickstartTutorial: (folderId?: string | null) => invoke<{ documentId: string; studySetId: string }>("import_quickstart_tutorial", { folderId: folderId ?? null }),
  createWorkbookFile: (path: string, workbook: Workbook) => invoke<string>("create_workbook_file", { path, workbook }),
  createWorkbookReplayJson: (workbook: Workbook) => invoke<{ path: string; revision: string }>("create_workbook_replay_json", { workbook }),
  listLibraryCategories: () => invoke<LibraryCategory[]>("list_library_categories"),
  createLibraryCategory: (name: string, parentName?: string | null) =>
    invoke<LibraryCategory>("create_library_category", { name, parentName: parentName ?? null }),
  applyLibraryCategoryAssignments: (kind: "document" | "study", ids: string[], changes: Record<string, boolean>) =>
    invoke<number>("apply_library_category_assignments", { kind, ids, changes }),
  listMindmapTemplates: () => invoke<MindMapTemplateInfo[]>("list_mindmap_templates"),
  makeMindmapTemplate: (id: string) => invoke<Workbook>("make_mindmap_template", { id }),
  makeMindmapShowcase: () => invoke<Workbook>("make_mindmap_showcase"),

  reorganizeDocument: <T = AexusDocument>(action: string, targetId: string | null, options: Record<string, unknown>) =>
    invoke<T>("reorganize_document", { action, targetId, options }),
  listDocuments: (includeTrashed = false) =>
    invoke<AexusDocument[]>("list_documents", { includeTrashed }),
  importDocument: (path: string, folderId?: string | null) =>
    invoke<AexusDocument>("import_document", { path, folderId: folderId ?? null }),
  createBlankNotebook: (title: string, paperStyle: string, pages: number, folderId?: string | null) =>
    invoke<AexusDocument>("create_blank_notebook", {
      title,
      paperStyle,
      pages,
      folderId: folderId ?? null,
    }),
  updateDocument: (doc: AexusDocument) => invoke<AexusDocument>("update_document", { doc }),
  patchDocumentProgress: (
    documentId: string,
    currentPage: number,
    readingProgress: number,
    mediaPositionMilliseconds?: number | null
  ) => invoke<AexusDocument>("patch_document_progress", {
    documentId, currentPage, readingProgress,
    mediaPositionMilliseconds: mediaPositionMilliseconds ?? null,
  }),
  deleteDocument: (id: string, permanent = false) =>
    invoke<void>("delete_document", { id, permanent }),

  listFolders: () => invoke<CategoryFolder[]>("list_folders"),
  createFolder: (name: string, parentId?: string | null) =>
    invoke<CategoryFolder>("create_folder", { name, parentId: parentId ?? null }),
  renameFolder: (id: string, name: string) =>
    invoke<CategoryFolder>("rename_folder", { id, name }),
  moveFolder: (id: string, parentId: string | null) =>
    invoke<CategoryFolder>("move_folder", { id, parentId }),
  deleteFolder: (id: string) => invoke<void>("delete_folder", { id }),

  listStudySets: (includeTrashed = false) =>
    invoke<StudySet[]>("list_study_sets", { includeTrashed }),
  createStudySet: (title: string, documentIds: string[], folderId?: string | null) =>
    invoke<StudySet>("create_study_set", {
      title,
      documentIds,
      folderId: folderId ?? null,
    }),
  updateStudySet: (study: StudySet) => invoke<StudySet>("update_study_set", { study }),
  deleteStudySet: (id: string, permanent = false) =>
    invoke<void>("delete_study_set", { id, permanent }),

  renderPdfPage: (documentId: string, pageIndex: number, scale: number, theme: ThemePreset) =>
    invoke<PdfRenderedTile>("render_pdf_page", { documentId, pageIndex, scale, theme }),
  getPdfTextSpans: (documentId: string, pageIndex: number) =>
    invoke<PdfTextSpan[]>("get_pdf_text_spans", { documentId, pageIndex }),
  getPdfSelectionLines: (documentId: string, pageIndex: number, rects: CodableRect[]) =>
    invoke<CodableRect[][]>("get_pdf_selection_lines", { documentId, pageIndex, rects }),
  getEpubContent: (documentId: string) =>
    invoke<ParsedEpub>("get_epub_content", { documentId }),
  getMarkdownContent: (documentId: string) =>
    invoke<string>("get_markdown_content", { documentId }),
  runOcrOnRegion: (documentId: string, pageIndex: number, rect: CodableRect) =>
    invoke<{ text: string; engine: string; confidence: number }>("run_ocr_on_region", {
      documentId,
      pageIndex,
      rect,
    }),

  listExcerpts: (studySetId?: string | null, documentId?: string | null) =>
    invoke<Excerpt[]>("list_excerpts", {
      studySetId: studySetId ?? null,
      documentId: documentId ?? null,
    }),
  createExcerpt: (input: {
    studySetId: string;
    documentId: string;
    pageIndex: number;
    text: string;
    colorIndex: number;
    rects: CodableRect[];
    kind?: Excerpt["kind"];
    mediaRange?: MediaTimeRange | null;
    imagePngBase64?: string | null;
    autoAddToMindMap?: boolean;
    targetParentTopicId?: string | null;
    sheetIndex?: number;
  }) => invoke<{ excerpt: Excerpt; linkedTopicId?: string | null }>("create_excerpt", { input }),
  updateExcerpt: (excerpt: Excerpt) => invoke<Excerpt>("update_excerpt", { excerpt }),
  deleteExcerpt: (id: string) => invoke<void>("delete_excerpt", { id }),

  listAnnotations: (studySetId: string, documentId: string, pageIndex?: number | null) =>
    invoke<PageAnnotation[]>("list_annotations", {
      studySetId,
      documentId,
      pageIndex: pageIndex ?? null,
    }),
  saveAnnotation: (annotation: PageAnnotation) =>
    invoke<PageAnnotation>("save_annotation", { annotation }),
  deleteAnnotation: (id: string) => invoke<void>("delete_annotation", { id }),

  listExtendedNotes: (studySetId: string, documentId: string) =>
    invoke<PdfExtendedNote[]>("list_extended_notes", { studySetId, documentId }),
  saveExtendedNote: (note: PdfExtendedNote) =>
    invoke<PdfExtendedNote>("save_extended_note", { note }),
  deleteExtendedNote: (id: string, expectedRevision?: number | null) =>
    invoke<void>("delete_extended_note", { id, expectedRevision: expectedRevision ?? null }),

  createVirtualPdf: (title: string, layout: VirtualPdfLayout) =>
    invoke<AexusDocument>("create_virtual_pdf", { title, layout }),

  encodeMindmapFile: (workbook: Workbook, sheetId: string, format: "svg" | "xmind", darkMode: boolean) =>
    invoke<string>("encode_mindmap_file", { workbook, sheetId, format, darkMode }),
  openWorkbookFile: (path: string) =>
    invoke<{ workbook: Workbook; revision: string }>("open_workbook_file", { path }),
  saveWorkbookFile: (path: string, workbook: Workbook, expectedRevision: string) =>
    invoke<string>("save_workbook_file", { path, workbook, expectedRevision }),
  getStudyWorkbook: (studySetId: string) =>
    invoke<{ revision: number; workbook: Workbook }>("get_study_workbook", { studySetId }),
  saveStudyWorkbook: (studySetId: string, workbook: Workbook, expectedRevision?: number | null) =>
    invoke<number>("save_study_workbook", {
      studySetId,
      workbook,
      expectedRevision: expectedRevision ?? null,
    }),
  computeMindmapLayout: (sheet: Sheet, isDarkHost: boolean, resources?: Record<string, string>, hostPaper?: string, hostInk?: string) =>
    invoke<SheetLayout>("compute_mindmap_layout", { sheet, isDarkHost, resources, hostPaper, hostInk }),
  serializeMindmapCode: (sheet: Sheet, format: "markdown" | "mermaid") =>
    invoke<string>("serialize_mindmap_code", { sheet, format }),
  parseMindmapCode: (code: string, format: "markdown" | "mermaid", baseSheet?: Sheet | null) =>
    invoke<{ sheet: Sheet; format: "markdown" | "mermaid"; warnings: string[] }>(
      "parse_mindmap_code",
      { code, format, baseSheet: baseSheet ?? null }
    ),
  getLiveCodeTemplates: () =>
    invoke<{
      templates: { id: string; name: string; format: "markdown" | "mermaid"; code: string }[];
      themes: { id: string; nameZh: string; nameEn: string; rootFill: string; rainbow: string[] }[];
    }>("get_live_code_templates"),

  listFlashcards: (studySetId?: string | null, dueOnly = false) =>
    invoke<Flashcard[]>("list_flashcards", { studySetId: studySetId ?? null, dueOnly }),
  syncStudyFlashcards: (studySetId: string) =>
    invoke<number>("sync_study_flashcards", { studySetId }),
  previewFlashcardRatings: (cardId: string) =>
    invoke<ReviewSchedulePreview[]>("preview_flashcard_ratings", { cardId }),
  rateFlashcard: (cardId: string, rating: number, durationMs = 1500) =>
    invoke<ReviewSchedulePreview>("rate_flashcard", { cardId, rating, durationMs }),
  patchFlashcardText: (cardId: string, expected: FlashcardTextPatch, changes: FlashcardTextPatch) =>
    invoke<Flashcard>("patch_flashcard_text", { cardId, expected, changes }),
  undoFlashcardRating: (reviewLogId: string) =>
    invoke<Flashcard>("undo_flashcard_rating", { reviewLogId }),
  updateFlashcard: (card: Flashcard) => invoke<Flashcard>("update_flashcard", { card }),
  getReviewStats: (studySetId?: string | null) =>
    invoke<ReviewStats>("get_review_stats", { studySetId: studySetId ?? null }),

  searchLibrary: (query: string, limit = 40) =>
    invoke<SearchHit[]>("search_library", { query, limit }),

  listVersions: (ownerId?: string | null) =>
    invoke<NotebookVersionInfo[]>("list_versions", { ownerId: ownerId ?? null }),
  saveVersion: (studySetId: string, note: string, reason = "manual") =>
    invoke<NotebookVersionInfo>("save_version", { studySetId, note, reason }),
  previewVersion: (versionId: string) =>
    invoke<{
      versionId: string;
      currentDigest: string;
      targetDigest: string;
      excerptDelta: number;
      flashcardDelta: number;
      workbookChanged: boolean;
      summary: string;
    }>("preview_version", { versionId }),
  restoreVersion: (versionId: string) =>
    invoke<NotebookVersionInfo>("restore_version", { versionId }),
  deleteVersion: (versionId: string) => invoke<void>("delete_version", { versionId }),
  getVersionStorage: () =>
    invoke<{ versionCount: number; uniqueObjectCount: number; dedupedBytes: number }>(
      "get_version_storage"
    ),
  compactVersions: () =>
    invoke<{ versionCount: number; uniqueObjectCount: number; dedupedBytes: number }>(
      "compact_versions"
    ),

  exportBackup: (mode: BackupScheduleConfig["mode"], outPath: string) =>
    invoke<BackupManifest>("export_backup", { mode, outPath }),
  captureWorkbookTransitionLayer: (snapshotRequestId?: string) => invoke<ArrayBuffer>("capture_workbook_transition_layer", { snapshotRequestId: snapshotRequestId ?? null }),
  sampleWorkbookLifecycle: (commitFrame: boolean) => invoke<WorkbookLifecycleSample>("sample_workbook_lifecycle", { commitFrame }),
  inspectBackupWithDigest: (bundlePath: string) => invoke<{ manifest: BackupManifest; packageDigest: string }>("inspect_backup_with_digest", { bundlePath }),
  restoreBackupIfPackage: (bundlePath: string, targetDir: string, expectedPackageDigest: string) =>
    invoke<string>("restore_backup_if_package", { bundlePath, targetDir, expectedPackageDigest }),
  inspectBackup: (bundlePath: string) => invoke<BackupManifest>("inspect_backup", { bundlePath }),
  restoreBackup: (bundlePath: string, targetDir: string) =>
    invoke<string>("restore_backup", { bundlePath, targetDir }),
  listBackups: () => invoke<{ path: string; manifest: BackupManifest }[]>("list_backups"),
  getBackupSchedule: () => invoke<BackupScheduleConfig>("get_backup_schedule"),
  saveBackupSchedule: (config: BackupScheduleConfig) =>
    invoke<BackupScheduleConfig>("save_backup_schedule", { config }),

  exportStudyFile: (
    studySetId: string,
    format: string,
    outPath: string,
    darkMode = false
  ) => invoke<string>("export_study_file", { studySetId, format, outPath, darkMode }),
  exportDocumentPdf: (request: PdfExportRequest) =>
    invoke<PdfExportSummary>("export_document_pdf", { ...request }),
  importNotebookFile: (path: string) =>
    invoke<ImportedNotebookPackage>("import_notebook_file", { path }),
  exportNotebookFile: (request: NotebookExportRequest) =>
    invoke<void>("export_notebook_file", { ...request }),
  importPackageFile: (path: string) => invoke<StudySet>("import_package_file", { path }),

  getSetting: (key: string) => invoke<string | null>("get_setting", { key }),
  setSetting: (key: string, value: string) => invoke<string>("set_setting", { key, value }),
  listSettings: () => invoke<Record<string, string>>("list_settings"),
  readMediaBase64: (path: string) => invoke<string>("read_media_base64", { path }),
};
