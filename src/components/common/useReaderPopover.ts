import { useEffectEvent, useLayoutEffect } from "react";

const dismiss = "aexus-reader-dismiss-popovers";

export function dismissReaderPopovers(): void {
  document.dispatchEvent(new Event(dismiss));
}

export function useReaderPopover(open: boolean, close: () => void) {
  const onDismiss = useEffectEvent(close);
  useLayoutEffect(() => {
    if (!open) return;
    let alive = true;
    dismissReaderPopovers();
    const hide = () => onDismiss();
    queueMicrotask(() => {
      if (alive) document.addEventListener(dismiss, hide);
    });
    return () => {
      alive = false;
      document.removeEventListener(dismiss, hide);
    };
  }, [open]);
}
