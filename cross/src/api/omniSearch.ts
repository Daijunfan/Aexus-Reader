import { invoke } from "@tauri-apps/api/core";
import type { OmniSearchRequest, OmniSearchResult } from "../types/omniSearch";

export const omniSearchApi = {
  searchOmni: (request: OmniSearchRequest) =>
    invoke<OmniSearchResult>("search_omni", { request }),
};
