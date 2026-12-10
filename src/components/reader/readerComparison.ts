import { createContext } from "react";

/** The primary reader owns progress while an attached notebook follows its page offset. */
export interface AttachedReadingPair {
  attached: boolean;
  primaryID: string;
  referenceID: string;
  primaryPage: number;
  referencePage: number;
  navigate: (documentID: string, page: number) => boolean;
}
export const ReaderComparisonContext = createContext<AttachedReadingPair | null>(null);
