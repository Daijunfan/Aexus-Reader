import type { ExcerptInsertionMode } from "../../types/aexus";
import type { ReaderGlyphKind } from "../common/ReaderGlyph";

export const GLOBAL_EXCERPT_INSERTION_MODE_KEY = "excerpt.default-insertion-mode";
export const NATIVE_EXCERPT_INSERTION_MODE_KEY = "excerpt.default_insertion_mode";

export function resolveGlobalInsertionMode(settings: Record<string, string>): ExcerptInsertionMode {
  const value = settings[GLOBAL_EXCERPT_INSERTION_MODE_KEY] ?? settings[NATIVE_EXCERPT_INSERTION_MODE_KEY];
  return excerptInsertionModes.find(mode => mode.id === value)?.id ?? "sibling";
}

interface Mode {
  id: ExcerptInsertionMode;
  icon: ReaderGlyphKind;
  shortLabel: [string, string];
  title: [string, string];
  subtitle: [string, string];
}

export const excerptInsertionModes: readonly Mode[] = [
  { id: "sibling", icon: "addSibling", shortLabel: ["并列", "Sibling"], title: ["全局并列", "Global Sibling"],
    subtitle: ["排在选中卡片之后，连续摘录保持同级", "Place after the selected card at the same level"] },
  { id: "child", icon: "addChild", shortLabel: ["子级", "Child"], title: ["全局子级", "Global Child"],
    subtitle: ["保留选中卡片，连续摘录都放在它下面", "Keep the parent selected for the next excerpt"] },
  { id: "root", icon: "mindMapTree", shortLabel: ["根分支", "Root"], title: ["全局根分支", "Global Root"],
    subtitle: ["直接连接到当前工作表的中心主题", "Connect directly to the sheet’s central topic"] },
  { id: "floating", icon: "focus", shortLabel: ["浮动", "Floating"], title: ["全局浮动", "Global Float"],
    subtitle: ["独立放在画布上，稍后可拖动归类", "Place separately and drag into a branch later"] },
];
