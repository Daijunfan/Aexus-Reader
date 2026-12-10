import type { AexusDocument, TocItem } from "./aexus";

export interface TocEditResult {
  document: AexusDocument;
  items: TocItem[];
}

// The server retains the private core guard; this identifier is single-use.
export interface TocEditSnapshot extends TocEditResult {
  snapshotId: string;
}
