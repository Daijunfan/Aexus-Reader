import { useMemo, useState } from "react";
import { useText } from "../../store/i18n";
import type { AexusDocument, StudySet, StudyViewMode } from "../../types/aexus";
import { ReaderGlyph, type ReaderGlyphKind } from "../common/ReaderGlyph";
import { AxSelect } from "../common/AxSelect";

interface StudyNavigatorSidebarProps {
  study: StudySet;
  studySets: StudySet[];
  folders: Array<{ id: string; name: string }>;
  mountedDocs: AexusDocument[];
  activeDocId: string | null;
  viewMode: StudyViewMode;
  onSelectMode: (mode: StudyViewMode) => void;
  onSelectDocument: (docId: string) => void;
  onOpenStudySet: (studyId: string) => void;
  onOpenSearch: (initialQuery: string) => void;
  onAttachDocument: (anchor: DOMRect, trigger: HTMLElement) => void;
  onClose: () => void;
}

function docGlyph(format: AexusDocument["format"]): ReaderGlyphKind {
  if (format === "epub") return "notebook";
  if (format === "markdown") return "outline";
  return "singleDocument";
}

function docExtentLabel(doc: AexusDocument, t: (zh: string, en: string) => string): string {
  const count = Math.max(1, doc.pageCount || 1);
  if (doc.format === "epub") return t(`${count} 章`, `${count} ch.`);
  if (doc.format === "media") return t("媒体", "Media");
  if (doc.format === "image") return t("图片", "Image");
  return t(`${count} 页`, `${count} pp.`);
}

export function StudyNavigatorSidebar({
  study,
  studySets,
  folders,
  mountedDocs,
  activeDocId,
  viewMode,
  onSelectMode,
  onSelectDocument,
  onOpenStudySet,
  onOpenSearch,
  onAttachDocument,
  onClose,
}: StudyNavigatorSidebarProps) {
  const t = useText();
  const [section, setSection] = useState<"contents" | "studySets">("contents");
  const [query, setQuery] = useState("");
  const [folderScope, setFolderScope] = useState<"all" | "unfiled" | string>("all");

  const trimmed = query.trim().toLocaleLowerCase();
  const matches = (title: string) => !trimmed || title.toLocaleLowerCase().includes(trimmed);

  const filteredDocuments = useMemo(
    () => mountedDocs.filter(d => !d.isTrashed && matches(d.title)),
    [mountedDocs, trimmed],
  );

  const filteredStudies = useMemo(
    () =>
      studySets.filter(s => {
        if (s.isTrashed || !matches(s.title)) return false;
        if (folderScope === "all") return true;
        if (folderScope === "unfiled") return !s.folderID;
        return s.folderID === folderScope;
      }),
    [studySets, trimmed, folderScope],
  );

  const showsOutline = viewMode === "outlineOnly" || viewMode === "splitDocAndOutline";
  const showsSynthesis = viewMode !== "docOnly";

  const showSynthesis = (outline: boolean) => {
    const hasDoc = viewMode !== "mindMapOnly" && viewMode !== "outlineOnly";
    if (outline) {
      onSelectMode(hasDoc ? "splitDocAndOutline" : "outlineOnly");
    } else {
      onSelectMode(hasDoc ? "splitDocAndMindMap" : "mindMapOnly");
    }
  };

  return (
    <aside className="study-side study-nav-sidebar" aria-label={t("学习集导航", "Study navigator")}>
      <header className="sn-header">
        <ReaderGlyph kind="notebook" size={16} />
        <strong>{t("学习集导航", "Study navigator")}</strong>
        <button
          type="button"
          className="sn-close"
          title={t("关闭学习集导航", "Close study navigator")}
          aria-label={t("关闭学习集导航", "Close study navigator")}
          onClick={onClose}
        >
          <ReaderGlyph kind="close" size={12} />
        </button>
      </header>

      <div className="sn-scope-wrap">
        <div className="study-segments sn-segments" role="tablist" aria-label={t("导航范围", "Navigation scope")}>
          <button
            type="button"
            role="tab"
            aria-selected={section === "contents"}
            aria-pressed={section === "contents"}
            onClick={() => { setSection("contents"); setQuery(""); }}
          >
            {t("当前学习集", "Current Study")}
          </button>
          <button
            type="button"
            role="tab"
            aria-selected={section === "studySets"}
            aria-pressed={section === "studySets"}
            onClick={() => { setSection("studySets"); setQuery(""); }}
          >
            {t("学习集", "Study Sets")}
          </button>
        </div>
      </div>

      <div className="sn-search-wrap">
        <label className="sn-search">
          <ReaderGlyph kind="search" size={13} />
          <input
            value={query}
            placeholder={section === "contents" ? t("查找文档或子脑图", "Find documents or submaps") : t("查找学习集名称", "Find study sets")}
            aria-label={t("查找名称", "Filter by name")}
            onChange={e => setQuery(e.target.value)}
          />
          {query && (
            <button
              type="button"
              className="sn-search-clear"
              aria-label={t("清除名称筛选", "Clear filter")}
              onClick={() => setQuery("")}
            >
              <ReaderGlyph kind="close" size={10} />
            </button>
          )}
        </label>
      </div>

      {section === "studySets" && folders.length > 0 && (
        <div className="sn-folder-wrap">
          <ReaderGlyph kind="folder" size={13} />
          <AxSelect
            size="sm"
            className="sn-folder-select"
            aria-label={t("按文件夹筛选学习集", "Filter study sets by folder")}
            value={folderScope}
            options={[
              { value: "all", label: t("全部文件夹", "All Folders") },
              { value: "unfiled", label: t("未分类", "Unfiled") },
              ...folders
                .slice()
                .sort((a, b) => a.name.localeCompare(b.name))
                .map(f => ({ value: f.id, label: f.name })),
            ]}
            onChange={setFolderScope}
          />
        </div>
      )}

      <div className="sn-scroll">
        {section === "studySets" ? (
          <>
            <div className="sn-section-head">
              <span>{t("学习集", "Study Sets")}</span>
              <small>{filteredStudies.length}</small>
            </div>
            {filteredStudies.length === 0 ? (
              <p className="sn-empty">{t("没有匹配的学习集", "No matching study sets")}</p>
            ) : (
              filteredStudies.map(item => {
                const selected = item.id === study.id;
                return (
                  <button
                    key={item.id}
                    type="button"
                    className={"sn-row" + (selected ? " is-selected" : "")}
                    onClick={() => onOpenStudySet(item.id)}
                  >
                    <span className="sn-row-icon">
                      <ReaderGlyph kind="notebook" size={15} />
                    </span>
                    <span className="sn-row-text">
                      <b>{item.title}</b>
                      <small>{t(`${item.documentIDs.length} 篇文档`, `${item.documentIDs.length} docs`)}</small>
                    </span>
                    {selected && (
                      <span className="sn-row-check">
                        <ReaderGlyph kind="check" size={11} />
                      </span>
                    )}
                  </button>
                );
              })
            )}
          </>
        ) : (
          <>
            <div className="sn-divider" />
            <div className="sn-section-head">
              <span>{t("脑图与大纲", "Mind Map & Outline")}</span>
            </div>
            <button
              type="button"
              className={"sn-row" + (showsSynthesis && !showsOutline ? " is-selected" : "")}
              onClick={() => showSynthesis(false)}
            >
              <span className="sn-row-icon">
                <ReaderGlyph kind="mindMapTree" size={15} />
              </span>
              <span className="sn-row-text">
                <b>{t("主脑图", "Main Mind Map")}</b>
              </span>
              {showsSynthesis && !showsOutline && (
                <span className="sn-row-check">
                  <ReaderGlyph kind="check" size={11} />
                </span>
              )}
            </button>
            <button
              type="button"
              className={"sn-row" + (showsOutline ? " is-selected" : "")}
              onClick={() => showSynthesis(true)}
            >
              <span className="sn-row-icon">
                <ReaderGlyph kind="outline" size={15} />
              </span>
              <span className="sn-row-text">
                <b>{t("大纲", "Outline")}</b>
              </span>
              {showsOutline && (
                <span className="sn-row-check">
                  <ReaderGlyph kind="check" size={11} />
                </span>
              )}
            </button>

            <div className="sn-section-head">
              <span>{t("当前学习集文档", "Study Set Documents")}</span>
              <small>{filteredDocuments.length}</small>
            </div>
            {filteredDocuments.length === 0 ? (
              <p className="sn-empty">{t("没有匹配的关联文档", "No matching documents")}</p>
            ) : (
              filteredDocuments.map(doc => {
                const selected = doc.id === activeDocId;
                return (
                  <button
                    key={doc.id}
                    type="button"
                    className={"sn-row" + (selected ? " is-selected" : "")}
                    onClick={() => onSelectDocument(doc.id)}
                  >
                    <span className="sn-row-icon">
                      <ReaderGlyph kind={docGlyph(doc.format)} size={15} />
                    </span>
                    <span className="sn-row-text">
                      <b>{doc.title}</b>
                      <small>{docExtentLabel(doc, t)}</small>
                    </span>
                    {selected && (
                      <span className="sn-row-check">
                        <ReaderGlyph kind="check" size={11} />
                      </span>
                    )}
                  </button>
                );
              })
            )}
          </>
        )}
      </div>

      <footer className="sn-footer">
        <button
          type="button"
          title={t("检索学习集卡片内容", "Search cards in study set")}
          onClick={() => onOpenSearch(query.trim())}
        >
          <ReaderGlyph kind="search" size={13} />
          <span>{t("全文检索", "Full-Text Search")}</span>
        </button>
        <button
          type="button"
          title={t("关联文档到当前学习集", "Attach documents to study set")}
          onClick={e => onAttachDocument(e.currentTarget.getBoundingClientRect(), e.currentTarget)}
        >
          <ReaderGlyph kind="importDoc" size={13} />
          <span>{t("关联文档", "Attach")}</span>
        </button>
      </footer>
    </aside>
  );
}
