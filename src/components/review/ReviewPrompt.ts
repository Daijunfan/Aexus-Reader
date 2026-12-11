import type { Flashcard } from "../../types/aexus";
import { splitClozes, type ClozePart } from "../common/clozeText";

export function headingKey(text: string): string {
  return text.trim().replace(/(?:(?:\.\.\.|…)\s*)+$/u, "").replace(/\s+/gu, " ").toLocaleLowerCase();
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
  if (!card.frontTitle || headingDuplicates(card.frontTitle, body) || headingDuplicates(card.frontTitle, masked)) return "";
  if (!revealed) return card.frontTitle;
  if (card.frontTitle.includes("{{")) return plain(card.frontTitle);
  if (card.frontTitle.includes("[…]") || card.frontTitle.includes("[...]")) return body.split("\n")[0] || body;
  return card.frontTitle;
}

export function suppressFrontOnBack(prompt: string, answer: string, cloze: boolean, revealed: boolean): boolean {
  return revealed && !cloze && headingDuplicates(prompt, answer) && headingKey(answer).length > headingKey(prompt).length;
}
