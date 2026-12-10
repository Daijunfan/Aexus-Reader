import { invoke } from "@tauri-apps/api/core";
import type { Topic, Workbook } from "../types/aexus";
import type {
  ClipboardCapture,
  ClipboardIntent,
  ClipboardPastePlan,
  MindmapClipboardSnapshot,
  NativeClipboardFormat,
  NativeClipboardRepresentations,
  NativeClipboardSelection,
} from "../types/mindmapClipboard";

export const mindmapClipboardApi = {
  encodeNativeClipboard: (selection: NativeClipboardSelection) =>
    invoke<NativeClipboardRepresentations>("encode_native_clipboard", { selection }),
  decodeNativeClipboard: (source: string, format: NativeClipboardFormat) =>
    invoke<NativeClipboardSelection>("decode_native_clipboard", { source, format }),
  captureClipboardSelection: (
    source: Workbook,
    sheetId: string,
    selectedIds: string[],
    intent: ClipboardIntent,
  ) => invoke<ClipboardCapture | null>("capture_clipboard_selection", {
    source, sheetId, selectedIds, intent,
  }),
  planClipboardPaste: (
    destination: Workbook,
    sheetId: string,
    parentId: string | null,
    selection: NativeClipboardSelection,
  ) => invoke<ClipboardPastePlan>("plan_clipboard_paste", {
    destination, sheetId, parentId, selection,
  }),
  parseClipboardForest: (text: string) =>
    invoke<Topic[]>("parse_clipboard_forest", { text }),
  writeMindmapClipboard: (
    selectionJson: string,
    plainText: string,
    legacyTopicsJson?: string | null,
    legacyTopicJson?: string | null,
  ) => invoke<void>("write_mindmap_clipboard", {
    selectionJson,
    plainText,
    legacyTopicsJson: legacyTopicsJson ?? null,
    legacyTopicJson: legacyTopicJson ?? null,
  }),
  readMindmapClipboard: () => invoke<MindmapClipboardSnapshot>("read_mindmap_clipboard"),
};
