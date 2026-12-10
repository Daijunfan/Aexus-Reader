import { invoke } from "@tauri-apps/api/core";
import type { ReaderTranslationAnchor } from "../types/readerTranslation";

export const readerTranslationApi = {
  readerTranslationAvailable: () => invoke<boolean>("reader_translation_available"),
  presentReaderTranslation: (requestId: string, text: string, anchor: ReaderTranslationAnchor) =>
    invoke<void>("present_reader_translation", {
      requestId,
      text,
      // DOMRect has additional fields; the native contract accepts these four only.
      anchor: { x: anchor.x, y: anchor.y, width: anchor.width, height: anchor.height },
    }),
  dismissReaderTranslation: (requestId: string) =>
    invoke<void>("dismiss_reader_translation", { requestId }),
};
