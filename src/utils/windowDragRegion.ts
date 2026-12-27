import { isTauri } from "@tauri-apps/api/core";
import { getCurrentWindow } from "@tauri-apps/api/window";

export const WINDOW_DRAG_INTERACTIVE_SELECTOR = [
  "button",
  "a",
  "input",
  "textarea",
  "select",
  "option",
  "summary",
  "label",
  '[role="button"]',
  '[role="tab"]',
  '[role="switch"]',
  '[role="checkbox"]',
  '[role="menuitem"]',
  '[role="combobox"]',
  '[role="slider"]',
  '[role="textbox"]',
  '[contenteditable="true"]',
  '[draggable="true"]',
  "[data-no-drag]",
].join(",");

export interface DragTargetLike {
  hasAttribute(name: string): boolean;
  closest(selector: string): unknown;
}

export type WindowDragClassification = "none" | "native" | "delegate";

// Tauri's built-in data-tauri-drag-region listener inspects only e.target directly
// and does not walk ancestors; classifyWindowDragTarget delegates non-interactive
// descendants inside any [data-tauri-drag-region] container without double-firing.
export function classifyWindowDragTarget(target: DragTargetLike | null): WindowDragClassification {
  if (!target) return "none";
  if (target.hasAttribute("data-tauri-drag-region")) return "native";
  if (target.closest(WINDOW_DRAG_INTERACTIVE_SELECTOR)) return "none";
  if (target.closest("[data-tauri-drag-region]")) return "delegate";
  return "none";
}

function resolveEventElement(target: EventTarget | null): Element | null {
  if (target instanceof Element) return target;
  if (target instanceof Node) return target.parentElement;
  return null;
}

export function installWindowDragRegion(targetWindow: Window = window): () => void {
  if (!isTauri()) return () => {};
  const onMouseDown = (event: MouseEvent) => {
    if (
      event.button !== 0 ||
      event.buttons !== 1 ||
      event.defaultPrevented ||
      event.metaKey ||
      event.ctrlKey ||
      event.altKey ||
      event.shiftKey
    ) {
      return;
    }
    const element = resolveEventElement(event.target);
    if (classifyWindowDragTarget(element) !== "delegate") return;
    const win = getCurrentWindow();
    if (event.detail === 2) {
      void win.toggleMaximize().catch(() => {});
    } else {
      void win.startDragging().catch(() => {});
    }
  };
  targetWindow.addEventListener("mousedown", onMouseDown);
  return () => targetWindow.removeEventListener("mousedown", onMouseDown);
}
