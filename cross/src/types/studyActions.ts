export type MindMapLayoutStyle =
  | "treeRight"
  | "framework"
  | "treeDown"
  | "radial"
  | "freeform";

export interface CreateStudySetInput {
  title: string;
  documentIds?: string[];
  folderId?: string | null;
  layoutStyle: MindMapLayoutStyle;
  // The domain validates the integer range 0..4.
  coverPaletteIndex: number;
}

export interface StudyDocumentSelectionChange {
  documentId: string;
  selected: boolean;
}
