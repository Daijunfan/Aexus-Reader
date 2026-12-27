import { useEffect, useRef, useState } from "react";
import { CheckCircle2, Circle, FileText, Network } from "lucide-react";
import { api } from "../../api/tauri";
import { leaveNotebookFor } from "../../store/useNotebookSession";
import { useAexusStore } from "../../store/useAexusStore";
import { useDialogImeGuard } from "../common/useDialogImeGuard";
import type { AexusDocument, StudySet } from "../../types/aexus";

interface Props {
  doc: AexusDocument;
  translate: (zh: string, en: string) => string;
  onDismiss: () => void;
}

export function DocumentAttachSheet({ doc, translate: t, onDismiss }: Props) {
  const studySets = useAexusStore(s => s.studySets);
  const dialog = useRef<HTMLDialogElement>(null);
  const saving = useRef(false);
  const savedId = useRef<string | null>(null);
  const [mode, setMode] = useState<"existing" | "new">("existing");
  const [selection, setSelection] = useState("");
  const [name, setName] = useState(doc.title);
  const [query, setQuery] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const live = studySets.filter(s => !s.isTrashed);
  const selected = live.find(s => s.id === selection);
  const available = live.filter(s => [s.title, ...s.tags].some(v => v.toLocaleLowerCase().includes(query.trim().toLocaleLowerCase())));
  const attached = selected?.documentIDs.includes(doc.id);
  useEffect(() => {
    const el = dialog.current;
    el?.showModal();
    return () => el?.close();
  }, []);

  async function confirm() {
    if (saving.current) return;
    const origin = useAexusStore.getState().route;
    saving.current = true;
    setBusy(true);
    setError("");
    try {
      if (!savedId.current) {
        const docs = await api.listDocuments(false);
        if (!docs.some(d => d.id === doc.id && !d.isTrashed)) throw new Error(t("此文档已不可用", "This document is no longer available"));
        let destination: StudySet;
        if (mode === "new") {
          const title = name.trim();
          if (!title) throw new Error(t("请输入名称", "Enter a name"));
          destination = await api.createStudySet(title, [doc.id], doc.folderID);
        } else {
          const current = (await api.listStudySets(false)).find(s => s.id === selection && !s.isTrashed);
          if (!current) throw new Error(t("所选学习集已不可用", "The selected study set is no longer available"));
          destination = current.documentIDs.includes(doc.id)
            ? current
            : await api.updateStudySet({ ...current, documentIDs: [...current.documentIDs, doc.id] });
        }
        savedId.current = destination.id;
      }
      await useAexusStore.getState().refreshLibrary();
      await leaveNotebookFor({ kind: "study", studySetId: savedId.current, initialDocId: doc.id }, origin);
    } catch (err) {
      setError(String(err));
    } finally {
      saving.current = false;
      setBusy(false);
    }
  }

  const committed = Boolean(savedId.current);
  const ime = useDialogImeGuard(() => { if (!busy) onDismiss(); });
  const submit = busy ? t("正在打开…", "Opening…")
    : attached || committed ? t("打开学习集", "Open study set")
    : mode === "new" ? t("创建并打开", "Create and open") : t("加入并打开", "Add and open");
  return <dialog className="doc-attach" ref={dialog} aria-labelledby="doc-attach-title"
    onCompositionStartCapture={ime.onCompositionStart}
    onCompositionEndCapture={ime.onCompositionEnd}
    onKeyDownCapture={e => { if (e.key === "Escape" && ime.isImeActive(e)) { e.preventDefault(); e.stopPropagation(); } }}
    onCancel={ime.onCancel}>
    <form onSubmit={e => { e.preventDefault(); void confirm(); }}>
      <h2 id="doc-attach-title"><Network size={18} />{t("加入学习集", "Add to study set")}</h2>
      <p className="doc-attach-source"><FileText size={14} />{doc.title}</p>
      <fieldset disabled={busy || committed}>
        <div className="doc-attach-switch">
          {(["existing", "new"] as const).map(key => <button key={key} type="button" aria-pressed={mode === key}
            onClick={() => { setMode(key); setError(""); }}>{key === "existing" ? t("已有学习集", "Existing study set") : t("新建学习集", "New study set")}</button>)}
        </div>
        {mode === "existing" ? <>
          <input type="search" autoFocus aria-label={t("搜索学习集", "Search study sets")} placeholder={t("搜索学习集名称或标签", "Search study sets or tags")}
            value={query} onChange={e => { setQuery(e.target.value); setSelection(""); }} />
          <div className="doc-attach-results">
            {available.map(s => <button type="button" key={s.id} aria-pressed={s.id === selection}
              onClick={() => { setSelection(s.id); setError(""); }}>
              {selection === s.id ? <CheckCircle2 size={16} /> : <Circle size={16} />}
              <span><strong>{s.title}</strong><small>{s.documentIDs.length} {t("份文档", "documents")}</small></span>
              {s.documentIDs.includes(doc.id) && <small>{t("已关联", "Attached")}</small>}
            </button>)}
            {!available.length && <p>{live.length ? t("没有匹配的学习集", "No matching study sets") : t("暂无学习集，可选择「新建学习集」", "Choose New study set to create your first one.")}</p>}
          </div>
        </> : <label>{t("学习集名称", "Study set name")}
          <input autoFocus value={name} onChange={e => setName(e.target.value)} required />
        </label>}
      </fieldset>
      {error && <p className="doc-inline-error" role="alert">{error}</p>}
      <footer>
        <button type="button" disabled={busy} onClick={onDismiss}>{t("取消", "Cancel")}</button>
        <button className="doc-primary" type="submit" disabled={busy || (!committed && (mode === "new" ? !name.trim() : !selected))}>{submit}</button>
      </footer>
    </form>
  </dialog>;
}
