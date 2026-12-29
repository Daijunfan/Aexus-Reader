import type { AexusDocument, CodablePoint } from "../../types/aexus";

export interface PdfPageLink {
  x: number;
  y: number;
  width: number;
  height: number;
  uri?: string;
  targetPage?: number;
}

const LINK_HIT_SLOP = 0.002;

/** Returns the smallest matching PDF link annotation containing `point`, if any. */
export function hitTestPdfLink(
  links: readonly PdfPageLink[],
  point: CodablePoint,
): PdfPageLink | null {
  let best: PdfPageLink | null = null;
  let bestArea = Number.POSITIVE_INFINITY;
  for (const link of links) {
    if (
      point.x >= link.x - LINK_HIT_SLOP &&
      point.x <= link.x + link.width + LINK_HIT_SLOP &&
      point.y >= link.y - LINK_HIT_SLOP &&
      point.y <= link.y + link.height + LINK_HIT_SLOP
    ) {
      const area = link.width * link.height;
      if (area < bestArea) {
        best = link;
        bestArea = area;
      }
    }
  }
  return best;
}

/** Resolves a PDF internal link target page to the active document's 0-based page index. */
export function resolvePdfLinkTargetPage(
  doc: AexusDocument,
  sourceId: string,
  targetSourcePage: number,
): number | null {
  if (!Number.isInteger(targetSourcePage) || targetSourcePage < 0) return null;
  if (!doc.filePath && doc.virtualPDF?.pages.length) {
    const idx = doc.virtualPDF.pages.findIndex(
      (page) => page.documentID === sourceId && page.pageIndex === targetSourcePage,
    );
    return idx >= 0 ? idx : null;
  }
  return targetSourcePage < doc.pageCount ? targetSourcePage : null;
}

/** Builds an accessible tooltip / aria-label for a PDF hyperlink annotation. */
export function pdfLinkLabel(
  link: PdfPageLink,
  formatPage: (oneBasedPage: number) => string,
): string {
  if (link.uri) return link.uri;
  if (typeof link.targetPage === "number" && link.targetPage >= 0) {
    return formatPage(link.targetPage + 1);
  }
  return "";
}
