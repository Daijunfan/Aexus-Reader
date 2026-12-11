import { useLayoutEffect, useState } from "react";
import type { AppRoute } from "../../store/useAexusStore";

export interface OmniActiveOwner {
  activeStudySetId: string | null;
  activeDocumentId: string | null;
  referenceDocumentId: string | null;
  studyOwner: HTMLElement | null;
  mounted: boolean;
}

/** Read the mounted study's own document state, including when its reader is hidden. */
export function readOmniActiveOwner(route: AppRoute): OmniActiveOwner {
  if (route.kind === "study") {
    const shell = Array.from(document.querySelectorAll<HTMLElement>(".study-shell"))
      .find(element => element.dataset.studySetId === route.studySetId) ?? null;
    return { activeStudySetId: route.studySetId, activeDocumentId: shell?.dataset.activeDocumentId || null,
      referenceDocumentId: shell?.dataset.referenceDocumentId || null, studyOwner: shell,
      mounted: Boolean(shell?.isConnected && shell.getClientRects().length) };
  }
  return { activeStudySetId: route.kind === "review" ? route.studySetId ?? null : null,
    activeDocumentId: route.kind === "document" ? route.documentId : null,
    referenceDocumentId: null, studyOwner: null, mounted: true };
}

function sameOwner(left: OmniActiveOwner, right: OmniActiveOwner) {
  return left.activeStudySetId === right.activeStudySetId && left.activeDocumentId === right.activeDocumentId
    && left.referenceDocumentId === right.referenceDocumentId && left.studyOwner === right.studyOwner && left.mounted === right.mounted;
}

export function useOmniActiveOwner(route: AppRoute, dbPath: string): OmniActiveOwner {
  const [snapshot, setSnapshot] = useState(() => ({ route, dbPath, owner: readOmniActiveOwner(route) }));
  useLayoutEffect(() => {
    const read = () => {
      const owner = readOmniActiveOwner(route);
      setSnapshot(previous => previous.route === route && previous.dbPath === dbPath && sameOwner(previous.owner, owner)
        ? previous : { route, dbPath, owner });
    };
    read();
    const observer = new MutationObserver(read);
    observer.observe(document.body, { childList: true, subtree: true, attributes: true,
      attributeFilter: ["data-study-set-id", "data-active-document-id", "data-reference-document-id"] });
    return () => observer.disconnect();
  }, [route, dbPath]);
  return snapshot.route === route && snapshot.dbPath === dbPath ? snapshot.owner : readOmniActiveOwner(route);
}
