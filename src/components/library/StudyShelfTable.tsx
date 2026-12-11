import { ChevronDown, ChevronUp } from "lucide-react";
import { useText } from "../../store/i18n";

export type ShelfColumnSort="name"|"pages"|"progress"|"size"|"updated"|"recent";
const listDate=new Intl.DateTimeFormat("sv-SE",{year:"numeric",month:"2-digit",day:"2-digit",hour:"2-digit",minute:"2-digit"});

export function ShelfTableHeader({sort,reverse,study,choose}:{sort:string;reverse:boolean;study:boolean;choose:(field:ShelfColumnSort)=>void}) {
  const t=useText();
  function header(label:string,field:ShelfColumnSort,extra="") {
    const active=sort===field || study && field==="updated" && sort==="recent";
    const Arrow=(field==="name")!==reverse ? ChevronUp : ChevronDown;
    return <button type="button" className={"al-study-cell "+extra} aria-pressed={active} onClick={()=>choose(field)}>
      {label}{active && <Arrow size={12} aria-hidden="true"/>}</button>;
  }
  return <div className="al-study-head">
    {header(t("名称","Name"),"name","al-study-name")}
    <span className="al-study-cell al-study-folder">{t("所属文件夹","Folder")}</span>
    <span className="al-study-cell al-study-tags">{t("标签","Tags")}</span>
    {header(study?t("节点数","Nodes"):t("页数/章数","Pages/chapters"),"pages")}{header(study?t("复习状态","Review"):t("阅读进度","Progress"),"progress")}
    {header(t("大小","Size"),"size","al-study-size")}{header(study?t("最近更新","Updated"):t("最近打开","Opened"),study?"updated":"recent","al-study-date")}
    <span className="al-study-action">{t("操作","Actions")}</span>
  </div>;
}

export function ShelfTableCells({folder,tags,count,review,due,bytes,date}:{
  folder?:string;tags?:string[];count?:string;review?:string;due?:boolean;bytes?:number;date:number;
}) {
  const size=bytes===undefined ? undefined : Math.max(0,bytes);
  const scale=size ? Math.min(3,Math.floor(Math.log10(size)/3)) : 0;
  const amount=(size ?? 0)/1000**scale;
  const decimals=scale===3 ? 2 : scale>0 && amount<10 ? 1 : 0;
  return <>
    <span className="al-study-cell al-study-folder">{folder ?? "—"}</span>
    <span className="al-study-cell al-study-tags">{tags?.map(tag=>tag.startsWith("#")?tag:"#"+tag).join(" · ") || "—"}</span>
    <span className="al-study-cell">{count ?? "—"}</span>
    <span className="al-study-cell" data-due={due}>{review ?? "—"}</span>
    <span className="al-study-cell al-study-size">{size===undefined?"—":amount.toFixed(decimals)+" "+["B","KB","MB","GB"][scale]}</span>
    <span className="al-study-cell al-study-date">{listDate.format(date).replaceAll("-","/")}</span>
  </>;
}
