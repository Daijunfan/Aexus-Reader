import type { TextPair } from "../../store/i18n";
import type { Sheet } from "../../types/aexus";
import type { CodeLanguage } from "./LiveCodeEditor";

// Match LiveCodeController debounce and undo-burst semantics in the native reader.
export const liveCodeSyncDelayMs = 150;
export const liveCodeUndoBurstMs = 1200;
export const liveCodeSceneTimeoutMs = 4000;
export const liveCodeSceneFrameMs = 16;

export function sameAppliedSheet(a: Sheet, b: Sheet): boolean {
  if (a === b) return true;
  const keys = Object.keys(a) as (keyof Sheet)[];
  return (keys.length === Object.keys(b).length && keys.every(key => a[key] === b[key])) ||
    JSON.stringify(a) === JSON.stringify(b);
}
export const liveCodeError = (error: unknown) => error instanceof Error ? error.message : String(error);

type CodeIssue = { message: string; show?: boolean };

export function checkLiveCodeSyntax(source: string, format: CodeLanguage, t: TextPair): CodeIssue | undefined {
  if (!source.trim()) return {message:t("请输入中心主题后同步。", "Enter a central topic to sync.")};
  const lines = source.replace(/^\uFEFF/,"").split(/\r\n?|\n/).map(line => line.trim());
  if (format === "mermaid") {
    const statements = lines.filter(line => line && !line.startsWith("%%") && !line.startsWith("```"));
    if (statements[0] !== "mindmap" || statements.length < 2) {
      return {message:t("Mermaid 代码需要 mindmap 声明和中心主题。", "Mermaid needs a mindmap declaration and a central topic.")};
    }
    return;
  }
  const first = lines.findIndex(Boolean);
  let bodyStart = first;
  if (lines[first] === "---") {
    const close = lines.indexOf("---", first + 1);
    if (close < 0) return {message:t("请补全前置配置与中心主题。", "Complete the front matter and central topic.")};
    bodyStart = close + 1;
  }
  let fence = "", inMath = false, sections = 0, sectionStarted = false, hasTopic = false;
  // The native Markdown reader treats separators inside fenced code and display math as content.
  for (const line of lines.slice(bodyStart)) {
    if (!line) continue;
    if (!inMath) {
      if (fence && line.startsWith(fence)) fence = "";
      else if (!fence && (line.startsWith("```") || line.startsWith("~~~"))) fence = line.slice(0,3);
    }
    if (!fence && line === "$$") inMath = !inMath;
    if (!fence && !inMath && (line === "---" || line === "***")) {
      sectionStarted = false;
      continue;
    }
    if (!sectionStarted) {
      sectionStarted = true;
      if (++sections > 1) {
        return {show:true, message:t(
          "这段 Markdown 包含多个工作表。当前编辑器只编辑一张，草稿已保留。请保留要应用的单个工作表，或将完整源码另存为 .md。",
          "This Markdown contains multiple sheets. Your draft is intact. Keep one sheet to apply it here, or save the complete source as .md."
        )};
      }
    }
    const title = line.replace(/^#{1,6}(?:\s+|$)|^[-*+](?:\s+|$)/,"").replace(/^\[[ xX]\]\s*/,"").trim();
    if (title && !title.startsWith(">")) hasTopic = true;
  }
  if (!hasTopic) return {message:t("请输入中心主题后同步。", "Enter a central topic to sync.")};
}

