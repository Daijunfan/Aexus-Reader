import { invoke } from "@tauri-apps/api/core";
import type { Sheet } from "../types/aexus";
import type { InspectorAutomaticColors, InspectorColorFailure } from "../types/inspectorColors";

function isInspectorFailure(value: unknown): value is InspectorColorFailure {
  if (!value || typeof value !== "object" || !("code" in value)
    || !("message" in value) || typeof value.message !== "string") return false;
  switch (value.code) {
    case "topicNotFound":
    case "ambiguousTopic":
      return "topicId" in value && typeof value.topicId === "string";
    case "invalidPaletteColor":
      return "themeId" in value && typeof value.themeId === "string"
        && "field" in value && typeof value.field === "string";
    case "executionFailed":
      return true;
    default:
      return false;
  }
}

export class InspectorColorError extends Error {
  readonly detail: InspectorColorFailure | null;

  constructor(cause: unknown) {
    const detail = isInspectorFailure(cause) ? cause : null;
    super(detail?.message ?? (cause instanceof Error ? cause.message : String(cause)), { cause });
    this.name = "InspectorColorError";
    this.detail = detail;
  }
}

export const inspectorColorsApi = {
  /** Pass the unfiltered sheet and the actual dark appearance AND adaptive preference. */
  async inspectorAutomaticColors(
    sheet: Sheet, topicId: string, darkAdaptationRequested: boolean,
  ): Promise<InspectorAutomaticColors> {
    try {
      return await invoke<InspectorAutomaticColors>("inspector_automatic_colors", {
        sheet, topicId, darkAdaptationRequested,
      });
    } catch (cause) {
      throw new InspectorColorError(cause);
    }
  },
};
