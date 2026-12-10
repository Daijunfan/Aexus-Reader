import { useEffect, useLayoutEffect, useMemo, useRef, useState, type FormEvent } from "react";
import type { AexusDocument, StudySet } from "../../types/aexus";
import { useAexusFields, useAexusStore } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import { LibraryDialog, LibraryDialogActions } from "./LibraryControls";
import { LibraryBlankNotebook } from "./LibraryBlankNotebook";
import { LibraryDocumentSelection } from "./LibraryDocumentSelection";
import { LibraryGlyph } from "./LibraryGlyph";
import { filterLibraryDocuments, importLibraryDialogDocuments, refreshLibraryDialogImport, LibraryDialogImportRefreshError, type LibraryDialogImportReceipt } from "./libraryDocumentImport";
import { requireLibraryOwner } from "./libraryEntryMetadata";
import "./LibraryStudyDialogs.css";
import "./LibraryAttachDocuments.css";

export interface LibraryAttachDocumentsProps {
  studySetID: string;
  signature: string;
  close: () => void;
  completed: () => void;
  save: (studySetID: string, changes: Record<string, boolean>) => Promise<StudySet>;
}

/** Only explicit choices are submitted; links changed elsewhere remain the service's current baseline. */
export function LibraryAttachDocuments({ studySetID, signature, close, completed, save }: LibraryAttachDocumentsProps) {
  const t = useText();
  const { documents, studySets, dbPath, refreshLibrary } = useAexusFields("documents", "studySets", "dbPath", "refreshLibrary");
  const ownerDB = useRef(dbPath).current, mounted = useRef(false), scope = useRef<object>({});
  const pending = useRef(false), committed = useRef<StudySet | null>(null), lastTitle = useRef<string | undefined>(undefined);
  const [changes, setChanges] = useState<Record<string, boolean>>({}), [query, setQuery] = useState("");
  const [busy, setBusy] = useState<"save" | "import" | null>(null), [error, setError] = useState("");
  const [importReceipt, setImportReceipt] = useState<LibraryDialogImportReceipt | null>(null);
  const [notebook, setNotebook] = useState<{ folderID: string | null; scope: object } | null>(null);
  const study = studySets.find(value => value.id === studySetID), available = !!study && !study.isTrashed;
  useLayoutEffect(() => {
    scope.current = {}; mounted.current = true; pending.current = false; committed.current = null; lastTitle.current = study?.title;
    setChanges({}); setQuery(""); setBusy(null); setError(""); setNotebook(null); setImportReceipt(null);
    return () => { mounted.current = false; scope.current = {}; };
  }, [studySetID, signature, ownerDB]);
  useLayoutEffect(() => { if (study) lastTitle.current = study.title; }, [study]);
  useEffect(() => { if (dbPath !== ownerDB) close(); }, [dbPath, ownerDB, close]);
  const activeDocuments = useMemo(() => documents.filter(document => !document.isTrashed), [documents]);
  const activeIDs = useMemo(() => new Set(activeDocuments.map(document => document.id)), [activeDocuments]);
  const visible = useMemo(() => filterLibraryDocuments(activeDocuments, query), [activeDocuments, query]);
  const selectedIDs = useMemo(() => {
    const selected = new Set(study?.documentIDs ?? []);
    for (const [id, selectedValue] of Object.entries(changes)) { if (selectedValue) selected.add(id); else selected.delete(id); }
    return selected;
  }, [study?.documentIDs, changes]);
  const selectedCount = [...selectedIDs].filter(id => activeIDs.has(id)).length;
  const saved = committed.current !== null, locked = busy !== null || saved || notebook !== null;
  const isCurrent = (token: object) => mounted.current && scope.current === token && useAexusStore.getState().dbPath === ownerDB;
  const currentStudy = () => useAexusStore.getState().studySets.find(value => value.id === studySetID && !value.isTrashed);
  const unavailable = t("学习集已删除或移入回收站，无法修改关联文档", "This study set was deleted or moved to Trash. Its linked documents cannot be changed.");

  function toggle(document: AexusDocument) {
    if (pending.current || locked || !available || !activeIDs.has(document.id)) return;
    setChanges(previous => ({ ...previous, [document.id]: !selectedIDs.has(document.id) }));
    setError("");
  }
  async function importDocuments() {
    if (pending.current || locked || !available) return;
    const token = scope.current, destination = currentStudy();
    if (!destination) { setError(unavailable); return; }
    pending.current = true; setBusy("import"); setError("");
    try {
      const current = () => isCurrent(token) && !!currentStudy();
      const owner = { ownerDB, isCurrent: current, t };
      const result = importReceipt ? await refreshLibraryDialogImport(importReceipt, owner)
        : await importLibraryDialogDocuments({ folderID: destination.folderID ?? null, ...owner });
      if (!result || !current()) return;
      setImportReceipt(null);
      const validIDs = new Set(useAexusStore.getState().documents.filter(document => !document.isTrashed).map(document => document.id));
      const importedIDs = result.documents.map(document => document.id).filter(id => validIDs.has(id));
      if (importedIDs.length) {
        setChanges(previous => { const next = { ...previous }; for (const id of importedIDs) next[id] = true; return next; });
        setQuery("");
      }
      if (result.importedCount) useAexusStore.getState().showToast(t("已导入 ", "Imported ") + result.importedCount);
      setError(result.warnings.join("\n"));
    } catch (reason) {
      if (isCurrent(token)) {
        if (reason instanceof LibraryDialogImportRefreshError) setImportReceipt(reason.receipt);
        setError(reason instanceof Error ? reason.message : String(reason));
      }
    } finally {
      if (isCurrent(token)) { pending.current = false; setBusy(null); }
    }
  }
  async function submit(event: FormEvent) {
    event.preventDefault();
    if (pending.current || notebook || importReceipt || (!available && !committed.current)) return;
    const token = scope.current;
    pending.current = true; setBusy("save"); setError("");
    try {
      requireLibraryOwner(ownerDB);
      if (!committed.current) {
        if (!currentStudy()) throw new Error(unavailable);
        const result = await save(studySetID, { ...changes });
        if (!isCurrent(token)) return;
        committed.current = result;
      }
      // Once committed, retries refresh the list only; they never repeat the association mutation.
      requireLibraryOwner(ownerDB);
      await refreshLibrary();
      if (!isCurrent(token)) return;
      if (!currentStudy()) throw new Error(t("关联已保存，但学习集已不可用。", "Links were saved, but the study set is no longer available."));
      completed();
    } catch (reason) {
      if (isCurrent(token)) setError(reason instanceof Error ? reason.message : String(reason));
    } finally {
      if (isCurrent(token)) { pending.current = false; setBusy(null); }
    }
  }
  function openNotebook() {
    if (pending.current || locked) return;
    const destination = currentStudy();
    if (!destination) { setError(unavailable); return; }
    setNotebook({ folderID: destination.folderID ?? null, scope: scope.current });
  }
  const title = t("管理关联文档 — ", "Manage linked documents — ") + (study?.title ?? lastTitle.current ?? t("学习集", "Study set"));
  return <>
    <LibraryDialog title={title} className="al-native-dialog al-attach-documents-dialog" showHeader={false}
      close={close} locked={busy !== null || notebook !== null}>
      <form className="al-native-form al-attach-documents" data-library-sheet={signature} onSubmit={event => { void submit(event); }}>
        <header className="al-study-dialog-heading"><LibraryGlyph name="document" size={16}/><h2 title={title}>{title}</h2></header>
        {!available && <p className="al-error" role="alert">{unavailable}</p>}
        <section className="al-study-dialog-group al-attach-document-group">
          <label className="al-dialog-field al-attach-document-search"><LibraryGlyph name="search" size={14}/>
            <input aria-label={t("搜索文档名称、文件名或标签", "Search title, filename, or tags")} value={query} readOnly={locked}
              placeholder={t("搜索文档名称、文件名或标签", "Search title, filename, or tags")} onChange={event => setQuery(event.target.value)}
              onKeyDown={event => { if (event.key === "Enter") event.preventDefault(); }}/></label>
          <p className="al-attach-document-count">{t("已选 " + selectedCount + " / " + activeDocuments.length + " 份文档", selectedCount + " / " + activeDocuments.length + " documents selected")}</p>
          <LibraryDocumentSelection documents={visible} selectedIDs={selectedIDs} onToggle={toggle} listHeight={204} disabled={locked || !available}
            emptyMessage={activeDocuments.length ? t("没有匹配的文档，已选文档会保留", "No matching documents. Your selection is retained.")
              : t("当前书库暂无可用文档，点击左下角导入本地文档", "No documents are available. Import local documents below.")}/>
        </section>
        {busy === "import" && <p className="al-study-dialog-status" role="status">{importReceipt ? t("正在刷新导入结果…", "Refreshing imported items…") : t("正在导入…", "Importing…")}</p>}
        {importReceipt && <p className="al-study-dialog-status" role="status">{t("已完成的导入已保留；请点击“重试刷新”后保存关联。", "Completed imports are retained. Choose Retry refresh before saving linked documents.")}</p>}
        {error && <p className="al-error" role="alert">{error}</p>}
        {saved && error && <p className="al-study-dialog-status">{t("关联修改已保存；重试仅刷新书库，不会再次提交。", "Link changes are saved. Retry refreshes the library without submitting them again.")}</p>}
        <footer className="al-attach-document-footer">
          <button type="button" className="al-attach-document-import" disabled={locked || !available} onClick={() => { void importDocuments(); }}><LibraryGlyph name="import" size={13.5} lineWidth={1.5}/>{importReceipt ? t("重试刷新", "Retry refresh") : t("导入本地文档…", "Import local documents…")}</button>
          <button type="button" className="al-attach-document-new" data-control-id="library.attachDocuments.createBlankNotebook" disabled={locked || !available} onClick={openNotebook}>{t("新建笔记本…", "New notebook…")}</button>
          <LibraryDialogActions confirmTitle={saved ? t("刷新并完成", "Refresh and finish") : t("完成", "Done")} close={close}
            locked={busy !== null || notebook !== null} confirmDisabled={(!available && !saved) || importReceipt !== null} autoFocusConfirm/>
        </footer>
      </form>
    </LibraryDialog>
    {notebook && <LibraryBlankNotebook parentID={notebook.folderID} signature={signature + ":blank-notebook"} close={() => setNotebook(null)} onCreated={document => {
      if (!isCurrent(notebook.scope)) return;
      setNotebook(null);
      if (!currentStudy() || !useAexusStore.getState().documents.some(value => value.id === document.id && !value.isTrashed)) return;
      setChanges(previous => ({ ...previous, [document.id]: true })); setQuery(""); setError("");
    }}/>}
  </>;
}
