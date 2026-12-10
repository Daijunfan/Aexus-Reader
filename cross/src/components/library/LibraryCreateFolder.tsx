import { useEffect, useRef, useState, type FormEvent } from "react";
import { api } from "../../api/tauri";
import { useAexusFields, useAexusStore } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import type { CategoryFolder } from "../../types/aexus";
import { LibraryDialog, LibraryDialogActions } from "./LibraryControls";
import { LibraryGlyph } from "./LibraryGlyph";
import { requireLibraryOwner } from "./libraryEntryMetadata";
import "./LibraryCreateFolder.css";

export function LibraryCreateFolder({ parentID, signature, close, completed }: {
  parentID: string | null; signature: string; close: () => void; completed: () => void;
}) {
  const t = useText();
  const { folders, refreshLibrary, dbPath } = useAexusFields("folders", "refreshLibrary", "dbPath");
  const ownerDB = useRef(dbPath).current;
  const [name, setName] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const pending = useRef(false);
  const created = useRef<CategoryFolder | null>(null);
  const mounted = useRef(true);
  const input = useRef<HTMLInputElement>(null);
  useEffect(() => { mounted.current = true; return () => { mounted.current = false; }; }, []);
  useEffect(() => { if (dbPath !== ownerDB) close(); }, [dbPath, ownerDB, close]);
  const title = parentID === null ? t("新建文件夹", "New folder") : t("新建子文件夹", "New subfolder");
  const location = parentID === null ? t("根目录", "Root") :
    folders.find(folder => folder.id === parentID)?.name ?? t("目标已不存在", "Destination unavailable");

  async function submit(event: FormEvent) {
    event.preventDefault();
    const trimmed = name.trim();
    if (pending.current || !trimmed) return;
    pending.current = true; setBusy(true); setError("");
    try {
      requireLibraryOwner(ownerDB);
      if (!created.current) {
        if (parentID !== null && !(await api.listFolders()).some(folder => folder.id === parentID)) {
          throw new Error(t("目标文件夹已不存在，请重新选择位置。", "The destination folder no longer exists. Please choose another location."));
        }
        requireLibraryOwner(ownerDB);
        created.current = await api.createFolder(trimmed, parentID);
      }
      if (useAexusStore.getState().dbPath !== ownerDB) return;
      await refreshLibrary();
      if (!mounted.current || useAexusStore.getState().dbPath !== ownerDB) return;
      const state = useAexusStore.getState();
      const persisted = state.folders.find(folder => folder.id === created.current?.id);
      if (!persisted || (persisted.parentID ?? null) !== parentID || persisted.name !== trimmed) {
        throw new Error(t("创建文件夹失败，请重试。", "The folder could not be created. Please try again."));
      }
      if (state.route.kind !== "library") return;
      state.setActiveFolderId(persisted.id);
      if (state.route.section !== "documents" && state.route.section !== "studySets") {
        state.setRoute({ kind: "library", section: "documents" });
      }
      completed();
    } catch (failure) {
      if (mounted.current && useAexusStore.getState().dbPath === ownerDB) { setError(failure instanceof Error ? failure.message : String(failure)); input.current?.focus(); }
    } finally {
      pending.current = false;
      if (mounted.current) setBusy(false);
    }
  }

  return <LibraryDialog title={title} className="al-native-dialog al-create-folder-dialog"
    showHeader={false} close={close} locked={busy}>
    <form className="al-native-form al-create-folder" data-library-sheet={signature} onSubmit={event => { void submit(event); }}>
      <header>
        <LibraryGlyph name="folderPlus" size={18}/>
        <h2>{title}</h2><span title={location}>{t("位置：", "Location: ") + location}</span>
      </header>
      <input ref={input} className="al-dialog-field" autoFocus required aria-label={t("文件夹名称", "Folder name")}
        placeholder={t("请输入文件夹名称", "Enter a folder name")} value={name} readOnly={busy || created.current !== null}
        onChange={event => { setName(event.target.value); setError(""); }}
        onKeyDown={event => {
          if (event.key === "Enter" && (event.nativeEvent.isComposing || event.keyCode === 229)) event.preventDefault();
        }}/>
      {error && <p className="al-error" role="alert">{error}</p>}
      <LibraryDialogActions confirmTitle={t("创建", "Create")} close={close} locked={busy} confirmDisabled={!name.trim()}/>
    </form>
  </LibraryDialog>;
}
