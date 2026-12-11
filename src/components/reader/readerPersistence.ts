import { api } from "../../api/tauri";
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
export function savePosition(docId:string, page:number, progress:number, ms?:number) {
  return queue(docId,()=>api.patchDocumentProgress(docId,page,progress,ms));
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
