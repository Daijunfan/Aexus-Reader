import { useState } from "react";
import { Check, ChevronDown, ChevronRight, Link2, Search } from "lucide-react";
import { useText } from "../../store/i18n";
import type { TitleBacklink } from "../mindmap/titleLinkIndex";
import "./TitleBacklinksPanel.css";

export interface TitleBacklinksPanelProps {
  title: string;
  currentSheetId?: string;
  backlinks: readonly TitleBacklink[];
  linkedTopicIds?: ReadonlySet<string>;
  onJumpTopic: (topicId: string, sheetId: string) => void;
  onPromoteRelationship?: (sourceTopicId: string) => void;
  onFindInDocument?: (term: string) => void;
}

export function TitleBacklinksPanel({
  title,
  currentSheetId,
  backlinks,
  linkedTopicIds,
  onJumpTopic,
  onPromoteRelationship,
  onFindInDocument,
}: TitleBacklinksPanelProps) {
  const t = useText();
  const [open, setOpen] = useState(true);
  const primaryTerm = title.split(/[;；]/)[0]?.trim() || title.trim();
  const canFindInDoc = Boolean(onFindInDocument && primaryTerm);

  if (backlinks.length === 0 && !canFindInDoc) return null;

  return (
    <section
      className="study-backlinks"
      aria-label={t("标题反向链接", "Title backlinks")}
      data-control-id="study.card.backlinksPanel"
    >
      <div className="study-backlinks-header">
        <button
          type="button"
          className="study-backlinks-toggle"
          aria-expanded={open}
          data-control-id="study.card.backlinksToggle"
          onClick={() => setOpen(prev => !prev)}
        >
          {open ? <ChevronDown size={13} /> : <ChevronRight size={13} />}
          <span>{t(`标题反向链接 (${backlinks.length})`, `Title backlinks (${backlinks.length})`)}</span>
        </button>

        {canFindInDoc && (
          <button
            type="button"
            className="study-backlinks-find"
            data-control-id="study.card.findInDoc"
            onClick={() => onFindInDocument?.(primaryTerm)}
          >
            <Search size={12} />
            <span>{t("在文档中查找此标题", "Find title in document")}</span>
          </button>
        )}
      </div>

      {open && backlinks.length > 0 && (
        <ul className="study-backlinks-list">
          {backlinks.map(item => {
            const isLinked = Boolean(linkedTopicIds?.has(item.sourceTopicId));
            return (
              <li key={item.sourceTopicId} className="study-backlinks-item">
                <button
                  type="button"
                  className="study-backlinks-pill"
                  data-control-id={`study.card.backlink.${item.sourceTopicId}`}
                  onClick={() => onJumpTopic(item.sourceTopicId, item.sourceSheetId)}
                >
                  <span className="study-backlinks-title-row">
                    <strong className="study-backlinks-source">{item.sourceTitle}</strong>
                    <span className="study-backlinks-term">{item.matchedTerm}</span>
                  </span>
                  <span className="study-backlinks-snippet">{item.snippet}</span>
                </button>

                {onPromoteRelationship && (!currentSheetId || item.sourceSheetId === currentSheetId) && (
                  <button
                    type="button"
                    className="study-backlinks-promote"
                    data-control-id="study.card.promoteBacklink"
                    data-source-topic-id={item.sourceTopicId}
                    data-linked={isLinked ? "true" : undefined}
                    disabled={isLinked}
                    title={isLinked ? t("已关联", "Linked") : t("升级为关联连线", "Promote to relationship")}
                    onClick={() => { if (!isLinked) onPromoteRelationship(item.sourceTopicId); }}
                  >
                    {isLinked ? <Check size={12} /> : <Link2 size={12} />}
                    <span>{isLinked ? t("已关联", "Linked") : t("升级为关联连线", "Promote to link")}</span>
                  </button>
                )}
              </li>
            );
          })}
        </ul>
      )}
    </section>
  );
}
