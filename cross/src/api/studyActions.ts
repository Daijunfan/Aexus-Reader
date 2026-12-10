import { invoke } from "@tauri-apps/api/core";
import type { StudySet } from "../types/aexus";
import type {
  CreateStudySetInput,
  StudyDocumentSelectionChange,
} from "../types/studyActions";

export const studyActionsApi = {
  createStudySetConfigured: (input: CreateStudySetInput) =>
    invoke<StudySet>("create_study_set_configured", { input }),
  applyStudyDocumentSelection: (
    studyId: string,
    changes: StudyDocumentSelectionChange[],
  ) => invoke<StudySet>("apply_study_document_selection", { studyId, changes }),
};
