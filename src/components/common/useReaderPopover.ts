import { useEffectEvent, useLayoutEffect } from "react";

const dismiss = "aexus-reader-dismiss-popovers";

export function useReaderPopover(open: boolean, close: () => void) {
  const onDismiss = useEffectEvent(close);
  useLayoutEffect(() => {
    if (!open) return;
    document.dispatchEvent(new Event(dismiss));
    const hide = () => onDismiss();
    document.addEventListener(dismiss, hide);
    return () => document.removeEventListener(dismiss, hide);
  }, [open]);
}
