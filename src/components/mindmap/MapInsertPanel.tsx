import { useText } from "../../store/i18n";
import { Braces, Calendar, CircleDot, FileText, Frame, GitMerge, ImagePlus, Link2, MessageSquare, Network, Sticker, Tags, X } from "lucide-react";

type Detail = "links"|"media"|"equation"|"task"|"details"|"notes"|"marker";
interface Props {
  hasTopic:boolean;
  onClose():void;
  detail(key:Detail):void;
  annotation(key:"boundaries"|"summaries"|"relationships"):void;
  float():void;
}
export function MapInsertPanel({hasTopic,onClose,detail,annotation,float}:Props){
  const t=useText();
  const choices=[
    [t("超链接","Hyperlink"),Link2,()=>detail("links")],
    [t("主题链接","Topic link"),Network,()=>detail("links")],
    [t("本地图片","Local image"),ImagePlus,()=>detail("media")],
    [t("公式","Equation"),Braces,()=>detail("equation")],
    [t("任务","Task"),Calendar,()=>detail("task")],
    [t("自由主题","Floating topic"),CircleDot,float],
    [t("标注","Callout"),MessageSquare,()=>detail("details")],
    [t("联系","Relationship"),GitMerge,()=>annotation("relationships")],
    [t("外框","Boundary"),Frame,()=>annotation("boundaries")],
    [t("概要","Summary"),Braces,()=>annotation("summaries")],
    [t("备注","Note"),FileText,()=>detail("notes")],
    [t("标签","Label"),Tags,()=>detail("details")],
    [t("图标与贴纸","Icons and stickers"),Sticker,()=>detail("marker")]
  ] as const;
  return <section className="mm-insert" data-map-detail="insert" role="dialog" aria-label={t("插入","Insert")}>
    <header><strong>{t("插入","Insert")}</strong><button aria-label={t("关闭","Close")} onClick={onClose}><X size={14}/></button></header>
    {choices.map(([name,Icon,act],i)=><button className={i===5||i===10?"mm-insert-divider":undefined} key={name} disabled={!hasTopic&&i!==5} onClick={act}><Icon size={14}/>{name}</button>)}
  </section>;
}
