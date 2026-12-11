import type { Boundary, Relationship, Sheet, Summary, Topic } from "./aexus";

export type NativeClipboardFormat = "selectionV1" | "legacyTopics" | "legacyTopic";

export interface NativeClipboardSelection {
  topics: Topic[];
  relationships: Relationship[];
  boundaries: Boundary[];
  summaries: Summary[];
  resources: Record<string, string>;
  nativeExtras: Record<string, unknown>;
  resourceManifest: Record<string, unknown>;
  // Unknown envelope fields are flattened, matching the Rust domain model.
  [field: string]: unknown;
}

export interface NativeClipboardRepresentations {
  selectionJson: string;
  legacyTopicsJson: string;
  legacyTopicJson: string;
}

export type ClipboardIntent = "copy" | "cut";

export interface ClipboardCapture {
  selection: NativeClipboardSelection;
  plainText: string;
  sourceSheetId: string;
  // Original source IDs, used for Cut only after the OS write and owner/revision checks.
  sourceRootIds: string[];
}

export interface ClipboardPastePlan {
  sheet: Sheet;
  // Only new destination resource keys; merge this delta into the current resource table.
  resources: Record<string, string>;
  // Complete final destination manifest, including untouched metadata.
  manifest: Record<string, unknown>;
  insertedRootIds: string[];
}

export interface MindmapClipboardImage {
  // PNG bytes encoded as Base64, without a data URL prefix.
  pngBase64: string;
  width: number;
  height: number;
}

export interface MindmapClipboardSnapshot {
  selectionJson: string | null;
  legacyTopicsJson: string | null;
  legacyTopicJson: string | null;
  plainText: string | null;
  image: MindmapClipboardImage | null;
}
