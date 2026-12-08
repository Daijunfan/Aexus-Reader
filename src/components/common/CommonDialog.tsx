import { useEffect, useRef, type KeyboardEvent, type ReactNode } from "react";
import "./common.css";

interface DialogProps {
  title: string;
  variant: "search" | "shortcuts" | "theme-left" | "theme-right";
  appearanceExpanded?: boolean;
  onDismiss: () => void;
  onKeyDown?: (event: KeyboardEvent<HTMLDialogElement>) => void;
  children: ReactNode;
}

export function CommonDialog({ title, variant, appearanceExpanded, onDismiss, onKeyDown, children }: DialogProps) {
  const dialog = useRef<HTMLDialogElement>(null);
  const pointerOutside = useRef(false);
  useEffect(() => {
    const element = dialog.current;
    if (!element) return;
    const opener = document.activeElement;
    element.showModal();
    return () => {
      element.close();
      if (opener instanceof HTMLElement && opener.isConnected) opener.focus({ preventScroll: true });
    };
  }, []);
  return <dialog ref={dialog} aria-modal="true" aria-label={title} data-appearance-expanded={appearanceExpanded} className={`ax-dialog ax-${variant}`}
    onCancel={event => { event.preventDefault(); onDismiss(); }}
    onPointerDown={event => { pointerOutside.current = event.target === event.currentTarget; }}
    onClick={event => { if (pointerOutside.current && event.target === event.currentTarget) onDismiss(); }}
    onKeyDown={event => {
      event.stopPropagation();
      if (!event.nativeEvent.isComposing && event.nativeEvent.keyCode !== 229) onKeyDown?.(event);
    }}>
    <div className="ax-dialog-inner">{children}</div>
  </dialog>;
}
