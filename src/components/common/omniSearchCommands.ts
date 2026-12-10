import type { TextPair } from "../../store/i18n";
import { THEME_OPTIONS } from "../../types/themePresets";
import type { OmniCommand, OmniContext } from "./omniSearchModel";

/** Native command order and availability; the search service alone matches these bounded texts. */
export function omniCommands(context: OmniContext, t: TextPair): OmniCommand[] {
  const { route, documents, studySets, activeDocumentId, platform } = context;
  const study = route.kind === "study" ? studySets.find(item => item.id === route.studySetId && !item.isTrashed) : undefined;
  const activeDocument = documents.find(item => item.id === activeDocumentId && !item.isTrashed);
  const reference = documents.find(item => item.id === context.referenceDocumentId && !item.isTrashed && study?.documentIDs.includes(item.id));
  const canCompare = Boolean(study && (reference || activeDocument && study.documentIDs.includes(activeDocument.id)
    && documents.some(item => !item.isTrashed && item.id !== activeDocument.id && study.documentIDs.includes(item.id))));
  const mac = platform === "macos", mod = mac ? "⌘" : "Ctrl+";
  const themes = THEME_OPTIONS.map(theme => t(theme.label, theme.englishLabel)).join(" / ");
  const commands: (OmniCommand & { available: boolean })[] = [
    { id: "cmd.cycleTheme", available: true,
      title: t("切换界面模板 (" + themes + ")", "Cycle interface theme (" + themes + ")"),
      description: t("切换至下一种阅读主题", "Switch to the next reading theme") + " (" + (mac ? "⇧⌘T" : "Ctrl+Shift+T") + ")",
      keywords: ["theme", "light", "dark", "gray", "sepia", "green", "主题", "界面模板", "浅色", "暗黑", "灰色", "棕褐色", "绿色", "护眼"] },
    { id: "cmd.splitDocMap", available: Boolean(study),
      title: t("切换为「左脑图 · 右文档」经典分屏", "Show the classic map-left, document-right split"),
      description: t("并排显示脑图与文档", "Show the map and document side by side") + " (" + (mac ? "⌃1" : "Ctrl+1") + ")",
      keywords: ["split", "mindmap", "分屏", "脑图", "双栏"] },
    { id: "cmd.biDocCompare", available: canCompare,
      title: t("开启/关闭双文对照视图", "Toggle document comparison"),
      description: t("并排对照阅读当前学习集中的两篇文档", "Compare two documents in the current study set") + " (" + (mac ? "⌥⌘S" : "Ctrl+Alt+S") + ")",
      keywords: ["compare", "dual", "双文对照", "对照", "并排"] },
    { id: "cmd.splitDocOutline", available: Boolean(study),
      title: t("切换为「文档 + 大纲」结构化模式", "Show the document and outline"),
      description: t("边读文档边用 Tab/⇧Tab 组织层级大纲", "Read and organize the outline with Tab/Shift+Tab") + " (" + (mac ? "⌃4" : "Ctrl+4") + ")",
      keywords: ["outline", "大纲", "结构"] },
    { id: "cmd.startReview", available: Boolean(study),
      title: t("进入复习卡片组（间隔复习）", "Open the spaced review deck"),
      description: t("从脑图与重点挖空同步待复习卡片", "Review cards from map topics and clozes") + " (" + (mac ? "⌃6 / ⇧⌘R" : "Ctrl+6 / Ctrl+Shift+R") + ")",
      keywords: ["review", "fsrs", "anki", "flashcard", "复习", "复习卡片组", "闪卡"] },
    { id: "cmd.toggleRecall", available: Boolean(activeDocument),
      title: t("开启/关闭回忆模式（遮挡荧光笔与挖空）", "Toggle recall masks for highlights and clozes"),
      description: t("遮盖文档荧光笔与卡片重点挖空自测", "Mask highlights and clozes for self-testing") + " (" + (mac ? "⇧Z / ⇧⌘M" : "Shift+Z / Ctrl+Shift+M") + ")",
      keywords: ["recall", "mask", "cloze", "遮挡", "回忆", "挖空"] },
    { id: "cmd.openResearch", available: Boolean(study || activeDocument),
      title: t("打开研究与词典", "Open research and dictionary"),
      description: t("查看词典释义与相关卡片", "View dictionary definitions and related cards") + " (" + (mac ? "⇧S / ⇧⌘D" : "Shift+S / Ctrl+Shift+D") + ")",
      keywords: ["research", "dictionary", "研究", "词典"] },
    { id: "cmd.openShortcuts", available: true,
      title: t("打开快捷键指南", "Open keyboard shortcuts"),
      description: t("查看全部文档、脑图、大纲与复习快捷键", "View document, map, outline and review shortcuts") + " (" + mod + "/)",
      keywords: ["shortcut", "key", "help", "快捷键"] },
  ];
  return commands.filter(command => command.available).map(({ id, title, description, keywords }) => ({ id, title, description, keywords }));
}
