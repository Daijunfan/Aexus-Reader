import type { Excerpt } from "./aexus";

/** A single study snapshot. Only mapped excerpts have an own key in the group index. */
export interface StudyExcerptCatalog {
  readonly studySetID: string;
  readonly excerpts: Excerpt[];
  readonly virtualGroupByExcerptID: Readonly<Record<string, string>>;
}
