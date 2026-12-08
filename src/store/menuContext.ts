import { useEffect } from "react";
import { isTauri } from "@tauri-apps/api/core";
import { api } from "../api/tauri";
import { useAexusStore } from "./useAexusStore";

const editable = 'input:not([type=button]):not([type=submit]), textarea, select, [contenteditable]:not([contenteditable="false"]), [role="textbox"]';
const modal = 'dialog[open], [aria-modal="true"], .modal-backdrop, [role="menu"]:not([hidden])';

function visible(selector: string): boolean {
  return Array.from(document.querySelectorAll<HTMLElement>(selector)).some(element =>
    element.getClientRects().length > 0 && !element.closest('[inert], [hidden], [aria-hidden="true"]'));
}

export function useNativeMenuContext(ready: boolean) {
  useEffect(() => {
    if (!ready || !isTauri()) return;
    let disposed = false;
    let frame = 0;
    let sent = "";
    let busy = false;
    let dirty = false;

    async function update() {
      frame = 0;
      if (disposed) return;
      if (busy) { dirty = true; return; }
      const state = useAexusStore.getState();
      const context = {
        route: state.route.kind,
        hasMap: (state.route.kind === "study" || state.route.kind === "workbook") && visible(".mm-workspace"),
        hasDocument: visible(".ar-reader-body"),
        editing: Boolean(document.activeElement?.closest(editable)),
        modal: visible(modal),
      };
      // Reapply after a language change rebuilds the native menu tree.
      const digest = JSON.stringify([state.settings.language, context]);
      if (digest === sent) return;
      busy = true;
      try {
        await api.setMenuContext(context);
        sent = digest;
      } catch (error) {
        // Report once per context even if the reader continues to paint its contents.
        sent = digest;
        if (!disposed) state.showToast(String(error));
      } finally {
        busy = false;
        if (dirty && !disposed) { dirty = false; schedule(); }
      }
    }

    function schedule() {
      if (!disposed && !frame) frame = requestAnimationFrame(() => { void update(); });
    }

    const unsubscribe = useAexusStore.subscribe((state, previous) => {
      if (state.route !== previous.route || state.settings.language !== previous.settings.language) schedule();
    });
    const observer = new MutationObserver(schedule);
    observer.observe(document.body, {
      subtree: true, childList: true, attributes: true,
      attributeFilter: ["open", "role", "hidden", "inert", "aria-modal", "aria-hidden", "style"],
    });
    document.addEventListener("focusin", schedule);
    document.addEventListener("focusout", schedule);
    window.addEventListener("focus", schedule);
    schedule();
    return () => {
      disposed = true;
      cancelAnimationFrame(frame);
      unsubscribe();
      observer.disconnect();
      document.removeEventListener("focusin", schedule);
      document.removeEventListener("focusout", schedule);
      window.removeEventListener("focus", schedule);
    };
  }, [ready]);
}
