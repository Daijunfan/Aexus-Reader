import { flushSync } from "react-dom";
import type { SheetLayout, Topic, Workbook } from "../../types/aexus";
import type { Box, Point } from "./GraphSurfaceGeometry";
import { stops } from "./GraphSurfaceGeometry";
import type { BranchClipboard, BranchOperation } from "./GraphSurfaceClipboard";
import type { CanvasSceneGeometry } from "./MapCanvasLive";

type Row=Record<string,unknown>;
type ReplayKind="actions"|"workspaceActions";
export interface MapReplayObservation {
  book:Workbook;sheetID:string;state:Row;geometry?:CanvasSceneGeometry;elements?:Record<string,Box>;
  layout?:SheetLayout|null;canvasBounds?:Box;canvas?:HTMLCanvasElement|null;
  frames?:{topics:Record<string,Box>;images:Record<string,Box>};
  motion?:{begin():Record<string,number>;end():Record<string,number>;tick(time:number,draw?:boolean):Record<string,unknown>;state():Record<string,number>;decorations?:()=>unknown[]};
  hoverDamage?:()=>{sequence:number;fullView:number;rectCount:number;totalArea:number;canvasArea:number};
  branchClipboard?:(operation:BranchOperation,buffer:BranchClipboard)=>void;
}
type Dispatch=(command:string,args:Record<string,string>)=>Promise<Row>;
type Observer=()=>MapReplayObservation|Promise<MapReplayObservation>;
const obj=(v:unknown):v is Row=>v!==null&&typeof v==="object"&&!Array.isArray(v);
const own=(o:object,k:string)=>Object.prototype.hasOwnProperty.call(o,k);
const strings=(v:unknown):v is string[]=>Array.isArray(v)&&v.every(s=>typeof s==="string");
const finite=(v:unknown):v is number=>typeof v==="number"&&Number.isFinite(v);
const pair=(v:unknown):v is [number,number]=>Array.isArray(v)&&v.length===2&&v.every(finite);
function str(value:unknown,key:string):string {if(typeof value!=="string")throw new Error("Expected string: "+key);return value;}
function num(value:unknown,key:string,fallback?:number):number {if(value===undefined&&fallback!==undefined)return fallback;if(!finite(value))throw new Error("Expected finite number: "+key);return value;}
function same(a:unknown,b:unknown):boolean {
  if(a===b)return true;
  if(Array.isArray(a)&&Array.isArray(b))return a.length===b.length&&a.every((item,i)=>same(item,b[i]));
  if(obj(a)&&obj(b)){const keys=Object.keys(a);return keys.length===Object.keys(b).length&&keys.every(k=>own(b,k)&&same(a[k],b[k]));}
  return false;
}
function walk(roots:Topic[]) {
  const stack=[...roots].reverse().map(topic=>({topic,parent:null as Topic|null})),rows:typeof stack=[];
  while(stack.length){
    const current=stack.pop()!;rows.push(current);
    for(let i=current.topic.children.length-1;i>=0;i--)stack.push({topic:current.topic.children[i],parent:current.topic});
  }
  return rows;
}
const meta=new Set(["action","expect","expectRevisionDelta","label","remember","rememberPoint"]);
const supportedWorkspace=new Set("assert map show-map outline show-outline code show-code pitch show-pitch zen show-zen tasks show-tasks close-mode marker markers inspector find insert details notes boundary-style boundary-details minimap zoom-in zoom-out zoom-reset focus fit child sibling undo redo escape outline-edit-commit outline-save-json".split(" "));
const wsFields="mode selection selectedTitle selectedParent topicCount revisionDelta canUndo canRedo editing dirty minimap focused focus zoom visible absent geometry unchangedDocument unchangedSelection routerHandled".split(" ");
const mapFields="topicCount visibleTopicCount relationshipCount boundaryCount summaryCount floatingCount selectionCount childCount editing canUndo canRedo marked annotationsValid idsUnique floating collapsed visible selected zoom zoomMin zoomMax imageAspect tolerance editorText topic title parent pointFrom sameSubtreeAs disjointFrom selection children boundaryStyles boundaryStylesWithin imageSize delta annotationsWithin".split(" ");
const actionFields:Record<string,string[]>={
  assert:mapFields,remember:["topic"],click:["topic","point","relative","count","modifiers"],key:["key","modifiers","phase"],type:["text"],
  hover:["topic","point","relative","modifiers","damage","damageRectCount"],
  drag:["topic","target","delta","targetOffset","targetEdge","destination","to","relative","modifiers"],
  "drag-hold":["topic","target","delta","targetOffset","targetEdge","destination","to","relative","modifiers"],"pointer-up":[],
  magnify:["topic","point","relative","amount","modifiers","assertAnchor"],scroll:["topic","point","relative","dx","dy","precise","modifiers"],
  "commit-input":["result"],"resize-image":["topic","corner","factor","cancel"],"undo-editor-before-refresh":["completion"],
  mark:["text"],unmark:[],"save-workbook":["path"],"motion-begin":[],"motion-end":[],"motion-change":["property","value","topic"],
  "motion-tick":["time","draw"],"motion-sample":["time","path","scale"]
};
function validateExpect(expect:unknown,workspace:boolean):Row {
  if(!obj(expect)||!Object.keys(expect).length)throw new Error("Expected a nonempty assertion object");
  const allowed=workspace?wsFields:mapFields;
  const integer="topicCount visibleTopicCount relationshipCount boundaryCount summaryCount floatingCount selectionCount childCount revisionDelta".split(" ");
  const bool="editing canUndo canRedo marked annotationsValid idsUnique floating collapsed selected dirty minimap focused unchangedDocument unchangedSelection routerHandled".split(" ");
  for(const [k,v] of Object.entries(expect)){
    if(!allowed.includes(k))throw new Error("Unknown expectation: "+k);
    let valid:boolean;
    if(integer.includes(k))valid=Number.isSafeInteger(v);
    else if(bool.includes(k)||(!workspace&&k==="visible"))valid=typeof v==="boolean";
    else if(["zoom","zoomMin","zoomMax","imageAspect","tolerance"].includes(k))valid=finite(v);
    else if(["imageSize","delta"].includes(k))valid=pair(v);
    else if(["selection","children","visible","absent","boundaryStyles","boundaryStylesWithin"].includes(k))valid=strings(v)&&
      (!["visible","absent"].includes(k)||v.length>0)&&(!k.startsWith("boundaryStyles")||v.every(s=>["solid","dashed","dotted"].includes(s)));
    else if(k==="annotationsWithin")valid=obj(v)&&Object.keys(v).length>0&&Object.entries(v).every(([n,c])=>["relationships","boundaries","summaries"].includes(n)&&Number.isSafeInteger(c)&&Number(c)>=0);
    else if(k==="geometry")valid=obj(v)&&Object.keys(v).length>0&&Object.values(v).every(b=>obj(b)&&Object.keys(b).length>0&&Object.entries(b).every(([d,n])=>["x","y","width","height"].includes(d)&&finite(n)));
    else valid=typeof v==="string";
    if(!valid)throw new Error("Invalid expectation value: "+k);
  }
  if(!workspace){
    if("delta" in expect||"tolerance" in expect)if(!("pointFrom" in expect))throw new Error("Coordinate expectation requires pointFrom");
    if("title childCount imageSize imageAspect parent floating collapsed visible selected children pointFrom annotationsWithin boundaryStylesWithin sameSubtreeAs disjointFrom".split(" ").some(k=>k in expect)&&!("topic" in expect))throw new Error("Topic expectation requires topic");
  }
  return expect;
}
function directedAssertions(s:Row){return Object.fromEntries(Object.entries(s).filter(([key])=>!meta.has(key)));}
function stepsOf(kind:ReplayKind,raw:string):Row[] {
  const root:unknown=JSON.parse(raw);
  if(obj(root)&&root.version!==undefined&&root.version!==1)throw new Error("Unsupported replay document version");
  const steps=Array.isArray(root)?root:obj(root)?root.steps:undefined,workspace=kind==="workspaceActions";
  if(!Array.isArray(steps)||!steps.length||steps.length>(workspace?200:1000))throw new Error("Expected an action array or version 1 document within the step limit");
  for(const [i,value] of steps.entries()){
    try{
      if(!obj(value)||typeof value.action!=="string")throw new Error("A named action is required");
      const {action}=value;
      if(workspace?!supportedWorkspace.has(action):!own(actionFields,action))throw new Error("Unknown action: "+action);
      const fields=workspace?["action","expect","label",...(action==="escape"?["responderFallback"]:[]),...(action.startsWith("outline-")?["text"]:[])]:[...meta,...actionFields[action]];
      for(const k of Object.keys(value))if(!fields.includes(k))throw new Error("Unknown action field: "+k);
      if(value.expect!==undefined)validateExpect(value.expect,workspace);
      if(value.label!==undefined)str(value.label,"label");
      for(const key of ["remember","rememberPoint"])if(value[key]!==undefined&&!str(value[key],key).length)throw new Error("Remembered names cannot be empty");
      if(workspace&&action==="assert"&&value.expect===undefined)throw new Error("assert requires expect");
      if(!workspace&&action==="assert")validateExpect(directedAssertions(value),false);
      if(value.expectRevisionDelta!==undefined&&!Number.isSafeInteger(value.expectRevisionDelta))throw new Error("Expected integer revision delta");
      if(value.responderFallback!==undefined&&typeof value.responderFallback!=="boolean")throw new Error("responderFallback requires a boolean");
      if(workspace&&action.startsWith("outline-")&&(!str(value.text,"text").trim()||str(value.text,"text").length>4096))throw new Error("Invalid Outline text");
      if(workspace&&obj(value.expect)&&"routerHandled" in value.expect&&action!=="escape")throw new Error("routerHandled requires escape");
    }catch(error){throw new Error("Replay step "+(i+1)+": "+String(error));}
  }
  return steps as Row[];
}
function selection(o:MapReplayObservation) {
  const ids=o.state.selectedNodeIDs??o.state.selection;
  if(!strings(ids))throw new Error("Map owner did not report selection");
  return ids;
}
function activeSheet(o:MapReplayObservation) {
  const sheet=o.book.sheets.find(s=>s.id===o.sheetID);
  if(!sheet)throw new Error("Replay sheet no longer exists");
  return sheet;
}
function resolve(o:MapReplayObservation,ref:string,refs:Map<string,string>):Topic {
  const sheet=activeSheet(o),rows=walk([sheet.root,...sheet.floating]);
  if(ref==="root")return sheet.root;
  const id=ref==="selected"?selection(o)[0]:ref.startsWith("$")?refs.get(ref.slice(1)):ref;
  const exact=rows.find(r=>r.topic.id.toLowerCase()===id?.toLowerCase());
  if(exact)return exact.topic;
  const matches=rows.filter(r=>r.topic.title===ref);
  if(matches.length!==1)throw new Error("Topic missing or ambiguous: "+ref);
  return matches[0].topic;
}
function boxFor(o:MapReplayObservation,id:string):Box {
  const full=o.frames?.topics[id];if(full)return full;
  const node=o.layout?.nodes.find(n=>n.id===id),vp=o.state.viewport,b=o.canvasBounds??o.canvas?.getBoundingClientRect();
  if(node&&b&&obj(vp)&&obj(vp.pan)&&finite(vp.pan.x)&&finite(vp.pan.y)&&finite(vp.zoom)){
    return {x:b.x+vp.pan.x+node.x*vp.zoom,y:b.y+vp.pan.y+node.y*vp.zoom,width:node.width*vp.zoom,height:node.height*vp.zoom};
  }
  const r=o.geometry?.topics[id];if(!r)throw new Error("Topic has no rendered canvas geometry: "+id);return r;
}
function center(b:Box):Point{return {x:b.x+b.width/2,y:b.y+b.height/2};}
function location(o:MapReplayObservation,s:Row,refs:Map<string,string>,topicKey="topic",pointKey="point"):Point {
  if(typeof s[topicKey]==="string")return center(boxFor(o,resolve(o,s[topicKey] as string,refs).id));
  const bounds=o.canvasBounds??o.canvas?.getBoundingClientRect();
  if(!bounds||!bounds.width||!bounds.height)throw new Error("The mounted canvas has no measured geometry");
  const absolute=s[pointKey],relative=s.relative;
  if(absolute!==undefined){if(!pair(absolute)||absolute[0]<0||absolute[1]<0||absolute[0]>=bounds.width||absolute[1]>=bounds.height)throw new Error("Point outside canvas");return {x:bounds.x+absolute[0],y:bounds.y+absolute[1]};}
  if(relative!==undefined){if(!pair(relative)||relative.some(n=>n<0||n>1))throw new Error("Invalid relative canvas coordinates");return {x:bounds.x+bounds.width*relative[0],y:bounds.y+bounds.height*relative[1]};}
  return center(bounds);
}
function realState(o:MapReplayObservation):Row {
  const sheet=activeSheet(o),topics=walk([sheet.root,...sheet.floating]),ids=selection(o),s=o.state;
  const result:Row={mode:s.mode,revision:s.revision,sheetIndex:o.book.sheets.indexOf(sheet),topicCount:topics.length,selection:[...ids].sort(),
    selectionCount:ids.length,selectedTitle:topics.find(row=>row.topic.id===ids[0])?.topic.title??"",selectedID:ids[0]??null,
    canUndo:s.canUndo,canRedo:s.canRedo,editing:s.editing??(s.editingID!==undefined?s.editingID!==null:undefined),
    dirty:s.dirty??s.isDirty,minimap:s.minimap??s.showMinimap,focused:s.focusID===undefined?undefined:s.focusID!==null,focusID:s.focusID,zoom:s.zoom,
    relationshipCount:sheet.relationships.length,boundaryCount:sheet.boundaries.length,summaryCount:sheet.summaries.length,
    boundaryStyles:sheet.boundaries.map(b=>b.lineStyle??"dashed"),floatingCount:sheet.floating.length,
    visibleTopicCount:o.layout?.nodes.length??(o.geometry?Object.keys(o.geometry.topics).length:undefined)};
  return result;
}

function sameSubtree(left:Topic,right:Topic):boolean {
  const a=walk([left]).map(r=>r.topic),b=walk([right]).map(r=>r.topic);
  if(a.length!==b.length||new Set(a.map(n=>n.id)).size!==a.length||new Set(b.map(n=>n.id)).size!==b.length)return false;
  function identities(nodes:Topic[]){const ids=new Map<string,number>();nodes.forEach((n,i)=>{ids.set(n.id.toLowerCase(),i);if(n.foreignID)ids.set(n.foreignID,i);});return ids;}
  function normalized(n:Topic,ids:Map<string,number>){
    const {children,id,foreignID,position,link,...properties}=n;
    let reference:unknown=link??null;
    if(link?.trim().toLowerCase().startsWith("xmind:#")){
      let target=link.trim().slice(7);
      try{target=decodeURIComponent(target);}catch{/* Preserve literal archive references. */}
      const index=ids.get(target)??ids.get(target.toLowerCase());
      if(index!==undefined)reference={topicIndex:index};
    }
    return {...properties,link:reference,childCount:children.length};
  }
  const ia=identities(a),ib=identities(b);
  return a.every((n,i)=>same(normalized(n,ia),normalized(b[i],ib)));
}
function assertions(w:Row,before:MapReplayObservation,after:MapReplayObservation,refs:Map<string,string>,points:Map<string,Point>,ack:Row,workspace:boolean) {
  const sheet=activeSheet(after),rows=walk([sheet.root,...sheet.floating]),selected=selection(after),state=realState(after);
  const editor=after.canvas?.parentElement?.querySelector<HTMLTextAreaElement>(".gs-editor");
  let count=0;
  function check(condition:boolean,what:string){if(!condition)throw new Error("Assertion failed: "+what);count++;}
  const expect=(key:string,actual:unknown)=>{if(key in w)check(actual!==undefined&&same(actual,w[key]),key+" expected "+JSON.stringify(w[key])+", received "+JSON.stringify(actual));};
  for(const k of ["mode","topicCount","visibleTopicCount","relationshipCount","boundaryCount","summaryCount","floatingCount","selectionCount","editing","canUndo","canRedo","dirty","minimap","focused","selectedTitle","boundaryStyles"])expect(k,state[k]);
  if("zoom" in w)check(finite(state.zoom)&&Math.abs(state.zoom-Number(w.zoom))<=.0001,"zoom");
  if("zoomMin" in w)check(finite(state.zoom)&&state.zoom>=Number(w.zoomMin),"minimum zoom");
  if("zoomMax" in w)check(finite(state.zoom)&&state.zoom<=Number(w.zoomMax),"maximum zoom");
  if("selection" in w){const expected=(w.selection as string[]).map(s=>resolve(after,s,refs).id);check(same([...new Set(expected)].sort(),[...selected].sort()),"selection");}
  const selectID=selected[0];
  if("selectedParent" in w)check(rows.find(row=>row.topic.id===selectID)?.parent?.id===resolve(after,str(w.selectedParent,"selectedParent"),refs).id,"selected parent");
  if("focus" in w)check(resolve(after,str(w.focus,"focus"),refs).id===state.focusID,"focus");
  if("revisionDelta" in w)check(finite(before.state.revision)&&finite(after.state.revision)&&after.state.revision-before.state.revision===w.revisionDelta,"revision delta");
  expect("unchangedDocument",same(before.book,after.book));expect("unchangedSelection",same([...selection(before)].sort(),[...selected].sort()));
  expect("routerHandled",ack.routerHandled);
  if(workspace){
    for(const key of ["visible","absent"])if(key in w){
      if(!after.elements)throw new Error("No named geometry was observed for this workspace");
      for(const name of w[key] as string[])check(own(after.elements,name)===(key==="visible"),key+" "+name);
    }
    if(obj(w.geometry))for(const [name,expected] of Object.entries(w.geometry)){
      const rect=after.elements&&own(after.elements,name)?after.elements[name]:undefined;
      if(!rect)throw new Error("Missing named workspace geometry: "+name);
      for(const [field,value] of Object.entries(expected as Row))check(Math.abs(rect[field as keyof Box]-Number(value))<=.6,name+"."+field);
    }
    return count;
  }
  if("editorText" in w)expect("editorText",editor?.value??after.state.editorText);
  if("marked" in w){
    if(!state.editing)throw new Error("Missing active title editor");
    expect("marked",editor?editor.dataset.composing==="true":after.state.marked);
  }
  const allIDs=rows.map(r=>r.topic.id),idSet=new Set(allIDs);
  expect("idsUnique",idSet.size===allIDs.length);
  if("annotationsValid" in w)expect("annotationsValid",sheet.relationships.every(r=>idSet.has(r.source)&&idSet.has(r.target))&&
    [...sheet.boundaries,...sheet.summaries].every(group=>group.topics.length>0&&group.topics.every(id=>idSet.has(id))));
  if(!("topic" in w))return count;
  const topic=resolve(after,str(w.topic,"topic"),refs),row=rows.find(r=>r.topic===topic)!;
  check(!!row,"topic exists");expect("title",topic.title);expect("childCount",topic.children.length);
  expect("floating",sheet.floating.some(t=>t.id===topic.id));expect("collapsed",topic.collapsed);expect("selected",selected.includes(topic.id));
  if("visible" in w){
    if(!after.layout&&!after.geometry)throw new Error("Missing canvas layout");
    expect("visible",after.layout?after.layout.nodes.some(n=>n.id===topic.id):own(after.geometry!.topics,topic.id));
  }
  if("parent" in w)check(resolve(after,str(w.parent,"parent"),refs).id===row.parent?.id,"parent");
  if(strings(w.children))check(same(w.children.map(r=>resolve(after,r,refs).id),topic.children.map(n=>n.id)),"ordered children");
  if("pointFrom" in w){
    const old=points.get(str(w.pointFrom,"pointFrom")),now=center(boxFor(after,topic.id)),delta=w.delta??[0,0];
    if(!old||!pair(delta))throw new Error("Unknown remembered point or invalid delta");
    check(Math.hypot(now.x-old.x-delta[0],now.y-old.y-delta[1])<=num(w.tolerance,"tolerance",.01),"remembered point delta");
  }
  if("imageSize" in w||"imageAspect" in w){
    const image=after.frames?.images[topic.id],zoom=after.state.zoom;
    const rect=image&&finite(zoom)&&zoom>0?{width:image.width/zoom,height:image.height/zoom}:after.layout?.nodes.find(n=>n.id===topic.id)?.imageRect;
    if(!rect||!(rect.width>0&&rect.height>0))throw new Error("Topic has no measured image size");
    if(pair(w.imageSize))check(Math.abs(rect.width-w.imageSize[0])<.01&&Math.abs(rect.height-w.imageSize[1])<.01,"imageSize");
    if("imageAspect" in w)check(Math.abs(rect.width/rect.height-Number(w.imageAspect))<.000001,"imageAspect");
  }
  const subtree=new Set(walk([topic]).map(r=>r.topic.id));
  const boundaries=sheet.boundaries.filter(g=>g.topics.length&&g.topics.every(id=>subtree.has(id)));
  expect("boundaryStylesWithin",boundaries.map(b=>b.lineStyle??"dashed"));
  if(obj(w.annotationsWithin)){
    const totals:Row={boundaries:boundaries.length,summaries:sheet.summaries.filter(g=>g.topics.length&&g.topics.every(id=>subtree.has(id))).length,
      relationships:sheet.relationships.filter(r=>subtree.has(r.source)&&subtree.has(r.target)).length};
    for(const [key,n] of Object.entries(w.annotationsWithin))check(totals[key]===n,"annotationsWithin."+key);
  }
  if(typeof w.sameSubtreeAs==="string")check(sameSubtree(topic,resolve(after,w.sameSubtreeAs,refs)),"copied subtree identity, content or link differs");
  if(typeof w.disjointFrom==="string")check(walk([resolve(after,w.disjointFrom,refs)]).every(r=>!subtree.has(r.topic.id)),"subtree IDs overlap");
  return count;
}
function modifiers(raw:unknown){
  const list=raw===undefined?[]:typeof raw==="string"?raw.split(",").map(s=>s.trim()).filter(Boolean):raw;
  if(!strings(list))throw new Error("modifiers must be strings");
  const keys={metaKey:false,ctrlKey:false,shiftKey:false,altKey:false};
  for(const token of list){
    switch(token.toLowerCase()){
      case "cmd":case "command":keys.metaKey=true;break;
      case "ctrl":case "control":keys.ctrlKey=true;break;
      case "shift":keys.shiftKey=true;break;
      case "opt":case "option":keys.altKey=true;break;
      default:throw new Error("Unknown replay modifier: "+token);
    }
  }
  return {keys,names:list.join(",")};
}
type Mods=ReturnType<typeof modifiers>["keys"];
type Held={canvas:HTMLCanvasElement;point:Point;keys:Mods};
function targetCanvas(o:MapReplayObservation,p:Point) {
  const canvas=o.canvas;
  if(!canvas?.isConnected||canvas.ownerDocument.elementFromPoint(p.x,p.y)!==canvas)throw new Error("Replay point is outside or covered on the owning canvas");
  return canvas;
}
function pointer(canvas:HTMLCanvasElement,type:string,p:Point,keys:Mods,dragging=false,id=-25){
  flushSync(()=>{canvas.dispatchEvent(new PointerEvent(type,{bubbles:true,cancelable:true,pointerType:"mouse",pointerId:id,isPrimary:true,
    clientX:p.x,clientY:p.y,button:type==="pointermove"?-1:0,buttons:type==="pointerup"||type==="pointercancel"||type==="pointermove"&&!dragging?0:1,...keys}));});
}

export async function replayMapActions(kind:ReplayKind,raw:string,run:Dispatch,observe:Observer,signal?:AbortSignal) {
  const steps=stepsOf(kind,raw),workspace=kind==="workspaceActions",refs=new Map<string,string>(),points=new Map<string,Point>();
  const reports:Row[]=[],clipboard:BranchClipboard={};
  const editors=new WeakMap<HTMLTextAreaElement,number>();let nextEditor=0;
  let composition:{editor:HTMLTextAreaElement;start:number;end:number}|null=null;
  let assertionCount=0,actionCount=0,held:Held|null=null,completed=false,sampling=false;
  let activeMotion:MapReplayObservation["motion"];
  function check(){if(signal?.aborted)throw new Error("Replay request expired");}
  async function read(){
    check();const current=await observe();check();
    if(!current||!activeSheet(current))throw new Error("No mounted workbook for map replay");
    return current;
  }
  let session:unknown;const initial=await fresh();session=initial.state.sessionID;
  if(!workspace&&!initial.canvas&&!initial.canvasBounds)throw new Error("Map replay requires the owning map canvas");
  async function fresh(){
    const deadline=performance.now()+2000;
    while(true){check();
      try{
        const o=await read();if(session!==undefined&&o.state.sessionID!==session)throw new Error("Workbook session changed");
        const motion=o.motion?.state();
        if(!motion?.manualSampling&&motion?.displayLinkRunning&&performance.now()<deadline){await new Promise(resolve=>setTimeout(resolve,16));continue;}
        return o;
      }catch(error){if(signal?.aborted||performance.now()>=deadline||!String(error).includes("paint"))throw error;await new Promise(resolve=>setTimeout(resolve,16));}
    }
  }
  async function command(name:string,args:Record<string,string>={}):Promise<Row>{check();const receipt=await run(name,args);check();if(!obj(receipt)||receipt.applied===false||receipt.passed===false)throw new Error("Missing or unsuccessful receipt for "+name);return receipt;}
  function gesture(argv:string[]){return command("mind.gesture",{argvJSON:JSON.stringify(argv)});}
  async function workspaceStep(s:Row,o:MapReplayObservation):Promise<Row>{
    const a=str(s.action,"action");
    if(a==="assert")return {};
    if(a==="map"||a.startsWith("show-"))return command("mind.mode",{value:a==="map"?"map":a.slice(5)});
    if(a==="zoom-in"||a==="zoom-out"||a==="zoom-reset"){
      const current=num(o.state.zoom,"canvas zoom");const value=a==="zoom-reset"?1:a==="zoom-in"?(stops.find(n=>n>current+.000001)??4):([...stops].reverse().find(n=>n<current-.000001)??.002);
      return command("mind.zoom",{value:String(value)});
    }
    if(a==="focus")return command("mind.focus",{nodeID:resolve(o,"selected",refs).id,sheetID:o.sheetID});
    if(a==="escape")return command("mind.replay-escape",{responderFallback:String(s.responderFallback??false)});
    if(a==="boundary-style"||a==="boundary-details")return command("mind.replay-"+a);
    if(a==="outline-edit-commit"||a==="outline-save-json")return command("mind.file-outline-replay",{text:str(s.text,"text"),saveJSON:String(a==="outline-save-json")});
    return command("mind."+(a==="markers"?"marker":a));
  }
  async function canvasStep(s:Row,o:MapReplayObservation):Promise<Row>{
    const a=str(s.action,"action"),{keys,names}=modifiers(s.modifiers);
    if(held&&held.canvas!==o.canvas)throw new Error("Held pointer belongs to a different map canvas");
    if(a==="assert"||a==="remember")return {};
    if(a.startsWith("motion-")){
      if(!o.motion)throw new Error("This map does not expose its production motion clock");
      if(a==="motion-begin"){
        if(sampling||held)throw new Error("Motion sampling requires a fresh session and released pointer");
        const state=o.motion.begin();activeMotion=o.motion;sampling=true;
        if(state.manualSampling!==1||state.displayLinkRunning!==0)throw new Error("The canvas did not enter the manual motion clock");
        return {motion:state,decorations:o.motion.decorations?.(),decorationCoordinateSpace:"canvas-local logical points"};
      }
      if(!sampling)throw new Error(a+" requires motion-begin");
      if(a==="motion-end"){
        if(held)throw new Error("Release the held pointer before motion-end");
        const state=o.motion.end();sampling=false;activeMotion=undefined;
        return {motion:state};
      }
      if(a==="motion-change"){
        const prop=str(s.property,"property");
        if(prop==="skeleton")return command("mind.map-skeleton",{value:str(s.value,"value")});
        if(prop==="branch-skeleton"){
          const id=resolve(o,str(s.topic,"topic"),refs).id;if(id===activeSheet(o).root.id)throw new Error("Branch structure requires a nonroot topic");
          await command("mind.select",{nodeID:id,sheetID:o.sheetID});return command("mind.branch-skeleton",{value:str(s.value,"value")});
        }
        if(prop==="compact"||prop==="auto-balance"){
          if(typeof s.value!=="boolean")throw new Error("Layout option requires a boolean");
          return command("mind.replay-layout-option",{property:prop,value:String(s.value)});
        }
        if(prop==="filter")return command("mind.replay-filter",{value:str(s.value,"value")});
        if(prop==="focus")return command("mind.replay-focus",{value:s.value==="none"?"none":resolve(o,str(s.value,"value"),refs).id});
        throw new Error("Unsupported motion property: "+prop);
      }
      const time=num(s.time,"time");
      if(s.draw!==undefined&&typeof s.draw!=="boolean")throw new Error("Motion draw must be boolean");
      if(a==="motion-tick")return o.motion.tick(time,s.draw===true);
      const scale=num(s.scale,"scale",2),path=str(s.path,"path");
      if(!Number.isInteger(scale)||scale<1||scale>3||!path.toLowerCase().endsWith(".png"))throw new Error("Motion capture requires a new PNG path and integer scale 1…3");
      const sample=o.motion.tick(time),latest=await fresh(),bounds=latest.canvasBounds??latest.canvas?.getBoundingClientRect();
      if(!latest.frames||!bounds)throw new Error("Motion capture requires real current presentation frames");
      const topics=Object.entries(latest.frames.topics).map(([id,bounds])=>({id,bounds})).sort((a,b)=>a.id.localeCompare(b.id));
      const canvasTopics=topics.map(({id,bounds:b})=>({id,bounds:{...b,x:b.x-bounds.x,y:b.y-bounds.y}}));
      const editor=latest.canvas?.parentElement?.querySelector<HTMLTextAreaElement>(".gs-editor");
      if(editor&&!editors.has(editor))editors.set(editor,++nextEditor);
      const marked=editor&&composition?.editor===editor&&editor.dataset.composing==="true"?{location:composition.start,length:composition.end-composition.start}:undefined;
      const inlineEditor=editor?{identity:editors.get(editor),markedRange:marked,topic:editor.dataset.topicId,text:editor.value,textUTF16Count:editor.value.length,hasMarkedText:editor.dataset.composing==="true",
        selection:{location:editor.selectionStart,length:editor.selectionEnd-editor.selectionStart},modelTitle:resolve(latest,editor.dataset.topicId??"",refs).title,
        revision:latest.state.revision}:undefined;
      const report={...sample,time,scale,topics,canvasTopics,decorations:latest.motion?.decorations?.(),images:latest.frames.images,annotations:latest.geometry?.annotations,
        commandAnchorX:latest.motion?.state().commandAnchorX,commandAnchorY:latest.motion?.state().commandAnchorY,
        appearance:latest.motion?.state().darkAppearance===1?"dark":"light",
        topicCount:realState(latest).topicCount,canvasWidth:bounds.width,canvasHeight:bounds.height,inlineEditor,
        coordinateSpace:"top-left WebView client points",decorationCoordinateSpace:"canvas-local logical points"};
      const artifact=await command("mind.replay-motion-artifact",{path,scale:String(scale),time:String(time),reportJSON:JSON.stringify(report)});
      return {...report,...artifact};
    }
    if(a==="pointer-up"){
      if(!held)throw new Error("There is no held replay pointer");
      const current=held;held=null;pointer(current.canvas,"pointerup",current.point,current.keys);return {point:current.point};
    }
    if(a==="click"){
      if(held)throw new Error("Release the held pointer before clicking");
      const count=num(s.count,"count",1);
      if((count!==1&&count!==2)||(count===2&&typeof s.topic!=="string"))throw new Error("Double click requires a named topic center");
      if(typeof s.topic==="string"){
        const argv=["click",resolve(o,s.topic,refs).id,names];if(count===2)argv.push("double");
        return gesture(argv);
      }
      const p=location(o,s,refs),canvas=targetCanvas(o,p);
      pointer(canvas,"pointerdown",p,keys);pointer(canvas,"pointerup",p,keys);return {point:p};
    }
    if(a==="key"){
      const key=str(s.key,"key").toLowerCase(),allowed="tab return enter space delete forward-delete escape left right up down f2 a b c l z v ] 0 x / = + -".split(" ");
      if(!allowed.includes(key))throw new Error("Unsupported canvas replay key: "+key);
      const phase=s.phase??"both";
      if(!["both","down","up"].includes(str(phase,"phase")))throw new Error("Invalid key phase");
      const editing=realState(o).editing===true,canvas=o.canvas;
      if(!editing)canvas?.focus({preventScroll:true});
      if(phase==="up")return gesture(["key",key,names,"up"]);
      if(!editing&&(keys.metaKey||keys.ctrlKey)&&key==="z")return command(keys.shiftKey?"mind.redo":"mind.undo");
      if((keys.metaKey||keys.ctrlKey)&&["c","v","x"].includes(key)){
        if(editing||!o.branchClipboard)throw new Error("Private branch clipboard requires the active graphic map");
        const operation:BranchOperation=key==="c"?"copy":key==="v"?"paste":"cut";
        flushSync(()=>o.branchClipboard!(operation,clipboard));
        return {operation,scope:"this map replay",branchCount:clipboard.value?.topics.length??0};
      }
      if(!editing&&key==="escape")return command("mind.replay-escape",{responderFallback:"true"});
      return gesture(["key",key,names,str(phase,"phase")]);
    }
    if(a==="mark"||a==="unmark"||(a==="type"&&composition)){
      const editor=o.canvas?.parentElement?.querySelector<HTMLTextAreaElement>(".gs-editor");
      if(!editor||editor!==document.activeElement||!editor.isConnected)throw new Error("No focused topic editor for composition replay");
      if(composition&&composition.editor!==editor)throw new Error("Composition belongs to a different editor");
      if(a==="unmark"&&!composition)throw new Error("No replay-owned marked range");
      if(!composition&&editor.dataset.composing==="true")throw new Error("The editor already has an external composition");
      const range=composition??{editor,start:editor.selectionStart,end:editor.selectionEnd};
      if(a==="mark"&&!composition)flushSync(()=>editor.dispatchEvent(new CompositionEvent("compositionstart",{bubbles:true,data:""})));
      if(a!=="unmark"){
        const text=str(s.text,"text"),value=editor.value.slice(0,range.start)+text+editor.value.slice(range.end);
        const setter=Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype,"value")?.set;
        if(!setter)throw new Error("The native textarea value setter is unavailable");
        flushSync(()=>{
          editor.dispatchEvent(new CompositionEvent("compositionupdate",{bubbles:true,data:text}));
          setter.call(editor,value);editor.setSelectionRange(range.start+text.length,range.start+text.length);
          editor.dispatchEvent(new InputEvent("input",{bubbles:true,data:text,inputType:"insertCompositionText",isComposing:true}));
        });
        if(editor.value!==value)throw new Error("The composition update did not reach the active draft");
        range.end=range.start+text.length;
      }
      composition=range;
      if(a!=="mark"){
        flushSync(()=>editor.dispatchEvent(new CompositionEvent("compositionend",{bubbles:true,data:editor.value.slice(range.start,range.end)})));
        composition=null;
      }
      if((editor.dataset.composing==="true")!==(a==="mark"))throw new Error("The mounted editor did not acknowledge composition");
      return {responder:"HTMLTextAreaElement",delivery:"WebView composition and input events",marked:a==="mark",editorText:editor.value};
    }
    if(a==="type")return gesture(["type",str(s.text,"text")]);
    if(a==="hover"){
      const expected=s.damage;
      if(expected!==undefined&&expected!=="unchanged"&&expected!=="localized"&&expected!=="full")throw new Error("Unknown hover damage expectation");
      if(s.damageRectCount!==undefined&&(expected===undefined||expected==="unchanged"||!Number.isSafeInteger(s.damageRectCount)||Number(s.damageRectCount)<0))throw new Error("Invalid hover damage rectangle expectation");
      if([s.topic,s.relative,s.point].filter(v=>v!==undefined).length!==1)throw new Error("Hover requires one location");
      const p=location(o,s,refs),canvas=targetCanvas(o,p),before=o.hoverDamage?.();
      pointer(canvas,"pointermove",p,keys,false,-26);
      const after=o.hoverDamage?.();
      if(expected!==undefined){
        if(!before||!after)throw new Error("The mounted scene did not expose its invalidation requests");
        if(expected==="unchanged"){if(!same(before,after))throw new Error("Unchanged hover requested another repaint");}
        else{
          if(after.sequence!==before.sequence+1)throw new Error("Expected one hover invalidation batch");
          if(expected==="localized"&&(after.fullView!==0||after.rectCount<1||after.totalArea<=0))throw new Error("Hover did not request a localized repaint");
          if(expected==="full"&&(after.fullView!==1||after.rectCount!==1||after.totalArea!==after.canvasArea))throw new Error("Hover did not invalidate the full canvas");
          if(s.damageRectCount!==undefined&&after.rectCount!==s.damageRectCount)throw new Error("Unexpected hover damage rectangle count");
        }
      }
      const latest=await fresh();
      if(!same(o.book,latest.book)||o.state.revision!==latest.state.revision||!same(selection(o),selection(latest))||o.state.canUndo!==latest.state.canUndo||o.state.canRedo!==latest.state.canRedo||o.state.zoom!==latest.state.zoom)throw new Error("Hover changed workbook, history, selection or camera");
      return {point:p,damageBefore:before,damageAfter:after,damageAreaRatio:after&&after.canvasArea?after.totalArea/after.canvasArea:undefined};
    }
    if(a==="drag"||a==="drag-hold"){
      if(held)throw new Error("Release the held pointer before beginning another drag");
      const id=resolve(o,str(s.topic,"topic"),refs).id,start=center(boxFor(o,id));
      if(a==="drag"&&!names&&s.delta===undefined&&s.targetOffset===undefined&&s.targetEdge===undefined&&typeof s.target==="string")
        return gesture(["drag",id,s.target==="blank"?"floating":resolve(o,s.target,refs).id]);
      let end:Point;
      if(s.delta!==undefined){if(!pair(s.delta))throw new Error("Invalid drag delta");end={x:start.x+s.delta[0],y:start.y+s.delta[1]};}
      else if(s.target==="blank"){
        const bounds=o.canvasBounds??o.canvas?.getBoundingClientRect();if(!bounds)throw new Error("No canvas bounds");
        const boxes=Object.values(o.geometry?.topics??{}),empty=[[.95,.95],[.05,.95],[.95,.05],[.05,.05]].map(([x,y])=>({x:bounds.x+x*bounds.width,y:bounds.y+y*bounds.height})).find(p=>!boxes.some(b=>p.x>=b.x-40&&p.x<=b.x+b.width+40&&p.y>=b.y-40&&p.y<=b.y+b.height+40)&&o.canvas?.ownerDocument.elementFromPoint(p.x,p.y)===o.canvas);
        if(!empty)throw new Error("No exposed empty corner on the canvas");end=empty;
      }else if(typeof s.target==="string"){
        const b=boxFor(o,resolve(o,s.target,refs).id);end=center(b);
        const off=s.targetOffset??[0,0];if(!pair(off))throw new Error("Invalid drag target offset");
        if(s.targetEdge==="top")end.y=b.y+1;else if(s.targetEdge==="bottom")end.y=b.y+b.height-1;
        else if(s.targetEdge==="left")end.x=b.x+1;else if(s.targetEdge==="right")end.x=b.x+b.width-1;
        else if(s.targetEdge===undefined){end.x+=off[0];end.y+=off[1];}else throw new Error("Unknown target edge");
      }else end=location(o,s,refs,"destination","to");
      const canvas=targetCanvas(o,start),path=Array.from({length:12},(_,i)=>({x:start.x+(end.x-start.x)*(i+1)/12,y:start.y+(end.y-start.y)*(i+1)/12}));
      for(const p of path)targetCanvas(o,p);
      held={canvas,point:start,keys};pointer(canvas,"pointerdown",start,keys);
      for(const p of path){check();targetCanvas(o,p);pointer(canvas,"pointermove",p,keys,true);held.point=p;}
      if(a==="drag"){pointer(canvas,"pointerup",end,keys);held=null;}
      return {from:start,to:end,held:a==="drag-hold"};
    }
    if(a==="resize-image"){
      if(held)throw new Error("Release the held pointer before resizing");
      const id=resolve(o,str(s.topic,"topic"),refs).id,corner=s.corner??"bottom-right",factor=num(s.factor,"factor",1.5);
      if(!["top-left","top-right","bottom-left","bottom-right"].includes(str(corner,"corner"))||factor<.1||factor>4||(s.cancel!==undefined&&typeof s.cancel!=="boolean"))throw new Error("Invalid image resize options");
      await gesture(["click",id]);const before=await fresh(),frame=before.frames?.images[id]??before.geometry?.images[id];
      if(!frame||!finite(before.state.zoom)||!finite(before.state.revision))throw new Error("No measured image, zoom or revision for resize");
      const parent=(o:MapReplayObservation)=>walk([activeSheet(o).root,...activeSheet(o).floating]).find(r=>r.topic.id===id)?.parent?.id;
      const initialParent=parent(before),left=String(corner).endsWith("left"),top=String(corner).startsWith("top");
      const start={x:left?frame.x:frame.x+frame.width,y:top?frame.y:frame.y+frame.height};
      const dx=frame.width*(factor-1)*(left?-1:1),dy=frame.height*(factor-1)*(top?-1:1),end={x:start.x+dx,y:start.y+dy};
      const path=Array.from({length:12},(_,i)=>({x:start.x+dx*(i+1)/12,y:start.y+dy*(i+1)/12})),canvas=targetCanvas(before,start);
      for(const p of path)targetCanvas(before,p);
      held={canvas,point:start,keys};pointer(canvas,"pointerdown",start,keys);
      const originalZoom=before.state.zoom,oldW=frame.width/originalZoom,oldH=frame.height/originalZoom;
      for(const p of path){check();pointer(canvas,"pointermove",p,keys,true);held.point=p;}
      if(s.cancel)flushSync(()=>canvas.dispatchEvent(new KeyboardEvent("keydown",{key:"Escape",bubbles:true,cancelable:true})));
      pointer(canvas,"pointerup",end,keys);held=null;
      const nextRevision=before.state.revision+(s.cancel?0:1),deadline=performance.now()+3000;
      const long=Math.max(oldW,oldH),ratio=s.cancel?1:Math.max(24,Math.min(2048,long*factor))/long;
      while(true){
        const after=await fresh(),next=after.frames?.images[id]??after.geometry?.images[id],zoom=after.state.zoom;
        if(parent(after)!==initialParent)throw new Error("Image resize changed the parent topic");
        if(next&&finite(zoom)&&after.state.revision===nextRevision&&Math.abs(next.width/zoom-oldW*ratio)<.02&&Math.abs(next.height/zoom-oldH*ratio)<.02){
          return {factor,cancelled:!!s.cancel,beforeImageSize:[oldW,oldH],afterImageSize:[next.width/zoom,next.height/zoom],revisionDelta:nextRevision-before.state.revision};
        }
        if(performance.now()>=deadline)throw new Error("Resize did not produce the expected image size and revision");
        await new Promise(resolve=>setTimeout(resolve,16));
      }
    }
    if(a==="magnify"||a==="scroll"){
      const p=location(o,s,refs),canvas=targetCanvas(o,p),precise=s.precise??true;
      if(typeof precise!=="boolean")throw new Error("precise requires a boolean");
      const zoom=a==="magnify"||keys.ctrlKey||keys.metaKey;
      const factor=a==="magnify"?Math.max(.1,1+num(s.amount,"amount",0)):1;
      const dx=a==="magnify"?0:-num(s.dx,"dx",0),dy=a==="magnify"?-Math.log(factor)/.008:-num(s.dy,"dy",0);
      const e=new WheelEvent("wheel",{clientX:p.x,clientY:p.y,deltaX:dx,deltaY:dy,deltaMode:precise?0:1,bubbles:true,cancelable:true,...keys,ctrlKey:a==="magnify"||keys.ctrlKey});
      flushSync(()=>canvas.dispatchEvent(e));
      if(!e.defaultPrevented)throw new Error("The owning canvas did not consume this wheel gesture");
      return {point:p,zoom};
    }
    if(a==="commit-input"){
      if(s.result!=="committed"&&s.result!=="composition-refused")throw new Error("Invalid input commit result");
      return command("mind.replay-commit-input",{result:s.result});
    }
    if(a==="save-workbook")return command("mind.replay-save-workbook",{path:str(s.path,"path")});
    if(a==="undo-editor-before-refresh"){
      if(s.completion!=="tab"&&s.completion!=="focus-loss")throw new Error("Invalid input completion");
      return command("mind.replay-undo-editor-before-refresh",{completion:s.completion});
    }
    throw new Error("The mounted renderer has no native replay responder for "+a);
  }
  try{
    for(const [i,s] of steps.entries()){
      const action=str(s.action,"action");check();
      try{
        const before=await fresh(),countBefore=assertionCount,ack=workspace?await workspaceStep(s,before):await canvasStep(s,before);
        const after=await fresh();
        if(typeof s.remember==="string"){if(!s.remember)throw new Error("Remember requires a nonempty name");refs.set(s.remember,resolve(after,str(s.topic??"selected","topic"),refs).id);}
        if(typeof s.rememberPoint==="string")points.set(s.rememberPoint,center(boxFor(after,resolve(after,str(s.topic??"selected","topic"),refs).id)));
        if(!workspace&&action==="assert")assertionCount+=assertions(directedAssertions(s),before,after,refs,points,ack,false);
        if(obj(s.expect))assertionCount+=assertions(s.expect,before,after,refs,points,ack,workspace);
        if(s.expectRevisionDelta!==undefined)assertionCount+=assertions({revisionDelta:s.expectRevisionDelta},before,after,refs,points,ack,false);
        if(action==="magnify"&&typeof s.topic==="string"&&s.assertAnchor!==false){
          const id=resolve(before,s.topic,refs).id,p=center(boxFor(before,id)),q=center(boxFor(after,id));
          if(Math.hypot(q.x-p.x,q.y-p.y)>=.01)throw new Error("Pointer-centered zoom anchor moved");assertionCount++;
        }
        if(action!=="assert"&&action!=="remember")actionCount++;
        reports.push({index:i+1,step:i+1,action,label:s.label??action,passed:true,before:realState(before),after:realState(after),detail:ack,assertionCount:assertionCount-countBefore});
      }catch(error){throw new Error("Replay step "+(i+1)+" ("+action+"): "+String(error));}
    }
    if(held!==null)throw new Error("Replay ended with an unreleased held drag");completed=true;
  }finally{
    const clock=activeMotion as MapReplayObservation["motion"];if(clock&&sampling)clock.end();
    const marked=composition as {editor:HTMLTextAreaElement;start:number;end:number}|null;
    if(!completed&&marked?.editor.isConnected)flushSync(()=>marked.editor.dispatchEvent(new CompositionEvent("compositionend",{bubbles:true,data:marked.editor.value.slice(marked.start,marked.end)})));
    const unfinished=held as Held|null;if(unfinished&&unfinished.canvas.isConnected)pointer(unfinished.canvas,"pointercancel",unfinished.point,unfinished.keys);
  }
  const final=await fresh();
  return {passed:true,stepCount:reports.length,actionCount,assertionCount,steps:reports,references:Object.fromEntries(refs),initial:realState(initial),final:realState(final)};
}
