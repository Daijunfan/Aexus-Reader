import { useState, type FormEvent } from "react";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import { useText } from "../../store/i18n";
import { LibraryTagEditor } from "./LibraryTagEditor";
import { LibraryDialog } from "./LibraryControls";
import { DocumentCover, formatName } from "./ShelfItem";

export type Entry = { kind: "document" | "study" | "folder"; id: string };
export type SheetRequest =
  | { type: "folder"; parent: string | null }
  | { type: "newTag"; parentName: string | null }
  | { type: "batchTags"; entries: Entry[] }
  | { type: "study"; documents: string[]; parent: string | null }
  | { type: "notebook"; parent: string | null }
  | { type: "rename" | "info" | "tags" | "attach"; entry: Entry }
  | { type: "move" | "trash" | "purge"; entries: Entry[] };

export function LibrarySheet({ request, close, completed }: { request: SheetRequest; close: () => void; completed: () => void }) {
  if (request.type === "tags" || request.type === "batchTags") {
    const entries = "entries" in request ? request.entries : [request.entry];
    return <LibraryTagEditor entries={entries} signature={JSON.stringify(request)} close={close} completed={completed}/>;
  }
  return <LibraryForm request={request} close={close} completed={completed}/>;
}

function LibraryForm({ request, close, completed }: {
  request: Exclude<SheetRequest,{type:"batchTags"}>; close:()=>void; completed:()=>void;
}) {
  const t = useText();
  const { folders, documents, studySets, refreshLibrary, setRoute } = useAexusStore();
  const entry = "entry" in request ? request.entry : undefined;
  const entity = entry?.kind === "document" ? documents.find(x => x.id === entry.id) : entry?.kind === "study" ? studySets.find(x => x.id === entry.id) : undefined;
  const folder = entry?.kind === "folder" ? folders.find(x => x.id === entry.id) : undefined;
  const doc = entry?.kind === "document" ? documents.find(x => x.id === entry.id) : undefined;
  const study = entry?.kind === "study" ? studySets.find(x => x.id === entry.id) : undefined;
  const [name, setName] = useState(request.type === "rename" ? entity?.title ?? folder?.name ?? "" : "");
  const [ids, setIds] = useState(request.type === "study" ? request.documents : study?.documentIDs ?? []);
  const movingFolders = new Set(request.type === "move" ? request.entries.filter(entry => entry.kind === "folder").map(entry => entry.id) : []);
  for (const id of movingFolders) for (const child of folders) if (child.parentID === id) movingFolders.add(child.id);
  const destinations = folders.filter(folder => !movingFolders.has(folder.id));
  const [destination, setDestination] = useState("");
  const [pages, setPages] = useState(12);
  const [paper, setPaper] = useState("ruled");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const titles: Record<typeof request.type,string> = {newTag: request.type === "newTag" && request.parentName ? t("新建子分类","New subcategory") : t("新建分类","New category"), folder:t("新建文件夹","New folder"), study:t("新建学习集","New study set"), notebook:t("空白笔记本","Blank notebook"), rename:t("重命名","Rename"), tags:t("编辑标签","Edit tags"), attach:t("关联文档","Attach documents"), info:t("详细信息","Details"), move:t("移到文件夹","Move to folder"), trash:t("移到回收站？","Move to trash?"), purge:t("永久删除？","Delete permanently?")};
  const title = titles[request.type];
  async function submit(e: FormEvent) {
    e.preventDefault();
    if (busy) return;
    setBusy(true); setError("");
    try {
      if (request.type === "folder") await api.createFolder(name.trim(), request.parent);
      if (request.type === "study") {
        const created = await api.createStudySet(name.trim(), ids, request.parent); await refreshLibrary(); completed(); setRoute({kind:"study", studySetId:created.id}); return;
      }
      if (request.type === "notebook") {
        const created = await api.createBlankNotebook(name.trim(), paper, pages, request.parent); await refreshLibrary(); completed(); setRoute({kind:"document", documentId:created.id}); return;
      }
      if (request.type === "rename") {
        if (folder) await api.renameFolder(folder.id, name.trim());
        else if (doc) await api.updateDocument({...doc,title:name.trim()});
        else if (study) await api.updateStudySet({...study,title:name.trim()});
      }
      if (request.type === "attach" && study) await api.updateStudySet({...study, documentIDs:ids, activeDocumentID:ids.includes(study.activeDocumentID ?? "") ? study.activeDocumentID : ids[0] ?? null});
      if (request.type === "newTag") await api.createLibraryCategory(name.trim(),request.parentName);
      if ("entries" in request) {
        for (const e of request.entries) {
          if (request.type === "move") {
            if (e.kind === "folder") {
              await api.moveFolder(e.id, destination || null);
              continue;
            }
            const d = documents.find(d => e.kind === "document" && d.id === e.id);
            const s = studySets.find(s => e.kind === "study" && s.id === e.id);
            if (d) await api.updateDocument({...d,folderID:destination || null});
            if (s) await api.updateStudySet({...s,folderID:destination || null});
          } else if (e.kind === "folder") await api.deleteFolder(e.id);
          else if (e.kind === "document") await api.deleteDocument(e.id, request.type === "purge");
          else await api.deleteStudySet(e.id, request.type === "purge");
        }
      }
      await refreshLibrary(); completed();
    } catch (err) { setError(String(err)); try { await refreshLibrary(); } catch { /* The operation error remains visible. */ } }
    finally { setBusy(false); }
  }
  const needsName = ["rename","folder","study","notebook","newTag"].includes(request.type);
  return <LibraryDialog title={title} close={close} locked={busy}><form data-control-id={request.type === "newTag" ? "library.category.create" : undefined} data-library-sheet={JSON.stringify(request)} onSubmit={submit}>
    {request.type === "newTag" && <p>{request.parentName ? t("所属分类","Parent category")+" · "+request.parentName : t("分类根目录","Category root")}</p>}
    {needsName && <label>{t("名称","Name")}<input data-control-id={request.type === "notebook" ? "library.blankNotebook.name" : request.type === "newTag" ? "library.category.create.name" : undefined} autoFocus required value={name} onChange={e => setName(e.target.value)}/></label>}
    {(request.type === "study" || request.type === "attach") && <fieldset><legend>{t("关联文档","Linked documents")}</legend><div className="al-checklist">{documents.filter(x => !x.isTrashed).map(d => <label key={d.id}><input type="checkbox" checked={ids.includes(d.id)} onChange={e => setIds(e.target.checked ? [...ids,d.id] : ids.filter(id => id !== d.id))}/>{d.title}</label>)}</div></fieldset>}
    {request.type === "notebook" && <div className="al-controls"><label>{t("页数","Pages")}<input data-control-id="library.blankNotebook.pageCount" type="number" min={1} max={500} value={pages} onChange={e => setPages(Number(e.target.value))}/></label><label>{t("纸张","Paper")}<select data-control-id="library.blankNotebook.paper" value={paper} onChange={e => setPaper(e.target.value)}><option value="ruled">{t("横线","Ruled")}</option><option value="grid">{t("方格","Grid")}</option><option value="blank">{t("空白","Blank")}</option></select></label></div>}
    {request.type === "move" && <select aria-label={title} autoFocus value={destination} onChange={e => setDestination(e.target.value)}><option value="">{t("文库根目录","Library root")}</option>{destinations.map(f => <option key={f.id} value={f.id}>{f.name}</option>)}</select>}
    {(request.type === "purge" || request.type === "trash") && <p>{request.entries.map(e => e.kind === "folder" ? folders.find(f => f.id === e.id)?.name : (e.kind === "document" ? documents : studySets).find(x => x.id === e.id)?.title).filter(Boolean).join("、")}</p>}
    {request.type === "info" && <div className="al-info">
      {doc && <DocumentCover doc={doc}/>}<h3>{entity?.title ?? folder?.name}</h3>
      {doc && <><p>{formatName[doc.format]} · {doc.pageCount} {t("页","pages")} · {Math.ceil(doc.fileSize / 1024)} KB</p><p>{doc.originalFilePath || doc.filePath}</p></>}
      {study && <div>{study.documentIDs.map(id => <p key={id}>{documents.find(d => d.id === id)?.title ?? id}</p>)}</div>}
      {entity && <><p>{entity.tags.map(tag => "#" + tag).join("  ")}</p><p>{t("修改于","Modified")} {new Date(entity.updatedAt).toLocaleString()}</p></>}
    </div>}
    {error && <p role="alert" className="al-error">{error}</p>}
    <footer><button type="button" onClick={close} disabled={busy}>{request.type === "info" ? t("完成","Done") : t("取消","Cancel")}</button>
    {request.type !== "info" && <button className="al-primary" disabled={busy || (needsName && !name.trim())}>{busy ? t("正在保存…","Saving…") : t("确认","Confirm")}</button>}</footer>
  </form></LibraryDialog>;
}
