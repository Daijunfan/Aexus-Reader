import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument } from "../../types/aexus";

const pending = new Map<string,Promise<AexusDocument>>();
function queue(id:string, action:()=>Promise<AexusDocument>) {
  const previous=pending.get(id);
  const task=previous?previous.then(action,action):action();
  pending.set(id,task);
  const done=()=>{if(pending.get(id)===task)pending.delete(id);};
  void task.then(done,done);
  return task;
}
export function savePosition(docId:string, page:number, progress:number, ms?:number, epubCharacterOffset?:number) {
  const { dbPath } = useAexusStore.getState();
  return queue(docId,async()=>{
    const saved = await api.patchDocumentProgress(docId,page,progress,ms,epubCharacterOffset);
    // The last debounced write can finish after the reader has unmounted.
    useAexusStore.setState(state=>{
      if (state.dbPath !== dbPath) return state;
      const index = state.documents.findIndex(d=>d.id===docId && !d.isTrashed);
      if (index < 0 || state.documents[index].updatedAt > saved.updatedAt) return state;
      const documents = state.documents.slice();
      documents[index] = saved;
      return { documents };
    });
    return saved;
  });
}
export function editDocument(docId:string, edit:(document:AexusDocument)=>AexusDocument) {
  return queue(docId,async()=>{
    const latest=(await api.listDocuments()).find(d=>d.id===docId);
    if(!latest)throw new Error("Document is no longer available");
    return api.updateDocument(edit(latest));
  });
}

export async function waitForReaderWrites(id:string){
  const write=pending.get(id);if(write)await write;
}

export async function flushReaderPositions() {
  window.dispatchEvent(new Event("aexus-flush-position"));
  await Promise.all(pending.values());
  return true;
}
