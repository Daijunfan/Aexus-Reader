import { useCallback, useEffect, useMemo, useState } from "react";
import { BookOpen, ChevronLeft, CirclePlus, FileText, HardDrive, History, RefreshCw, Search, Trash2 } from "lucide-react";
import { api } from "../../api/tauri";
import { useAexusFields } from "../../store/useAexusStore";
import type { NotebookVersionInfo } from "../../types/aexus";
import { LibraryDialog, LibraryDialogActions } from "./LibraryControls";
import { useJob, type Translate } from "./LibraryUtilities";
import "./VersionLibrary.css";

type Notebook = { kind: "document" | "study"; id:string; title:string; available:boolean };
const key = (item: Notebook) => item.kind + ":" + item.id;
const order = new Intl.Collator(undefined,{numeric:true});

export function VersionLibrary({ t, goBack }: { t:Translate; goBack:()=>void }) {
  const { documents, studySets, refreshLibrary, showToast, settings, setSetting } =
    useAexusFields("documents", "studySets", "refreshLibrary", "showToast", "settings", "setSetting");
  const auto = settings["history.auto-versions"] === "true";
  const [query,setQuery] = useState("");
  const [owner,setOwner] = useState("");
  const [note,setNote] = useState("");
  const [versions,setVersions] = useState<NotebookVersionInfo[]>([]);
  const [storage,setStorage] = useState<Awaited<ReturnType<typeof api.getVersionStorage>>>();
  const [selectedId,setSelectedId] = useState("");
  const [preview,setPreview] = useState<Awaited<ReturnType<typeof api.previewVersion>>>();
  const [previewError,setPreviewError] = useState("");
  const [dialog,setDialog] = useState<"restore"|"delete"|"storage"|null>(null);
  const {busy,error,run} = useJob();
  const load = useCallback(async () => {
    const [list,stats] = await Promise.all([api.listVersions(),api.getVersionStorage()]);
    setVersions(list);
    setStorage(stats);
  },[]);
  useEffect(()=>{ void run(load); },[load,run]);

  const {notebooks,history} = useMemo(()=>{
    const items = new Map<string,Notebook>();
    const history = new Map<string,NotebookVersionInfo[]>();
    for (const [kind,records] of [["document",documents],["study",studySets]] as const) {
      for (const {id,title,isTrashed} of records) {
        if (!isTrashed) items.set(kind+":"+id,{kind,id,title,available:true});
      }
    }
    for (const version of versions) {
      const {ownerKind:kind,ownerId:id,ownerTitle:title} = version;
      if (kind !== "study" && kind !== "document") continue;
      const k = kind+":"+id;
      if (!items.has(k)) items.set(k,{kind,id,title,available:false});
      if (!history.has(k)) history.set(k,[]);
      history.get(k)!.push(version);
    }
    const notebooks = [...items.values()].sort((a,b)=>Number(b.available)-Number(a.available) || order.compare(a.title,b.title));
    return {notebooks,history};
  },[documents,studySets,versions]);
  const matches = notebooks.filter(n=>n.title.toLowerCase().includes(query.trim().toLowerCase()));
  const notebook = matches.find(n=>key(n)===owner) ?? matches[0];
  const rows = notebook && history.get(key(notebook));
  const selected = rows?.find(v=>v.id===selectedId) ?? rows?.[0];
  useEffect(()=>{
    let active = true;
    setPreview(undefined);
    setPreviewError("");
    if (selected) void api.previewVersion(selected.id).then(
      result=>{ if (active) setPreview(result); },
      cause=>{ if (active) setPreviewError(String(cause)); }
    );
    return ()=>{ active=false; };
  },[selected]);
  const current = preview && preview.versionId===selected?.id ? preview : null;
  const save = ()=>void run(async()=>{
    if (!notebook?.available) return;
    const saved = await api.saveVersion(notebook.id,note.trim(),"manual",notebook.kind);
    setNote(""); setSelectedId(saved.id); await load();
    showToast(t("已保存版本","Version saved"));
  });
  const confirm = ()=>void run(async()=>{
    if (dialog==="storage") await api.compactVersions();
    if (dialog==="delete" && selected) await api.deleteVersion(selected.id);
    if (dialog==="restore" && current) {
      await api.restoreVersion(current.versionId,current.currentDigest);
      await refreshLibrary();
      showToast(t("已恢复版本","Version restored"));
    }
    setDialog(null);
    await load();
  });
  const reason:Record<string,string> = {
    manual:t("手动保存","Manual save"),idle:t("空闲时自动保存","Saved while idle"),
    leave:t("返回资料库时保存","Saved on exit"),beforeRestore:t("恢复前的安全版本","Before restore"),
  };
  const storageText = storage ? t(`${storage.versionCount} 个版本 · 版本对象 ${storage.dedupedBytes.toLocaleString()} 字节`,
    `${storage.versionCount} versions · ${storage.dedupedBytes.toLocaleString()} bytes`) : "";
  const label = dialog==="storage"?t("整理磁盘空间","Compact storage"):dialog==="restore"?t("恢复此版本","Restore version"):t("删除版本","Delete version");
  return <div className="al-utility av-history" data-control-id="history.browser" data-ready={!!storage && !busy && !error && (!selected || !!current || !!previewError)}>
    <header data-tauri-drag-region>
      <button className="al-icon" onClick={goBack} aria-label={t("返回书库","Back to library")}><ChevronLeft size={16}/></button>
      <strong>{t("版本库","Version history")}</strong><small>·　{storageText}</small>
      <label>{t("自动记录版本","Automatic versions")}<input type="checkbox" role="switch" data-control-id="history.autoVersions"
        disabled={busy} checked={auto} onChange={()=>void run(()=>setSetting("history.auto-versions",String(!auto)))}/></label>
      <button className="al-icon" data-control-id="history.storage" aria-label={t("存储空间","Storage")} onClick={()=>setDialog("storage")}><HardDrive size={16}/></button>
      <button className="al-icon" disabled={busy} aria-label={t("刷新","Refresh")} onClick={()=>void run(load)}><RefreshCw size={14}/></button>
    </header>
    {error && !dialog && <p role="alert" className="al-error">{error}</p>}
    <div className="av-columns">
      <aside data-control-id="history.notebooks">
        <label><Search size={14}/><input aria-label={t("查找笔记","Find notebook")} placeholder={t("查找笔记","Find notebook")} value={query} onChange={e=>setQuery(e.target.value)}/></label>
        {matches.map(n=><button key={key(n)} aria-pressed={n===notebook} title={n.title} onClick={()=>{setOwner(key(n));setSelectedId("");setNote("");}}>
          {n.kind==="document"?<FileText size={16}/>:<BookOpen size={16}/>}<span>{n.title}</span>
          {!n.available && <small>{t("不可用","Unavailable")}</small>}<small>{history.get(key(n))?.length}</small>
        </button>)}
      </aside>
      {selected ? <>
        <aside data-control-id="history.versions">
          {rows?.map(v=><button key={v.id} aria-pressed={v===selected} onClick={()=>setSelectedId(v.id)}>
            <span>{v.note || reason[v.reason] || v.reason}<small>{new Date(v.createdAt).toLocaleString()}</small></span>
          </button>)}
        </aside>
        <article data-control-id="history.preview"><h2>{selected.ownerTitle}</h2>
          <p>{reason[selected.reason]} · {new Date(selected.createdAt).toLocaleString()} · {selected.recordCount} {t("条记录","records")}</p>
          {selected.note && <p>{selected.note}</p>}<h3>{t("恢复预览","Restore preview")}</h3>
          <p aria-live="polite">{previewError || current?.summary || t("正在比较…","Comparing…")}</p>
        </article>
      </> : <article className="av-empty" data-control-id="history.emptyUnified">
        <History size={52} strokeWidth={1.3}/>
        <h2>{notebook?t(`「${notebook.title}」尚无历史版本`,`No versions of “${notebook.title}”`):t("尚未创建任何版本快照","No snapshots yet")}</h2>
        <p>{t("你可以手动保存版本。开启「自动记录版本」后，编辑空闲 30 秒或返回资料库时会保存更改。","Save snapshots manually, or turn on automatic versions to save edits after 30 seconds of inactivity and when returning to the library.")}</p>
        {notebook?.available && <button className="al-primary" data-control-id="history.emptyCreateSnapshot" disabled={busy} onClick={save}><CirclePlus size={14}/>{t("创建首个版本快照","Create first snapshot")}</button>}
      </article>}
    </div>
    <form onSubmit={e=>{e.preventDefault();save();}}>
      <input value={note} onChange={e=>setNote(e.target.value)} placeholder={t("版本说明（可选）","Version note (optional)")}/>
      <button data-control-id="history.save" disabled={!notebook?.available || busy}>{t("保存当前版本","Save version")}</button>
      <button type="button" className="al-icon" data-control-id="history.remove" aria-label={t("删除版本","Delete version")} disabled={!selected || busy} onClick={()=>setDialog("delete")}><Trash2 size={15}/></button>
      <button type="button" data-control-id="history.restore" disabled={!current || busy} onClick={()=>setDialog("restore")}>{t("恢复此版本…","Restore version…")}</button>
    </form>
    {dialog && <LibraryDialog title={dialog==="storage"?t("版本存储空间","Version storage"):label} locked={busy} close={()=>setDialog(null)}>
      <form onSubmit={e=>{e.preventDefault();confirm();}}>
        <p>{dialog==="storage"?storageText:selected?.ownerTitle+" · "+new Date(selected!.createdAt).toLocaleString()}</p>
        {dialog==="restore" && <p>{current?.summary}</p>}
        {error && <p role="alert" className="al-error">{error}</p>}
        <LibraryDialogActions confirmTitle={label} close={()=>setDialog(null)} locked={busy}/>
      </form>
    </LibraryDialog>}
  </div>;
}
