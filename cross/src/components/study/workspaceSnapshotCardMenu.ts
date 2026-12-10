import type { CommentBlock } from "../../types/aexus";
import { onScreen, type SceneContext } from "./workspaceSnapshotEvidence";
import type { CardPanel } from "./StudyCardPopover";

interface Owner { c:SceneContext; editor:HTMLElement; check:()=>void }
interface Menu { control:HTMLElement; surface:HTMLElement; entry:string }

export async function openSnapshotCardMenu(owner:Owner,panel:CardPanel,blockID?:string):Promise<Menu> {
  const {c,editor,check}=owner;
  const button=await c.wait(()=>{
    check();
    return Array.from(editor.querySelectorAll<HTMLButtonElement>("[data-card-trigger]"))
      .find(item=>item.dataset.cardTrigger===panel&&(!blockID||item.dataset.commentId===blockID)&&!item.disabled);
  },"card toolbar control");
  button.scrollIntoView({block:"nearest",inline:"nearest"});
  await c.wait(()=>{check();return onScreen(button);},"visible card toolbar control");
  check();
  if(button.getAttribute("aria-expanded")!=="true")button.click();
  const surface=await c.wait(()=>{
    check();
    const element=c.element("[data-card-panel="+panel+"]");
    return element&&button.getAttribute("aria-expanded")==="true"&&(!blockID||element.dataset.commentId===blockID)?element:null;
  },"visible anchored card menu");
  return {control:button,surface,entry:"toolbar"};
}

export async function openSnapshotCommentMenu(owner:Owner,block:CommentBlock):Promise<Menu> {
  const {c,editor,check}=owner;
  const row=await c.wait(()=>{
    check();
    return editor.querySelector<HTMLElement>('.study-card-comments article[data-comment-id="'+CSS.escape(block.id)+'"]');
  },"specified real comment row");
  row.scrollIntoView({block:"nearest",inline:"nearest"});
  await c.wait(()=>{check();return onScreen(row);},"visible specified comment row");
  const toolbar=()=>row.querySelector<HTMLButtonElement>('[data-card-trigger="comment-actions"]');
  let entry="existing-edit-header";
  if(!toolbar()){
    const prose=block.kind!=="image"&&block.kind!=="drawing"?row.querySelector<HTMLElement>(".study-card-prose"):null;
    if(prose){
      prose.scrollIntoView({block:"nearest",inline:"nearest"});
      await c.wait(()=>{check();return onScreen(prose);},"visible editable comment content");
      check();
      // Exercise the production double-click handler; do not seed editor state.
      prose.dispatchEvent(new MouseEvent("dblclick",{bubbles:true,cancelable:true,detail:2}));
      entry="content-double-click";
    }else{
      check();
      row.focus({preventScroll:true});
      const rect=row.getBoundingClientRect();
      const x=Math.max(1,Math.min(innerWidth-1,rect.left+12)),y=Math.max(1,Math.min(innerHeight-1,rect.top+8));
      row.dispatchEvent(new MouseEvent("contextmenu",{bubbles:true,cancelable:true,clientX:x,clientY:y,button:2}));
      const context=await c.wait(()=>{
        check();
        const element=c.element('[data-card-panel="comment-actions"]');
        return element?.dataset.commentId===block.id?element:null;
      },"real comment context menu");
      // Existing drawings have no native Edit action. Keep their actual context menu.
      if(block.kind==="drawing")return {control:row,surface:context,entry:"drawing-context-menu"};
      const edit=await c.wait(()=>{check();return c.button(["编辑批注","Edit comment"],context);},"comment context edit action");
      check();edit.click();entry="context-edit";
    }
  }
  const menu=await openSnapshotCardMenu(owner,"comment-actions",block.id);
  return {...menu,entry};
}
