import { useCallback, useEffect, useRef, useState, type Dispatch, type SetStateAction } from "react";
import { api } from "../../api/tauri";
import { useText } from "../../store/i18n";
import type { PageAnnotation } from "../../types/aexus";

type EditStep = { before: PageAnnotation | null; after: PageAnnotation | null };
type Edit = EditStep[];

/** Serializes ink writes and keeps undo tied to the exact persisted annotation. */
export function useReaderInkHistory(documentID: string, studyID: string, generation: number, ink: PageAnnotation[],
  setInk: Dispatch<SetStateAction<PageAnnotation[]>>, report: (error: unknown) => void) {
  const t = useText();
  const tRef = useRef(t); tRef.current = t;
  const reportRef = useRef(report); reportRef.current = report;
  const current = useRef(ink); current.current = ink;
  const alive = useRef(true), queue = useRef<Promise<unknown>>(Promise.resolve());
  const scopeGen = useRef(0);
  const reloadGen = useRef(0);
  const history = useRef<{ undo: Edit[]; redo: Edit[] }>({ undo: [], redo: [] });
  const [, update] = useState(0);
  const [pending, setPending] = useState(0);
  useEffect(() => {alive.current = true; return () => {alive.current = false;};}, []);
  useEffect(() => {scopeGen.current++;}, [documentID, studyID]);
  useEffect(() => {reloadGen.current++; history.current = {undo: [], redo: []}; update(n => n + 1);}, [documentID, studyID, generation]);
  const refresh = useCallback(() => {if (alive.current) update(n => n + 1);}, []);
  const enqueue = useCallback((work: () => Promise<boolean>): Promise<boolean> => {
    if (alive.current) setPending(n => n + 1);
    const job = queue.current.then(work, work);
    queue.current = job;
    return job.then(ok => ok, error => {reportRef.current(error); return false;}).finally(() => {if (alive.current) setPending(n => Math.max(0, n - 1));});
  }, []);
  const applyMany = useCallback((changes: ReadonlyArray<{ id: string; saved: PageAnnotation | null }>) => {
    if (!changes.length) return;
    const removed = new Set(changes.map(c => c.id));
    const added = changes.flatMap(c => c.saved ? [c.saved] : []);
    current.current = [...current.current.filter(row => !removed.has(row.id)), ...added];
    if (alive.current) setInk(prev => {
      const next = [...prev.filter(row => !removed.has(row.id)), ...added];
      current.current = next;
      return next;
    });
  }, [setInk]);
  const remember = useCallback((edit: Edit) => {
    if (!edit.length) return;
    history.current.undo.push(edit); history.current.undo = history.current.undo.slice(-100);
    history.current.redo = []; refresh();
  }, [refresh]);
  const save = useCallback((annotation: PageAnnotation) => {
    const sGen = scopeGen.current, rGen = reloadGen.current;
    return enqueue(async () => {
      if (scopeGen.current !== sGen) return false;
      const before = current.current.find(row => row.id === annotation.id) ?? null;
      const after = await api.saveAnnotation(annotation);
      if (scopeGen.current !== sGen) return false;
      applyMany([{ id: after.id, saved: after }]);
      if (reloadGen.current === rGen) remember([{before, after}]);
      return true;
    });
  }, [enqueue, applyMany, remember]);
  const removeBatch = useCallback((ids: readonly string[]) => {
    const unique = Array.from(new Set(ids));
    if (!unique.length) return Promise.resolve(false);
    const sGen = scopeGen.current, rGen = reloadGen.current;
    return enqueue(async () => {
      if (scopeGen.current !== sGen) return false;
      const targets = unique.map(id => current.current.find(row => row.id === id)).filter((row): row is PageAnnotation => Boolean(row));
      if (!targets.length) return false;
      const steps: EditStep[] = [];
      const changes: Array<{ id: string; saved: PageAnnotation | null }> = [];
      for (const before of targets) {
        await api.deleteAnnotation(before.id);
        if (scopeGen.current !== sGen) return false;
        steps.push({ before, after: null });
        changes.push({ id: before.id, saved: null });
      }
      applyMany(changes);
      if (reloadGen.current === rGen) remember(steps);
      return true;
    });
  }, [enqueue, applyMany, remember]);
  const remove = useCallback((id: string) => removeBatch([id]), [removeBatch]);
  const travel = useCallback((redo: boolean) => {
    const sGen = scopeGen.current, rGen = reloadGen.current;
    return enqueue(async () => {
      if (scopeGen.current !== sGen || reloadGen.current !== rGen) return false;
      const from = redo ? history.current.redo : history.current.undo;
      const to = redo ? history.current.undo : history.current.redo;
      const edit = from.at(-1); if (!edit?.length) return false;
      const ordered = redo ? edit : [...edit].reverse();
      const applied: EditStep[] = [];
      const changes: Array<{ id: string; saved: PageAnnotation | null }> = [];
      try {
        for (const step of ordered) {
          const expected = redo ? step.before : step.after, desired = redo ? step.after : step.before;
          const id = (expected ?? desired)!.id;
          const saved = await api.applyAnnotationHistoryStep(id, expected, desired);
          if (scopeGen.current !== sGen) return false;
          changes.push({ id, saved });
          applied.push(redo ? { ...step, after: saved } : { ...step, before: saved });
        }
      } catch (reason) {
        if (changes.length) applyMany(changes);
        if (scopeGen.current !== sGen || reloadGen.current !== rGen) return false;
        if (String(reason).includes("annotation conflict")) {
          history.current = {undo: [], redo: []}; refresh();
          throw new Error(tRef.current("这条批注已在其他位置修改，请重新打开文档后再撤销。", "The annotation changed outside this editor. Reopen the document before undoing."));
        }
        throw reason;
      }
      applyMany(changes);
      if (reloadGen.current === rGen) {
        from.pop();
        to.push(redo ? applied : applied.reverse());
        refresh();
      }
      return true;
    });
  }, [enqueue, applyMany, refresh]);
  const undo = useCallback(() => travel(false), [travel]);
  const redo = useCallback(() => travel(true), [travel]);
  return {save, remove, removeBatch, undo, redo,
    canUndo: history.current.undo.length > 0 && !pending, canRedo: history.current.redo.length > 0 && !pending, pending: pending > 0};
}
