import type { AiCapabilities, AiLiveContext, AiPermissionPolicy, AiWorkspaceKind } from "../../types/aiAgent";
import { isZeroBasedPageAllowed } from "./aiPageRange";

export interface AiQuickActionSpec {
  id: string;
  labelZh: string;
  labelEn: string;
  promptZh: string;
  promptEn: string;
  requiredCapability: keyof AiCapabilities;
  workspaces: readonly AiWorkspaceKind[];
  needsDocument?: boolean;
  needsSelection?: boolean;
  needsMindMapSelection?: boolean;
}

export interface ResolvedAiQuickAction extends AiQuickActionSpec {
  enabled: boolean;
  disabledReasonZh?: string;
  disabledReasonEn?: string;
}

export const AI_QUICK_ACTIONS: readonly AiQuickActionSpec[] = [
  {
    id: "excerpt-current",
    labelZh: "摘录当前内容",
    labelEn: "Excerpt current",
    promptZh: "请把当前页面或选中内容提炼成结构化摘录并保存到当前文档。",
    promptEn: "Extract the current page or selected text into a structured excerpt on this document.",
    requiredCapability: "excerpt",
    workspaces: ["document", "study"],
    needsDocument: true,
  },
  {
    id: "generate-toc",
    labelZh: "生成/优化目录",
    labelEn: "Generate / refine TOC",
    promptZh: "请阅读当前文档结构，为当前文档生成或优化清晰的分级目录。",
    promptEn: "Inspect this document and generate or refine a clean hierarchical table of contents.",
    requiredCapability: "outline",
    workspaces: ["document", "study"],
    needsDocument: true,
  },
  {
    id: "to-mindmap",
    labelZh: "导成思维导图",
    labelEn: "Export to Mind Map",
    promptZh: "请提炼当前文档核心脉络，并导入生成清晰的多级思维导图。",
    promptEn: "Synthesize the key structure of the current document and import it as a multi-level mind map.",
    requiredCapability: "mindmap",
    workspaces: ["document", "study"],
    needsDocument: true,
  },
  {
    id: "add-to-studyset",
    labelZh: "加入学习集",
    labelEn: "Add to Study Set",
    promptZh: "请将当前文档加入合适的学习集（若不存在则新建），并整理初始学习脉络。",
    promptEn: "Attach the current document to a matching study set (or create one) and prepare an initial study structure.",
    requiredCapability: "studyset",
    workspaces: ["document"],
    needsDocument: true,
  },
  {
    id: "organize-branch",
    labelZh: "整理选中分支",
    labelEn: "Organize branch",
    promptZh: "请梳理当前选中的思维导图分支，优化层级、合并冗余并补充关键关联。",
    promptEn: "Reorganize the selected mind map branch, improve hierarchy, and clarify key relationships.",
    requiredCapability: "mindmap",
    workspaces: ["study"],
    needsMindMapSelection: true,
  },
  {
    id: "generate-flashcards",
    labelZh: "生成复习卡",
    labelEn: "Generate flashcards",
    promptZh: "请基于当前学习内容提炼高价值问答或填空复习卡并同步到复习队列。",
    promptEn: "Generate high-value Q&A or cloze review cards from the current study content and sync to review.",
    requiredCapability: "studyset",
    workspaces: ["study", "review"],
  },
  {
    id: "search-library",
    labelZh: "检索文库",
    labelEn: "Search library",
    promptZh: "请帮我检索文库中相关文档、摘录与学习集，并汇总关键出处。",
    promptEn: "Search my library for relevant documents, excerpts, and study sets, and summarize key sources.",
    requiredCapability: "read",
    workspaces: ["library"],
  },
  {
    id: "create-studyset",
    labelZh: "新建学习集",
    labelEn: "New Study Set",
    promptZh: "请根据文库里的相关文档帮我规划并创建一个新的学习集。",
    promptEn: "Plan and create a new study set from relevant documents in my library.",
    requiredCapability: "studyset",
    workspaces: ["library"],
  },
  {
    id: "explain-card",
    labelZh: "解析当前复习卡",
    labelEn: "Explain card",
    promptZh: "请结合原文出处，深入解析当前复习知识点并给出记忆锚点。",
    promptEn: "Explain the current review concept with source context and memory anchors.",
    requiredCapability: "read",
    workspaces: ["review"],
  },
];

const CAPABILITY_LABELS: Record<keyof AiCapabilities, readonly [string, string]> = {
  read: ["读取内容", "Read content"],
  excerpt: ["创建/修改摘录", "Create/edit excerpts"],
  outline: ["生成/修改目录", "Edit table of contents"],
  mindmap: ["操作思维导图", "Edit mind map"],
  studyset: ["管理学习集与复习卡", "Manage study sets & cards"],
};

export function resolveQuickActions(
  context: AiLiveContext,
  policy: AiPermissionPolicy,
): ResolvedAiQuickAction[] {
  const pageAccess = isZeroBasedPageAllowed(
    policy,
    context.pageIndex,
    context.documentId,
    context.pageCount,
  );
  const matching = AI_QUICK_ACTIONS.filter(action => action.workspaces.includes(context.workspace));
  return matching.map(action => {
    if (!policy.capabilities[action.requiredCapability]) {
      const [zhCap, enCap] = CAPABILITY_LABELS[action.requiredCapability];
      return {
        ...action,
        enabled: false,
        disabledReasonZh: `当前权限已关闭「${zhCap}」`,
        disabledReasonEn: `Disabled by policy (${enCap})`,
      };
    }
    if (action.needsDocument && !context.documentId) {
      return {
        ...action,
        enabled: false,
        disabledReasonZh: "请先打开一篇文档",
        disabledReasonEn: "Open a document first",
      };
    }
    if (action.needsDocument && !pageAccess.allowed && action.id === "excerpt-current") {
      return {
        ...action,
        enabled: false,
        disabledReasonZh: pageAccess.pageNumber
          ? `第 ${pageAccess.pageNumber} 页受权限策略屏蔽`
          : "当前页受权限策略屏蔽",
        disabledReasonEn: pageAccess.pageNumber
          ? `Page ${pageAccess.pageNumber} is blocked by policy`
          : "Current page is blocked by policy",
      };
    }
    if (action.needsMindMapSelection && !(context.selectedNodeIds?.length)) {
      return {
        ...action,
        enabled: false,
        disabledReasonZh: "请先在脑图中选中节点",
        disabledReasonEn: "Select a mind map node first",
      };
    }
    return { ...action, enabled: true };
  });
}
