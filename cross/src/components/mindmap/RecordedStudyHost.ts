import type { StudySet } from "../../types/aexus";

/** Captured synchronously by the Study host before layout or history work starts. */
export interface RecordedStudyHost {
  readonly expectedStyle: StudySet["layoutStyle"];
  canAdopt(): boolean;
  /** Publish both models in one UI update, then confirm the original host still owns them. */
  adopt(study: StudySet | null, publishWorkbook: () => void, check: () => void): Promise<boolean>;
}
