import { invoke } from "@tauri-apps/api/core";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import { sceneAction } from "./workspaceSnapshotActions";
import { decoded, onScreen, type SceneContext } from "./workspaceSnapshotEvidence";

interface ReviewDelivery {command:string|null;applied:string|null}
const readQueue=()=>invoke<ReviewDelivery>("get_review_ui_state",{});

export const REVIEW_SCENES=[
  "review-deck","review-front","review-back","review-card","review-source-card","library-review-session","review-stats",
  "review-settings","review-statistics-panel","review-edit-card","review-deck-selector-panel","review-filters",
  "review-generate-deck","review-new-card","review-rename-deck","export-configuration-panel","export-deck-picker-panel",
] as const;

async function exportPanel(c:SceneContext,studyID:string,pickDeck:boolean) {
  const config=await c.region("exportConfiguration","[data-review-surface=export] [data-review-export-config=md]");
  if(config.querySelector<HTMLSelectElement>("select[data-review-export-study]")?.value!==studyID)
    throw new Error("The export configuration belongs to a different study set");
  if(!pickDeck) {
    const hierarchy=Array.from(config.querySelectorAll("select")).find(control=>control.value==="headingsAndBullets");
    if(!hierarchy || !onScreen(hierarchy) || !config.querySelector('input[type="checkbox"]'))
      throw new Error("Markdown export options are unavailable");
    c.register("snapshotSurface",c.element("[data-review-surface=export]")!);
    c.register("exportHierarchy",hierarchy);
    return;
  }
  const cards=await api.listFlashcards(studyID,false);
  c.check();
  const expected=new Set(cards.map(card=>card.deckName).filter(Boolean));
  if(expected.size<2)throw new Error("Selecting an export deck requires two named decks in the active study set");
  const anki=await c.region("exportFormatAnki","button[data-review-export-format=apkg]");
  anki.click();
  await c.wait(()=>config.dataset.reviewExportConfig==="apkg" && anki.getAttribute("aria-pressed")==="true","Anki export format");
  const toggle=await c.region("exportDeckSelector","button[data-review-export-decks]");
  toggle.click();
  const list=await c.region("snapshotSurface",'[data-review-export-deck-list][role="listbox"]');
  const names=Array.from(list.querySelectorAll<HTMLElement>('[role="option"][data-review-export-deck]')).map(row=>row.dataset.reviewExportDeck).filter(Boolean);
  if(toggle.getAttribute("aria-expanded")!=="true" || new Set(names).size!==expected.size || names.some(name=>!expected.has(name!)))
    throw new Error("The open deck picker did not match the actual review decks");
}

export async function reviewScene(c:SceneContext) {
  const scene=c.req.args.scene,route=useAexusStore.getState().route;
  if(route.kind!=="review" || !route.studySetId || c.host.dataset.reviewDeckId!==route.studySetId) throw new Error("Snapshot review deck is not mounted");
  const panels:Record<string,[string,string[]]>={
    "review-settings":["settings",["复习设置","Review settings"]],
    "review-statistics-panel":["stats",["复习统计","Review statistics"]],
    "review-edit-card":["edit",[]],"review-deck-selector-panel":["deck",[]],
    "review-filters":["filter",["筛选卡片","Filter cards"]],
    "export-configuration-panel":["export",["导出卡片","Export cards"]],"export-deck-picker-panel":["export",["导出卡片","Export cards"]],
    "review-generate-deck":["generate",["添加卡片到复习卡片组","Generate review cards"]],
    "review-new-card":["newCard",["新建复习卡片","New review card"]],
    "review-rename-deck":["rename",["重命名复习卡片组","Rename review deck"]],
  };
  const editCard=scene==="review-edit-card"?(await api.listFlashcards(route.studySetId,false))[0]:undefined;
  if(scene==="review-edit-card" && !editCard) throw new Error("Editing a card requires a populated deck");
  const panel=panels[scene],tab=editCard?"cramAllStage":panel?.[0]==="filter"?"dueStage":panel?"deckHome":scene==="review-stats"?"statsHeatmap":"dueStage";
  const back=["review-back","review-card","review-source-card","library-review-session"].includes(scene);
  const drawer=scene==="review-card"?"originalBookPDF":scene==="review-source-card"?"sourceCard":"closed";
  await c.wait(()=>Number(c.host.dataset.reviewRead)>0,"initial review read");
  const requestID=crypto.randomUUID(),studySetID=route.studySetId;
  const command={requestID,studySetID,...(editCard?{cardID:editCard.id}:{}),expiresAt:Date.now()+12000,tab,isBackRevealed:back,rightDrawer:drawer,leftSidebar:false,
    dueOnly:false,rating:0,documentID:"",tag:"",deckName:"",colorIndex:-1,starredOnly:false,sort:"dueDateAscending",search:"",compact:false,multiSelect:false};
  c.check();
  const prior=await readQueue();
  c.check();
  const accepted=await invoke<boolean>("queue_snapshot_review_state",{snapshotRequestId:c.req.id,expectedCommand:prior.command,command:JSON.stringify(command)});
  if(accepted!==true)throw new Error("A newer review command already owns the snapshot deck");
  await sceneAction(c,"workspace.reload");
  const {applied:raw}=await readQueue();
  c.check();
  const receipt=raw && JSON.parse(raw);
  if(receipt?.requestID!==requestID||receipt.applied!==true||receipt.studySetID!==studySetID||
     receipt.tab!==tab||receipt.rightDrawer!==drawer||receipt.isBackRevealed!==back)
    throw new Error("The live review stage did not acknowledge this snapshot state");
  await c.region("reviewStage",'[data-review-page="'+tab+'"]');
  if(tab==="statsHeatmap") {
    await c.region("reviewStatistics",".rv-analytics .rv-kpis");
    await c.region("reviewHeatmap",".rv-analytics .rv-calendar");
    await c.wait(()=>c.host.querySelectorAll("[data-review-day]").length===371 && c.host.querySelectorAll("[data-review-forecast-day]").length===14,"complete review calendar and forecast");
  }else if(tab==="dueStage"||tab==="cramAllStage"){
    const card=await c.region("flashcardCard",".rv-paper");
    if(!receipt.cardID || card.dataset.cardId!==receipt.cardID)throw new Error("The due card did not render");
    await c.wait(()=>!!card.querySelector(".rv-question,.rv-answer")?.textContent?.trim() || !!card.querySelector("h2")?.textContent?.trim(),"card question");
    if(back) await c.wait(()=>c.host.querySelectorAll(".rv-ratings button:not(:disabled)").length===4,"four scheduling previews after reveal");
    else {
      await c.region("reviewShowAnswer","[data-review-show-answer]");
      if(c.host.querySelector(".rv-ratings"))throw new Error("A hidden answer must not expose rating controls");
    }
    await c.wait(()=>c.button(["翻转卡片","Flip card"])?.getAttribute("aria-pressed")===String(back),"requested card side");
  }else await c.region("reviewDeckList",".rv-deck-grid");

  if(drawer!=="closed"){
    const source=await c.region("reviewSource",".rv-source");
    if(!receipt.cardID||source.dataset.sourceCard!==receipt.cardID)
      throw new Error("The source drawer belongs to a different review card");
    if(drawer==="originalBookPDF") {
      const img=await c.wait(()=>{
        const image=c.host.querySelector<HTMLImageElement>(".rv-source-page .rv-pdf img");
        return decoded(image)?image:null;
      },"decoded review source PDF");
      c.register("reviewSourcePage",img);
    }else await c.wait(()=>{
      const article=source.querySelector<HTMLElement>('.rv-source-card[data-source-ready="true"]');
      if(!article||!article.textContent?.trim()||source.dataset.sourceCard!==receipt.cardID)return false;
      return !article.querySelector("[data-source-image-pending]")&&Array.from(article.querySelectorAll("img")).every(image=>decoded(image));
    },"loaded source card content and decoded images");
  }
  if(panel){
    const [key,labels]=panel;
    if(key==="edit"){
      c.check();
      if(!editCard)throw new Error("The requested flashcard is unavailable");
      window.dispatchEvent(new CustomEvent("aexus-presentation",{detail:{id:crypto.randomUUID(),surface:"card-editor",
        studySetID,nodeID:editCard.id,isPresented:true}}));
      await c.wait(()=>c.element("[data-review-surface=edit] form")?.dataset.cardId===editCard.id,"chosen flashcard editor");
    }else if(key==="deck") (await c.region("reviewDeckSelector",".rv-deck")).click();
    else if(key==="settings") (await c.region("reviewSettingsTrigger",'[data-review-anchor="settings"]')).click();
    else {
      if(["generate","newCard","rename","export"].includes(key)) {
        (await c.region("reviewSettingsTrigger",'[data-review-anchor="settings"]')).click();
      }
      await c.click(labels);
    }
    if(key==="export") {
      await exportPanel(c,studySetID,scene==="export-deck-picker-panel");
      return {activeReviewDeckID:studySetID};
    }
    await c.region("snapshotSurface",'[data-review-surface="'+key+'"]');
    const content=["generate","newCard","rename"].includes(key)?'form[data-review-deck-action="'+key+'"]':key==="stats"?".rv-stats dd":key==="edit"?"[data-review-surface=edit] form[data-card-id] textarea":
      key==="settings"?'[data-review-surface=settings] button[data-review-setting="algorithm.fsrs"]':key==="filter"?'[data-review-surface=filter] .rv-filter-list button[data-control-id="review.filter.due"]':key==="deck"?"[data-review-surface=deck] .rv-row":'[data-review-surface="'+key+'"] select';
    await c.region("reviewPanelContent",content);
  }
  return {activeReviewDeckID:studySetID};
}
