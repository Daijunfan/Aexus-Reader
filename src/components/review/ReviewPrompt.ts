import type { Flashcard } from "../../types/aexus";
import { splitClozes, type ClozePart } from "../common/clozeText";
import { sanitizeUnflippedCardTitle, stripMarkdownFormatting } from "./reviewWorkspaceHelpers";

export function headingKey(text: string): string {
  return text.trim()
    .replace(/\s*\(\d+\/\d+\)\s*$/u, "")
    .replace(/(?:(?:\.\.\.|…)\s*)+$/u, "")
    .replace(/\s+/gu, " ")
    .toLocaleLowerCase();
}

export function headingDuplicates(heading: string, body: string): boolean {
  const first = headingKey(heading), second = headingKey(body);
  return !!first && !!second && (second === first || second.startsWith(first));
}

function plain(text: string): string {
  return splitClozes(text).map(part => part.text).join("");
}

/** Match the native prompt without repeating a list title above the same question. */
export function frontPrompt(card: Flashcard): string {
  const title = card.frontTitle.trim();
  const truncated = /(?:\.\.\.|…)$/u.test(title);
  let prompt = card.questionMode === "titleToContent"
    ? title && !(truncated && card.frontPrompt.length > title.length) ? card.frontTitle : card.frontPrompt
    : card.frontPrompt || card.frontTitle;
  const prefix = prompt.trim().replace(/(?:(?:\.\.\.|…)\s*)+$/u, "");
  if (prefix === prompt.trim() || !prefix) return prompt;
  const body = plain(card.backContent).trim();
  if (body.length <= prefix.length || !body.toLocaleLowerCase().startsWith(prefix.toLocaleLowerCase())) return prompt;
  let end = prefix.length;
  while (end < body.length) {
    const character = String.fromCodePoint(body.codePointAt(end)!);
    if (!/^[\p{L}\p{N}'’\-]$/u.test(character)) break;
    end += character.length;
  }
  prompt = body.slice(0, end).trim();
  return body.slice(end).trim() ? prompt + "…" : prompt;
}

export function clozeHeading(card: Flashcard, parts: ClozePart[], revealed: boolean): string {
  const body = parts.map(part => part.text).join("");
  const masked = parts.map(part => part.group === undefined ? part.text : "[…]").join("");
  const plainTitle = plain(card.frontTitle);
  const strippedTitle = stripMarkdownFormatting(plainTitle);
  const strippedBody = stripMarkdownFormatting(body);
  if (
    !card.frontTitle
    || headingDuplicates(card.frontTitle, body)
    || headingDuplicates(plainTitle, body)
    || headingDuplicates(strippedTitle, strippedBody)
    || headingDuplicates(card.frontTitle, masked)
  ) return "";
  if (!revealed) {
    const trimmed = card.frontTitle.trim();
    const sanitized = sanitizeUnflippedCardTitle(card.frontTitle, card.frontPrompt, card.clozeMarkup, card.backContent);
    if (sanitized !== trimmed) return "";
    return card.frontTitle;
  }
  if (card.frontTitle.includes("{{")) return plain(card.frontTitle);
  if (card.frontTitle.includes("[…]") || card.frontTitle.includes("[...]")) return body.split("\n")[0] || body;
  return card.frontTitle;
}

export function suppressFrontOnBack(prompt: string, answer: string, cloze: boolean, revealed: boolean): boolean {
  return revealed && !cloze && headingDuplicates(prompt, answer) && headingKey(answer).length > headingKey(prompt).length;
}

function normalizeBlock(text: string): string {
  return plain(text).replace(/\r\n?/g, "\n").replace(/[ \t]+$/gm, "").trim();
}

/** Remove whole repeated paragraphs only. A shared prefix or math delimiter is part of the answer. */
export function answerText(body: string, heading: string, cloze: string, comments: string[]) {
  let source = body.replace(/\r\n?/g, "\n");
  if (cloze) {
    const normBody = normalizeBlock(source);
    const normCloze = normalizeBlock(cloze);
    if (!normBody || (normCloze && (normBody === normCloze || normCloze.includes(normBody)))) return "";
    if (normCloze && normBody.startsWith(normCloze)) {
      source = normBody.slice(normCloze.length).trim();
    }
  }
  const omit = new Set(comments.map(text => text.trim()).filter(Boolean));
  const hasMath = /\$|\\(?:[([\]]|frac|sum|int|begin\{|end\{)/.test(source);
  if (cloze && !hasMath) {
    for (const line of plain(cloze).replace(/\r\n?/g, "\n").split("\n")) {
      const trimmed = line.trim();
      if (trimmed) omit.add(trimmed);
    }
  }
  const title = headingKey(heading);
  const lines = source.split("\n");
  const kept: string[] = [];
  let fence: { char: string; len: number } | null = null;
  for (const rawLine of lines) {
    const trimmed = rawLine.trim();
    const fenceMatch = rawLine.match(/^\s*(`{3,}|~{3,})/);
    if (fence) {
      kept.push(rawLine);
      if (fenceMatch && fenceMatch[1][0] === fence.char && fenceMatch[1].length >= fence.len && trimmed === fenceMatch[1]) {
        fence = null;
      }
      continue;
    }
    if (fenceMatch) {
      fence = { char: fenceMatch[1][0], len: fenceMatch[1].length };
      kept.push(rawLine);
      continue;
    }
    if (!trimmed) {
      kept.push("");
      continue;
    }
    if (omit.has(trimmed) || (title && headingKey(trimmed) === title)) continue;
    kept.push(rawLine);
  }
  return kept.join("\n").replace(/^\n+|\n+$/g, "").replace(/\n{3,}/g, "\n\n");
}
