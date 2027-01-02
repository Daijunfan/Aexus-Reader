import { Fragment, memo, type ReactNode } from "react";
import { marked, type Token, type Tokens } from "marked";
import { isTauri } from "@tauri-apps/api/core";
import { open as openExternal } from "@tauri-apps/plugin-shell";
import type { Flashcard } from "../../types/aexus";
import { protectMarkdownMath, renderMathHtml, restoreProtectedMathRaw, splitInlineDollarMath, splitProtectedMathSegments, type ProtectedMarkdownMath } from "../reader/markdownMath";
import "../study/StudyCardRich.css";

export type Translate = (zh: string, en: string) => string;

export { useResource } from "../common/useResource";

import { splitClozes, type ClozePart } from "../common/clozeText";
export { splitClozes, type ClozePart } from "../common/clozeText";

export function escapeLatexText(value: string): string {
  return value.replace(/([\\{}$%&#_])/g, "\\$1");
}

export function hasRichMarkdownMarkup(text: string): boolean {
  return /[$\\`~]|\{\{c|\*\*|\*[^*\n]+\*|<u>|<\/u>|^\s*(?:#{1,6}\s|[-*+]\s|\d+\.\s|>\s|---+|===+|\|)/m.test(text);
}

export interface BuiltClozeMarkdown {
  markedSource: string;
  clozePattern: RegExp | null;
  clozeMap: Map<string, { part: ClozePart; index: number }>;
}

export function buildClozeMarkdown(
  parts: ClozePart[],
  isInteractive: (part: ClozePart) => boolean = part => part.group !== undefined,
): BuiltClozeMarkdown {
  let raw = "";
  for (const part of parts) raw += part.text;
  let prefix = "AEXUSCLOZE";
  while (raw.includes(prefix)) prefix += "X";
  const clozeMap = new Map<string, { part: ClozePart; index: number }>();
  let markedSource = "";
  let clozeIdx = 0;
  parts.forEach((part, index) => {
    if (!isInteractive(part)) {
      markedSource += part.text;
      return;
    }
    const token = `${prefix}C${clozeIdx++}E`;
    clozeMap.set(token, { part, index });
    markedSource += token;
  });
  const clozePattern = clozeMap.size ? new RegExp(`(${prefix}C\\d+E)`, "g") : null;
  return { markedSource, clozePattern, clozeMap };
}

export function cardClozes(card: Flashcard) {
  for (const source of [card.clozeMarkup,card.frontPrompt,card.backContent]) {
    if (!source) continue;
    const parts = splitClozes(source);
    if (parts.some(p=>p.group !== undefined)) return parts;
  }
  return splitClozes(card.frontPrompt);
}

function safeHref(raw?: string | null): string | null {
  if (!raw) return null;
  const trimmed = raw.trim();
  if (!trimmed) return null;
  if (trimmed.startsWith("#") || trimmed.startsWith("/")) return trimmed;
  try {
    const url = new URL(trimmed, "https://aexus.invalid/");
    if (["http:", "https:", "mailto:"].includes(url.protocol)) return trimmed;
  } catch {
    return null;
  }
  return null;
}

function renderTextSegments(
  value: string,
  keyPrefix: string,
  protectedMath?: Pick<ProtectedMarkdownMath, "tokens" | "pattern">,
  clozePattern?: RegExp | null,
  renderCloze?: (token: string, key: string) => ReactNode,
  resolveClozeText?: (token: string, inMath?: boolean) => string,
): ReactNode[] {
  const mathParts = splitProtectedMathSegments(value, protectedMath);
  const out: ReactNode[] = [];
  mathParts.forEach((segment, si) => {
    if (segment.kind === "math") {
      const tex = clozePattern && resolveClozeText
        ? segment.tex.replace(clozePattern, tok => resolveClozeText(tok, true))
        : segment.tex;
      const html = renderMathHtml(tex, segment.display);
      out.push(<span key={`${keyPrefix}-m-${si}`} dangerouslySetInnerHTML={{ __html: html }} />);
      return;
    }
    if (!clozePattern || (!renderCloze && !resolveClozeText)) {
      out.push(segment.text);
      return;
    }
    const pieces = segment.text.split(clozePattern);
    pieces.forEach((piece, ci) => {
      if (!piece) return;
      if (ci % 2 === 1) {
        out.push(renderCloze ? renderCloze(piece, `${keyPrefix}-c-${si}-${ci}`) : resolveClozeText!(piece, false));
      } else {
        out.push(piece);
      }
    });
  });
  return out;
}

export const RichText = memo(function RichText({ text }: { text: string }) {
  const segments = splitInlineDollarMath(text);
  return <>{segments.map((segment, i) => {
    if (segment.kind === "math") {
      const html = renderMathHtml(segment.tex, segment.display);
      return <span key={i} dangerouslySetInnerHTML={{ __html: html }} />;
    }
    return <Fragment key={i}>{segment.text.split(/(\n)/).map((line, j) => {
      if (
        !/[A-Za-z]:\\/.test(line) &&
        /^\s*[A-Za-z\\][^=\n]{0,80}=/.test(line) &&
        /\\(?:cdot|frac|sqrt|sum|int|left|right)\b/.test(line)
      ) {
        const html = renderMathHtml(line.trim(), false);
        return <span key={j} dangerouslySetInnerHTML={{ __html: html }} />;
      }
      return <Fragment key={j}>{line.split(/(\*\*[^*\n]+\*\*|`[^`\n]+`)/g).map((s, k) => {
        if (k % 2 === 0) return s;
        if (s.startsWith("**") && s.endsWith("**")) return <strong key={k}>{s.slice(2, -2)}</strong>;
        if (s.startsWith("`") && s.endsWith("`")) return <code key={k}>{s.slice(1, -1)}</code>;
        return s;
      })}</Fragment>;
    })}</Fragment>;
  })}</>;
});

export interface RichMarkdownProps {
  text: string;
  clozePattern?: RegExp | null;
  renderCloze?: (token: string, key: string) => ReactNode;
  resolveClozeText?: (token: string, inMath?: boolean) => string;
}

const BARE_LATEX_LINE_CMD = /\\(?:cdot|frac|sqrt|sum|int|left|right|alpha|beta|gamma|delta|theta|lambda|sigma|omega|times|approx|leq|geq|neq|infty|partial|nabla|vec|hat|bar|mathrm|text)\b/;

function normalizeBareLatexLines(source: string, clozePattern?: RegExp | null): string {
  if (!source.includes("\\")) return source;
  const clozeTest = clozePattern ? new RegExp(clozePattern.source, clozePattern.flags.replace(/g/g, "")) : null;
  const lines = source.split("\n");
  let inFence = false;
  let fenceChar = "";
  let fenceLen = 0;
  let changed = false;
  const mapped = lines.map(line => {
    const trimmed = line.replace(/^ {0,3}/, "");
    if (!inFence) {
      const m = /^(`{3,}|~{3,})/.exec(trimmed);
      if (m && (m[1][0] === "~" || !trimmed.slice(m[1].length).includes("`"))) {
        inFence = true;
        fenceChar = m[1][0];
        fenceLen = m[1].length;
        return line;
      }
    } else {
      let count = 0;
      while (count < trimmed.length && trimmed[count] === fenceChar) count++;
      if (count >= fenceLen && /^[ \t]*$/.test(trimmed.slice(count))) {
        inFence = false;
      }
      return line;
    }
    const clean = line.trim();
    if (
      clean &&
      !clean.includes("$") &&
      !clean.includes("`") &&
      !clean.includes("\\(") &&
      !clean.includes("\\[") &&
      !/[A-Za-z]:\\/.test(clean) &&
      !(clozeTest && clozeTest.test(clean)) &&
      /^[A-Za-z\\][^=\n]{0,80}=/.test(clean) &&
      BARE_LATEX_LINE_CMD.test(clean)
    ) {
      changed = true;
      return `$$${clean}$$`;
    }
    return line;
  });
  return changed ? mapped.join("\n") : source;
}

export const RichMarkdown = memo(function RichMarkdown({ text, clozePattern, renderCloze, resolveClozeText }: RichMarkdownProps) {
  const protectedMath = protectMarkdownMath(normalizeBareLatexLines(text, clozePattern));
  const tokens = marked.lexer(protectedMath.text, { gfm: true, breaks: true });
  const renderPlainWithCloze = (value: string, keyPrefix: string): ReactNode => {
    if (!clozePattern || (!renderCloze && !resolveClozeText)) return value;
    const pieces = value.split(clozePattern);
    if (pieces.length === 1) return value;
    return pieces.map((piece, idx) => {
      if (!piece) return null;
      if (idx % 2 === 1) {
        return renderCloze
          ? <Fragment key={`${keyPrefix}-cz-${idx}`}>{renderCloze(piece, `${keyPrefix}-cz-${idx}`)}</Fragment>
          : resolveClozeText!(piece, false);
      }
      return piece;
    });
  };

  const renderInline = (inlineTokens: Token[] | undefined, keyPrefix: string): ReactNode[] => {
    if (!inlineTokens?.length) return [];
    const out: ReactNode[] = [];
    for (let i = 0; i < inlineTokens.length; i++) {
      const token = inlineTokens[i];
      const key = `${keyPrefix}-${i}`;
      switch (token.type) {
        case "text": {
          const textToken = token as Tokens.Text;
          if (textToken.tokens?.length) {
            out.push(<Fragment key={key}>{renderInline(textToken.tokens, key)}</Fragment>);
          } else {
            out.push(<Fragment key={key}>{renderTextSegments(textToken.text, key, protectedMath, clozePattern, renderCloze, resolveClozeText)}</Fragment>);
          }
          break;
        }
        case "escape":
          out.push(<Fragment key={key}>{renderTextSegments((token as Tokens.Escape).text, key, protectedMath, clozePattern, renderCloze, resolveClozeText)}</Fragment>);
          break;
        case "strong":
          out.push(<strong key={key}>{renderInline((token as Tokens.Strong).tokens, key)}</strong>);
          break;
        case "em":
          out.push(<em key={key}>{renderInline((token as Tokens.Em).tokens, key)}</em>);
          break;
        case "del":
          out.push(<del key={key}>{renderInline((token as Tokens.Del).tokens, key)}</del>);
          break;
        case "codespan":
          out.push(<code key={key}>{renderPlainWithCloze(restoreProtectedMathRaw((token as Tokens.Codespan).text, protectedMath), key)}</code>);
          break;
        case "br":
          out.push(<br key={key} />);
          break;
        case "link": {
          const link = token as Tokens.Link;
          const href = safeHref(link.href);
          const inner = renderInline(link.tokens, key);
          if (!href) {
            out.push(<Fragment key={key}>{inner}</Fragment>);
          } else {
            out.push(
              <a
                key={key}
                href={href}
                title={link.title ?? undefined}
                target="_blank"
                rel="noopener noreferrer"
                onClick={event => {
                  if (/^(?:https?:|mailto:)/i.test(href) && isTauri()) {
                    event.preventDefault();
                    void openExternal(href).catch(() => {});
                  }
                }}
              >
                {inner}
              </a>,
            );
          }
          break;
        }
        case "image": {
          const img = token as Tokens.Image;
          const alt = restoreProtectedMathRaw(img.text, protectedMath);
          const title = img.title ? restoreProtectedMathRaw(img.title, protectedMath) : undefined;
          if (/^data:image\/(?:png|jpeg|gif|webp);base64,/i.test(img.href)) {
            out.push(<img key={key} src={img.href} alt={alt} title={title} />);
          } else {
            out.push(<Fragment key={key}>{alt || restoreProtectedMathRaw(img.raw, protectedMath)}</Fragment>);
          }
          break;
        }
        case "html": {
          const rawHtml = (token as Tokens.HTML).text;
          if (/^<br\s*\/?>$/i.test(rawHtml.trim())) {
            out.push(<br key={key} />);
            break;
          }
          if (/^<u>$/i.test(rawHtml.trim())) {
            const closeIdx = inlineTokens.findIndex((t, idx) => idx > i && t.type === "html" && /^<\/u>$/i.test((t as Tokens.HTML).text.trim()));
            if (closeIdx > i) {
              out.push(<u key={key}>{renderInline(inlineTokens.slice(i + 1, closeIdx), key + "-u")}</u>);
              i = closeIdx;
              break;
            }
          }
          out.push(<Fragment key={key}>{renderTextSegments(rawHtml, key, protectedMath, clozePattern, renderCloze, resolveClozeText)}</Fragment>);
          break;
        }
        default:
          out.push("raw" in token && typeof token.raw === "string"
            ? <Fragment key={key}>{renderPlainWithCloze(token.raw, key)}</Fragment>
            : null);
      }
    }
    return out;
  };

  const renderBlocks = (blockTokens: Token[] | undefined, keyPrefix: string): ReactNode[] => {
    if (!blockTokens?.length) return [];
    return blockTokens.map((token, i) => {
      const key = `${keyPrefix}-${i}`;
      switch (token.type) {
        case "space":
          return null;
        case "heading": {
          const h = token as Tokens.Heading;
          const Tag = (`h${Math.min(6, Math.max(1, h.depth))}`) as "h1" | "h2" | "h3" | "h4" | "h5" | "h6";
          return <Tag key={key}>{renderInline(h.tokens, key)}</Tag>;
        }
        case "paragraph":
          return <p key={key}>{renderInline((token as Tokens.Paragraph).tokens, key)}</p>;
        case "text": {
          const t = token as Tokens.Text;
          return t.tokens?.length
            ? <Fragment key={key}>{renderInline(t.tokens, key)}</Fragment>
            : <Fragment key={key}>{renderTextSegments(t.text, key, protectedMath, clozePattern, renderCloze, resolveClozeText)}</Fragment>;
        }
        case "hr":
          return <hr key={key} />;
        case "blockquote":
          return <blockquote key={key}>{renderBlocks((token as Tokens.Blockquote).tokens, key)}</blockquote>;
        case "code": {
          const code = token as Tokens.Code;
          return (
            <pre key={key}>
              <code className={code.lang ? `language-${code.lang}` : undefined}>{renderPlainWithCloze(restoreProtectedMathRaw(code.text, protectedMath), key)}</code>
            </pre>
          );
        }
        case "list": {
          const list = token as Tokens.List;
          const ListTag = list.ordered ? "ol" : "ul";
          return (
            <ListTag key={key} start={list.ordered && list.start !== 1 ? Number(list.start) : undefined}>
              {list.items.map((item, idx) => (
                <li key={`${key}-li-${idx}`} className={item.task ? "ax-md-task" : undefined}>
                  {item.task ? <>
                    <input type="checkbox" checked={Boolean(item.checked)} disabled readOnly />
                    <div className="ax-md-task-body">{renderBlocks(item.tokens, `${key}-li-${idx}`)}</div>
                  </> : renderBlocks(item.tokens, `${key}-li-${idx}`)}
                </li>
              ))}
            </ListTag>
          );
        }
        case "table": {
          const table = token as Tokens.Table;
          return (
            <div key={key} className="ax-md-table-wrap">
              <table>
                <thead>
                  <tr>
                    {table.header.map((cell, ci) => (
                      <th key={ci} style={table.align[ci] ? { textAlign: table.align[ci]! } : undefined}>
                        {renderInline(cell.tokens, `${key}-th-${ci}`)}
                      </th>
                    ))}
                  </tr>
                </thead>
                <tbody>
                  {table.rows.map((row, ri) => (
                    <tr key={ri}>
                      {row.map((cell, ci) => (
                        <td key={ci} style={table.align[ci] ? { textAlign: table.align[ci]! } : undefined}>
                          {renderInline(cell.tokens, `${key}-td-${ri}-${ci}`)}
                        </td>
                      ))}
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          );
        }
        case "html":
          return <p key={key}>{renderTextSegments((token as Tokens.HTML).text, key, protectedMath, clozePattern, renderCloze, resolveClozeText)}</p>;
        default:
          return null;
      }
    });
  };

  return <div className="ax-rich-md">{renderBlocks(tokens, "md")}</div>;
});
