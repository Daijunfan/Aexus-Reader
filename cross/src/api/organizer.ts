import { invoke } from "@tauri-apps/api/core";
import type { AexusDocument } from "../types/aexus";
import type {
  OrganizerBatch, OrganizerPendingRegion, OrganizerSourceGuard, OrganizerSourceSnapshot,
} from "../types/organizer";

const failureCodes = [
  "expired", "conflict", "invalidRequest", "unavailable", "storage",
  "workspaceRequired", "executionFailed",
] as const;

export type OrganizerErrorCode = typeof failureCodes[number] | "ipc";

export class OrganizerError extends Error {
  readonly code: OrganizerErrorCode;

  constructor(cause: unknown) {
    const failure = cause && typeof cause === "object" && "code" in cause
      && "message" in cause && typeof cause.message === "string"
      ? { code: cause.code, message: cause.message } : null;
    const code = failureCodes.find(value => value === failure?.code);
    const fallback = cause instanceof Error ? cause.message : typeof cause === "string" ? cause : null;
    super(code && failure ? failure.message : fallback ?? "Organizer IPC failed", { cause });
    this.name = "OrganizerError";
    this.code = code ?? "ipc";
  }
}

async function organizerInvoke<T>(command: string, args: Record<string, unknown>): Promise<T> {
  try {
    return await invoke<T>(command, args);
  } catch (cause) {
    throw new OrganizerError(cause);
  }
}

export const organizerApi = {
  prepareOrganizerSource: (
    documentId: string, ownerStudySetId: string, pending: readonly OrganizerPendingRegion[] = [],
  ) =>
    organizerInvoke<OrganizerSourceSnapshot>("prepare_organizer_source", {
      documentId, ownerStudySetId, pending,
    }),
  closeOrganizerSource: (guard: OrganizerSourceGuard) =>
    organizerInvoke<void>("close_organizer_source", { guard }),
  applyOrganizerBatch: (batch: OrganizerBatch) =>
    organizerInvoke<AexusDocument>("apply_organizer_batch", { batch }),
};
