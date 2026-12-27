import type { AexusDocument, Topic } from "../../types/aexus";
import { sourcesFor } from "./SourceMerge";
import { rawDetail, sourceOf } from "../study/StudyCardModel";

export type TopicLabelTranslate = (zh: string, en: string) => string;

export function isGraphicExcerptFallback(topic: Topic): boolean {
  if (topic.title.trim()) return false;
  const imagePath = rawDetail(topic).imagePath;
  return Boolean(topic.image || (typeof imagePath === "string" && imagePath.trim()));
}

function explicitPageIndex(topic: Topic): number | null {
  const detailPage = rawDetail(topic).pageIndex;
  if (typeof detailPage === "number" && Number.isInteger(detailPage) && detailPage >= 0) return detailPage;
  const sourcePage = sourcesFor(topic)[0]?.extras.aexusPageIndex;
  if (typeof sourcePage === "number" && Number.isInteger(sourcePage) && sourcePage >= 0) return sourcePage;
  const directPage = topic.extras.aexusPageIndex;
  if (typeof directPage === "number" && Number.isInteger(directPage) && directPage >= 0) return directPage;
  return null;
}

export function topicDisplayLabel(
  topic: Topic,
  docTitles: ReadonlyMap<string, string> | readonly AexusDocument[],
  t: TopicLabelTranslate,
  formatTitle: (title: string) => string = value => value,
): string {
  const text = formatTitle(topic.title);
  if (text.trim()) return text;
  if (!isGraphicExcerptFallback(topic)) return t("未命名", "Untitled");
  const src = sourceOf(topic);
  const docTitle = src.documentID
    ? (docTitles instanceof Map
      ? docTitles.get(src.documentID)
      : (docTitles as readonly AexusDocument[]).find(d => d.id === src.documentID)?.title)?.trim() ?? ""
    : "";
  const page = explicitPageIndex(topic);
  const parts = [docTitle, page !== null ? `p.${page + 1}` : ""].filter(Boolean);
  return parts.length ? `${t("区域摘录", "Graphic excerpt")} · ${parts.join(" · ")}` : t("图片摘录", "Image excerpt");
}
