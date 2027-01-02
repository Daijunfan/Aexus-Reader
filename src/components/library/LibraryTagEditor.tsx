import { useEffect, useState, type FormEvent } from "react";
import { api } from "../../api/tauri";
import { useText } from "../../store/i18n";
import { useAexusFields } from "../../store/useAexusStore";
import { LibraryDialog } from "./LibraryControls";
import { normalizeLibraryTag } from "./libraryFiltering";
import type { Entry } from "./LibrarySheet";

interface Props {
  entries: Entry[];
  signature: string;
  close: () => void;
  completed: () => void;
}

export function LibraryTagEditor({ entries, signature, close, completed }: Props) {
  const t = useText();
  const { documents, studySets, refreshLibrary } = useAexusFields("documents", "studySets", "refreshLibrary");
  const kind = entries[0]?.kind;
  const ids = [...new Set(entries.map(entry=>entry.id))];
  const records = (kind === "document" ? documents : studySets).filter(record=>!record.isTrashed);
  const targets = records.filter(record=>ids.includes(record.id));
  const valid = (kind === "document" || kind === "study") && ids.length > 0 && targets.length === ids.length && entries.every(entry=>entry.kind === kind);
  const [catalog,setCatalog] = useState<string[] | null>(null);
  const [loadAttempt,setLoadAttempt] = useState(0);
  const [changes,setChanges] = useState(new Map<string,boolean>());
  const [input,setInput] = useState("");
  const [busy,setBusy] = useState(false);
  const [error,setError] = useState("");
  useEffect(()=>{
    let live = true;
    setError("");
    void api.listLibraryCategories().then(categories=>{
      if(live)setCatalog(categories.map(category=>category.name));
    }).catch(error=>{if(live)setError(String(error));});
    return ()=>{live=false;};
  },[loadAttempt]);
  const names = [...new Set([...(catalog ?? []),...records.flatMap(record=>record.tags.map(normalizeLibraryTag)),...changes.keys()].filter(Boolean))].sort((a,b)=>a.localeCompare(b,undefined,{numeric:true}));
  const newName = normalizeLibraryTag(input);
  function hasTag(tags: readonly string[], name: string): boolean {
    return tags.some(tag => normalizeLibraryTag(tag) === name);
  }
  function membership(name:string):boolean|"mixed" {
    const assigned = changes.get(name);
    if (assigned !== undefined) return assigned;
    const count = targets.filter(item=>hasTag(item.tags, name)).length;
    if (!count) return false;
    return count === targets.length ? true : "mixed";
  }
  function assign(name:string, assigned:boolean) {
    setChanges(previous=>{
      const next = new Map(previous);
      const same = targets.every(item=>hasTag(item.tags, name) === assigned);
      if(same)next.delete(name);else next.set(name,assigned);
      return next;
    });
    setError("");
  }
  function addName() {
    if (!newName) return;
    assign(newName,true); setInput("");
  }
  async function submit(event:FormEvent) {
    event.preventDefault();
    if (busy || !valid || !catalog || (kind !== "document" && kind !== "study")) return;
    const pending = new Map(changes);
    if(newName)pending.set(newName,true);
    if(!pending.size)return;
    setBusy(true); setError("");
    try {
      await api.applyLibraryCategoryAssignments(kind,ids,Object.fromEntries(pending));
      await refreshLibrary(); completed();
    } catch(error) { setError(String(error)); }
    finally { setBusy(false); }
  }
  const ready = valid && catalog !== null;
  return <LibraryDialog title={t("编辑标签","Edit tags")} close={close} locked={busy}>
    <form data-library-sheet={signature} data-library-sheet-ready={ready} onSubmit={submit}>
      {ids.length > 1 && <><p>{ids.length} {t("个项目","items")}</p><p>{t("勾选或取消标签。横线表示仅部分项目包含该标签。","Check or clear a tag. A dash means only some selected items have it.")}</p></>}
      <fieldset disabled={!ready || busy} data-control-id="library.categoryEditor.categories"><legend>{t("标签","Tags")}</legend>
        {catalog === null && !error && <p role="status">{t("正在读取标签…","Loading tags…")}</p>}
        {ready && names.length === 0 && <p>{t("暂无标签，可在下方新建。","No tags yet. Add one below.")}</p>}
        <div className="al-checklist">{names.map(name=>{
          const value=membership(name);
          return <label key={name}><input type="checkbox" data-control-id={"library.categoryEditor.category."+name} checked={value===true}
            aria-checked={value} ref={node=>{if(node)node.indeterminate=value==="mixed";}} onChange={()=>assign(name,value!==true)}/>{name}
            {value==="mixed" && <small>{t("部分项目","Some items")}</small>}</label>;
        })}</div>
      </fieldset>
      <div className="al-controls"><input data-control-id="library.categoryEditor.newCategory" aria-label={t("新标签","New tag")} placeholder={t("输入新标签…","Add new tag…")} value={input}
        autoFocus disabled={!ready || busy} onChange={event=>setInput(event.target.value)} onKeyDown={event=>{
          if (event.key !== "Enter") return;
          event.preventDefault();
          if (!event.nativeEvent.isComposing && event.keyCode !== 229) addName();
        }}/>
        <button data-control-id="library.categoryEditor.add" type="button" disabled={!ready || busy || !newName || membership(newName)===true} onClick={addName}>{t("添加","Add")}</button></div>
      {(!valid || error) && (
        <div className="al-controls">
          <p role="alert" className="al-error">{error || t("所选项目已不可用","A selected item is unavailable")}</p>
          {valid && catalog === null && error && (
            <button type="button" data-control-id="library.categoryEditor.retry" onClick={()=>setLoadAttempt(n=>n+1)}>{t("重试","Retry")}</button>
          )}
        </div>
      )}
      <footer><button type="button" onClick={close} disabled={busy}>{t("取消","Cancel")}</button>
        <button className="al-primary" disabled={!ready || busy || (!changes.size && (!newName || membership(newName)===true))}>{t("保存","Save")}</button></footer>
    </form>
  </LibraryDialog>;
}
