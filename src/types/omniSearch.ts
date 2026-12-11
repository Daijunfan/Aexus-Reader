import type { SearchHit } from "./aexus";

export interface OmniSearchRequest {
  query: string;
  scope?: OmniSearchScope;
  activeStudySetId?: string | null;
  budgets?: OmniSearchBudgets;
  quickCommands?: OmniQuickCommandCandidate[];
}

export interface OmniSearchScope {
  studySetId?: string | null;
  documentId?: string | null;
}

// Omitted fields use the domain defaults; zero disables the corresponding source.
export interface OmniSearchBudgets {
  primaryPerKind?: number;
  outlines?: number;
  nodeTags?: number;
  documentTags?: number;
}

export type OmniQueryMode = "idle" | "literal" | "structured" | "tags";

export type OmniCandidateKind = "outline" | "nodeTag" | "documentTag";

export interface OmniCandidate {
  id: string;
  kind: OmniCandidateKind;
  nodeId: string | null;
  studySetId: string | null;
  documentId: string | null;
  pageIndex: number | null;
  title: string;
  snippet: string;
  tags: string[];
  breadcrumb: string;
  colorIndex: number | null;
  tag: string | null;
}

export interface OmniQuickCommandCandidate {
  id: string;
  text: string;
}

export type OmniDisplaySource =
  | "primary"
  | "outline"
  | "nodeTag"
  | "documentTag"
  | "quickCommand";

export interface OmniDisplayEntry {
  source: OmniDisplaySource;
  // Index into the corresponding result array, including quickCommandIds.
  index: number;
}

export interface OmniPrimaryPresentation {
  breadcrumb: string;
  colorIndex: number | null;
}

export interface OmniSearchResult {
  queryMode: OmniQueryMode;
  primaryHits: SearchHit[];
  // Keys are complete SearchHit.id values, not entity IDs.
  primaryPresentations: Record<string, OmniPrimaryPresentation>;
  outlines: OmniCandidate[];
  nodeTags: OmniCandidate[];
  documentTags: OmniCandidate[];
  quickCommandIds: string[];
  displayOrder: OmniDisplayEntry[];
}
