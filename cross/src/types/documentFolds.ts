import type { AexusDocument } from "./aexus";

// Keep this server-captured guard unchanged; its JSON strings are opaque to the client.
export interface FoldEditGuard {
  readonly version: 1;
  readonly documentID: string;
  readonly foldID: string;
  readonly source: string;
  // Null means the captured fold ID was absent.
  readonly previousFold: string | null;
  readonly fileStamp: string;
}

export interface FoldSnapshot {
  document: AexusDocument;
  expected: FoldEditGuard;
}

export type FoldEditErrorKind = "conflict" | "operationFailed" | "ipc";
