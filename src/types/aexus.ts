import type { SkeletonDescriptor, SkeletonKey } from "./mapSkeletons";
import type { ThemePreset } from "./themePresets";

export type { ThemePreset } from "./themePresets";

export type DocumentFormat = "pdf" | "epub" | "markdown" | "image" | "media";

export type SplitOrientation =
  | "leftMapRightDoc"
  | "leftDocRightMap"
  | "topMapBottomDoc"
  | "topDocBottomMap";

export type StudyViewMode =
  | "splitDocAndMindMap"
  | "docOnly"
  | "mindMapOnly"
  | "splitDocAndOutline"
  | "outlineOnly"
  | "reviewMode";

export type ReaderToolMode =
  | "selectText"
  | "extendNote"
  | "rectExcerpt"
  | "lassoExcerpt"
  | "ocrBox"
  | "pen"
  | "highlighter"
  | "eraser"
  | "shapeRect"
  | "shapeArrow"
  | "textbox"
  | "hand";

export type MindMapViewTab = "map" | "outline" | "tasks" | "code";

export type { SkeletonDescriptor, SkeletonKey } from "./mapSkeletons";

export interface CodablePoint {
  x: number;
  y: number;
}

export interface CodableRect {
  x: number;
  y: number;
  width: number;
  height: number;
  isNormalized?: boolean;
}

export interface CategoryFolder {
  id: string;
  name: string;
  parentID?: string | null;
  iconName: string;
  sortOrder: number;
  createdAt: number;
}

export interface TocItem {
  id: string;
  title: string;
  pageIndex: number;
  anchor?: string;
  level: number;
  children: TocItem[];
}

export interface PdfReadingFoldBand {
  pageIndex: number;
  from: number;
  to: number;
}

export interface PdfReadingFold {
  id: string;
  title: string;
  chapterID?: string | null;
  bands: PdfReadingFoldBand[];
  collapsed: boolean;
}

export interface InkLayerMeta {
  id: string;
  name: string;
  visible: boolean;
}

export interface ReaderInkLayerState {
  activeID: string;
  referenceID?: string | null;
  customLayers: InkLayerMeta[];
  bindsTextboxes: boolean;
}

export interface VirtualPdfPage {
  id: string;
  documentID: string;
  pageIndex: number;
  sourceExcerptIds: string[];
}

export interface VirtualPdfLayout {
  pages: VirtualPdfPage[];
}

export interface AexusDocument {
  id: string;
  title: string;
  filePath: string;
  conversionWarnings?: string[] | null;
  mediaInfo?: { durationMs: number; hasVideo: boolean; mimeType?: string | null } | null;
  mediaPositionMilliseconds?: number | null;
  epubCharacterOffset?: number | null;
  originalFilePath?: string | null;
  coverImagePath?: string | null;
  format: DocumentFormat;
  pageCount: number;
  currentPage: number;
  readingProgress: number;
  fileSize: number;
  folderID?: string | null;
  tags: string[];
  bookmarks: number[];
  smartCropEnabled: boolean;
  isPinned: boolean;
  isTrashed: boolean;
  createdAt: number;
  updatedAt: number;
  lastOpenedAt?: number | null;
  inkLayers?: ReaderInkLayerState | null;
  virtualPDF?: VirtualPdfLayout | null;
  pdfReadingFolds?: PdfReadingFold[] | null;
  customToc?: TocItem[] | null;
  notebookPaperStyle?: string | null;
}

export type ExcerptInsertionMode = "sibling" | "child" | "root" | "floating";

export interface StudySet {
  inkLayersByDocument?: Record<string, ReaderInkLayerState> | null;
  attachedNotebooks?: { id?: string; sourceDocumentID: string; notebookDocumentID: string; pageOffset: number }[] | null;
  id: string;
  title: string;
  documentIDs: string[];
  activeDocumentID?: string | null;
  layoutStyle: string;
  splitOrientation: SplitOrientation;
  splitRatio: number;
  viewMode: StudyViewMode;
  autoAddToMindMap: boolean;
  excerptInsertionMode: ExcerptInsertionMode;
  autoOcr: boolean;
  folderID?: string | null;
  tags: string[];
  isPinned: boolean;
  isTrashed: boolean;
  createdAt: number;
  updatedAt: number;
}

export type ImportedNotebookPackage =
  | { kind: "study"; value: StudySet }
  | { kind: "document"; value: AexusDocument };

export type NotebookExportRequest = (
  | { studySetId: string; documentId?: null }
  | { documentId: string; studySetId?: null }
) & {
  includeDocuments: boolean;
  includeHistory: boolean;
  outputPath: string;
};

export interface MediaTimeRange {
  startMs: number;
  endMs: number;
}

export interface ExcerptPlacement {
  sheetIndex: number;
  targetTopicId: string | null;
  insertionMode: ExcerptInsertionMode;
}

export interface CreateExcerptInput extends ExcerptPlacement {
  studySetId: string;
  documentId: string;
  pageIndex: number;
  text: string;
  colorIndex: number;
  rects: CodableRect[];
  kind?: Excerpt["kind"];
  textGeometryAnchor?: Excerpt["textGeometryAnchor"];
  mediaRange?: MediaTimeRange | null;
  imagePngBase64?: string | null;
  autoAddToMindMap: boolean;
}

export interface CreateExcerptOutput {
  excerpt: Excerpt;
  linkedTopicId: string | null;
}

export interface AttachExcerptInput extends ExcerptPlacement {
  id: string;
  expectedUpdatedAt: number;
}

export interface Excerpt {
  clozeSpans?: { id: string; clozeIndex: number; location: number; length: number; answerText: string; hint?: string | null }[];
  id: string;
  studySetID: string;
  documentID: string;
  pageIndex: number;
  kind: "text" | "rectImage" | "lassoImage" | "ocrText" | "mediaClip";
  text: string;
  ocrText?: string | null;
  imagePath?: string | null;
  rects: CodableRect[];
  colorIndex: number;
  linkedNodeID?: string | null;
  tags: string[];
  isEmphasis: boolean;
  createdAt: number;
  updatedAt: number;
  commentText?: string | null;
  mediaRange?: MediaTimeRange | null;
  textGeometryAnchor?: ReaderTextGeometryAnchor | null;
}

/** UTF-16 character position plus the displacement measured in the source line's height. */
export interface ReaderTextAnchorPoint {
  utf16Offset: number;
  dxInLineHeights: number;
  dyInLineHeights: number;
}

export interface ReaderTextGeometryAnchor {
  schemaVersion: number;
  sectionIndex: number;
  utf16Length: number;
  sourceTextDigest: string;
  points: ReaderTextAnchorPoint[];
  rectCorners: ReaderTextAnchorPoint[][];
}

export interface PageAnnotation {
  textGeometryAnchor?: ReaderTextGeometryAnchor | null;
  id: string;
  studySetID: string;
  documentID: string;
  pageIndex: number;
  kind: "inkPen" | "highlighterStroke" | "rect" | "ellipse" | "arrow" | "line" | "textbox";
  points: CodablePoint[];
  rect: CodableRect;
  colorIndex: number;
  lineWidth: number;
  opacity: number;
  linkedNodeID?: string | null;
  createdAt: number;
  textContent?: string | null;
  inkLayerID?: string | null;
}

export interface CommentBlock {
  id: string;
  kind: "plainText" | "markdown" | "latex" | "image" | "drawing";
  content: string;
  imagePath?: string | null;
  drawingStrokes: CodablePoint[][];
  createdAt: number;
}

export interface PdfExtendedNote {
  id: string;
  documentID: string;
  studySetID: string;
  pageIndex: number;
  sourceExcerptID?: string | null;
  // Anchors use the displayed page's normalized, top-left coordinates.
  anchorX?: number;
  anchorY: number;
  minimumHeight?: number;
  // Ink points are on the note paper, independent of page rotation or anchor.
  strokes?: { id: string; points: CodablePoint[]; colorIndex: number; width: number }[];
  displayMode: "embedded" | "margin" | "collapsed";
  blocks: CommentBlock[];
  revision: number;
  updatedAt: number;
}

export interface TopicStyle {
  shape: string;
  fill?: string | null;
  border?: string | null;
  textColor?: string | null;
  fontSize?: number | null;
  fontName?: string | null;
  lineWidth: number;
  lineStyle: string;
  tapered: boolean;
  handDrawn: boolean;
  fillOpacity?: number | null;
  borderWidth?: number | null;
  borderDash?: string | null;
  branchDash?: string | null;
  bold?: boolean | null;
  italic?: boolean | null;
  underline?: boolean | null;
  strikethrough?: boolean | null;
  textAlignment?: string | null;
  fixedWidth?: number | null;
  branchColor?: string | null;
  fontWeight?: string | null;
  textCase?: string | null;
  shadow?: boolean | null;
  quickStyle?: string | null;
}

export interface TaskInfo {
  start?: string | null;
  due?: string | null;
  progress: number | string;
  assignee: string;
}

export interface TopicImageReference {
  src?: string | null;
  width?: number | string;
  height?: number | string;
  [property: string]: unknown;
}

export interface Topic {
  image?: string | TopicImageReference | null;
  imagePlacement?: string | null;
  id: string;
  title: string;
  children: Topic[];
  skeleton?: SkeletonKey | null;
  style: TopicStyle;
  notes: string;
  labels: string[];
  markers: string[];
  link?: string | null;
  equation?: string | null;
  task?: TaskInfo | null;
  callout?: string | null;
  calloutOffset?: CodablePoint | null;
  calloutStyle?: TopicStyle | null;
  sticker?: string | null;
  collapsed: boolean;
  position?: CodablePoint | null;
  foreignID?: string | null;
  extras: Record<string, unknown>;
}

export interface Relationship {
  id: string;
  source: string;
  target: string;
  title: string;
  lineShape?: string | null;
  control1?: CodablePoint | null;
  control2?: CodablePoint | null;
  lineStyle?: string | null;
  lineColor?: string | null;
  lineWidth?: number | null;
  startArrow?: string | null;
  endArrow?: string | null;
}

export interface Boundary {
  id: string;
  topics: string[];
  title: string;
  lineStyle?: string | null;
  shape?: string | null;
  fillColor?: string | null;
  borderColor?: string | null;
  borderWidth?: number | null;
}

export interface Summary {
  topicStyle?: TopicStyle | null;
  id: string;
  topics: string[];
  title: string;
  braceShape?: string | null;
  lineColor?: string | null;
}

export interface Sheet {
  foreignID?: string | null;
  numberingStyle?: string | null;
  id: string;
  title: string;
  root: Topic;
  floating: Topic[];
  skeleton: SkeletonKey;
  theme: string;
  options: {
    background?: string | null;
    rainbow: boolean;
    autoBalance: boolean;
    freePosition: boolean;
    compact: boolean;
    numbering: boolean;
  };
  relationships: Relationship[];
  boundaries: Boundary[];
  summaries: Summary[];
  globalFont?: string | null;
  allowOverlap: boolean;
  showLegend: boolean;
  taperedDefault: boolean;
  extras: Record<string, unknown>;
}

export interface LibraryCategory {
  name: string;
  parentName?: string;
}

export interface MindMapTemplateInfo {
  id: string;
  name: string;
  category: string;
  subtitle: string;
  skeleton: SkeletonKey;
  theme: string;
  sheetCount: number;
  topicCount: number;
  searchIndex?: string;
}

export interface Workbook {
  resources?: Record<string, string>;
  sheets: Sheet[];
  metadata: Record<string, unknown>;
  manifest: Record<string, unknown>;
}

export type LayoutRect = Pick<CodableRect, "x" | "y" | "width" | "height">;

export interface LayoutNode {
  titleWidthScale?: number | null;
  imageRect?: LayoutRect | null;
  textContentRect?: LayoutRect | null;
  id: string;
  parentId?: string | null;
  depth: number;
  branchIndex: number;
  side: number;
  x: number;
  y: number;
  width: number;
  height: number;
  resolvedSkeleton: SkeletonKey;
  effectiveFill: string;
  effectiveBorder: string;
  effectiveText: string;
  branchColor: string;
  collapsed: boolean;
  childCount: number;
  hasSource: boolean;
  title: string;
  labels: string[];
  markers: string[];
  notesPreview: string;
  equation?: string | null;
  shape: string;
  fontSize: number;
  bold: boolean;
  italic: boolean;
  underline: boolean;
  strikethrough: boolean;
  textAlignment: string;
  borderWidth: number;
  borderDash: string;
  fillOpacity: number;
  taskProgress?: number | null;
}

export interface LayoutEdge {
  fromId: string;
  toId: string;
  kind: string;
  points: CodablePoint[];
  color: string;
  width: number;
  dash: string;
  tapered: boolean;
}

export interface LayoutBoundary {
  id: string;
  title: string;
  x: number;
  y: number;
  width: number;
  height: number;
  shape: string;
  lineStyle: string;
  fillColor: string;
  borderColor: string;
  borderWidth: number;
}

export interface LayoutSummary {
  id: string;
  title: string;
  braceX: number;
  braceY1: number;
  braceY2: number;
  labelX: number;
  labelY: number;
  braceShape: string;
  lineColor: string;
}

export interface LayoutRelationship {
  id: string;
  sourceId: string;
  targetId: string;
  title: string;
  p0: CodablePoint;
  c1: CodablePoint;
  c2: CodablePoint;
  p3: CodablePoint;
  lineStyle: string;
  lineColor: string;
  lineWidth: number;
  startArrow: string;
  endArrow: string;
}

export interface LayoutCallout {
  topicId: string;
  text: string;
  body: LayoutRect;
  textRect: LayoutRect;
  tail: CodablePoint[];
  bounds: LayoutRect;
  cornerRadius: number;
  fontSize: number;
}

export interface CanvasPalette {
  paper: string;
  ink: string;
  usesHostPaper: boolean;
  calloutFill: string;
  calloutText: string;
}

export interface SheetLayout {
  /** Older saved layouts may omit the resolved palette; current backend replies include it. */
  canvasPalette?: CanvasPalette;
  sheetId: string;
  skeleton: SkeletonKey;
  nodes: LayoutNode[];
  edges: LayoutEdge[];
  boundaries: LayoutBoundary[];
  summaries: LayoutSummary[];
  relationships: LayoutRelationship[];
  callouts: LayoutCallout[];
  boundsMinX: number;
  boundsMinY: number;
  boundsMaxX: number;
  boundsMaxY: number;
  topicCount: number;
  wordCount: number;
}

export type ReviewTab = "deckHome" | "dueStage" | "cramAllStage" | "incorrect" | "cardBrowser" | "statsHeatmap";

export interface Flashcard {
  imagePath?: string | null;
  highlightRect?: CodableRect | null;
  isQuestionManuallyEdited?: boolean | null;
  id: string;
  studySetID: string;
  deckName: string;
  sourceNodeID?: string | null;
  sourceExcerptID?: string | null;
  documentID?: string | null;
  pageIndex?: number | null;
  questionMode: "cloze" | "titleToContent" | "excerptToComment" | "frontBack";
  frontTitle: string;
  frontPrompt: string;
  backContent: string;
  clozeMarkup: string;
  tags: string[];
  colorIndex: number;
  isStarred: boolean;
  stability: number;
  difficulty: number;
  elapsedDays: number;
  scheduledDays: number;
  reps: number;
  lapses: number;
  state: number;
  sm2EaseFactor: number;
  sm2Interval: number;
  dueAt: number;
  lastReviewedAt?: number | null;
  createdAt: number;
}

export interface ReviewLog {
  id: string;
  cardID: string;
  studySetID: string;
  rating: number;
  algorithm: "fsrs" | "sm2";
  stateBefore: number;
  stabilityBefore: number;
  stabilityAfter: number;
  difficultyBefore: number;
  difficultyAfter: number;
  scheduledDays: number;
  durationMs: number;
  reviewedAt: number;
}

export interface ReviewSchedulePreview {
  reviewLog: ReviewLog;
  rating: number;
  algorithm: "fsrs" | "sm2";
  updatedCard: Flashcard;
  intervalSeconds: number;
  scheduledDays: number;
  formattedInterval: string;
  compactEnglishInterval: string;
  retrievabilityBefore: number;
  predictedRetrievabilityAtDue: number;
}

export interface ReviewStats {
  totalCards: number;
  dueCards: number;
  newCards: number;
  learningCards: number;
  reviewCards: number;
  relearningCards: number;
  reviewedToday: number;
  totalReviews: number;
  retentionRate: number;
  averageStability: number;
  averageDifficulty: number;
  streakDays: number;
  longestStreakDays: number;
  activeDays: number;
  averageRetrievability: number;
  heatmap: { date: string; count: number; level: number; ratings: number[]; isFuture: boolean }[];
  forecast: { date: string; dueCount: number; learningCount: number; reviewCount: number }[];
  stabilityDistribution: number[];
  decks: { name: string; totalCards: number; newDue: number; learningDue: number; reviewDue: number }[];
}

export interface SearchHit {
  id: string;
  kind: string;
  entityID: string;
  studySetID?: string | null;
  documentID?: string | null;
  pageIndex?: number | null;
  title: string;
  snippet: string;
  tags: string[];
  score: number;
}

export interface NotebookVersionInfo {
  id: string;
  ownerKind: string;
  ownerId: string;
  ownerTitle: string;
  reason: string;
  note: string;
  createdAt: number;
  digest: string;
  recordCount: number;
  sizeBytes: number;
}

export interface BackupManifest {
  schema: string;
  formatVersion: number;
  snapshotId: string;
  mode: "full" | "studyDocuments" | "notesOnly" | "notesAndHistory";
  createdAt: string;
  counts: Record<string, number>;
  createdAtMicroseconds: number;
  entries: { path: string; kind: string; size: number; sha256: string }[];
}

export interface BackupScheduleConfig {
  folder: string;
  frequency: "manual" | "hourly" | "6h" | "12h" | "daily" | "weekly";
  mode: "full" | "studyDocuments" | "notesOnly" | "notesAndHistory";
  lastBackupAt?: string | null;
  lastBackupPath?: string | null;
}

export interface LibraryStats {
  documentCount: number;
  trashedDocumentCount: number;
  studySetCount: number;
  folderCount: number;
  excerptCount: number;
  annotationCount: number;
  extendedNoteCount: number;
  flashcardCount: number;
  dueFlashcardCount: number;
  versionCount: number;
  tagCounts: Record<string, number>;
  documentCardCounts?: Record<string, number>;
}

export interface PdfExportOptions {
  mode?: "flattened" | "editable" | "source";
  pages?: string;
  marginColumn?: boolean;
  marginWidth?: number;
  includeExcerpts?: boolean;
  includeAnnotations?: boolean;
  includePopupNotes?: boolean;
  theme?: string;
}

export interface PdfExportRequest {
  documentId?: string | null;
  studySetId?: string | null;
  outputPath: string;
  options?: PdfExportOptions | null;
}

export interface PdfExportSummary {
  outputPath: string;
  sourceDocumentTitle: string;
  exportedPageCount: number;
  bakedExcerptCount: number;
  bakedStrokeCount: number;
  includedMarginColumn: boolean;
  byteSize: number;
}

export interface PdfRenderedTile {
  pageIndex: number;
  widthPx: number;
  heightPx: number;
  pageWidthPt: number;
  pageHeightPt: number;
  /** Affine from normalized, top-left bitmap coordinates to native PDF points. */
  displayToPage?: readonly [number, number, number, number, number, number];
  /** Present on desktop raster responses. Prefer the URL helpers in api/pdfRaster. */
  pngBlob?: Blob;
  /** Legacy consumers only. Binary responses encode this property on demand. */
  pngBase64: string;
}

export interface PdfTextSpan {
  /** Optional typographic line bounds in the same top-left normalized bitmap coordinates as the ink. */
  lineBounds?: Pick<CodableRect, "x" | "y" | "width" | "height"> | null;
  writingDirection?: "horizontal" | "vertical" | null;
  text: string;
  x: number;
  y: number;
  width: number;
  height: number;
}

export interface ParsedEpub {
  title: string;
  author: string;
  chapters: {
    index: number;
    title: string;
    href: string;
    html: string;
    plainText: string;
  }[];
  toc: TocItem[];
}

export interface BootstrapState {
  appVersion: string;
  platform: string;
  dbPath: string;
  theme: ThemePreset;
  folders: CategoryFolder[];
  documents: AexusDocument[];
  studySets: StudySet[];
  stats: LibraryStats;
  settings: Record<string, string>;
  skeletons: SkeletonDescriptor[];
}

export { HIGHLIGHT_PALETTE } from "./highlightPalette";
export { THEME_OPTIONS } from "./themePresets";
