import { useMemo, useRef, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { save } from "@tauri-apps/plugin-dialog";
import { writeFile } from "@tauri-apps/plugin-fs";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import { DocumentPdfExport } from "../reader/DocumentPdfExport";
import { pngMap } from "../mindmap/LiveCodeExport";
import { useResource, type Translate } from "./ReviewContent";
import type { Topic } from "../../types/aexus";

const formats = [
  ["md","Markdown 笔记","Markdown notes"],["apkg","Anki 闪卡包","Anki deck"],["opml","OPML 大纲","OPML outline"],
  ["pdf","带批注 PDF","Annotated PDF"],["png","脑图高清长图","Mind map image"],["svg","脑图矢量图","Vector mind map"],
  ["opkg","开放学习集包","Open study package"],["marginpkg","原生笔记包","Native notebook package"],
] as const;
type Format=typeof formats[number][0];
const markdownOptions=[
  ["includeExcerpts","包含摘录正文","Include excerpts",true],["includeComments","包含评论与评论图片","Include comments and their images",true],
  ["includeSnapshots","包含摘录截图","Include excerpt images",true],["includePageCitations","包含来源页码与链接","Include source pages and links",true],
  ["includeTags","包含标签","Include tags",true],["includeColorSwatches","包含摘录颜色","Include excerpt colors",false],
  ["useObsidianWikilinks","使用 Obsidian 双链","Use Obsidian wikilinks",false],
] as const;
const opmlOptions=[
  ["includeExcerptBodyInNote","包含摘录正文","Include excerpts",true],["includeCommentsInNote","包含评论","Include comments",true],
  ["includePageCitations","包含来源页码","Include page citations",true],["includeColorAndMetadataAttrs","包含颜色与卡片属性","Include colors and card metadata",true],
] as const;
function branches(topics:Topic[]) {
  const choices:Topic[]=[],stack=topics.slice().reverse();
  while(stack.length) {const topic=stack.pop()!;choices.push(topic);for(let i=topic.children.length-1;i>=0;i--)stack.push(topic.children[i]);}
  return choices;
}
function filename(title:string,ext:string) {
  let name=Array.from(title.replace(/[\\/:*?"<>|\u0000-\u001f]/g,"-").trim()).slice(0,100).join("").replace(/[. ]+$/,"")||"Aexus";
  if(/^(con|nul|aux|prn|com[1-9]|lpt[1-9])(?:\.|$)/i.test(name))name="_"+name;
  return name+"."+ext;
}

export function ReviewExportConfiguration({initial,t,busyChanged}:{initial:string|null;t:Translate;busyChanged:(busy:boolean)=>void}) {
  const sets=useAexusStore(s=>s.studySets).filter(s=>!s.isTrashed);
  const documents=useAexusStore(s=>s.documents);
  const [id,setID]=useState(initial??sets[0]?.id??"");const study=sets.find(s=>s.id===id);
  const [format,setFormat]=useState<Format>("md"),[hierarchy,setHierarchy]=useState("headingsAndBullets");
  const [flags,setFlags]=useState<Record<string,boolean>>({}),[root,setRoot]=useState(""),[deck,setDeck]=useState("");
  const [citation,setCitation]=useState(true);
  const [progress,setProgress]=useState(true),[logs,setLogs]=useState(true),[media,setMedia]=useState(true);
  const [source,setSource]=useState(false),[history,setHistory]=useState(true),[transparent,setTransparent]=useState(false);
  const [picker,setPicker]=useState(false),[pdf,setPdf]=useState(false),[busy,setBusy]=useState(false);
  const [error,setError]=useState(""),[receipt,setReceipt]=useState("");const locked=useRef(false),host=useRef<HTMLDivElement>(null);
  const cards=useResource(useMemo(()=>id?()=>api.listFlashcards(id,false):null,[id]));
  const book=useResource(useMemo(()=>id?()=>api.getStudyWorkbook(id):null,[id]));
  const names=[...new Set((cards?.data??[]).map(c=>c.deckName).filter(Boolean))].sort((a,b)=>a.localeCompare(b));
  const topics=useMemo(()=>book?.data?branches(book.data.workbook.sheets.flatMap(s=>[s.root,...s.floating])):[],[book]);
  const linked=documents.filter(d=>!d.isTrashed && study?.documentIDs.includes(d.id)), scoped=["md","opml","apkg"].includes(format);
  const isPackage=format==="opkg"||format==="marginpkg";
  function selectFormat(next:Format) {setFormat(next);setPicker(false);setReceipt("");setError("");}
  async function exportFile() {
    if(!study||locked.current)return;
    if(format==="pdf"){setPdf(true);return;}
    locked.current=true;setBusy(true);busyChanged(true);setReceipt("");setError("");
    try {
      const chooser={filters:[{name:format.toUpperCase(),extensions:[format]}]};
      let path=await save({...chooser,defaultPath:filename(study.title,format)});
      while(path&&!path.toLowerCase().endsWith("."+format))path=await save({...chooser,defaultPath:path+"."+format});
      if(!path)return;
      let result:string;
      if(format==="apkg") {
        result=await invoke<string>("export_review_package",{studySetId:id,filePath:path,options:{filterDeckName:deck||null,
          rootNodeID:root||null,includeSchedulingProgress:progress,includeReviewHistory:logs,includeMediaImages:media,includeSourceCitationFooter:citation}});
      } else if(format==="md"||format==="opml"){
        const table=format==="md"?markdownOptions:opmlOptions;
        const options=Object.fromEntries(table.map(([key,,,fallback])=>[key,flags[format+"."+key]??fallback]));
        result=await invoke<string>("export_study_outline_configured",{studySetId:id,filePath:path,format:format==="md"?"markdown":"opml",
          rootNodeID:root||null,options:format==="md"?{...options,hierarchyStyle:hierarchy}:options});
      } else if(isPackage){
        await api.exportNotebookFile({studySetId:id,outputPath:path,includeDocuments:source,includeHistory:history});result=path;
      } else {
        const {workbook}=await api.getStudyWorkbook(id),active=workbook.metadata.activeSheetId;
        const sheet=workbook.sheets.find(s=>s.id===active||s.foreignID===active)??workbook.sheets[0];
        if(!sheet||!host.current)throw new Error(t("工作表不可用","No worksheet available"));
        if(format==="png"){
          const blob=await pngMap(sheet,host.current,transparent,workbook.resources);
          await writeFile(path,new Uint8Array(await blob.arrayBuffer()));
        } else {
          const svg=await api.encodeMindmapFile(workbook,sheet.id,"svg",false);
          await writeFile(path,new TextEncoder().encode(svg));
        }
        result=path;
      }
      if(!result)throw new Error(t("未返回导出文件路径","The exporter did not return a file path"));
      setReceipt(result);
    }catch(reason){setError(String(reason));}
    finally{locked.current=false;setBusy(false);busyChanged(false);}
  }
  return <div ref={host} className="rv-export-config" data-review-export-config={format}>
    <fieldset disabled={busy}>
      <label>{t("学习集","Study set")}<select value={id} onChange={e=>{setID(e.target.value);setDeck("");setRoot("");setPicker(false);setReceipt("");setError("");}}>
        {sets.map(s=><option key={s.id} value={s.id}>{s.title}</option>)}</select></label>
      <div className="rv-export-formats" role="group" aria-label={t("导出格式","Export format")}>{formats.map(([ext,zh,en])=>
        <button type="button" data-review-export-format={ext} key={ext} aria-pressed={ext===format} onClick={()=>selectFormat(ext)}>{t(zh,en)} (.{ext})</button>)}</div>
      <strong>{t("导出设置","Export settings")}</strong>
      {scoped && topics.length>0 && <label>{t("导出范围","Export scope")}<select value={root} onChange={e=>setRoot(e.target.value)}>
        <option value="">{t("全部卡片","All cards")}</option>{topics.map(node=><option value={node.id} key={node.id}>{node.title||node.id}</option>)}</select></label>}
      {format==="md"&&<label>{t("层级样式","Hierarchy style")}<select value={hierarchy} onChange={e=>setHierarchy(e.target.value)}>
        <option value="headingsAndBullets">{t("标题与列表","Headings and lists")}</option><option value="pureIndentedOutline">{t("缩进大纲","Indented outline")}</option></select></label>}
      {(format==="md"||format==="opml")&&(format==="md"?markdownOptions:opmlOptions).map(([key,zh,en,fallback])=>
        <label key={key}><input type="checkbox" checked={flags[format+"."+key]??fallback} onChange={e=>setFlags({...flags,[format+"."+key]:e.target.checked})}/>{t(zh,en)}</label>)}
      {format==="apkg"&&<>
        {!!cards?.error&&<p role="alert">{cards.error}</p>}
        {(names.length>1||deck)&&<div className="rv-export-decks"><button type="button" data-review-export-decks aria-haspopup="listbox" aria-expanded={picker} onClick={()=>setPicker(!picker)}>{deck||t("全部复习卡片组","All review decks")} ▾</button>
          {picker&&<div role="listbox" data-review-export-deck-list aria-label={t("复习卡片组","Review decks")}>{["",...names].map(name=><button type="button" role="option" key={name} data-review-export-deck={name} aria-selected={deck===name} onClick={()=>{setDeck(name);setPicker(false);}}>{name||t("全部复习卡片组","All review decks")}</button>)}</div>}</div>}
        <label><input type="checkbox" checked={citation} onChange={e=>setCitation(e.target.checked)}/>{t("包含来源引用","Include source citation footer")}</label>
        <label><input type="checkbox" checked={progress} onChange={e=>setProgress(e.target.checked)}/>{t("包含复习进度","Include scheduling progress")}</label>
        <label><input type="checkbox" checked={logs} onChange={e=>setLogs(e.target.checked)}/>{t("包含复习历史","Include review history")}</label>
        <label><input type="checkbox" checked={media} onChange={e=>setMedia(e.target.checked)}/>{t("包含媒体图片","Include media images")}</label></>}
      {isPackage&&<><label><input type="checkbox" checked={source} onChange={e=>setSource(e.target.checked)}/>{t("包含原始文档","Include source documents")}</label>
        <label><input type="checkbox" checked={history} onChange={e=>setHistory(e.target.checked)}/>{t("包含版本历史","Include version history")}</label></>}
      {format==="png"&&<label><input type="checkbox" checked={transparent} onChange={e=>setTransparent(e.target.checked)}/>{t("透明背景","Transparent background")}</label>}
      {book?.error&&scoped&&<p role="alert">{book.error}</p>}
      <button type="button" className="rv-primary" disabled={!study||busy||(format==="pdf"&&!linked.some(d=>d.format==="pdf"))||(format==="apkg"&&!cards?.data)} onClick={exportFile}>{format==="pdf"?t("选择 PDF 与页面…","Choose PDF and pages…"):t("导出…","Export…")}</button>
    </fieldset>
    {error&&<p role="alert">{error}</p>}{receipt&&<output>{t("已导出至 ","Exported to ")}{receipt}</output>}
    {pdf&&study&&<DocumentPdfExport documents={linked} activeDocumentId={study.activeDocumentID} studySetId={id} onClose={()=>setPdf(false)}/>}
  </div>;
}
