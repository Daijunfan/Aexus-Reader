const FOCUSABLE_SELECTOR = [
  'a[href]',
  'button:not([disabled])',
  'input:not([disabled]):not([type="hidden"])',
  'select:not([disabled])',
  'textarea:not([disabled])',
  '[tabindex]:not([tabindex="-1"])',
].join(",");

export function listFocusableElements(container: HTMLElement | null): HTMLElement[] {
  if (!container) return [];
  return Array.from(container.querySelectorAll<HTMLElement>(FOCUSABLE_SELECTOR)).filter(
    el => !el.closest('[hidden],[inert],[aria-hidden="true"]') && el.getClientRects().length > 0,
  );
}

/** Traps Tab / Shift+Tab cycling within a modal dialog container. Returns true when handled. */
export function trapTabFocus(container: HTMLElement | null, event: KeyboardEvent): boolean {
  if (event.key !== "Tab" || !container) return false;
  const items = listFocusableElements(container);
  if (!items.length) {
    event.preventDefault();
    container.focus({ preventScroll: true });
    return true;
  }
  const active = document.activeElement instanceof HTMLElement ? document.activeElement : null;
  const index = active ? items.indexOf(active) : -1;
  const next = event.shiftKey
    ? (index <= 0 ? items[items.length - 1] : items[index - 1])
    : (index < 0 || index >= items.length - 1 ? items[0] : items[index + 1]);
  event.preventDefault();
  event.stopPropagation();
  next.focus({ preventScroll: true });
  return true;
}
