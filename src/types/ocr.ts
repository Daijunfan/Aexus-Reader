export type OcrRecognitionMode = "accurate" | "fast";

export interface OcrTextLine {
  text: string;
  x: number;
  y: number;
  width: number;
  height: number;
  confidence: number;
}

export interface OcrResult {
  text: string;
  engine: string;
  confidence: number;
  lines?: OcrTextLine[];
}

export interface OcrLanguageOption {
  tag: string;
  nameZh: string;
  nameEn: string;
}

export interface DocumentOcrStatus {
  totalPages: number;
  indexedOcrPages: number;
  textPages: number;
  scannedCandidatePages: number;
}

export interface DocumentOcrBatchOptions {
  pages?: number[];
  skipPagesWithText: boolean;
  forceReocr: boolean;
  languages?: string[];
  mode?: OcrRecognitionMode;
  joinParagraphs?: boolean;
}

export interface DocumentOcrBatchSummary {
  documentId: string;
  totalPages: number;
  completed: number;
  indexed: number;
  skipped: number;
  failed: number;
  status: "completed" | "cancelled" | "failed";
  lastError?: string | null;
}

export interface OcrProgressEvent {
  documentId: string;
  currentPage: number;
  totalPages: number;
  completed: number;
  indexed: number;
  skipped: number;
  failed: number;
  status: "running" | "completed" | "cancelled" | "failed";
  lastError?: string | null;
}

export interface OcrPageOptions {
  languages?: string[];
  mode?: OcrRecognitionMode;
  joinParagraphs?: boolean;
  forceReocr?: boolean;
}
