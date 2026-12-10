import { Fragment, useEffect, useRef, useState } from "react";
import { api } from "../../api/tauri";
import { useAexusFields, useAexusStore } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import type { AexusDocument } from "../../types/aexus";
import { LibraryDialog, LibraryDialogActions } from "./LibraryControls";
import { LibraryGlyph } from "./LibraryGlyph";
import { DocumentCover } from "./ShelfItem";
import "./LibraryDocumentInfo.css";

function fileExtension(path: string): string {
  const name = path.split(/[\\/]/u).at(-1) ?? "";
  const dot = name.lastIndexOf(".");
  return dot > 0 ? name.slice(dot + 1).toLowerCase() : "";
}

function fileSizeLabel(value: number): string {
  const bytes = Number.isFinite(value) ? Math.trunc(Math.max(0, value)) : 0;
  const units = ["bytes", "KB", "MB", "GB", "TB", "PB", "EB"];
  const unit = bytes > 0 ? Math.min(units.length - 1, Math.floor(Math.log10(bytes) / 3)) : 0;
  const digits = unit <= 1 ? 0 : unit === 2 ? 1 : 2;
  return new Intl.NumberFormat(undefined, { maximumFractionDigits: digits }).format(bytes / 1000 ** unit) + " " + units[unit];
}

function clockLabel(milliseconds: number): string {
  const seconds = Math.floor((Number.isFinite(milliseconds) ? Math.max(0, milliseconds) : 0) / 1000);
  const minutes = Math.floor(seconds / 60);
  return (minutes >= 60 ? Math.floor(minutes / 60) + ":" + String(minutes % 60).padStart(2, "0") : String(minutes)) +
    ":" + String(seconds % 60).padStart(2, "0");
}

function progressLabel(doc: AexusDocument, t: ReturnType<typeof useText>): string {
  if (doc.format === "media") {
    return clockLabel(doc.mediaPositionMilliseconds ?? 0) + " / " +
      (doc.mediaInfo ? clockLabel(doc.mediaInfo.durationMs) : t("时长待解析", "Duration pending"));
  }
  if (doc.pageCount <= 0) return doc.format === "epub" ? t("章数待解析", "Chapter count pending") : t("页数待解析", "Page count pending");
  const page = Math.min(Math.max(0, doc.currentPage), doc.pageCount - 1) + 1;
  const progress = Math.round((Number.isFinite(doc.readingProgress) ? Math.max(0, Math.min(1, doc.readingProgress)) : 0) * 100);
  return t("第 ", "") + page + " / " + doc.pageCount + (doc.format === "epub" ? t(" 章", " chapters") : t(" 页", " pages")) +
    t("（" + progress + "%）", " (" + progress + "%)");
}

export function LibraryDocumentInfo({ documentID, signature, close }: {
  documentID: string; signature: string; close: () => void;
}) {
  const t = useText();
  const { documents, folders, studySets, platform, refreshLibrary, setRoute, setActiveTag } =
    useAexusFields("documents", "folders", "studySets", "platform", "refreshLibrary", "setRoute", "setActiveTag");
  const current = documents.find(item => item.id === documentID);
  const opened = useRef(current);
  const doc = current ?? opened.current;
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const pending = useRef(false);
  const mounted = useRef(true);
  useEffect(() => { mounted.current = true; return () => { mounted.current = false; }; }, []);

  async function perform(action: () => Promise<void>) {
    if (pending.current || !mounted.current) return;
    pending.current = true; setBusy(true); setError("");
    try {
      await action();
    } catch (failure) {
      if (mounted.current) setError(failure instanceof Error ? failure.message : String(failure));
    } finally {
      pending.current = false;
      if (mounted.current) setBusy(false);
    }
  }

  function open(kind: "document" | "study", id: string) {
    return perform(async () => {
      await refreshLibrary();
      if (!mounted.current) return;
      const state = useAexusStore.getState();
      const available = kind === "document" ? state.documents.some(item => item.id === id && !item.isTrashed) :
        state.studySets.some(item => item.id === id && !item.isTrashed);
      if (!available) throw new Error(kind === "document" ? t("文档已删除或移入回收站", "The document was deleted or moved to Trash") :
        t("学习集已删除或移入回收站", "The study set was deleted or moved to Trash"));
      close();
      state.setRoute(kind === "document" ? { kind: "document", documentId: id } : { kind: "study", studySetId: id });
    });
  }

  function reveal() {
    return perform(async () => {
      const available = useAexusStore.getState().documents.some(item => item.id === documentID);
      if (!available) throw new Error(t("文档已不存在，请重新选择。", "The document is no longer available. Please select it again."));
      await api.revealDocumentSource(documentID);
    });
  }

  if (!doc) return <LibraryDialog title={t("文档信息", "Document information")} close={close}>
    <p role="alert">{t("文档已不存在，请重新选择。", "The document is no longer available. Please select it again.")}</p>
  </LibraryDialog>;

  const sourcePath = doc.originalFilePath?.trim() ? doc.originalFilePath : doc.filePath;
  const sourceExtension = fileExtension(sourcePath);
  const converted = !!doc.originalFilePath && (sourceExtension !== fileExtension(doc.filePath) || !!doc.conversionWarnings?.length);
  const warnings = (doc.conversionWarnings ?? []).map(warning => warning.trim()).filter(Boolean).join("\n");
  const tags = Array.from(new Set(doc.tags.map(tag => tag.trim().replace(/^#+/u, "")).filter(Boolean)));
  const linked = studySets.filter(study => !study.isTrashed && study.documentIDs.includes(doc.id));
  const rows: Array<[string, string]> = [
    [t("文件格式", "File format"), sourceExtension.toUpperCase() || doc.format.toUpperCase()],
    [doc.format === "epub" ? t("章节与进度", "Chapters and progress") : t("页数与进度", "Pages and progress"), progressLabel(doc, t)],
    [t("文件大小", "File size"), fileSizeLabel(doc.fileSize)],
    [t("所属文件夹", "Folder"), folders.find(folder => folder.id === doc.folderID)?.name ?? t("根目录", "Root")],
    [t("书签数量", "Bookmarks"), doc.bookmarks.length + t(" 个", "")],
  ];
  const revealLabel = platform === "macos" || platform === "darwin" ? t("在 Finder 中显示", "Show in Finder") :
    t("在文件管理器中显示", "Show in file manager");

  return <LibraryDialog title={t("文档信息", "Document information")} close={close} locked={busy}
    className="al-native-dialog al-document-info-dialog" showHeader={false}>
    <form className="al-document-info" data-library-sheet={signature}
      onSubmit={event => { event.preventDefault(); void open("document", doc.id); }}>
      <div className="al-document-info-top">
        <div className="al-document-info-cover"><DocumentCover doc={doc}/></div>
        <div className="al-document-info-summary">
          <h2 title={doc.title}>{doc.title}</h2>
          <dl>{rows.map(([label, value]) => <Fragment key={label}>
            <dt>{label}</dt><dd title={value}>{value}</dd>
          </Fragment>)}</dl>
          {!!tags.length && <div className="al-document-info-tags" role="group" aria-label={t("标签", "Tags")}>
            {tags.map(tag => <button key={tag} type="button" disabled={busy} title={t("按标签筛选：", "Filter by tag: ") + "#" + tag}
              onClick={() => { setActiveTag(tag); close(); setRoute({ kind: "library", section: "documents" }); }}>{"#" + tag}</button>)}
          </div>}
        </div>
      </div>
      <hr/>
      <section className="al-document-info-text">
        <h3>{converted ? t("原始文件路径", "Original file path") : t("本地文件路径", "Local file path")}</h3>
        <p title={sourcePath}>{sourcePath}</p>
      </section>
      {warnings && <section className="al-document-info-text al-document-info-warning">
        <h3>{t("转换提示", "Conversion notes")}</h3><p title={warnings}>{warnings}</p>
      </section>}
      {!!linked.length && <section className="al-document-info-linked">
        <h3>{t("关联学习集", "Linked study sets") + "（" + linked.length + "）"}</h3>
        <div>{linked.map(study => <button key={study.id} type="button" disabled={busy} title={study.title}
          onClick={() => { void open("study", study.id); }}><LibraryGlyph name="study" size={13}/><span>{study.title}</span></button>)}</div>
      </section>}
      {error && <p className="al-error" role="alert">{error}</p>}
      <footer>
        <button type="button" className="al-document-info-reveal" disabled={busy || !current || !sourcePath.trim()}
          onClick={() => { void reveal(); }}><LibraryGlyph name="folder" size={14}/>{revealLabel}</button>
        <LibraryDialogActions cancelTitle={t("关闭", "Close")} confirmTitle={t("打开文档", "Open document")}
          close={close} locked={busy} confirmDisabled={!current || current.isTrashed} autoFocusConfirm/>
      </footer>
    </form>
  </LibraryDialog>;
}
