import { liveCodeInputSelector, readLiveCodeText, readCodeSelection } from "../mindmap/LiveCodeDocument";

const semanticEditor = liveCodeInputSelector + ',[data-live-code-input="true"][role="textbox"]';

export function focusedDocumentText(scope: Element | null): HTMLElement | null {
  const focused = scope?.ownerDocument.activeElement;
  if (!(focused instanceof HTMLElement) || !scope?.contains(focused)) return null;
  if (focused instanceof HTMLInputElement && !["text","search","url","email","tel"].includes(focused.type)) return null;
  const native = focused instanceof HTMLTextAreaElement || focused instanceof HTMLInputElement;
  const editor = native ? focused : focused.closest<HTMLElement>(semanticEditor);
  if (!editor || !scope.contains(editor) || !editor.isConnected || !editor.getClientRects().length ||
      editor.closest("[hidden],[inert],[aria-hidden=true],[aria-disabled=true]") || getComputedStyle(editor).visibility !== "visible") return null;
  if (editor instanceof HTMLInputElement || editor instanceof HTMLTextAreaElement) return editor.disabled || editor.readOnly ? null : editor;
  return editor.isContentEditable && focused.isContentEditable && !editor.matches('[aria-readonly="true"]') ? editor : null;
}

export function documentText(editor: HTMLElement): string {
  return editor instanceof HTMLInputElement || editor instanceof HTMLTextAreaElement ? editor.value : readLiveCodeText(editor);
}

export function documentTextRange(editor: HTMLElement) {
  if (editor instanceof HTMLInputElement || editor instanceof HTMLTextAreaElement) {
    const {selectionStart,selectionEnd} = editor;
    return selectionStart === null || selectionEnd === null ? null : {location:selectionStart,length:selectionEnd-selectionStart};
  }
  const range = readCodeSelection(editor);
  return range && {location:Math.min(range.anchor,range.focus),length:Math.abs(range.focus-range.anchor)};
}
