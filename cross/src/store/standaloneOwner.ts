import { createContext } from "react";
import type { StandaloneFileStatus } from "./useAexusStore";

export interface StandaloneDocumentOwner {
  active(): boolean;
  status(): StandaloneFileStatus;
}

export const StandaloneOwnerContext = createContext<StandaloneDocumentOwner | null>(null);
