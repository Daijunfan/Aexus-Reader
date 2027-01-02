import { ChevronDown, ChevronUp } from "lucide-react";
import { useText } from "../../store/i18n";
import { formatBytes } from "../../utils/formatBytes";

export type ShelfColumnSort="name"|"pages"|"progress"|"size"|"updated"|"recent";
const listDate=new Intl.DateTimeFormat("sv-SE",{year:"numeric",month:"2-digit",day:"2-digit",hour:"2-digit",minute:"2-digit"});

export function ShelfTableHeader({sort,ascending,study,choose}:{sort:string;ascending:boolean;study:boolean;choose:(field:ShelfColumnSort)=>void}) {
  const t=useText();
  function header(label:string,field:ShelfColumnSort,extra="") {
    const active=sort===field || study && field==="updated" && sort==="recent";
    const Arrow=ascending ? ChevronUp : ChevronDown;
    return <button type="button" className={"al-study-cell "+extra} aria-pressed={active} onClick={()=>choose(field)}>
      {label}{active && <Arrow size={12} aria-hidden="true"/>}</button>;
  }
  return <div className="al-study-head">
    {header(t("名称","Name"),"name","al-study-name")}
    <span className="al-study-cell al-study-folder">{t("所属文件夹","Folder")}</span>
    <span className="al-study-cell al-study-tags">{t("标签","Tags")}</span>
    {header(study?t("节点数","Nodes"):t("页数/章数","Pages/chapters"),"pages")}{header(study?t("复习状态","Review"):t("阅读进度","Progress"),"progress","al-study-progress")}
    {header(t("大小","Size"),"size","al-study-size")}{header(study?t("最近更新","Updated"):t("最近打开","Opened"),study?"updated":"recent","al-study-date")}
    <span className="al-study-action">{t("操作","Actions")}</span>
  </div>;
}

export function ShelfTableCells({folder,tags,count,review,due,bytes,date}:{
  folder?:string;tags?:string[];count?:string;review?:string;due?:boolean;bytes?:number;date:number;
}) {
  return <>
    <span className="al-study-cell al-study-folder">{folder ?? "—"}</span>
    <span className="al-study-cell al-study-tags">{tags?.map(tag=>tag.startsWith("#")?tag:"#"+tag).join(" · ") || "—"}</span>
    <span className="al-study-cell">{count ?? "—"}</span>
    <span className="al-study-cell al-study-progress" data-due={due}>{review ?? "—"}</span>
    <span className="al-study-cell al-study-size">{bytes===undefined?"—":formatBytes(bytes)}</span>
    <span className="al-study-cell al-study-date">{listDate.format(date).replaceAll("-","/")}</span>
  </>;
}
