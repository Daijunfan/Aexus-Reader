/** Cross-window presentation contract from AexusUIPresentation.swift. */
export const presentationSurfaces = [
  "library-new-folder", "library-rename-folder", "library-move", "library-new-studyset",
  "library-document-info", "library-studyset-info", "library-sort", "library-filter",
  "appearance", "omni-search", "reader-pen-box", "study-navigator", "mindmap-style",
  "mindmap-filter", "card-editor", "review-settings", "review-statistics", "review-export",
] as const;

export interface PresentationRequest {
  id: string;
  surface: typeof presentationSurfaces[number];
  isPresented: boolean;
  studySetID?: string | null;
  documentID?: string | null;
  nodeID?: string | null;
  folderID?: string | null;
}

export function isPresentationRequest(payload: unknown): payload is PresentationRequest {
  if (typeof payload !== "object" || payload === null) return false;
  const fields = payload as Record<string, unknown>;
  return typeof fields.id === "string" && fields.id.length > 0
    && presentationSurfaces.some((surface) => surface === fields.surface)
    && typeof fields.isPresented === "boolean"
    && ["studySetID", "documentID", "nodeID", "folderID"].every((key) =>
      fields[key] == null || typeof fields[key] === "string");
}

declare global {
  interface WindowEventMap {
    "aexus-request-presentation": CustomEvent<PresentationRequest>;
    "aexus-presentation": CustomEvent<PresentationRequest>;
    "aexus-open-workbook": Event;
  }
}
