import type { ExcerptInsertionMode } from "../../types/aexus";
import type { ReaderGlyphKind } from "../common/ReaderGlyph";

interface Mode {
  id: ExcerptInsertionMode;
  icon: ReaderGlyphKind;
  shortLabel: [string, string];
  title: [string, string];
  subtitle: [string, string];
}

export const excerptInsertionModes: readonly Mode[] = [
  { id: "sibling", icon: "addSibling", shortLabel: ["同级", "Sibling"], title: ["添加到同级", "Add as sibling"],
    subtitle: ["排在选中卡片之后，连续摘录保持同级", "Place after the selected card at the same level"] },
  { id: "child", icon: "addChild", shortLabel: ["子级", "Child"], title: ["添加到子级", "Add as child"],
    subtitle: ["保留选中卡片，连续摘录都放在它下面", "Keep the parent selected for the next excerpt"] },
  { id: "root", icon: "mindMapTree", shortLabel: ["根分支", "Root"], title: ["添加到根分支", "Add a root branch"],
    subtitle: ["直接连接到当前工作表的中心主题", "Connect directly to the sheet’s central topic"] },
  { id: "floating", icon: "focus", shortLabel: ["浮动", "Floating"], title: ["添加为浮动主题", "Add a floating topic"],
    subtitle: ["独立放在画布上，稍后可拖动归类", "Place separately and drag into a branch later"] },
];
