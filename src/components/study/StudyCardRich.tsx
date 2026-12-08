import { useEffect, useLayoutEffect, useRef, useState, useSyncExternalStore, type CSSProperties, type ReactNode } from "react";
import { BookOpen, Check, ChevronDown, Ellipsis, GitBranch, Image as ImageIcon, Plus, Sigma } from "lucide-react";
import { invoke } from "@tauri-apps/api/core";
import { api } from "../../api/tauri";
import { HIGHLIGHT_PALETTE, type Flashcard } from "../../types/aexus";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import { finishPresentation } from "../../store/presentationAck";
import { dispatchLiveCommand } from "../../store/liveCommands";
import { studySession } from "../mindmap/WorkbookSession";
import { entries } from "../mindmap/workbookEditing";
import { ownedSheets } from "../mindmap/MapChildSheet";
import { planMapAction } from "../mindmap/MapLiveActions";
import { CardImage,CardExcerpt,cardBodyMarkup,useCardSources } from "./StudyCardSources";
import { RichText,splitClozes } from "../review/ReviewContent";
import { NoteResource } from "../reader/NoteResource";
import { bodyOf,colorOf,commentsOf,draftKey,editText,keepRichDraft,locateCard,makeBlock,nodeKey,rawDetail,richDraft,sourceOf,writeDetails,type RichDraft } from "./StudyCardModel";
import { appendImage,changeComment,hierarchy,persistRichCard,pngForCard,snippets } from "./StudyCardActions";
import { StudyCardPopover,type CardAnchor,type CardPanel } from "./StudyCardPopover";
import { useStudyCardFrame } from "./StudyCardFrame";
import "./StudyCardRich.css";

interface Props {
  study:string; node:string; orphaned:string[]; requestId?:string|null; flush:()=>Promise<boolean>; close:()=>void;
  colorRevision?:number;
  goTo:(doc:string,page:number,excerpt?:string)=>void; openFlashcard:(id:string)=>void; select:(node:string)=>void;
}

export function StudyCardRich({study,node,requestId,flush,close,goTo,openFlashcard,select,orphaned,colorRevision}:Props){
  const t=useText(),session=studySession(study),state=useSyncExternalStore(session.subscribe,session.snapshot);
  const db=useAexusStore(s=>s.dbPath),documents=useAexusStore(s=>s.documents),recall=useAexusStore(s=>s.settings["excerpt.recall-mask"]==="true");
  const key=draftKey(db,study,node),d=richDraft(key),row=state.book?locateCard(state.book,node):undefined,topic=row?.topic;
  const [,redraw]=useState(0),[error,setError]=useState(""),[busy,setBusy]=useState(false),[anchor,setAnchor]=useState<CardAnchor|null>(null);
  const [linked,setLinked]=useState<Flashcard[]|null>(null),[editing,setEditing]=useState<string|null>(null),[tags,setTags]=useState(false);
  const [cloze,setCloze]=useState(false),[links,setLinks]=useState(false),[peer,setPeer]=useState(""),[focus,setFocus]=useState(false);
  const [linkRead,setLinkRead]=useState(0),lock=useRef(false),host=useRef<HTMLElement>(null),file=useRef<HTMLInputElement>(null);
  const composer=useRef<HTMLTextAreaElement>(null),bodyInput=useRef<HTMLTextAreaElement>(null),ack=useRef<string|null>(null);
  const {handle,frame,scrim}=useStudyCardFrame(host);
  const blocks=topic?commentsOf(topic):[],source=topic?sourceOf(topic):null;
  const sw=HIGHLIGHT_PALETTE[topic?colorOf(topic):0],doc=documents.find(x=>x.id===source?.documentID&&!x.isTrashed);
  const evidence=useCardSources(study,topic,state.revision),primaryImage=topic?rawDetail(topic).imagePath:null;
  const imagePath=typeof primaryImage==="string"&&primaryImage?primaryImage:evidence.primary?.imagePath;
  const title=d.title?.text??topic?.title??"",body=d.body?.text??(topic?cardBodyMarkup(bodyOf(topic),evidence.primary):"");
  const held=!!(d.title||d.body||d.tags||Object.keys(d.blocks).length||d.composer.trim());
  const selected=blocks.find(b=>b.id===anchor?.block),index=selected?blocks.indexOf(selected):-1;
  const hasChildMap=!!(state.book&&topic&&ownedSheets(state.book,topic).length);
  const mapVisible=()=>!!host.current?.closest(".study-shell")?.querySelector<HTMLElement>(".mm-workspace")?.getBoundingClientRect().width;

  useEffect(()=>{
    if(!topic)return;
    let live=true;setLinked(null);
    const ids=new Set([topic.id,nodeKey(topic)]);
    api.listFlashcards(study).then(all=>{if(live)setLinked(all.filter(c=>c.studySetID===study && !!c.sourceNodeID && ids.has(c.sourceNodeID)));})
      .catch(e=>{if(live)setError(String(e));});
    return()=>{live=false;};
  },[study,node,topic?.id,linkRead,colorRevision]);
  useLayoutEffect(()=>{
    if(!requestId||ack.current===requestId||!topic||host.current?.dataset.nodeId!==topic.id)return;
    ack.current=requestId;finishPresentation({id:requestId},true);
  },[requestId,topic]);

  function change(next:RichDraft){keepRichDraft(key,next);redraw(n=>n+1);}
  function field(f:"title"|"body"|"tags",base:string,text:string){const old=richDraft(key);change({...old,[f]:editText(old[f],base,text)});}
  function blockText(id:string,base:string,text:string){const old=richDraft(key),edits={...old.blocks},next=editText(edits[id],base,text);if(next)edits[id]=next;else delete edits[id];change({...old,blocks:edits});}
  async function run(work:()=>Promise<void>){
    if(lock.current)return;lock.current=true;setBusy(true);setError("");
    try{await work();}catch(e){if(host.current)setError(String(e));}finally{lock.current=false;if(host.current){setBusy(false);redraw(n=>n+1);}}
  }
  const persist=(fn?:Parameters<typeof persistRichCard>[4],submit=false)=>persistRichCard(study,node,key,flush,fn,submit);
  function show(panel:CardPanel,button:HTMLButtonElement,block?:string){setAnchor(prev=>prev?.panel===panel&&prev.block===block?null:{panel,button,block});}
  const panelLabels:Record<CardPanel,string>={
    "review-actions":t("卡片与复习操作","Card and review actions"),color:t("卡片颜色","Card color"),
    "comment-actions":t("批注操作","Comment actions"),image:t("图片","Image"),formula:t("公式","Formula"),
    hierarchy:t("卡片层级","Card hierarchy"),more:t("更多操作","More actions")};
  function trigger(panel:CardPanel,icon:ReactNode,block?:string){return <button type="button" data-card-trigger={panel} data-comment-id={block}
    aria-label={panelLabels[panel]} title={panelLabels[panel]} aria-expanded={anchor?.panel===panel&&anchor.block===block} disabled={busy}
    onClick={e=>show(panel,e.currentTarget,block)}>{icon}</button>;}
  function item(label:string,action:()=>void|Promise<void>,disabled=false,danger=false){return <button key={label} type="button" disabled={disabled||busy} data-danger={danger||undefined}
    onClick={()=>{setAnchor(null);void run(async()=>{await action();});}}>{label}</button>;}
  async function mapAction(command:string,id=node,args:Record<string,string>={}){return dispatchLiveCommand({id:crypto.randomUUID(),command:"mind."+command,nodeID:id,studySetID:study,args});}
  async function reveal(id:string){if(mapVisible())await mapAction("select",id);select(id);}
  async function addHierarchy(action:"child"|"sibling"|"child-map"){const result=await persist((b,r)=>hierarchy(b,r,study,action));if(result.select)await reveal(result.select);}
  async function membership(action:"sync"|"remove"){
    await persist(undefined,true);
    const s=session.snapshot();if(!s.book||s.dirty||s.conflict||s.saving)throw new Error("Workbook changed");
    const cards=await invoke<Flashcard[]>("set_node_review_membership",{studySetId:study,nodeId:node,expectedRevision:s.revision,action});
    setLinked(cards);
  }
  async function comment(action:"up"|"down"|"split"|"merge"|"remove"){
    if(!selected)return;
    const observed={...selected,content:d.blocks[selected.id]?.text??selected.content};
    await persist((b,r)=>changeComment(b,r,study,selected.id,action,observed));
  }
  async function image(blob:Blob){const data=await pngForCard(blob);await persist(async(_b,r,revision)=>{await appendImage(r,study,revision,data);});}
  async function paste(){
    if(!navigator.clipboard?.read)throw new Error(t("系统未提供图片剪贴板读取，可选择本地图片。","Image clipboard access is unavailable. Choose a local image."));
    for(const part of await navigator.clipboard.read()){
      const type=part.types.find(x=>x==="image/png")??part.types.find(x=>x.startsWith("image/"));
      if(type){await image(await part.getType(type));return;}
    }
    throw new Error(t("剪贴板中没有图片","The clipboard has no image"));
  }
  function insertCloze(){
    const input=bodyInput.current;if(!input||!topic)return;
    const start=input.selectionStart,end=input.selectionEnd;if(start===end){setError(t("请先在正文中选中文字","Select text in the body first"));return;}
    const occupied=new Set([...splitClozes(title),...splitClozes(body)].map(p=>p.group));let group=1;
    while(occupied.has(group)&&group<1000)group++;
    if(group>999||!body.slice(start,end).trim()||/[{}]/.test(body.slice(start,end))){setError(t("请选择有效且未标记的关键词句","Select an unmarked, nonempty phrase"));return;}
    field("body",bodyOf(topic),body.slice(0,start)+"{{c"+group+"::"+body.slice(start,end)+"}}"+body.slice(end));
  }
  if(!row||!topic)return <aside className="study-side study-cards"><p role="alert">{t("此节点已移除","This topic was removed")}</p><button onClick={close}>{t("关闭","Close")}</button></aside>;
  const isRoot=topic.id===row.sheet.root.id;
  const peers=entries(row.sheet).map(r=>r.topic).filter(x=>x.id!==node),rel=row.sheet.relationships.filter(x=>x.source===node||x.target===node);
  const childMapLabel=hasChildMap?t("进入独立子脑图","Enter child map"):t("转化为独立子脑图","Create independent child map");
  const paperStyle:CSSProperties & {"--note-color":string;"--note-tint":string}={...frame,"--note-color":sw.cardHeader,"--note-tint":sw.base};
  return <><div className="study-card-scrim" aria-hidden="true" style={scrim}/><aside ref={host} className="study-rich-card" data-node-id={topic.id} data-study-id={study} aria-label={t("卡片编辑器","Card editor")}
    style={paperStyle}>
    <header className="study-card-bar">
      {trigger("review-actions",<><b>{linked?.length?t("复习卡片","Review card"):t("笔记卡片","Note card")}</b><ChevronDown size={10}/></>)}
      <button className="study-card-move" aria-label={t("移动卡片编辑器","Move card editor")} title={t("拖动以移动卡片编辑器","Drag to move the card editor")} {...handle("move")}><i/></button><span className="study-card-spacer"/>{trigger("color",<i className="study-card-dot"/>)}
      <button aria-label={t("收起卡片编辑器","Close card editor")} title={t("收起卡片编辑器","Close card editor")} disabled={busy} onClick={()=>void run(async()=>{await persist(undefined,true);close();})}><ChevronDown size={15}/></button>
    </header>
    {error&&<div role="alert" className="study-card-error">{error}<button onClick={()=>{setError("");setLinkRead(n=>n+1);}}>{t("重新读取","Reload")}</button></div>}
    <div className="study-card-paper">
      <section className="study-card-heading"><input aria-label={t("卡片标题","Card title")} data-card-title value={title} disabled={busy} placeholder={t("无标题卡片","Untitled card")} onChange={e=>field("title",topic.title,e.target.value)} onKeyDown={e=>{if(e.key==="Enter"&&!e.nativeEvent.isComposing){e.preventDefault();void run(async()=>{await persist();});}}}/>
        {!title.trim()&&body.trim()&&<button onClick={()=>field("title",topic.title,Array.from(body.trim().split(/[。！？.!?\n]/,1)[0]).slice(0,80).join(""))}>{t("设为标题","Use first sentence as title")}</button>}
        {doc&&source&&<button type="button" className="study-card-source" onClick={()=>goTo(doc.id,source.page,source.excerptID)}><BookOpen size={12}/>{doc.title} · {t("第 "+(source.page+1)+" 页","p. "+(source.page+1))}</button>}
      </section>
      <section className="study-card-body">
        {evidence.error&&<p role="alert">{evidence.error}</p>}
        {imagePath&&<CardImage path={imagePath} onJump={doc&&source?()=>goTo(doc.id,source.page,source.excerptID):undefined}/>}
        {editing==="body"||cloze?<><textarea ref={bodyInput} aria-label={t("摘录正文","Card body")} value={body} disabled={busy} onChange={e=>field("body",bodyOf(topic),e.target.value)} autoFocus/>
          {cloze&&<button onMouseDown={e=>e.preventDefault()} onClick={insertCloze}>{t("将所选文字设为填空","Make selection a cloze")}</button>}
          <button onClick={()=>{setEditing(null);setCloze(false);}}>{t("预览","Preview")}</button></>:<button className="study-card-prose" title={t("编辑正文","Edit body")} onClick={()=>setEditing("body")}>{body?<CardExcerpt text={body}/>:t("添加正文…","Add body text…")}</button>}
      </section>
      {evidence.merged.map(ex=><article className="study-card-merged" key={ex.id} data-source-excerpt-id={ex.id}>
        <button className="study-card-source" onClick={()=>goTo(ex.documentID,ex.pageIndex,ex.id)}><BookOpen size={12}/>{documents.find(x=>x.id===ex.documentID)?.title??t("摘录来源","Excerpt source")} · p.{ex.pageIndex+1}</button>
        {ex.imagePath&&<CardImage path={ex.imagePath} onJump={()=>goTo(ex.documentID,ex.pageIndex,ex.id)}/>}
        <div className="study-card-prose"><CardExcerpt text={cardBodyMarkup(ex.ocrText||ex.text,ex)}/></div></article>)}
      <section className="study-card-comments" aria-label={t("批注","Comments")}>
        {blocks.map(b=><article key={b.id} data-comment-id={b.id}>
          <div className="study-card-comment-head"><small>{b.kind==="latex"?"LaTeX":b.kind==="image"?t("图片","Image"):b.kind==="drawing"?t("绘图","Drawing"):t("批注","Comment")}</small>{trigger("comment-actions",<Ellipsis size={13}/>,b.id)}</div>
          {(b.kind==="image"||b.kind==="drawing")&&<NoteResource block={b}/>}
          {editing===b.id?<textarea autoFocus aria-label={t("编辑批注","Edit comment")} disabled={busy} value={d.blocks[b.id]?.text??b.content} onChange={e=>blockText(b.id,b.content,e.target.value)} onBlur={()=>setEditing(null)}/>:<button className="study-card-prose" title={t("编辑批注","Edit comment")} onClick={()=>setEditing(b.id)}><RichText text={b.kind==="latex"&&b.content?"$$"+(d.blocks[b.id]?.text??b.content)+"$$":d.blocks[b.id]?.text??b.content}/>{!b.content&&!d.blocks[b.id]?.text&&t("编辑…","Edit…")}</button>}
        </article>)}
      </section>
      <div className="study-card-tags">
        {tags?<input autoFocus aria-label={t("标签（逗号分隔）","Tags (comma-separated)")} disabled={busy} value={d.tags?.text??topic.labels.join(", ")} onChange={e=>field("tags",topic.labels.join(", "),e.target.value)} onBlur={()=>setTags(false)}/>:<>{(d.tags?.text??topic.labels.join(", ")).split(/[,，]/).map(v=>v.trim()).filter(Boolean).map((v,i)=><button key={i} onClick={()=>setTags(true)}>#{v}</button>)}<button title={t("编辑标签","Edit tags")} onClick={()=>setTags(true)}># <Plus size={10}/></button></>}
      </div>
      <div className="study-card-composer"><textarea ref={composer} aria-label={t("添加批注","Add comment")} placeholder={d.kind==="latex"?t("输入 LaTeX 公式…","Enter LaTeX…"):t("添加批注…","Add a comment…")} disabled={busy} value={d.composer} onChange={e=>change({...richDraft(key),composer:e.target.value})}
        onKeyDown={e=>{if((e.ctrlKey||e.metaKey)&&e.key==="Enter"&&!e.nativeEvent.isComposing){e.preventDefault();void run(async()=>{await persist(undefined,true);});}}}/>
        <div><select aria-label={t("批注格式","Comment format")} value={d.kind} disabled={busy} onChange={e=>change({...richDraft(key),kind:e.target.value as RichDraft["kind"]})}><option value="plainText">{t("文本","Text")}</option><option value="markdown">Markdown</option><option value="latex">LaTeX</option></select>
        <button disabled={!d.composer.trim()||busy} onClick={()=>void run(async()=>{await persist(undefined,true);})}>{t("添加","Add")}</button></div>
      </div>
      {orphaned.map(id=><button key={id} onClick={()=>select(id)}>{t("恢复已移除节点的草稿","Recover removed topic draft")} · {id}</button>)}
      {(links||rel.length>0)&&<section className="study-card-links">
        <b>{t("关联卡片","Linked cards")}</b>
        {rel.map(line=>{const id=line.source===node?line.target:line.source,other=peers.find(p=>p.id===id);return other&&<button key={line.id} onClick={()=>void run(()=>reveal(id))}>{other.title||t("无标题","Untitled")}</button>;})}
        {links&&<><select aria-label={t("选择关联节点","Choose a related topic")} value={peer} onChange={e=>setPeer(e.target.value)}><option value="">{t("选择卡片","Choose a card")}</option>{peers.filter(p=>!rel.some(x=>x.source===p.id||x.target===p.id)).map(p=><option key={p.id} value={p.id}>{p.title||p.id}</option>)}</select>
        <button disabled={!peer||busy} onClick={()=>void run(async()=>{await persist((book,r)=>({book:planMapAction(book,{sheetId:r.sheet.id,ids:[node]},"relationship",{source:node,target:peer}).workbook}));setPeer("");setLinks(false);})}>{t("关联","Link")}</button></>}
      </section>}
    </div>
    {held&&<div className="study-card-save"><button disabled={busy} onClick={()=>void run(async()=>{await persist(undefined,true);})}>{t("保存修改","Save changes")}</button><button disabled={busy} onClick={close}>{t("保留草稿并关闭","Keep draft and close")}</button>
      <button disabled={busy} onClick={()=>{keepRichDraft(key,{blocks:{},composer:"",kind:"plainText"});setError("");redraw(n=>n+1);}}>{t("放弃草稿","Discard draft")}</button></div>}
    <footer className="study-card-bar">{trigger("image",<ImageIcon size={16}/>)}{trigger("formula",<Sigma size={16}/>)}<span className="study-card-spacer"/>
      {trigger("hierarchy",<GitBranch size={16}/>)}{trigger("more",<Ellipsis size={17}/>)}</footer>
    <button className="study-card-resize" aria-label={t("调整卡片编辑器大小","Resize card editor")} title={t("调整大小","Resize")} {...handle("resize")}><i/></button>
    <input ref={file} type="file" accept="image/*" hidden onChange={e=>{const chosen=e.target.files?.[0];e.target.value="";if(chosen)void run(()=>image(chosen));}}/>
    {anchor&&<StudyCardPopover anchor={anchor} close={()=>setAnchor(null)} label={panelLabels[anchor.panel]}>
      {anchor.panel==="review-actions"&&<><small data-card-membership={linked===null?"loading":linked.length?"linked":"unlinked"}>{linked===null?t("正在读取复习状态…","Loading review status…"):linked.length?t("已添加到复习卡片组","In the review deck"):t("笔记卡片","Note card")}</small><hr/>
        {item(linked?.length?t("同步最新内容至复习卡片","Sync latest content to review"):t("添加到复习","Add to review"),()=>membership("sync"),linked===null)}
        {item(t("开始复习","Start review"),async()=>{await persist(undefined,true);useAexusStore.getState().setRoute({kind:"review",studySetId:study});},!linked?.length)}
        {!!linked?.length&&<><hr/>{item(t("编辑复习卡片","Edit review card"),()=>openFlashcard(linked[0].id))}{item(t("从复习卡片组移除","Remove from review deck"),()=>membership("remove"),false,true)}</>}
      </>}
      {anchor.panel==="color"&&<><div className="study-card-color-caption"><small>{panelLabels.color}</small><small>{t(sw.name,"Color "+(sw.index+1))}</small></div><div className="study-card-swatches">
        {HIGHLIGHT_PALETTE.map(s=><button key={s.index} title={t(s.name,"Color "+(s.index+1))} aria-label={t(s.name,"Color "+(s.index+1))} aria-pressed={sw.index===s.index} disabled={busy} data-color-index={s.index}
        onClick={()=>{setAnchor(null);void run(async()=>{await persist((_b,r)=>writeDetails(r,study,{color:s.index}));});}}><i style={{background:s.base,color:"#222"}}>{s.index===sw.index&&<Check size={11}/>}</i></button>)}</div></>}
      {anchor.panel==="comment-actions"&&selected&&<>{index>0&&item(t("上移批注","Move comment up"),()=>comment("up"))}{index<blocks.length-1&&item(t("下移批注","Move comment down"),()=>comment("down"))}
        {!!(d.blocks[selected.id]?.text??selected.content)&&<>{item(t("拆分为独立子卡片","Split into a child card"),()=>comment("split"))}{item(t("合并入摘录正文","Merge into body"),()=>comment("merge"),selected.kind==="image"||selected.kind==="drawing")}</>}
        <hr/>{item(t("删除此条批注","Delete comment"),()=>comment("remove"),false,true)}</>}
      {anchor.panel==="image"&&<>{item(t("粘贴剪贴板图片","Paste clipboard image"),paste)}{item(t("选择本地图片…","Choose local image…"),()=>file.current?.click())}</>}
      {anchor.panel==="formula"&&<>{item(t("新建独立 LaTeX 公式块","New LaTeX formula block"),async()=>{const b=makeBlock("latex");await persist((_book,r)=>writeDetails(r,study,{comments:[...commentsOf(r.topic),b]}));setEditing(b.id);})}<hr/><small>{t("常用数学结构","Math structures")}</small>
        {snippets.map(([cn,en,tex])=>item(t(cn,en)+"   "+tex,()=>{const draft=richDraft(key);change({...draft,composer:draft.composer+(draft.kind==="latex"?(draft.composer?" ":"")+tex:"$"+tex+"$")});requestAnimationFrame(()=>composer.current?.focus());}))}</>}
      {anchor.panel==="hierarchy"&&<>{item(t("新建子卡 (Tab)","New child card (Tab)"),()=>addHierarchy("child"))}{item(t("新建同级卡片 (Return)","New sibling card (Return)"),()=>addHierarchy("sibling"))}<hr/>{item(childMapLabel,()=>addHierarchy("child-map"))}</>}
      {anchor.panel==="more"&&<>{doc&&source&&item(t("返回原文 · 第 "+(source.page+1)+" 页","Open source · p. "+(source.page+1)),()=>goTo(doc.id,source.page,source.excerptID))}
        {item(cloze?t("完成划词填空","Finish cloze selection"):t("划词填空","Select cloze text"),()=>{setCloze(!cloze);setEditing(cloze?null:"body");},!body.trim())}
        {item(t("复制卡片内容","Copy card contents"),()=>navigator.clipboard.writeText([title,body,...blocks.map(b=>d.blocks[b.id]?.text??b.content)].filter(x=>x.trim()).join("\n\n")))}<hr/>
        {item(t("关联卡片","Link card"),()=>setLinks(true),!peers.length)}
        {item(t("编辑学习集的复习卡片","Edit study review cards"),()=>openFlashcard(""))}
        {item(recall?t("关闭回忆遮罩","Disable recall mask"):t("开启回忆遮罩","Enable recall mask"),()=>useAexusStore.getState().setSetting("excerpt.recall-mask",String(!recall)))}
        {item(focus?t("退出焦点分支","Leave focused branch"):t("聚焦当前分支","Focus branch"),async()=>{await mapAction(focus?"select":"focus");setFocus(!focus);},!mapVisible())}
        {item(childMapLabel,()=>addHierarchy("child-map"))}<hr/>{item(t("删除此卡片","Delete card"),async()=>{await persist(undefined,true);await mapAction("select");await mapAction("delete",node,{topics:JSON.stringify([node])});close();},isRoot||!mapVisible(),true)}
      </>}
    </StudyCardPopover>}
  </aside></>;
}
