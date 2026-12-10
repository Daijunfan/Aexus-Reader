import { onScreen } from "../study/workspaceSnapshotEvidence";
import { importedContent } from "./liveElements";

/** Only mounted PDF/EPUB snapshot readers offer the two mutually exclusive page modes. */
export function snapshotAppearanceReady(dialog: Element) {
  const panel = dialog.querySelector<HTMLElement>(".ax-reading-panel");
  if (!panel || panel.getAttribute("aria-busy") !== "false" || !onScreen(panel)) return false;
  const error = panel.querySelector('[role="alert"]');
  if (error) throw new Error("Reading appearance did not load: " + error.textContent);
  const modes = panel.querySelector(".ax-read-segments");
  return modes?.querySelectorAll('button[aria-pressed="true"]:enabled').length === 1 &&
    modes.querySelectorAll("button[aria-pressed]:enabled").length === 2;
}

/** A temporarily unanchored record can become visible again after the next map paint. */
export function assertNoOtherSnapshotDialog(expected?: HTMLElement) {
  for (const panel of document.querySelectorAll<HTMLElement>('dialog[open],[role="dialog"],[aria-modal="true"]')) {
    if (panel === expected || expected?.contains(panel) || panel.closest(importedContent)) continue;
    if (panel.matches("dialog[open],form[data-map-record]") || onScreen(panel))
      throw new Error("Another workspace dialog is still mounted: " +
        (panel.dataset.mapStudyScene ?? panel.getAttribute("aria-label") ?? panel.className));
  }
}

export function excerptOverflow(host: HTMLElement) {
  const anchors = Array.from(host.querySelectorAll<HTMLButtonElement>(
    '.ar-reader [data-excerpt-action="overflow"][aria-expanded="true"][aria-controls]',
  )).filter(onScreen);
  if (anchors.length !== 1) return null;
  const id = anchors[0].getAttribute("aria-controls");
  if (!id) return null;
  const matches = document.querySelectorAll<HTMLElement>("#" + CSS.escape(id));
  const panel = matches[0];
  return matches.length === 1 && panel.matches('.ar-excerpt-menu[role="menu"][data-excerpt-overflow="true"]') &&
    (panel.parentElement === document.body || host.contains(panel)) && onScreen(panel) ? panel : null;
}
