import { useEffect, useRef, type KeyboardEvent, type ReactNode } from "react";
import { hasOpenFloatingOverlay, isInsideFloatingOverlay } from "./AxSelect";
import { useDialogImeGuard } from "./useDialogImeGuard";
import "./common.css";

interface DialogProps {
  title: string;
  variant: "search" | "shortcuts" | "theme-left" | "theme-right" | "reader-translation" | "updater";
  appearanceExpanded?: boolean;
  position?: {left:number;top:number;maxHeight?:number};
  restoreFocus?: boolean;
  onDismiss: () => void;
  onKeyDown?: (event: KeyboardEvent<HTMLDialogElement>) => void;
  children: ReactNode;
}

export function CommonDialog({ title, variant, appearanceExpanded, position, restoreFocus=true, onDismiss, onKeyDown, children }: DialogProps) {
  const dialog = useRef<HTMLDialogElement>(null);
  const restore = useRef(restoreFocus);
  restore.current = restoreFocus;
  const pointerOutside = useRef(false);
  const nonModal = variant === "theme-right";
  const ime = useDialogImeGuard(onDismiss);
  const imeRef = useRef(ime);
  imeRef.current = ime;
  const dismissRef = useRef(onDismiss);
  dismissRef.current = onDismiss;
  useEffect(() => {
    const element = dialog.current;
    if (!element) return;
    const opener = document.activeElement;
    if (nonModal) {
      element.show();
      if (!element.contains(document.activeElement)) {
        const target = element.querySelector<HTMLElement>(
          '[autofocus], button, input, select, textarea, a[href], [tabindex]:not([tabindex="-1"])',
        );
        target?.focus({ preventScroll: true });
      }
      const onOutsidePointerDown = (event: PointerEvent) => {
        const target = event.target;
        if (!(target instanceof Element)) return;
        if (element.contains(target) || target.closest("[data-doc-popover-toggle], [data-study-theme-toggle]") || isInsideFloatingOverlay(target)) return;
        dismissRef.current();
      };
      const onWindowKeyDown = (event: globalThis.KeyboardEvent) => {
        if (event.defaultPrevented || event.key !== "Escape" || imeRef.current.isImeActive(event)) return;
        if (hasOpenFloatingOverlay() || document.querySelector(".ai-popover")) return;
        const hasForegroundModal = Array.from(document.querySelectorAll('dialog[open],[aria-modal="true"]'))
          .some(modal => modal !== element && modal.getAttribute("aria-modal") !== "false");
        if (hasForegroundModal) return;
        event.preventDefault();
        event.stopPropagation();
        dismissRef.current();
      };
      window.addEventListener("pointerdown", onOutsidePointerDown, true);
      window.addEventListener("keydown", onWindowKeyDown, true);
      return () => {
        window.removeEventListener("pointerdown", onOutsidePointerDown, true);
        window.removeEventListener("keydown", onWindowKeyDown, true);
        element.close();
        const active = document.activeElement;
        if (restore.current && opener instanceof HTMLElement && opener.isConnected && (!active || active === document.body || element.contains(active))) {
          opener.focus({ preventScroll: true });
        }
      };
    }
    element.showModal();
    return () => {
      element.close();
      if (restore.current && opener instanceof HTMLElement && opener.isConnected) opener.focus({ preventScroll: true });
    };
  }, [nonModal]);
  const isOutside = (clientX: number, clientY: number) => {
    const rect = dialog.current?.getBoundingClientRect();
    return !!rect && (clientX < rect.left || clientX > rect.right || clientY < rect.top || clientY > rect.bottom);
  };
  return <dialog ref={dialog} style={position} aria-modal={!nonModal} aria-label={title} data-appearance-expanded={appearanceExpanded} className={`ax-dialog ax-${variant}`}
    onCompositionStartCapture={ime.onCompositionStart}
    onCompositionEndCapture={ime.onCompositionEnd}
    onCancel={ime.onCancel}
    onPointerDown={event => { pointerOutside.current = event.target === event.currentTarget && isOutside(event.clientX, event.clientY); }}
    onClick={event => {
      const outside = pointerOutside.current;
      pointerOutside.current = false;
      if (outside && event.target === event.currentTarget && isOutside(event.clientX, event.clientY)) onDismiss();
    }}
    onKeyDownCapture={event => {
      if (event.key === "Escape" && !ime.isImeActive(event)) {
        if (hasOpenFloatingOverlay()) return;
        event.preventDefault();
        event.stopPropagation();
        event.nativeEvent.stopPropagation();
        onDismiss();
      }
    }}
    onKeyDown={event => {
      if (!(nonModal && (event.metaKey || event.ctrlKey))) {
        event.stopPropagation();
        event.nativeEvent.stopPropagation();
      }
      if (ime.isImeActive(event)) return;
      onKeyDown?.(event);
      if (event.defaultPrevented || event.key !== "Tab" || event.ctrlKey || event.metaKey || event.altKey) return;
      const controls = Array.from(event.currentTarget.querySelectorAll<HTMLElement>(
        'button,input,select,textarea,a[href],[tabindex]'
      )).filter(element => !element.matches(':disabled,[type="hidden"],[tabindex="-1"]') && element.getClientRects().length > 0);
      const first = controls[0], last = controls.at(-1), active = document.activeElement;
      if (first && last && (!event.currentTarget.contains(active) ||
          event.shiftKey && active === first || !event.shiftKey && active === last)) {
        event.preventDefault();
        (event.shiftKey ? last : first).focus();
      }
    }}>
    <div className="ax-dialog-inner">{children}</div>
  </dialog>;
}
