import { useMemo } from "react";
import katex from "katex";
import type { Topic } from "../../types/aexus";
import { topicAttachment } from "./GraphSurfaceImages";
import { taskProgressPercent } from "./TaskProgressValue";
import { useAexusStore } from "../../store/useAexusStore";
import { externalTopicUrl, openTopicExternalLink } from "./topicExternalLink";
import "katex/dist/katex.min.css";

interface Props {
  topic: Topic;
  resources?: Record<string, string>;
  right: number;
  text: (zh: string, en: string) => string;
  onClose: () => void;
  onJumpSource?: (anchor?: DOMRect) => void;
}

export function GraphTopicDetails({ topic, resources, right, text, onClose, onJumpSource }: Props) {
  const attachment = topicAttachment(topic, resources);
  const externalHref = topic.link ? externalTopicUrl(topic.link) : null;
  const formula = useMemo(() => topic.equation ? katex.renderToString(topic.equation, {
    throwOnError: false, trust: false, strict: "ignore", output: "htmlAndMathml",
  }) : "", [topic.equation]);
  return <section role="dialog" data-topic-id={topic.id} aria-label={text("主题详情", "Topic details")}
    className="gs-detail" style={{ right }}>
    <header><strong>{topic.title}</strong><button type="button" aria-label={text("关闭", "Close")} onClick={onClose}>×</button></header>
    {topic.notes && <p>{topic.notes}</p>}
    {formula && <div className="gs-formula" dangerouslySetInnerHTML={{ __html: formula }}/>}
    {topic.callout && <blockquote>{topic.callout}</blockquote>}
    {topic.link && <p>{externalHref ? <a href={externalHref} onClick={e => { e.preventDefault(); void openTopicExternalLink(externalHref).catch(err => useAexusStore.getState().showToast(String(err))); }}>{topic.link}</a> : topic.link}</p>}
    {attachment && <p>{attachment.href ? <a href={attachment.href} download={attachment.name}>{attachment.name}</a> : attachment.name}</p>}
    {topic.sticker && <p>{topic.sticker}</p>}
    {topic.task && <p>{text("任务进度", "Progress")} {taskProgressPercent(topic.task.progress)}% · {[topic.task.assignee, topic.task.start, topic.task.due].filter(Boolean).join(" · ")}</p>}
    {!!topic.labels.length && <p>{topic.labels.map(label => "#" + label).join(" ")}</p>}
    {onJumpSource && <button type="button" onClick={e => onJumpSource(e.currentTarget.getBoundingClientRect())}>{text("查看原文", "Go to source")}</button>}
  </section>;
}
