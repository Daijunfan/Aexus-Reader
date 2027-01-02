import { useEffect, useMemo, useRef, useState, type FormEvent } from "react";
import { useAexusFields, useAexusStore } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import { ReaderGlyph } from "../common/ReaderGlyph";
import { MiddleEllipsis } from "../common/MiddleEllipsis";
import { LibraryDialog, LibraryDialogActions } from "./LibraryControls";
import { LibraryGlyph } from "./LibraryGlyph";
import { libraryEntryMetadata, moveLibraryEntry, readLibraryModels, requireLibraryOwner } from "./libraryEntryMetadata";
import { filterFolderChoices, matchesFolderSearch, moveFolderChoices } from "./libraryMoveTargets";
import type { Entry } from "./LibrarySheet";
import "./LibraryMove.css";

export function LibraryMove({ entries: requestedEntries, signature, close, completed }: {
  entries: Entry[]; signature: string; close: () => void; completed: () => void;
}) {
  const t = useText();
  const models = useAexusFields("documents", "studySets", "folders", "refreshLibrary", "dbPath");
  const ownerDB = useRef(models.dbPath).current;
  const entries = useMemo(() => [...new Map(requestedEntries.map(entry => [entry.kind + ":" + entry.id, entry])).values()], [requestedEntries]);
  const movingIDs = useMemo(() => new Set(entries.filter(entry => entry.kind === "folder").map(entry => entry.id)), [entries]);
  const hierarchy = useMemo(() => moveFolderChoices(models.folders, movingIDs), [models.folders, movingIDs]);
  // undefined is no choice; null is the explicitly chosen root destination.
  const [selected, setSelected] = useState<string | null | undefined>(undefined);
  const [search, setSearch] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const pending = useRef(false);
  const mounted = useRef(true);
  const ownsDialog = () => mounted.current && useAexusStore.getState().dbPath === ownerDB;
  useEffect(() => { mounted.current = true; return () => { mounted.current = false; }; }, []);
  useEffect(() => { if (models.dbPath !== ownerDB) close(); }, [models.dbPath, ownerDB, close]);
  const sources = entries.map(entry => libraryEntryMetadata(entry, models));
  const validSources = entries.length > 0 && sources.every(source => source !== null);
  const locations = new Set(sources.flatMap(source => source ? [source.folderID] : []));
  const canMove = selected !== undefined && validSources && [...locations].some(location => location !== selected) &&
    (selected === null || hierarchy.some(choice => choice.folder.id === selected));
  useEffect(() => {
    if (!busy && selected !== undefined && !canMove) setSelected(undefined);
  }, [busy, canMove, selected]);
  const query = search.trim();
  const rootTitle = t("根目录", "Root");
  const showRoot = !query || matchesFolderSearch(rootTitle, query);
  const visibleFolders = filterFolderChoices(hierarchy, query);
  const first = entries[0];
  const title = entries.length === 1 && first?.kind === "folder"
    ? t("移动文件夹「", "Move folder “") + (sources[0]?.name ?? "") + t("」", "”")
    : entries.every(entry => entry.kind === "document")
      ? t("移动 " + entries.length + " 份文档至文件夹", `Move ${entries.length} ${entries.length === 1 ? "document" : "documents"} to a folder`)
      : entries.every(entry => entry.kind === "study")
        ? t("移动 " + entries.length + " 个学习集至文件夹", `Move ${entries.length} ${entries.length === 1 ? "study set" : "study sets"} to a folder`)
        : t("移动 " + entries.length + " 个项目至文件夹", `Move ${entries.length} ${entries.length === 1 ? "item" : "items"} to a folder`);
  const chosen = selected === null ? rootTitle : hierarchy.find(choice => choice.folder.id === selected)?.path;
  const summary = !validSources ? t("所选项目已变化，请关闭后重新选择。", "The selected items have changed. Close this dialog and select them again.") :
    selected === undefined ? t("请选择目标文件夹", "Choose a destination folder") :
      chosen ? t("目标：", "Destination: ") + chosen : t("目标文件夹已不可用，请重新选择", "The destination is unavailable. Choose another folder.");

  async function submit(event: FormEvent) {
    event.preventDefault();
    if (pending.current || !canMove || selected === undefined) return;
    const destination = selected;
    pending.current = true; setBusy(true); setError("");
    try {
      requireLibraryOwner(ownerDB);
      const latest = await readLibraryModels();
      requireLibraryOwner(ownerDB);
      const current = entries.map(entry => ({ entry, metadata: libraryEntryMetadata(entry, latest) }));
      if (!current.length || current.some(item => !item.metadata)) {
        throw new Error(t("所选项目已变化，请关闭后重新选择。", "The selected items have changed. Close this dialog and select them again."));
      }
      if (destination !== null && !moveFolderChoices(latest.folders, movingIDs).some(choice => choice.folder.id === destination)) {
        throw new Error(t("目标文件夹已不可用，请重新选择。", "The destination is unavailable. Choose another folder."));
      }
      const changed = current.filter(item => item.metadata?.folderID !== destination);
      if (!changed.length) throw new Error(t("所选项目已在目标位置。", "The selected items are already in this location."));
      for (const item of changed) await moveLibraryEntry(item.entry, destination, ownerDB);
      if (useAexusStore.getState().dbPath !== ownerDB) return;
      await models.refreshLibrary();
      if (!ownsDialog()) return;
      const refreshed = useAexusStore.getState();
      if (changed.some(item => libraryEntryMetadata(item.entry, refreshed)?.folderID !== destination)) {
        throw new Error(t("未能完成移动，请检查当前位置后重试。", "The move could not be completed. Check the current locations and try again."));
      }
      completed();
    } catch (failure) {
      if (ownsDialog()) setError(failure instanceof Error ? failure.message : String(failure));
      if (useAexusStore.getState().dbPath === ownerDB) {
        try { await models.refreshLibrary(); } catch { /* Preserve the move failure and any remaining selection. */ }
      }
    } finally {
      pending.current = false;
      if (mounted.current) setBusy(false);
    }
  }

  function folderRow(id: string | null, name: string, path: string, depth: number) {
    const chosen = selected !== undefined && selected === id;
    const current = validSources && locations.size === 1 && locations.has(id);
    return <button key={id === null ? "root" : "folder:" + id} type="button" className="al-move-choice"
      aria-pressed={chosen} aria-label={path + (current ? t("，当前位置", ", current location") : "")}
      title={path} disabled={busy || !validSources || current}
      onClick={() => { setSelected(id); setError(""); }}>
      {depth > 0 && <span className="al-move-indent" style={{ width: Math.min(depth, 6) * 14 }}/>}
      <LibraryGlyph name="folder" size={15}/>
      <span className="al-move-name">{name}</span>
      {current ? <small>{t("当前位置", "Current location")}</small> : chosen &&
        <svg aria-hidden="true" focusable="false" width="13.5" height="13.5" viewBox="0 0 100 100"
          fill="none" stroke="currentColor" strokeWidth={1.5 * 100 / 13.5} strokeLinecap="round" strokeLinejoin="round">
          <path d="M19 52L42 75L82 26"/>
        </svg>}
    </button>;
  }

  return <LibraryDialog title={title} className="al-native-dialog al-move-dialog" showHeader={false} close={close} locked={busy}>
    <form className="al-native-form al-move-form" data-library-sheet={signature} onSubmit={event => { void submit(event); }}>
      <header><LibraryGlyph name="folder" size={18}/><h2 title={title}>{title}</h2></header>
      <div className="al-dialog-field al-move-search">
        <ReaderGlyph kind="search" size={14}/>
        <input aria-label={t("搜索目标文件夹", "Search destination folders")} placeholder={t("搜索目标文件夹", "Search destination folders")}
          value={search} readOnly={busy} onChange={event => setSearch(event.target.value)}
          onKeyDown={event => { if (event.key === "Enter") event.preventDefault(); }}/>
      </div>
      <div className="al-dialog-inset al-move-list" role="group" aria-label={t("目标文件夹", "Destination folders")}>
        {showRoot && folderRow(null, rootTitle, rootTitle, 0)}
        {visibleFolders.map(choice => folderRow(choice.folder.id, choice.folder.name, choice.path, choice.depth + (showRoot ? 1 : 0)))}
        {!showRoot && !visibleFolders.length && <p className="al-move-empty">{t("没有匹配的目标文件夹", "No matching destination folders")}</p>}
      </div>
      <p className="al-move-summary"><MiddleEllipsis text={summary}/></p>
      {error && <p className="al-error" role="alert">{error}</p>}
      <LibraryDialogActions confirmTitle={t("移动到此处", "Move here")} close={close} locked={busy} confirmDisabled={!canMove}/>
    </form>
  </LibraryDialog>;
}
