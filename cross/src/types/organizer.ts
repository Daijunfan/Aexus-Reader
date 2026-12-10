import type { AexusDocument, CodableRect, Excerpt, PageAnnotation } from "./aexus";

/** Issued by prepare; valid only on its original connection until closed or consumed. */
export type OrganizerSourceGuard = string & { readonly __organizerGuard: unique symbol };

export interface OrganizerSourceSnapshot {
  readonly document: AexusDocument;
  readonly guard: OrganizerSourceGuard;
}

export interface OrganizerPendingRegion {
  logicalPageIndex: number;
  viewportRects: readonly CodableRect[];
}

export type OrganizerRegionSource =
  | { kind: "annotation"; expected: PageAnnotation }
  | { kind: "excerpt"; expected: Excerpt }
  | { kind: "pending"; pendingIndex: number };

/** Zero-based, inclusive. A region refers to a single logical page. */
export type OrganizerSelection = {
  documentID: string;
  firstPage: number;
  lastPage: number;
} & (
  | { kind: "pages" | "contents"; regionSource?: never }
  | { kind: "selection"; regionSource: OrganizerRegionSource }
);

export type OrganizerSelectionKind = OrganizerSelection["kind"];

export type OrganizerDestination =
  | { kind: "create"; title: string; folderID?: string | null }
  | { kind: "append"; target: OrganizerSourceGuard; ifOrder?: readonly string[] | null };

export interface OrganizerBatch {
  /** The standalone owner is the empty string. */
  ownerStudySetID: string;
  /** One guard per distinct source document, even for repeated selections. */
  sources: readonly OrganizerSourceGuard[];
  destination: OrganizerDestination;
  selections: readonly OrganizerSelection[];
}
