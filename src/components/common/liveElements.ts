/** Explicit application-owned body portals; imported article content stays excluded. */
export const localRoots = ".aexus-shell,body > .study-popup[role=dialog],body > .ax-action-menu[role=menu],body > .ax-select-menu[role=listbox],body > .ax-date-menu,body > .ax-confirm-scrim,body > .ar-excerpt-menu[role=menu][data-excerpt-overflow=true]";
export const importedContent = "iframe,object,embed,.ar-reader-article,.katex,.gs-formula";

const sessionIDs = new WeakMap<Element, string>();
let sequence = 0;

export function identifier(element: Element) {
  const explicit = element.getAttribute("data-control-id") || element.getAttribute("data-accessibility-id") || element.id;
  if (explicit) return explicit;
  let id = sessionIDs.get(element);
  if (!id) {
    id = "control-" + ++sequence;
    sessionIDs.set(element, id);
  }
  return id;
}

export function accessibleLabel(element: HTMLElement) {
  const ids = element.getAttribute("aria-labelledby")?.split(/\s+/) ?? [];
  const referenced = ids.map(id => document.getElementById(id)?.textContent?.trim()).filter(Boolean).join(" ");
  return element.getAttribute("aria-label") || referenced || element.title ||
    element.closest("label")?.textContent?.trim() || element.textContent?.trim().slice(0, 200) || null;
}
