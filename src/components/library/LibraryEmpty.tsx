import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import { isMacPlatform } from "../../store/desktopCommands";
import { ReaderGlyph } from "../common/ReaderGlyph";
import { LibraryGlyph } from "./LibraryGlyph";

interface Props {
  kind:"documents"|"studySets"|"review"|"trash"|"search";
  folder?:boolean;
  action:()=>void;
  secondary?:()=>void;
}

export function LibraryEmpty({kind,folder,action,secondary}:Props) {
  const t = useText();
  const mac = useAexusStore(state=>isMacPlatform(state.platform));
  const primary = mac ? "⌘" : "Ctrl+";
  const shift = mac ? "⇧⌘" : "Ctrl+Shift+";
  const study = t("新建学习集","New study set"), back = t("返回学习集","Study sets"), search = t("全库检索","Search library"), ai = t("AI 助手","AI Assistant");
  const details = {
    documents: {
      title:folder?t("此文件夹暂无文档","No documents in this folder"):t("暂无文档","No documents yet"),
      subtitle:folder?t("导入 PDF、EPUB、Markdown 或图片到当前文件夹，\n或直接将文件拖入此处。","Import a PDF, EPUB, Markdown file or image into this folder, or drop it here."):
        t("导入 PDF、EPUB、Markdown 或图片开始阅读，\n亦可直接将文件拖入此处。","Import a PDF, EPUB, Markdown file or image to start reading, or drop it here."),
      button:t("导入本地文档","Import documents"), hints:[["O",t("导入文档","Import")],["N",study],["F",t("搜索","Search")],["J",ai]],
    },
    studySets: {
      title:folder?t("此文件夹暂无学习集","No study sets in this folder"):t("暂无学习集","No study sets yet"),
      subtitle:folder?t("可在此新建学习集，或将已有学习集拖入当前文件夹。","Create a study set or drag one into this folder."):
        t("新建学习集，将关联文档、摘录与脑图整理在一起。","Keep documents, excerpts and mind maps together in a study set."),
      button:study+"…", hints:[["N",study],["S-N",t("新建文件夹","New folder")],["J",ai],...folder?[]:[["S-T",t("切换主题","Change theme")]]],
    },
    trash: {title:t("回收站为空","Trash is empty"),subtitle:t("移入回收站的文档与学习集会显示在这里。","Deleted documents and study sets appear here."),
      button:t("返回文档库","Back to documents"),hints:[["1",t("返回文档","Documents")],["2",back]]},
    review: {title:t("暂无复习卡片组","No review decks"),subtitle:t("在学习集中将重点卡片加入复习卡片组。","Add cards from your study sets to review them here."),
      button:t("前往学习集","Open study sets"),hints:[["2",back],["K",search]]},
    search: {title:t("未找到匹配内容","No matches"),subtitle:t("请尝试更换关键词，或清除当前筛选条件。","Try another keyword or clear the current filters."),
      button:t("清除搜索与筛选","Clear search and filters"),hints:[["F",t("聚焦搜索","Focus search")],["K",search]]},
  }[kind];
  return <div className="al-empty">
    <div>{kind==="trash"?<ReaderGlyph kind="trash" size={22}/>:<LibraryGlyph size={22} name={kind==="documents"?"document":kind==="studySets"?"study":kind}/>}</div>
    <h3>{details.title}</h3>
    <p>{details.subtitle}</p>
    <div><button onClick={action}><ReaderGlyph size={15} kind={kind==="documents"?"importDoc":kind==="search"?"close":kind==="studySets"?"plus":"notebook"}/>{details.button}</button>
      {secondary && <button onClick={secondary}>{kind==="documents"?t("打开本地入门实验学习集","Open the introductory study set"):t("导入学习集备份…","Import study set backup…")}</button>}</div>
    <footer>{details.hints.map(([key,label])=><span key={key}><kbd>{key.startsWith("S-")?shift:primary}{key.at(-1)}</kbd>{label}</span>)}</footer>
  </div>;
}
