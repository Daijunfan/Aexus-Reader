import { useEffect, useRef, useState, type Dispatch, type SetStateAction } from "react";
import { api } from "../../api/tauri";
import { useText } from "../../store/i18n";
import type { PageAnnotation } from "../../types/aexus";

type Edit = { before: PageAnnotation | null; after: PageAnnotation | null };

/** Serializes ink writes and keeps undo tied to the exact persisted annotation. */
export function useReaderInkHistory(documentID: string, studyID: string, generation: number, ink: PageAnnotation[],
  setInk: Dispatch<SetStateAction<PageAnnotation[]>>, report: (error: unknown) => void) {
  const t = useText();
  const current = useRef(ink); current.current = ink;
  const alive = useRef(true), queue = useRef<Promise<unknown>>(Promise.resolve());
  const history = useRef<{ undo: Edit[]; redo: Edit[] }>({ undo: [], redo: [] });
  const [, update] = useState(0);
  const [pending, setPending] = useState(0);
  useEffect(() => {alive.current = true; return () => {alive.current = false;};}, []);
  useEffect(() => {history.current = {undo: [], redo: []}; update(n => n + 1);}, [documentID, studyID, generation]);
  const refresh = () => {if (alive.current) update(n => n + 1);};
  function enqueue(work: () => Promise<void>) {
    if (alive.current) setPending(n => n + 1);
    const job = queue.current.then(work, work);
    queue.current = job;
    return job.then(()=>true,error=>{report(error);return false;}).finally(() => {if (alive.current) setPending(n => Math.max(0, n - 1));});
  }
  function put(saved: PageAnnotation | null, id: string) {
    const next = [...current.current.filter(row => row.id !== id), ...(saved ? [saved] : [])];
    current.current = next;
    if (alive.current) setInk(next);
  }
  const remember = (edit: Edit) => {
    history.current.undo.push(edit); history.current.undo = history.current.undo.slice(-100);
    history.current.redo = []; refresh();
  };
  function save(annotation: PageAnnotation) {
    return enqueue(async () => {
      const before = current.current.find(row => row.id === annotation.id) ?? null;
      const after = await api.saveAnnotation(annotation);
      put(after, after.id); remember({before, after});
    });
  }
  function remove(id: string) {
    return enqueue(async () => {
      const before = current.current.find(row => row.id === id);
      if (!before) return;
      await api.deleteAnnotation(id); put(null, id); remember({before, after: null});
    });
  }
  function travel(redo: boolean) {
    return enqueue(async () => {
      const from = redo ? history.current.redo : history.current.undo;
      const to = redo ? history.current.undo : history.current.redo;
      const edit = from.at(-1); if (!edit) return;
      const expected = redo ? edit.before : edit.after, desired = redo ? edit.after : edit.before;
      const id = (expected ?? desired)!.id;
      const persisted = (await api.listAnnotations(studyID, documentID)).find(row => row.id === id) ?? null;
      if (JSON.stringify(persisted) !== JSON.stringify(expected)) {
        history.current = {undo: [], redo: []}; refresh();
        throw new Error(t("这条批注已在其他位置修改，请重新打开文档后再撤销。", "The annotation changed outside this editor. Reopen the document before undoing."));
      }
      const saved = desired ? await api.saveAnnotation(desired) : (await api.deleteAnnotation(id), null);
      put(saved, id); from.pop(); to.push(redo ? {...edit, after: saved} : {...edit, before: saved}); refresh();
    });
  }
  return {save, remove, undo: () => travel(false), redo: () => travel(true),
    canUndo: history.current.undo.length > 0 && !pending, canRedo: history.current.redo.length > 0 && !pending, pending: pending > 0};
}
