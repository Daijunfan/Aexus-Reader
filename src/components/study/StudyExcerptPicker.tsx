import { useMemo, useRef, useState, useSyncExternalStore } from "react";
import { FileText, Quote, Search, X } from "lucide-react";
import { AxSelect } from "../common/AxSelect";
import { useAexusStore } from "../../store/useAexusStore";
import { resolveGlobalInsertionMode } from "./excerptInsertionModes";
import { useText } from "../../store/i18n";
import { HIGHLIGHT_PALETTE, type AexusDocument, type Excerpt, type ExcerptInsertionMode } from "../../types/aexus";
import { splitClozes } from "../common/clozeText";
import { linkedExcerptIDs } from "../mindmap/StudyExcerptNavigation";
import { studySession } from "../mindmap/WorkbookSession";
import { ExcerptInsertionModeControl } from "./ExcerptInsertionModeControl";
import { Popup } from "./StudyControls";
import type { StudyExcerptPickerModel } from "./useStudyExcerptPicker";
import "./StudyExcerptPicker.css";

interface Props {
  studyID: string;
  onChangeMode: (mode: ExcerptInsertionMode) => Promise<void>;
  model: StudyExcerptPickerModel;
  documents: readonly AexusDocument[];
  anchor: DOMRect | null;
  trigger?: HTMLElement | null;
  close: () => void;
  onSelect: (excerpt: Excerpt) => void;
  onInsert: (excerpt: Excerpt) => Promise<void>;
}

function sourcePosition(excerpt: Excerpt) {
  if (!excerpt.mediaRange) return String(excerpt.pageIndex + 1);
  const { startMs, endMs } = excerpt.mediaRange;
  const fractions = startMs % 1000 !== 0 || endMs % 1000 !== 0;
  const pad = (value: number) => String(value).padStart(2, "0");
  function clock(ms: number) {
    const time = Math.max(0, ms);
    const seconds = Math.floor(time / 1000), minutes = Math.floor(seconds / 60);
    const prefix = minutes >= 60 ? Math.floor(minutes / 60) + ":" + pad(minutes % 60) : String(minutes);
    return prefix + ":" + pad(seconds % 60) + (fractions ? "." + String(time % 1000).padStart(3, "0") : "");
  }
  return startMs === endMs ? clock(startMs) : clock(startMs) + "–" + clock(endMs);
}

export function StudyExcerptPicker({ studyID, onChangeMode, model, documents, anchor, trigger, close, onSelect, onInsert }: Props) {
  const t = useText();
  const { criteria, change, matches, colors, exLoading, exError, loadExcerpts, ownsPicker } = model;
  const { query, documentID, colorIndex, active } = criteria;
  const insertionMode = useAexusStore(s => resolveGlobalInsertionMode(s.settings));
  const session = studySession(studyID);
  const book = useSyncExternalStore(session.subscribe, () => session.snapshot().book);
  // Badges represent direct references. The map also resolves group and legacy matches on activation.
  const linked = useMemo(() => book ? linkedExcerptIDs(book) : null, [book]);
  const ready = model.excerptFilter?.studySetID === studyID;
  const search = useRef<HTMLInputElement>(null);
  const running = useRef<typeof ownsPicker | null>(null);
  const [operation, setOperation] = useState<{ owner: typeof ownsPicker; error: string } | null>(null);
  const insertError = operation?.owner === ownsPicker ? operation.error : "";
  const busy = operation?.owner === ownsPicker && !insertError;
  const titles = useMemo(() => new Map(documents.map(doc => [doc.id, doc.title])), [documents]);
  const colorName = (index: number) => {
    const swatch = HIGHLIGHT_PALETTE[index];
    return swatch ? t(swatch.name, swatch.englishName) : t("颜色 ", "Color ") + String(index + 1);
  };
  const searchLabel = t("搜索摘录正文、批注或标签", "Search excerpt text, comments or tags");
  const empty = model.excerpts.length === 0;
  const run = async (action: () => Promise<void>) => {
    if (running.current === ownsPicker || !ownsPicker()) return;
    running.current = ownsPicker;
    setOperation({ owner: ownsPicker, error: "" });
    let message = "";
    try { await action(); }
    catch (error) { message = String(error) || t("无法添加或定位摘录", "Could not add or reveal the excerpt"); }
    finally { if (running.current === ownsPicker) running.current = null; }
    if (ownsPicker() && search.current?.isConnected) setOperation(message ? { owner: ownsPicker, error: message } : null);
  };

  return <Popup className="study-excerpt-picker" anchor={anchor} trigger={trigger}
    close={close} label={t("摘录选择器", "Excerpt picker")}>
    <div className="sep-query">
      <Search size={12} aria-hidden="true"/>
      <input data-autofocus data-control-id="study.mindmap.excerptQuery" role="searchbox"
        ref={search} aria-label={searchLabel} placeholder={searchLabel} value={query}
        onChange={event => change({ query: event.currentTarget.value })}/>
      {query && <button type="button" aria-label={t("清除搜索", "Clear search")} onClick={() => {
        change({ query: "" });
        search.current?.focus();
      }}><X size={9} strokeWidth={3} aria-hidden="true"/></button>}
    </div>
    <div className="sep-choices">
      <div className="sep-doc-row">
        <FileText size={12} aria-hidden="true"/>
        <AxSelect
          size="sm"
          className="sep-doc-select"
          aria-label={t("文档", "Document")}
          value={documentID ?? ""}
          options={[
            { value: "", label: t("全部文档", "All documents") },
            ...(documentID !== null && !titles.has(documentID)
              ? [{ value: documentID, label: t("来源文档不可用", "Source unavailable"), disabled: true }]
              : []),
            ...documents.map(doc => ({ value: doc.id, label: doc.title })),
          ]}
          onChange={value => change({ documentID: value || null })}
        />
      </div>
      {(colors.length > 0 || colorIndex !== null) && (
        <div className="sep-color-bar" role="group" aria-label={t("颜色", "Color")}>
          <button type="button" className="sep-color-all" aria-pressed={colorIndex === null}
            onClick={() => change({ colorIndex: null })}>{t("全部", "All")}</button>
          {(colorIndex !== null && !colors.includes(colorIndex) ? [colorIndex, ...colors] : colors).map(index => (
            <button key={index} type="button" className="sep-color-dot"
              aria-label={colorName(index)} title={colorName(index)} aria-pressed={colorIndex === index}
              onClick={() => change({ colorIndex: colorIndex === index ? null : index })}>
              <i aria-hidden="true" style={{ backgroundColor: HIGHLIGHT_PALETTE[index]?.base }}/>
            </button>
          ))}
        </div>
      )}
    </div>
    <ExcerptInsertionModeControl value={insertionMode} disabled={busy} onChange={mode => void run(() => onChangeMode(mode))}/>
    <div className="sep-filter">
      <label><input data-control-id="study.mindmap.filterTopics" type="checkbox" checked={active}
        disabled={!ready} onChange={event => change({ active: event.currentTarget.checked })}/>
        {t("仅显示匹配摘录的主题", "Show only topics with matching excerpts")}</label>
      {ready && <span aria-live="polite">{matches.length}{t(" 条", matches.length === 1 ? " match" : " matches")}</span>}
    </div>
    <div className="sep-divider"/>
    {exLoading && <p role="status">{t("正在读取摘录…", "Loading excerpts…")}</p>}
    {exError && <div className="sep-error"><p role="alert">{exError}</p>
      <button type="button" disabled={exLoading} onClick={() => void loadExcerpts()}>{t("重试", "Retry")}</button>
    </div>}
    {insertError && <p role="alert">{insertError}</p>}
    {ready && (matches.length === 0 ? <div className="sep-empty">
      {empty ? <Quote size={18} aria-hidden="true"/> : <Search size={18} aria-hidden="true"/>}
      {empty ? t("此学习集还没有摘录", "No excerpts in this study set") : t("没有匹配的摘录", "No matching excerpts")}
    </div> : <div className="sep-results" aria-busy={busy}>
      {matches.map(excerpt => {
        const source = titles.get(excerpt.documentID) ?? t("来源文档", "Source document");
        const body = excerpt.text || excerpt.ocrText || t("图像摘录", "Image excerpt");
        const isLinked = linked?.has(excerpt.id);
        return <div className="sep-row" key={excerpt.id}>
          <i aria-hidden="true" style={{ backgroundColor: HIGHLIGHT_PALETTE[excerpt.colorIndex]?.base }}/>
          <button type="button" className="sep-source" disabled={busy} onClick={() => {
            if (ownsPicker() && running.current !== ownsPicker && excerpt.studySetID === studyID) onSelect(excerpt);
          }}>
            <span>{splitClozes(body).map(part => part.text).join("")}</span>
            <small>{source} · {sourcePosition(excerpt)}</small>
          </button>
          <button type="button" className="sep-action" disabled={busy || !book} data-linked={isLinked}
            onClick={() => {
              if (excerpt.studySetID === studyID && session.snapshot().book === book) void run(() => onInsert(excerpt));
            }}>
            {isLinked === undefined ? t("等待脑图", "Waiting for map") : isLinked ? t("定位", "Reveal") : t("添加", "Add")}
          </button>
        </div>;
      })}
    </div>)}
  </Popup>;
}
