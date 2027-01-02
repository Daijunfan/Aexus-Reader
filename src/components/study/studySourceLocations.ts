import type { CodableRect, Excerpt, Topic } from "../../types/aexus";
import { sourcesFor } from "../mindmap/SourceMerge";

export interface SourceLocation {
  doc: string;
  page: number;
  ex?: string;
  rects?: CodableRect[];
  mediaRange?: Excerpt["mediaRange"];
  anchor?: string;
  headingId?: string;
  headingTitle?: string;
}

function record(value: unknown): value is Record<string, unknown> {
  return !!value && typeof value === "object" && !Array.isArray(value);
}

function sourceRects(raw: unknown) {
  return (Array.isArray(raw) ? raw : [raw]).filter((r): r is CodableRect =>
    record(r) && [r.x, r.y, r.width, r.height].every(n => typeof n === "number" && Number.isFinite(n)) &&
    Number(r.width) > 0 && Number(r.height) > 0);
}

// Match imported Swift UUIDs without folding case-sensitive external IDs.
function key(value: string) {
  return /^[\da-f]{8}(?:-[\da-f]{4}){3}-[\da-f]{12}$/i.test(value) ? value.toLowerCase() : value;
}

/** Build once per catalog. A map selection only walks the selected topic's sources. */
export function indexStudySources(excerpts: readonly Excerpt[]) {
  const byID = new Map<string, Excerpt>();
  const byNode = new Map<string, Excerpt[]>();
  for (const ex of excerpts) {
    byID.set(key(ex.id), ex);
    if (!ex.linkedNodeID) continue;
    const node = key(ex.linkedNodeID);
    const rows = byNode.get(node);
    if (rows) rows.push(ex);
    else byNode.set(node, [ex]);
  }

  return (id: string, topic: Topic): SourceLocation[] => {
    const result: SourceLocation[] = [];
    const seen = new Set<string>();
    function add(
      documentID: unknown,
      pageIndex: unknown,
      excerptID: unknown,
      rects?: CodableRect[],
      anchor?: string,
      headingTitle?: string,
      headingId?: string,
    ) {
      const ref = typeof excerptID === "string" && excerptID ? excerptID : undefined;
      const ex = ref ? byID.get(key(ref)) : undefined;
      const doc = ex?.documentID ?? documentID;
      const stored = typeof pageIndex === "number" ? pageIndex :
        typeof pageIndex === "string" && /^\d+$/.test(pageIndex.trim()) ? Number(pageIndex) : NaN;
      const page = ex?.pageIndex ?? stored;
      if (typeof doc !== "string" || !doc || !Number.isSafeInteger(page) || page < 0) return;
      const sourceID = ex?.id ?? ref;
      const cleanAnchor = !sourceID && typeof anchor === "string" && anchor.trim() ? anchor.trim() : undefined;
      const cleanHeadingId = !sourceID && typeof headingId === "string" && headingId.trim() ? headingId.trim() : undefined;
      const identity = sourceID ? "ex:" + sourceID : "page:" + doc + ":" + page + (cleanHeadingId ? ":h:" + cleanHeadingId : cleanAnchor ? ":" + cleanAnchor : "");
      if (seen.has(identity)) return;
      seen.add(identity);
      // A moved excerpt must never inherit a rectangle from its previous page.
      const fallback = doc === documentID && page === stored ? rects : undefined;
      result.push({
        doc,
        page,
        ex: sourceID,
        rects: ex?.rects.length ? ex.rects : fallback,
        mediaRange: ex?.mediaRange,
        ...(cleanAnchor ? { anchor: cleanAnchor } : {}),
        ...(cleanHeadingId ? { headingId: cleanHeadingId } : {}),
        ...(!sourceID && headingTitle?.trim() ? { headingTitle: headingTitle.trim() } : {}),
      });
    }

    const projections = sourcesFor(topic);
    const topicHeadingId = typeof topic.extras.aexusHeadingID === "string" && topic.extras.aexusHeadingID.trim()
      ? topic.extras.aexusHeadingID.trim()
      : undefined;
    const topicAnchor = typeof topic.extras.aexusHeadingAnchor === "string" && topic.extras.aexusHeadingAnchor.trim()
      ? topic.extras.aexusHeadingAnchor.trim()
      : topicHeadingId;
    for (const { extras } of projections) {
      const rects = sourceRects(extras.rects);
      const headingId = typeof extras.aexusHeadingID === "string" && extras.aexusHeadingID.trim()
        ? extras.aexusHeadingID.trim()
        : topicHeadingId;
      const anchor = typeof extras.aexusHeadingAnchor === "string" && extras.aexusHeadingAnchor.trim()
        ? extras.aexusHeadingAnchor.trim()
        : headingId ?? topicAnchor;
      add(extras.aexusDocumentID, extras.aexusPageIndex, extras.aexusExcerptID,
        rects.length ? rects : sourceRects(extras.highlightRect ?? extras.aexusRect), anchor, topic.title, headingId);
    }
    const details = topic.extras["aexus.margin.nodeDetails"];
    if (record(details)) {
      if (!projections.length || details.excerptID)
        add(details.documentID, details.pageIndex, details.excerptID, sourceRects(details.highlightRect), topicAnchor, topic.title, topicHeadingId);
      if (Array.isArray(details.mergedExcerptIDs))
        for (const ref of details.mergedExcerptIDs) add(undefined, undefined, ref);
    }
    for (const ex of byNode.get(key(id)) ?? []) add(ex.documentID, ex.pageIndex, ex.id);
    if (result.length < 2) return result;
    const captured = new Set(result.filter(item => item.ex).map(item => item.doc + ":" + item.page));
    return result.filter(item => item.ex || item.rects?.length || !captured.has(item.doc + ":" + item.page));
  };
}
