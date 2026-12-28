import type { Flashcard } from "./aexus";

export type MindMapThemeCategory = "classic" | "nature" | "academic" | "dark" | "vibrant";

export interface MindMapColorTheme {
  id: string;
  nameZh: string;
  nameEn: string;
  rootFill: string;
  rainbow: string[];
  category?: MindMapThemeCategory;
  isDark?: boolean;
  isLegacy?: boolean;
  calloutFill?: string;
  calloutText?: string;
  defaultTapered?: boolean;
  defaultShadow?: boolean;
  usesSolidMainTopics?: boolean;
  rootShape?: string;
  mainShape?: string;
  subtopicShape?: string;
  rootBorder?: string;
  rootText?: string;
  mainFill?: string;
  mainBorder?: string;
  mainText?: string;
  subFill?: string;
  subBorder?: string;
  subText?: string;
  darkCanvasBg?: string;
  lightCanvasBg?: string;
}

export interface MindMapReviewAddRequest {
  studySetId: string;
  nodeIds: string[];
  includeDescendants: boolean;
  deckName?: string | null;
  preferredMode?: string | null;
  splitCloze: boolean;
  onlyMarked: boolean;
}

export interface MindMapReviewAddResult {
  deckName: string;
  createdCount: number;
  updatedCount: number;
  skippedCount: number;
  cards: Flashcard[];
}

export interface MindMapReviewRemoveRequest {
  studySetId: string;
  nodeIds: string[];
  includeDescendants: boolean;
  deckName?: string | null;
}

export interface MindMapReviewRemoveResult {
  removedCount: number;
  removedCardIds: string[];
}

export interface MindMapNodeReviewStatus {
  nodeId: string;
  cardCount: number;
  dueCount: number;
  deckNames: string[];
  cardIds: string[];
}

export interface StudyReviewMembership {
  decks: string[];
  nodes: MindMapNodeReviewStatus[];
}

export interface ReviewDeckGenerationOptions {
  deckName?: string | null;
  branchNodeId?: string | null;
  preferredMode?: string | null;
  splitCloze?: boolean;
  onlyMarked?: boolean;
}
