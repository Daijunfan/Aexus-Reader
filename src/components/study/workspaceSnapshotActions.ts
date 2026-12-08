import { dispatchLiveCommand } from "../../store/liveCommands";
import { waitForVisiblePdf, type SceneContext } from "./workspaceSnapshotEvidence";

export async function sceneAction(c:SceneContext,command:string,args:Record<string,string>={}) {
  c.check("mounted control "+command+(args.value?" = "+args.value:""));
  // The shell has already authenticated the isolated capture and mounted the destination.
  // Nested commands use the same cancellation signal and resolve through the live component.
  const result=await dispatchLiveCommand({id:c.req.id,command,args,signal:c.req.signal,reportPhase:c.req.reportPhase});
  c.check();
  if(command==="reader.page" || command==="reader.mode" || command==="reader.annotations")await waitForVisiblePdf(c);
  return result;
}

export async function navigator(c:SceneContext,tab:number|null) {
  const labels=["文档导航","Document navigator"];
  await c.toggle(labels,tab!==null,"aria-expanded");
  if(tab===null) return;
  const panel=await c.region("readerSideDrawer",".ar-reader-nav");
  const select=panel.querySelector<HTMLSelectElement>("select");
  if(!select || !Array.from(select.options).some(o=>o.value===String(tab))) throw new Error("Reader navigation category unavailable");
  if(select.value!==String(tab)){
    select.value=String(tab);
    select.dispatchEvent(new Event("change",{bubbles:true}));
  }
  await c.wait(()=>select.value===String(tab) && !!c.element(".ar-nav-list"),"selected reader navigation category");
  if(tab===5) await c.wait(()=>{
    const image=c.element(".ar-nav-thumb .ar-thumb-image img");
    return image instanceof HTMLImageElement && image.complete && image.naturalWidth>0;
  },"decoded page thumbnail");
}

export async function setChrome(c:SceneContext,name:string,wanted:boolean,selector:string) {
  if(Boolean(c.element(selector))!==wanted) await sceneAction(c,"reader."+name,{value:String(wanted)});
  await c.wait(()=>Boolean(c.element(selector))===wanted,"reader "+name+" state");
}
