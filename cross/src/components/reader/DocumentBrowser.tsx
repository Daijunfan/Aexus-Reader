import { useEffect, useRef, useState } from "react";
import { BookOpen, Check, FileText, FolderOpen, Image, Play, Search, Upload, X } from "lucide-react";
import { convertFileSrc } from "@tauri-apps/api/core";
import type { AexusDocument, CategoryFolder } from "../../types/aexus";

export function DocumentIcon({ doc }: { doc: AexusDocument }) {
  const [failed, setFailed] = useState<string | null>(null);
  const path = doc.coverImagePath;
  const canLoad = typeof window !== "undefined" && "__TAURI_INTERNALS__" in window;
  if (path && failed !== path && canLoad) {
    return <img className="doc-cover-icon" src={convertFileSrc(path)} alt="" onError={() => setFailed(path)} />;
  }
  const Icon = doc.format === "epub" ? BookOpen : doc.format === "media" ? Play : doc.format === "image" ? Image : FileText;
  return <Icon size={16} aria-hidden="true" />;
}

interface Props {
  kind: "sidebar" | "picker";
  docs: AexusDocument[];
  folders: CategoryFolder[];
  current: string;
  openIds: string[];
  importing: boolean;
  onOpen: (id: string) => void;
  onImport: () => void;
  onClose: () => void;
  translate: (zh: string, en: string) => string;
}

export function DocumentBrowser({ kind, docs, folders, current, openIds, importing, onOpen, onImport, onClose, translate: t }: Props) {
  const [query, setQuery] = useState("");
  const [folder, setFolder] = useState("");
  const dialog = useRef<HTMLDialogElement>(null);
  useEffect(() => {
    const el = dialog.current;
    if (kind === "picker") el?.showModal();
    return () => el?.close();
  }, [kind]);
  const parents = new Map(folders.map(f => [f.id, f.parentID]));
  const visible = docs.filter(doc => {
    if (!doc.title.toLocaleLowerCase().includes(query.trim().toLocaleLowerCase())) return false;
    if (!folder) return true;
    let ancestor = doc.folderID;
    const seen = new Set<string>();
    while (ancestor && !seen.has(ancestor)) {
      if (ancestor === folder) return true;
      seen.add(ancestor);
      ancestor = parents.get(ancestor);
    }
    return false;
  });
  const title = kind === "picker" ? t("打开文档", "Open document") : t("文档库", "Document library");
  const content = <>
    <header><strong>{title}</strong><button type="button" className="doc-icon" aria-label={t("关闭", "Close")} onClick={onClose}><X size={15} /></button></header>
    <div className="doc-browser-controls">
      <label><Search size={14} /><input autoFocus={kind === "picker"} type="search" value={query}
        aria-label={t("搜索文档名称", "Search document titles")} placeholder={t("搜索文档名称", "Search document titles")}
        onChange={e => setQuery(e.target.value)} onKeyDown={e => {
          if (e.key === "Enter" && !e.nativeEvent.isComposing && visible[0]) onOpen(visible[0].id);
        }} /></label>
      <label><FolderOpen size={14} /><select aria-label={t("文档文件夹", "Document folder")} value={folder} onChange={e => setFolder(e.target.value)}>
        <option value="">{t("全部文件夹", "All folders")}</option>
        {folders.map(f => <option key={f.id} value={f.id}>{f.name}</option>)}
      </select></label>
    </div>
    <div className="doc-browser-list">{visible.map(doc => <button key={doc.id} type="button" onClick={() => onOpen(doc.id)}
      className={doc.id === current ? "selected" : ""} aria-current={doc.id === current ? "page" : undefined}>
      <DocumentIcon doc={doc} />
      <span><strong>{doc.title}</strong><small>{doc.format.toUpperCase()}{doc.format !== "media" && doc.pageCount > 0 && (" · " + doc.pageCount + " " + (doc.format === "epub" ? t("章", "chapters") : t("页", "pages")))}{openIds.includes(doc.id) && " · " + t("已打开", "Open")}</small></span>
      {doc.id === current && <Check size={13} />}
    </button>)}{!visible.length && <p>{t("没有匹配的文档", "No matching documents")}</p>}</div>
    <footer><button type="button" disabled={importing} onClick={onImport}><Upload size={14} />{importing ? t("正在导入…", "Importing…") : t("从文件导入…", "Import files…")}</button></footer>
  </>;
  return kind === "picker"
    ? <dialog ref={dialog} aria-label={title} className="doc-browser doc-picker" onCancel={e => { e.preventDefault(); onClose(); }}>{content}</dialog>
    : <aside aria-label={title} className="doc-browser doc-sidebar">{content}</aside>;
}
