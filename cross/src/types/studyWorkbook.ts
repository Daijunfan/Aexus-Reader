import type { Workbook } from "./aexus";

export interface StudyWorkbookEnvelope {
  revision: number;
  workbook: Workbook;
}
