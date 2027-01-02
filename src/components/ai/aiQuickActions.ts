import type { AiCapabilities, AiLibrarySection, AiLiveContext, AiPermissionPolicy, AiWorkspaceKind } from "../../types/aiAgent";
import { isZeroBasedPageAllowed } from "./aiPageRange";

export interface AiQuickActionSpec {
  id: string;
  labelZh: string;
  labelEn: string;
  promptZh: string;
  promptEn: string;
  requiredCapability: keyof AiCapabilities;
  workspaces: readonly AiWorkspaceKind[];
  librarySections?: readonly AiLibrarySection[];
  excludeLibrarySections?: readonly AiLibrarySection[];
  needsDocument?: boolean;
  needsSelection?: boolean;
  needsMindMapSelection?: boolean;
  needsActiveCard?: boolean;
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
    workspaces: ["study", "workbook"],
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
    id: "organize-folder",
    labelZh: "整理当前文件夹",
    labelEn: "Organize folder",
    promptZh: "请梳理当前文件夹下的文档与学习集，给出清晰的子文件夹分类建议并按需整理归档。",
    promptEn: "Review the documents and study sets in the current folder, suggest a clean hierarchy, and organize them.",
    requiredCapability: "studyset",
    workspaces: ["library"],
    excludeLibrarySections: ["trash", "review", "versions", "backup"],
  },
  {
    id: "batch-tag-classify",
    labelZh: "批量归类打标",
    labelEn: "Batch tag & classify",
    promptZh: "请根据当前选中或可见的文档主题，批量归类并添加统一规范的标签。",
    promptEn: "Classify the selected or visible library items by topic and apply consistent tags in batch.",
    requiredCapability: "studyset",
    workspaces: ["library"],
    excludeLibrarySections: ["trash", "review", "versions", "backup"],
  },
  {
    id: "inspect-review-decks",
    labelZh: "盘点复习牌组",
    labelEn: "Inspect review decks",
    promptZh: "请盘点当前复习卡片组中的到期与薄弱牌组，总结易错知识点并规划今日复习顺序。",
    promptEn: "Inspect my review flashcard decks for due and weak cards, summarize difficult topics, and plan today's review order.",
    requiredCapability: "read",
    workspaces: ["library"],
    librarySections: ["review"],
  },
  {
    id: "generate-deck-flashcards",
    labelZh: "从学习集生成复习卡",
    labelEn: "Generate deck cards",
    promptZh: "请基于文库中的学习集与核心摘录，批量生成或补充高质量问答与填空复习卡到对应牌组。",
    promptEn: "Generate or refresh high-value Q&A and cloze flashcards from my study sets into review decks.",
    requiredCapability: "studyset",
    workspaces: ["library"],
    librarySections: ["review"],
  },
  {
    id: "search-library",
    labelZh: "检索文库",
    labelEn: "Search library",
    promptZh: "请帮我检索文库中相关文档、摘录与学习集，并汇总关键出处。",
    promptEn: "Search my library for relevant documents, excerpts, and study sets, and summarize key sources.",
    requiredCapability: "read",
    workspaces: ["library", "review", "workbook"],
    excludeLibrarySections: ["trash"],
  },
  {
    id: "create-studyset",
    labelZh: "新建学习集",
    labelEn: "New Study Set",
    promptZh: "请根据文库里的相关文档帮我规划并创建一个新的学习集。",
    promptEn: "Plan and create a new study set from relevant documents in my library.",
    requiredCapability: "studyset",
    workspaces: ["library"],
    excludeLibrarySections: ["trash"],
  },
  {
    id: "inspect-trash",
    labelZh: "检查回收站",
    labelEn: "Inspect trash",
    promptZh: "请检查回收站里的文档与学习集清单，帮我判断哪些值得恢复、哪些可以安全清理。",
    promptEn: "Inspect items in Trash and help decide which ones to restore and which can be safely removed.",
    requiredCapability: "read",
    workspaces: ["library"],
  },
  {
    id: "restore-trash",
    labelZh: "恢复选中/全部项",
    labelEn: "Restore items",
    promptZh: "请将回收站中选中的项目（若未选中则列出全部可恢复项并确认后恢复）还原回文库。",
    promptEn: "Restore the selected items from Trash (or list all recoverable items for confirmation).",
    requiredCapability: "studyset",
    workspaces: ["library"],
    librarySections: ["trash"],
  },
  {
    id: "clean-trash",
    labelZh: "清理无用回收项",
    labelEn: "Clean unused trash",
    promptZh: "请盘点回收站中长期无用或重复的残留项，列出清单并在确认后彻底清理。",
    promptEn: "Identify obsolete or duplicate items in Trash and list them for safe cleanup.",
    requiredCapability: "studyset",
    workspaces: ["library"],
    librarySections: ["trash"],
  },
  {
    id: "explain-card",
    labelZh: "解析当前复习卡",
    labelEn: "Explain card",
    promptZh: "请结合原文出处，深入解析当前复习知识点并给出记忆锚点。",
    promptEn: "Explain the current review concept with source context and memory anchors.",
    requiredCapability: "read",
    workspaces: ["review"],
    needsActiveCard: true,
  },
  {
    id: "analyze-weak-cards",
    labelZh: "梳理薄弱卡片",
    labelEn: "Review weak cards",
    promptZh: "请梳理当前牌组中容易遗忘或难度较高的薄弱卡片，总结共性易错点并给出巩固建议。",
    promptEn: "Analyze weak or frequently lapsed cards in the current deck and suggest targeted reinforcement.",
    requiredCapability: "read",
    workspaces: ["review"],
  },
];

const CAPABILITY_LABELS: Record<keyof AiCapabilities, readonly [string, string]> = {
  read: ["读取内容", "Read content"],
  excerpt: ["创建/修改摘录", "Create/edit excerpts"],
  outline: ["生成/修改目录", "Edit table of contents"],
  mindmap: ["操作思维导图", "Edit mind map"],
  studyset: ["文库与学习集管理", "Library, study sets & review"],
};

function matchesLibrarySection(action: AiQuickActionSpec, context: AiLiveContext): boolean {
  if (context.workspace !== "library") return true;
  const section = (context.librarySection || "documents") as AiLibrarySection;
  if (action.librarySections && !action.librarySections.includes(section)) return false;
  if (action.excludeLibrarySections && action.excludeLibrarySections.includes(section)) return false;
  return true;
}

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
  const matching = AI_QUICK_ACTIONS.filter(
    action => action.workspaces.includes(context.workspace) && matchesLibrarySection(action, context),
  );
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
    if (action.needsActiveCard && !context.activeCard) {
      return {
        ...action,
        enabled: false,
        disabledReasonZh: "请先打开一张复习卡",
        disabledReasonEn: "Open a review card first",
      };
    }
    return { ...action, enabled: true };
  });
}

export function getHeroDescription(
  context: AiLiveContext,
  t: (zh: string, en: string) => string,
): string {
  if (context.workspace === "library") {
    if (context.librarySection === "trash") {
      return t(
        "可直接盘点回收站中的文档与学习集，协助恢复重要资料或安全清理残留项。",
        "Inspect trashed documents and study sets to restore important files or clean up unused items safely.",
      );
    }
    if (context.librarySection === "review") {
      return t(
        "可盘点全部复习卡片组与到期队列、梳理薄弱知识点、从学习集批量生成复习卡并检索原文出处。",
        "Inspect review flashcard decks and due queues, identify weak topics, generate cards from study sets, and search source materials.",
      );
    }
    return t(
      "可整理文库文件与文件夹、批量归类打标、全局检索出处、规划新建学习集并检查回收站。",
      "Organize library files and folders, batch-tag documents, search sources, create study sets, and inspect Trash.",
    );
  }
  if (context.workspace === "review") {
    return t(
      "可结合原文解析当前复习卡、梳理薄弱知识点、补充新复习卡并随时检索文库出处。",
      "Explain active flashcards with source context, identify weak cards, generate new cards, and search your library.",
    );
  }
  if (context.workspace === "study") {
    return t(
      "可同步读取学习集文档与思维导图，执行摘录、生成目录、整理选中分支与创建复习卡。",
      "Reads your study documents and mind map to create excerpts, refine TOCs, organize branches, and generate flashcards.",
    );
  }
  if (context.workspace === "workbook") {
    return t(
      "可协助整理独立脑图分支结构、梳理核心脉络并检索关联文库资料。",
      "Helps reorganize standalone mind map branches, synthesize ideas, and search related library materials.",
    );
  }
  return t(
    "可直接读取当前文档页面与选区，执行结构化摘录、生成目录、导出思维导图与加入学习集。",
    "Reads your active document and selection to create excerpts, build TOCs, export mind maps, and organize study sets.",
  );
}

export function getComposerPlaceholder(
  context: AiLiveContext,
  t: (zh: string, en: string) => string,
): string {
  if (context.workspace === "library") {
    if (context.librarySection === "trash") {
      return t("输入指令（如：检查回收站里有哪些可恢复的 PDF）…", "Give a command (e.g. list recoverable PDFs in Trash)…");
    }
    if (context.librarySection === "review") {
      return t("输入复习卡组指令（如：盘点到期牌组并规划今日复习计划）…", "Ask about your review decks (e.g. prioritize due flashcards for today)…");
    }
    return t("输入文库整理指令（如：把当前文件夹按主题归类打标）…", "Ask AI to organize your library (e.g. group and tag this folder)…");
  }
  if (context.workspace === "review") {
    return t("针对当前复习卡提问，或让 AI 梳理薄弱知识点…", "Ask about the active flashcard or review weak concepts…");
  }
  if (context.workspace === "study") {
    return t("向 AI 提问，或输入指令（如：整理选中分支并生成复习卡）…", "Ask AI or give a command (e.g. organize selected branch into flashcards)…");
  }
  if (context.workspace === "workbook") {
    return t("输入脑图整理指令，或让 AI 检索关联资料…", "Ask AI to organize mind map branches or search related notes…");
  }
  return t("向 AI 提问，或输入指令（如：把本章导成脑图）…", "Ask AI or give a command (e.g. turn this chapter into a mind map)…");
}
