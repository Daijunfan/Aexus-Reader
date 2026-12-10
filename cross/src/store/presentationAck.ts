import { invoke } from "@tauri-apps/api/core";
import type { PresentationRequest } from "../types/presentation";

type RequestId = Pick<PresentationRequest, "id">;

// The native PresentationHost waits for one window response at a time. A later
// native delivery means its previous request is no longer the active owner.
let pending: { id: string; timer: number } | null = null;

export function nativePresentationPending(request: RequestId): boolean {
  return pending?.id === request.id;
}

export function finishPresentation(request: RequestId, applied: boolean, error?: string): void {
  if (!pending || pending.id !== request.id) return;
  window.clearTimeout(pending.timer);
  pending = null;
  window.removeEventListener("pagehide", clearNativePresentations);
  void invoke("acknowledge_presentation", {
    requestId: request.id,
    applied,
    ...(applied ? {} : { error: error?.trim() || "The requested surface could not apply the change." }),
  }).catch(cause => {
    // Rust reports a lost webview or expired waiter to the original CLI caller.
    console.warn("Could not deliver the presentation acknowledgement", cause);
  });
}

export function trackNativePresentation(request: PresentationRequest): boolean {
  if (nativePresentationPending(request)) return false;
  if (pending) finishPresentation(pending, false, "A subsequent native request superseded this request.");
  // The synchronous CLI waits five seconds. Leave time for the return IPC.
  const timer = window.setTimeout(() => {
    finishPresentation(request, false, "The target surface did not confirm its state in time.");
  }, 4700);
  pending = { id: request.id, timer };
  window.addEventListener("pagehide", clearNativePresentations);
  return true;
}

export function clearNativePresentations(): void {
  if (pending) finishPresentation(pending, false, "The desktop window closed before the surface confirmed its state.");
}
