import { useEffect, useRef, useState, type FormEvent } from "react";
import { useAexusFields, useAexusStore } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import { LibraryDialog, LibraryDialogActions } from "./LibraryControls";
import { libraryEntryMetadata, readLibraryEntry, renameLibraryEntry, requireLibraryOwner } from "./libraryEntryMetadata";
import type { Entry } from "./LibrarySheet";

export function LibraryRename({ entry, signature, close, completed }: {
  entry: Entry; signature: string; close: () => void; completed: () => void;
}) {
  const t = useText();
  const models = useAexusFields("documents", "studySets", "folders", "refreshLibrary", "dbPath");
  const ownerDB = useRef(models.dbPath).current;
  const [name, setName] = useState(() => libraryEntryMetadata(entry, models)?.name ?? "");
  const [ready, setReady] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const input = useRef<HTMLInputElement>(null);
  const dirty = useRef(false);
  const pending = useRef(false);
  const mounted = useRef(true);
  const ownsDialog = () => mounted.current && useAexusStore.getState().dbPath === ownerDB;
  useEffect(() => { mounted.current = true; return () => { mounted.current = false; }; }, []);
  useEffect(() => { if (models.dbPath !== ownerDB) close(); }, [models.dbPath, ownerDB, close]);
  const title = entry.kind === "folder" ? t("重命名文件夹", "Rename folder") :
    entry.kind === "document" ? t("重命名文档", "Rename document") : t("重命名学习集", "Rename study set");

  useEffect(() => {
    let current = true;
    setReady(false);
    if (models.dbPath !== ownerDB) return;
    void readLibraryEntry(entry).then(item => {
      if (!current || useAexusStore.getState().dbPath !== ownerDB) return;
      if (!item) throw new Error(t("项目已不存在，名称草稿仍保留。", "This item is no longer available. Your name draft is preserved."));
      if (!dirty.current) setName(item.name);
    }).catch(failure => {
      if (current && useAexusStore.getState().dbPath === ownerDB) setError(failure instanceof Error ? failure.message : String(failure));
    }).finally(() => { if (current && useAexusStore.getState().dbPath === ownerDB) setReady(true); });
    return () => { current = false; };
  }, [entry.id, entry.kind, models.dbPath, ownerDB, t]);

  async function submit(event: FormEvent) {
    event.preventDefault();
    const trimmed = name.trim();
    if (pending.current || !ready || !trimmed) return;
    pending.current = true; setBusy(true); setError("");
    try {
      requireLibraryOwner(ownerDB);
      if (!(await readLibraryEntry(entry))) {
        throw new Error(t("项目已不存在，名称草稿仍保留。", "This item is no longer available. Your name draft is preserved."));
      }
      await renameLibraryEntry(entry, trimmed, ownerDB);
      if (useAexusStore.getState().dbPath !== ownerDB) return;
      await models.refreshLibrary();
      if (!ownsDialog()) return;
      if (libraryEntryMetadata(entry, useAexusStore.getState())?.name !== trimmed) {
        throw new Error(t("未能保存名称，项目可能已被移除。请重试。", "The name could not be saved. The item may have been removed. Please try again."));
      }
      completed();
    } catch (failure) {
      if (ownsDialog()) {
        setError(failure instanceof Error ? failure.message : String(failure));
        input.current?.focus();
      }
    } finally {
      pending.current = false;
      if (mounted.current) setBusy(false);
    }
  }

  return <LibraryDialog title={title} className="al-native-dialog" showHeader={false} close={close} locked={busy}>
    <form className="al-native-form" data-library-sheet={signature} data-library-sheet-ready={ready}
      onSubmit={event => { void submit(event); }}>
      <h2>{title}</h2>
      <input className="al-dialog-field" ref={input} autoFocus required aria-label={t("新名称", "New name")}
        placeholder={t("输入新名称", "Enter a new name")} value={name} readOnly={busy}
        onChange={event => { dirty.current = true; setName(event.target.value); setError(""); }}
        onKeyDown={event => {
          if (event.key === "Enter" && (event.nativeEvent.isComposing || event.keyCode === 229)) event.preventDefault();
        }}/>
      {error && <p className="al-error" role="alert">{error}</p>}
      <LibraryDialogActions confirmTitle={t("保存", "Save")} close={close} locked={busy} confirmDisabled={!ready || !name.trim()}/>
    </form>
  </LibraryDialog>;
}
