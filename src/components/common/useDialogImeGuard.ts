import { useRef, type SyntheticEvent } from "react";

export interface KeyLikeEvent {
  nativeEvent?: { isComposing?: boolean; keyCode?: number };
  isComposing?: boolean;
  keyCode?: number;
}

export function isImeKeyEvent(event: KeyLikeEvent): boolean {
  const isComposing = event.nativeEvent ? event.nativeEvent.isComposing : event.isComposing;
  const keyCode = event.nativeEvent ? event.nativeEvent.keyCode : event.keyCode;
  return Boolean(isComposing || keyCode === 229);
}

export function useDialogImeGuard(onClose: () => void, graceMs = 120) {
  const composing = useRef(false);
  const endedAt = useRef(-Infinity);

  const onCompositionStart = () => {
    composing.current = true;
  };

  const onCompositionEnd = () => {
    composing.current = false;
    endedAt.current = performance.now();
  };

  const isImeActive = (event?: KeyLikeEvent): boolean => {
    if (composing.current) return true;
    if (event && isImeKeyEvent(event)) return true;
    return performance.now() - endedAt.current < graceMs;
  };

  const onCancel = (event: SyntheticEvent) => {
    event.preventDefault();
    if (!isImeActive()) onClose();
  };

  return { onCompositionStart, onCompositionEnd, isImeActive, onCancel };
}
