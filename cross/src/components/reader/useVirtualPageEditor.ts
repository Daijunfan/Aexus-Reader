import { useLayoutEffect, useRef, useState, type RefObject } from "react";
import { useAexusStore, type AppRoute } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import type { AexusDocument } from "../../types/aexus";
import { updateStudy } from "../study/StudyControls";
import { waitForReaderWrites } from "./readerPersistence";
import type { ReaderOrganizerHost } from "./useReaderOrganizer";
import { currentPDF, virtualSourceKey, type OrganizerMode, type SourcePageSelection } from "./virtualPageOrder";

interface Request {
  mode: OrganizerMode;
  selection?: SourcePageSelection;
  selections?: readonly SourcePageSelection[];
  target?: AexusDocument;
}

interface Options {
  host: RefObject<HTMLElement | null>;
  organizer?: ReaderOrganizerHost;
  sourceID: string;
  study: string;
  blocked: () => boolean;
  flush: () => void;
  beforeSave?: () => Promise<boolean>;
  onCurrent: (updated: AexusDocument) => void;
  refresh?: () => void | Promise<void>;
}

/** A successful write is final. Retrying its adoption must not append a second copy or reselect the Study twice. */
export function useVirtualPageEditor(options: Options) {
  const t = useText();
  const [request, setRequest] = useState<(Request & {id: string; dbPath: string; route: AppRoute}) | null>(null);
  const [dirty, setDirty] = useState(false);
  const current = useRef(request);
  const latest = useRef(options);
  const progress = useRef<{receipt: AexusDocument; selected: boolean; refreshed: boolean} | null>(null);
  useLayoutEffect(() => { latest.current = options; });
  useLayoutEffect(() => {
    current.current = request;
    progress.current = null;
    return () => { current.current = null; };
  }, [request]);
  const {host, sourceID, study, organizer} = options;
  function open(value: Request) {
    const {dbPath, route} = useAexusStore.getState();
    setRequest({ ...value, id: crypto.randomUUID(), dbPath, route });
  }
  function ownsRequest() {
    const state = useAexusStore.getState();
    return request !== null && request.dbPath === state.dbPath && request.route === state.route && current.current === request && !!host.current?.isConnected &&
      (!organizer || organizer.owns(request.target?.id ?? null));
  }
  function close() {
    if (current.current !== request) return;
    current.current = null;
    setRequest(null);
    setDirty(false);
  }
  async function beforeSave(target: AexusDocument | null) {
    function check() {
      if (!ownsRequest() || latest.current.blocked()) throw new Error(t("请先完成当前编辑", "Finish the current reader edit first"));
    }
    check();
    const prepare = latest.current.beforeSave;
    if (prepare && !await prepare()) return false;
    check();
    latest.current.flush();
    await waitForReaderWrites(sourceID);
    check();
    if (target && target.id !== sourceID) {
      await waitForReaderWrites(target.id);
      check();
    }
    return true;
  }
  async function onSaved(updated: AexusDocument, reveal: boolean, owns: () => boolean) {
    const savedKey = virtualSourceKey(updated);
    const valid = () => {
      if (!ownsRequest() || !owns()) return false;
      if (progress.current?.receipt === updated) {
        const stored = useAexusStore.getState().documents.find(item => item.id === updated.id);
        if (!currentPDF(stored) || virtualSourceKey(stored) !== savedKey)
          throw new Error(t("已保存的目标文档发生变化，请重新打开", "The saved document changed. Reopen it to continue."));
      }
      return true;
    };
    if (!valid()) return;
    const switchDoc = reveal && updated.id !== sourceID;
    if (progress.current?.receipt !== updated) {
      progress.current = {receipt: updated, selected: false, refreshed: false};
      useAexusStore.setState(state => ({documents: [...state.documents.filter(doc => doc.id !== updated.id), updated]}));
      if (updated.id === sourceID) latest.current.onCurrent(updated);
    }
    const done = progress.current;
    if (study && switchDoc && !done.selected) {
      if (!valid()) return;
      await updateStudy(study, latestStudy => {
        if (!latestStudy.documentIDs.includes(updated.id))
          throw new Error(t("目标文档已不属于当前学习集", "The target is no longer in this study set."));
        if (!valid()) throw new Error(t("原阅读器已关闭", "Reader closed"));
        return {activeDocumentID: updated.id};
      });
      done.selected = true;
    }
    if (!valid()) return;
    if (!done.refreshed) {
      await useAexusStore.getState().refreshLibrary();
      done.refreshed = true;
    }
    if (!valid()) return;
    await latest.current.refresh?.();
    if (!valid()) return;
    if (reveal) organizer?.close();
    if (switchDoc) {
      close();
      useAexusStore.getState().setRoute(study
        ? {kind: "study", studySetId: study, initialDocId: updated.id, initialPage: updated.currentPage}
        : {kind: "document", documentId: updated.id, initialPage: updated.currentPage});
    }
  }
  return {request, dirty, open, bindings: {close, ownsRequest, onPending: setDirty, beforeSave, onSaved}};
}
