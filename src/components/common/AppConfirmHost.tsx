import { useEffect, useId, useLayoutEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { AlertTriangle, Info } from "lucide-react";
import type { ConfirmOptions } from "../../api/confirmAction";
import { useDialogImeGuard } from "./useDialogImeGuard";
import { trapTabFocus } from "./focusTrap";
import "./AppConfirmHost.css";

interface ConfirmRequest extends ConfirmOptions {
  resolve: (accepted: boolean) => void;
}

let activeConfirmListener: ((req: ConfirmRequest | null) => void) | null = null;
let pendingConfirmRequest: ConfirmRequest | null = null;

export function openAppConfirm(options: ConfirmOptions): Promise<boolean> {
  if (!activeConfirmListener || typeof document === "undefined") {
    return Promise.resolve(false);
  }
  if (pendingConfirmRequest) {
    pendingConfirmRequest.resolve(false);
    pendingConfirmRequest = null;
  }
  return new Promise(resolve => {
    const req: ConfirmRequest = { ...options, resolve };
    pendingConfirmRequest = req;
    activeConfirmListener?.(req);
  });
}

export function AppConfirmHost() {
  const [request, setRequest] = useState<ConfirmRequest | null>(null);
  const titleId = useId();
  const bodyId = useId();
  const modalRef = useRef<HTMLDialogElement>(null);
  const dialogRef = useRef<HTMLDivElement>(null);
  const cancelRef = useRef<HTMLButtonElement>(null);
  const okRef = useRef<HTMLButtonElement>(null);
  const previousFocusRef = useRef<HTMLElement | null>(null);

  const finish = (accepted: boolean) => {
    const pending = pendingConfirmRequest;
    pendingConfirmRequest = null;
    setRequest(null);
    const prev = previousFocusRef.current;
    previousFocusRef.current = null;
    pending?.resolve(accepted);
    if (prev?.isConnected) {
      requestAnimationFrame(() => prev.focus({ preventScroll: true }));
    }
  };

  const ime = useDialogImeGuard(() => finish(false));

  useEffect(() => {
    activeConfirmListener = req => {
      if (req) {
        previousFocusRef.current = document.activeElement instanceof HTMLElement ? document.activeElement : null;
      }
      setRequest(req);
    };
    return () => {
      activeConfirmListener = null;
      if (pendingConfirmRequest) {
        pendingConfirmRequest.resolve(false);
        pendingConfirmRequest = null;
      }
    };
  }, []);

  useLayoutEffect(() => {
    const modal = modalRef.current;
    if (!request || !modal) return;
    if (!modal.open) modal.showModal();
    const destructive = request.kind === "warning" || request.kind === "error";
    const target = destructive ? cancelRef.current : (okRef.current ?? cancelRef.current);
    (target ?? dialogRef.current)?.focus({ preventScroll: true });
    return () => {
      if (modal.open) modal.close();
    };
  }, [request]);

  useEffect(() => {
    if (!request) return;
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        if (ime.isImeActive(event)) return;
        event.preventDefault();
        event.stopPropagation();
        finish(false);
        return;
      }
      if (trapTabFocus(dialogRef.current, event)) return;
      if (event.target instanceof Node && dialogRef.current?.contains(event.target)) return;
      event.preventDefault();
      event.stopPropagation();
    };
    window.addEventListener("keydown", onKeyDown, true);
    return () => window.removeEventListener("keydown", onKeyDown, true);
  }, [request, ime]);

  if (!request || typeof document === "undefined") return null;

  const isDestructive = request.kind === "warning" || request.kind === "error";

  return createPortal(
    <dialog
      ref={modalRef}
      className="ax-confirm-scrim"
      role="alertdialog"
      aria-labelledby={titleId}
      aria-describedby={bodyId}
      onCancel={ime.onCancel}
      onMouseDown={e => { if (e.target === e.currentTarget) finish(false); }}
      onKeyDown={e => e.stopPropagation()}
    >
      <div
        ref={dialogRef}
        className="ax-confirm-dialog"
        tabIndex={-1}
        onCompositionStartCapture={ime.onCompositionStart}
        onCompositionEndCapture={ime.onCompositionEnd}
        onKeyDown={e => e.stopPropagation()}
      >
        <div className="ax-confirm-head">
          <span className={`ax-confirm-icon${isDestructive ? " is-danger" : ""}`} aria-hidden="true">
            {isDestructive ? <AlertTriangle size={16} /> : <Info size={16} />}
          </span>
          <h3 id={titleId}>{request.title}</h3>
        </div>
        <p id={bodyId} className="ax-confirm-body">{request.message}</p>
        <div className="ax-confirm-actions">
          <button ref={cancelRef} type="button" className="ax-confirm-cancel" onClick={() => finish(false)}>
            {request.cancelLabel}
          </button>
          <button
            ref={okRef}
            type="button"
            className={isDestructive ? "ax-confirm-ok is-danger" : "ax-confirm-ok"}
            onClick={() => finish(true)}
          >
            {request.okLabel}
          </button>
        </div>
      </div>
    </dialog>,
    document.body,
  );
}
