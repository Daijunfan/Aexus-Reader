import type { Sheet, Topic } from "../../types/aexus";
import { detailKey, rawDetail } from "../study/StudyCardModel";
import { entries } from "./workbookEditing";

const CJK_RE = /[\u4e00-\u9fff]/g;
const ALNUM_RE = /[A-Za-z0-9]/g;
const HAS_CJK_RE = /[\u4e00-\u9fff]/;

export interface TitleLinkEntry {
  topicId: string;
  sheetId: string;
  title: string;
  aliases: string[];
}

export interface TitleBacklink {
  sourceTopicId: string;
  sourceSheetId: string;
  sourceTitle: string;
  matchedTerm: string;
  snippet: string;
}

export interface TitleLinkIndex {
  entries: readonly TitleLinkEntry[];
  byTopicId: ReadonlyMap<string, TitleLinkEntry>;
  sheets: readonly Sheet[];
}

function isValidTitleTerm(term: string): boolean {
  const cjkCount = term.match(CJK_RE)?.length ?? 0;
  if (cjkCount >= 2) return true;
  const alnumCount = term.match(ALNUM_RE)?.length ?? 0;
  return alnumCount >= 3;
}

export function extractTitleAliases(title: string): string[] {
  const parts = title.split(/[;；]/);
  const seen = new Set<string>();
  const aliases: string[] = [];
  for (const raw of parts) {
    const cleaned = raw.trim();
    if (!cleaned || !isValidTitleTerm(cleaned)) continue;
    const key = cleaned.toLowerCase();
    if (seen.has(key)) continue;
    seen.add(key);
    aliases.push(cleaned);
  }
  return aliases;
}

export function buildTitleLinkIndex(sheets: readonly Sheet[]): TitleLinkIndex {
  const list: TitleLinkEntry[] = [];
  const byTopicId = new Map<string, TitleLinkEntry>();

  for (const sheet of sheets) {
    for (const { topic } of entries(sheet)) {
      if (topic.id === sheet.root.id) continue;
      const aliases = extractTitleAliases(topic.title);
      if (aliases.length === 0) continue;
      const entry: TitleLinkEntry = {
        topicId: topic.id,
        sheetId: sheet.id,
        title: topic.title,
        aliases,
      };
      list.push(entry);
      byTopicId.set(topic.id, entry);
    }
  }

  return { entries: list, byTopicId, sheets };
}

function escapeRegExp(value: string): string {
  return value.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

function findTermPosition(text: string, term: string): number {
  if (!text) return -1;
  if (HAS_CJK_RE.test(term)) {
    return text.toLowerCase().indexOf(term.toLowerCase());
  }
  const regex = new RegExp(`(?<![A-Za-z0-9])${escapeRegExp(term)}(?![A-Za-z0-9])`, "i");
  const match = regex.exec(text);
  return match ? match.index : -1;
}

function buildSnippet(text: string, index: number, length: number): string {
  const normalized = text.replace(/\s+/g, " ").trim();
  if (!normalized) return "";
  const pos = findTermPosition(normalized, text.slice(index, index + length));
  const startPos = pos >= 0 ? pos : Math.min(index, Math.max(0, normalized.length - 1));
  const before = 24;
  const after = 48;
  const from = Math.max(0, startPos - before);
  const to = Math.min(normalized.length, startPos + length + after);
  const prefix = from > 0 ? "…" : "";
  const suffix = to < normalized.length ? "…" : "";
  return `${prefix}${normalized.slice(from, to).trim()}${suffix}`;
}

function collectSearchableSegments(topic: Topic): string[] {
  const segments: string[] = [];
  if (topic.title.trim()) segments.push(topic.title);
  if (topic.notes.trim()) segments.push(topic.notes);

  const detail = rawDetail(topic);
  if (typeof detail.bodyText === "string" && detail.bodyText.trim() && detail.bodyText !== topic.notes) {
    segments.push(detail.bodyText);
  }
  if (Array.isArray(detail.comments)) {
    for (const block of detail.comments) {
      if (block && typeof block === "object" && !Array.isArray(block)) {
        const content = (block as Record<string, unknown>).content;
        if (typeof content === "string" && content.trim()) segments.push(content);
      }
    }
  }
  return segments;
}

export function findTitleBacklinks(index: TitleLinkIndex, targetTopicId: string): TitleBacklink[] {
  const target = index.byTopicId.get(targetTopicId);
  if (!target || target.aliases.length === 0) return [];

  const sortedAliases = [...target.aliases].sort((a, b) => b.length - a.length);
  const results: TitleBacklink[] = [];
  const seenSources = new Set<string>();

  for (const sheet of index.sheets) {
    for (const { topic } of entries(sheet)) {
      if (topic.id === sheet.root.id || topic.id === targetTopicId || seenSources.has(topic.id)) continue;
      const segments = collectSearchableSegments(topic);
      if (segments.length === 0) continue;

      for (const alias of sortedAliases) {
        let found: { segment: string; pos: number } | null = null;
        for (const segment of segments) {
          const pos = findTermPosition(segment, alias);
          if (pos >= 0) {
            found = { segment, pos };
            break;
          }
        }
        if (found) {
          seenSources.add(topic.id);
          results.push({
            sourceTopicId: topic.id,
            sourceSheetId: sheet.id,
            sourceTitle: topic.title,
            matchedTerm: alias,
            snippet: buildSnippet(found.segment, found.pos, alias.length),
          });
          break;
        }
      }
    }
  }

  return results;
}

export { detailKey };
