import { useEffect } from "react";
import { useText } from "../../store/i18n";
import { Braces, Calendar, CircleDot, FileText, Frame, GitMerge, ImagePlus, Link2, MessageSquare, Network, Sigma, Sticker, Tags, X } from "lucide-react";

type Detail = "links"|"media"|"equation"|"task"|"details"|"notes"|"marker";
interface Props {
  hasTopic:boolean;
  onClose():void;
  detail(key:Detail):void;
  annotation(key:"boundaries"|"summaries"|"relationships"):void;
  callout?():void;
  float():void;
}
export function MapInsertPanel({hasTopic,onClose,detail,annotation,callout,float}:Props){
  const t=useText();
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => { if (e.key === "Escape") onClose(); };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [onClose]);
  const choices=[
    [t("超链接","Hyperlink"),Link2,()=>detail("links"),false],
    [t("主题链接","Topic link"),Network,()=>detail("links"),false],
    [t("本地图片","Local image"),ImagePlus,()=>detail("media"),false],
    [t("公式","Equation"),Sigma,()=>detail("equation"),false],
    [t("任务","Task"),Calendar,()=>detail("task"),false],
    [t("自由主题","Floating topic"),CircleDot,float,true],
    [t("标注","Callout"),MessageSquare,()=>callout?callout():detail("details"),false],
    [t("联系","Relationship"),GitMerge,()=>annotation("relationships"),false],
    [t("外框","Boundary"),Frame,()=>annotation("boundaries"),false],
    [t("概要","Summary"),Braces,()=>annotation("summaries"),false],
    [t("备注","Note"),FileText,()=>detail("notes"),false],
    [t("标签","Label"),Tags,()=>detail("details"),false],
    [t("图标与贴纸","Icons and stickers"),Sticker,()=>detail("marker"),true]
  ] as const;
  return <section className="mm-insert" data-map-detail="insert" role="dialog" aria-label={t("插入","Insert")}>
    <header><strong>{t("插入","Insert")}</strong><button aria-label={t("关闭","Close")} onClick={onClose}><X size={14}/></button></header>
    {choices.map(([name,Icon,act,alwaysEnabled],i)=><button className={i===5||i===10?"mm-insert-divider":undefined} key={name} disabled={!hasTopic&&!alwaysEnabled} onClick={act}><Icon size={14}/>{name}</button>)}
  </section>;
}
