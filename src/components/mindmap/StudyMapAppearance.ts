import { useAexusStore } from "../../store/useAexusStore";
import { HIGHLIGHT_PALETTE, type Workbook } from "../../types/aexus";
import { hasRichDraft, rawDetail, writeDetails } from "../study/StudyCardModel";
import type { StudyGraphLayoutStyle } from "./StudyGraphOptions";
import { studySession } from "./WorkbookSession";
import { entries } from "./workbookEditing";

interface InputOwner {
  book():Workbook;
  prepare():Promise<boolean>;
}
export function activeStudyShell(study:string) {
  const state=useAexusStore.getState();
  if(state.route.kind!=="study"||state.route.studySetId!==study)throw new Error("The study is no longer active");
  const shell=document.querySelector<HTMLElement>('.study-shell[data-study-set-id="'+CSS.escape(study)+'"]');
  if(!shell?.getClientRects().length)throw new Error("The study workspace is no longer visible");
  return shell;
}
export function isStudyLayoutStyle(value:string):value is StudyGraphLayoutStyle {
  return ["treeRight","framework","treeDown","radial","freeform"].includes(value);
}
async function prepareStudyAction(study:string,owner:InputOwner) {
  const shell=activeStudyShell(study),session=studySession(study);
  if(!await owner.prepare()||!await session.flush())throw new Error("Could not save pending workbook edits");
  const before=session.snapshot(),book=owner.book();
  if(activeStudyShell(study)!==shell||!before.book||before.book!==book||before.conflict||before.dirty||before.saving||
    hasRichDraft(useAexusStore.getState().dbPath,study)||shell.querySelector(".gs-editor,.mm-tree-text input,.ma-dialog[open],[data-workbook-editing=true]"))
    throw new Error("The current workbook has an uncommitted edit");
  return {shell,session,before,book};
}

interface SelectionOwner extends InputOwner {
  selection():{sheetId:string;ids:string[]};
  apply(before:Workbook,next:Workbook,revision:number):Promise<boolean>;
}
export async function colorStudyMapSelection(study:string,index:number,owner:SelectionOwner):Promise<void> {
  const swatch=HIGHLIGHT_PALETTE[index];
  if(!Number.isInteger(index)||!swatch)throw new Error("Unknown study card color");
  activeStudyShell(study);
  const initial=owner.selection(),ids=new Set(initial.ids);
  if(!ids.size)return;
  const {book,before}=await prepareStudyAction(study,owner),active=owner.selection();
  if(active.sheetId!==initial.sheetId||active.ids.length!==ids.size||active.ids.some(id=>!ids.has(id)))
    throw new Error("The selected study cards changed");
  const sheet=book.sheets.find(s=>s.id===active.sheetId);
  if(!sheet)throw new Error("The selected worksheet is unavailable");
  const rows=entries(sheet).filter(row=>ids.has(row.topic.id));
  if(rows.length!==ids.size)throw new Error("The selected cards are no longer in the worksheet");
  const updates=new Set(rows.filter(({topic})=>topic.extras.aexusColorIndex!==index||topic.style.fill!==swatch.cardHeader||
    rawDetail(topic).colorIndex!==index).map(row=>row.topic.id));
  if(!updates.size)return;
  const next=structuredClone(book),changed=next.sheets.find(s=>s.id===sheet.id)!;
  for(const row of entries(changed))if(updates.has(row.topic.id)){
    const {topic}=row,detail=topic.extras["aexus.margin.nodeDetails"];
    if(detail && typeof detail==="object" && !Array.isArray(detail)){
      topic.extras["aexus.margin.nodeDetails"]={...detail,colorIndex:index,updatedAt:Date.now()};
      topic.extras.aexusColorIndex=index;
      topic.style.fill=swatch.cardHeader;
    }else writeDetails({...row,sheet:changed},study,{color:index});
  }
  if(!await owner.apply(book,next,before.revision))throw new Error("Could not save the selected study card colors");
}
