export type AiEngineStatus = "ready" | "broken" | "missing";

export type AiEngineKind =
  | "codex"
  | "claude"
  | "agy"
  | "deepseekharness"
  | "pi"
  | "cline"
  | "kilocode"
  | "custom";

export interface AiEngineInfo {
  id: string;
  name: string;
  kind: AiEngineKind | string;
  binaryPath?: string | null;
  status: AiEngineStatus;
  version?: string | null;
  healthError?: string | null;
  supportsResume: boolean;
  supportsStreaming: boolean;
  isCustom: boolean;
  defaultModels: string[];
  customProfile?: AiCustomEngineProfile | null;
}

export interface AiCustomEngineProfile {
  id: string;
  name: string;
  command: string;
  args: string[];
  promptArgMode: "arg" | "stdin";
  env?: Record<string, string>;
}

export type AiPermissionPreset = "full" | "scoped" | "readOnly" | "custom";
export type AiPageScopeMode = "all" | "allowOnly" | "deny";

export interface AiPageScope {
  mode: AiPageScopeMode;
  ranges: string;
  documentId?: string | null;
}

export interface AiCapabilities {
  read: boolean;
  excerpt: boolean;
  outline: boolean;
  mindmap: boolean;
  studyset: boolean;
}

export interface AiPermissionPolicy {
  preset: AiPermissionPreset;
  pageScope: AiPageScope;
  capabilities: AiCapabilities;
}

export type AiSessionScopeKind = "global" | "document" | "study";

export interface AiSession {
  id: string;
  title: string;
  scopeKind: AiSessionScopeKind;
  scopeId: string | null;
  engineId: string;
  model: string | null;
  nativeSessionId: string | null;
  permission: AiPermissionPolicy;
  createdAt: string;
  updatedAt: string;
}

export interface AiCreateSessionInput {
  title?: string;
  scopeKind?: AiSessionScopeKind;
  scopeId?: string | null;
  engineId?: string;
  model?: string | null;
  permission?: AiPermissionPolicy;
}

export interface AiUpdateSessionPatch {
  title?: string;
  scopeKind?: AiSessionScopeKind;
  scopeId?: string | null;
  engineId?: string;
  model?: string | null;
  permission?: AiPermissionPolicy;
}

export type AiToolCallStatus = "running" | "success" | "denied" | "error";

export interface AiToolCall {
  id: string;
  name: string;
  summary: string;
  command?: string | null;
  output?: string | null;
  status: AiToolCallStatus;
}

export type AiDeepLinkKind = "document" | "study" | "mindmap" | "toc";

export interface AiDeepLink {
  kind: AiDeepLinkKind;
  label: string;
  documentId?: string | null;
  pageIndex?: number | null;
  studySetId?: string | null;
  nodeId?: string | null;
}

export type AiWorkspaceKind = "library" | "document" | "study" | "review" | "workbook";

export type AiLibrarySection = "documents" | "studySets" | "review" | "versions" | "backup" | "trash";

export interface AiSelectedLibraryItem {
  id: string;
  kind: "document" | "study";
  title: string;
}

export interface AiActiveReviewCard {
  cardId: string;
  deckName: string | null;
  frontTitle: string;
  frontPrompt: string;
  backContent: string;
  clozeMarkup: string;
  flipped: boolean;
  sourceNodeId: string | null;
  documentId: string | null;
  pageIndex: number | null;
}

export interface AiLiveContext {
  workspace: AiWorkspaceKind;
  librarySection?: AiLibrarySection | string | null;
  folderId?: string | null;
  folderName?: string | null;
  activeTag?: string | null;
  selectedItems?: AiSelectedLibraryItem[];
  documentId?: string | null;
  documentTitle?: string | null;
  documentFormat?: string | null;
  pageIndex?: number | null;
  pageCount?: number | null;
  selectionText?: string | null;
  selectionDocumentId?: string | null;
  selectionPageIndex?: number | null;
  activeExcerptId?: string | null;
  activeExcerptText?: string | null;
  studySetId?: string | null;
  studySetTitle?: string | null;
  selectedNodeIds?: string[];
  selectedNodeTitles?: string[];
  reviewDeckName?: string | null;
  activeCard?: AiActiveReviewCard | null;
  workbookPath?: string | null;
}

export type AiMessageRole = "user" | "assistant" | "system";
export type AiMessageStatus = "streaming" | "completed" | "error" | "cancelled";

export interface AiMessage {
  id: string;
  sessionId: string;
  role: AiMessageRole;
  content: string;
  reasoning?: string | null;
  status: AiMessageStatus;
  error?: string | null;
  contextSnapshot?: AiLiveContext | null;
  toolCalls: AiToolCall[];
  deepLinks: AiDeepLink[];
  createdAt: string;
}

export interface AiSendMessageRequest {
  sessionId: string;
  prompt: string;
  context?: AiLiveContext | null;
  quickAction?: string | null;
  attachContext: boolean;
  model?: string | null;
  clientRunId?: string | null;
}

export interface AiSendMessageResponse {
  runId: string;
  sessionId: string;
  sessionTitle?: string | null;
  sessionModel?: string | null;
  userMessage: AiMessage;
  assistantMessage: AiMessage;
}

export interface AiPageScopeValidation {
  valid: boolean;
  normalized: string;
  pageCount?: number | null;
  error?: string | null;
}

export type AiStreamEventKind =
  | "turnStarted"
  | "textDelta"
  | "reasoningDelta"
  | "toolStarted"
  | "toolCompleted"
  | "turnCompleted"
  | "turnError"
  | "turnCancelled";

export interface AiStreamEvent {
  runId: string;
  sessionId: string;
  messageId: string;
  seq: number;
  kind: AiStreamEventKind;
  text?: string | null;
  toolId?: string | null;
  toolName?: string | null;
  toolSummary?: string | null;
  command?: string | null;
  output?: string | null;
  status?: string | null;
  error?: string | null;
  nativeSessionId?: string | null;
  deepLinks?: AiDeepLink[] | null;
}

export type AiDataChangedDomain =
  | "library"
  | "reader"
  | "excerpts"
  | "toc"
  | "annotations"
  | "notes"
  | "mindmap"
  | "layout"
  | "review"
  | "settings";

export interface AiDataChangedEvent {
  domains: AiDataChangedDomain[];
  documentId?: string | null;
  studySetId?: string | null;
}

export const FULL_AI_CAPABILITIES: AiCapabilities = {
  read: true,
  excerpt: true,
  outline: true,
  mindmap: true,
  studyset: true,
};

export const READ_ONLY_AI_CAPABILITIES: AiCapabilities = {
  read: true,
  excerpt: false,
  outline: false,
  mindmap: false,
  studyset: false,
};

export const DEFAULT_AI_PERMISSION_POLICY: AiPermissionPolicy = {
  preset: "full",
  pageScope: {
    mode: "all",
    ranges: "",
    documentId: null,
  },
  capabilities: { ...FULL_AI_CAPABILITIES },
};

export function createPolicyForPreset(
  preset: AiPermissionPreset,
  current?: AiPermissionPolicy,
  defaultRanges = "1-20",
  documentId?: string | null,
): AiPermissionPolicy {
  switch (preset) {
    case "full":
      return {
        preset: "full",
        pageScope: { mode: "all", ranges: "", documentId: null },
        capabilities: { ...FULL_AI_CAPABILITIES },
      };
    case "scoped": {
      const existingMode = current?.pageScope.mode;
      const mode: AiPageScopeMode = existingMode === "deny" ? "deny" : "allowOnly";
      const ranges = current?.pageScope.ranges.trim() ? current.pageScope.ranges : defaultRanges;
      return {
        preset: "scoped",
        pageScope: { mode, ranges, documentId: current?.pageScope.documentId ?? documentId ?? null },
        capabilities: { ...FULL_AI_CAPABILITIES },
      };
    }
    case "readOnly":
      return {
        preset: "readOnly",
        pageScope: { mode: "all", ranges: "", documentId: null },
        capabilities: { ...READ_ONLY_AI_CAPABILITIES },
      };
    case "custom":
      return current
        ? {
            preset: "custom",
            pageScope: { ...current.pageScope },
            capabilities: { ...current.capabilities },
          }
        : {
            preset: "custom",
            pageScope: { mode: "all", ranges: "", documentId: null },
            capabilities: { ...FULL_AI_CAPABILITIES },
          };
  }
}

export function inferPolicyPreset(policy: AiPermissionPolicy): AiPermissionPreset {
  const { capabilities: c, pageScope: s } = policy;
  const allCap = c.read && c.excerpt && c.outline && c.mindmap && c.studyset;
  const readOnlyCap = c.read && !c.excerpt && !c.outline && !c.mindmap && !c.studyset;
  if (allCap && s.mode === "all") return "full";
  if (allCap && s.mode !== "all") return "scoped";
  if (readOnlyCap && s.mode === "all") return "readOnly";
  return "custom";
}
