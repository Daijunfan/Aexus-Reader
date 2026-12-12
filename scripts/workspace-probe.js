// Browser side of verify-headless-workspace.mjs. Dispatch through the real
// mounted command owners and confirm editor changes against the Rust store.
export async function probeWorkspace(store, dispatch, api, endpoint) {
  const report = {complete:false, steps:[], faults:window.probeFaults};
  const query = s => document.querySelector(s);
  const sleep = ms => new Promise(resolve => setTimeout(resolve,ms));
  const check = (ok,message) => { if (!ok) throw Error(message); };
  const wait = async (fn,label) => {
    const end = performance.now()+6500;
    do {
      const result = await fn();
      if (result) return result;
      await sleep(30);
    } while (performance.now()<end);
    throw Error("Timed out waiting for " + label);
  };
  const p95 = samples => [...samples].sort((a,b)=>a-b)[Math.ceil(samples.length*.95)-1];
  const command = (name,args={}) => dispatch({id:crypto.randomUUID(),command:name,args});
  const scene = (scene,theme="lightWhite") => command("app.snapshot-prepare",{
    scene,theme,width:String(innerWidth),height:String(innerHeight),scale:"2"});
  const key = (el,key,opts={}) => el.dispatchEvent(new KeyboardEvent("keydown",
    {key,code:key,bubbles:true,cancelable:true,...opts}));
  const data = () => store.getState();
  const invoke = (command,args) => window.__TAURI_INTERNALS__.invoke(command,args);
  try {
    await wait(()=>data().ready,"startup");
    check(data().headlessHost,"Refusing to test a visible window");
    report.readyMs=performance.now();
    for (const theme of ["darkBlack","warmParchment","eyeCareGreen","softGray","lightWhite"]) {
      await command("app.set-theme",{theme});
      await wait(()=>data().theme===theme && query('[data-theme="'+theme+'"]'),theme);
    }
    report.steps.push("themes");
    await scene("document-reader");
    const activeImage = () => query('.ar-reader-page[data-pdf-primary="true"] > img');
    const decoded = img => img?.complete && img.naturalWidth>0 && img.getBoundingClientRect().width>0;
    await wait(()=>decoded(activeImage()),"initial PDF raster");
    check(activeImage().src.startsWith("blob:"),"Expected a binary raster URL");
    const times=[];
    let watching=true, frames=0, blank=0, phase="start";
    const missing=[];
    // Hidden WKWebView may suspend rAF. Observe actual resize delivery too.
    const observer = new ResizeObserver(() => {
      observer.disconnect();
      if (watching) {
        sample(false);
        setTimeout(observe,0);
      }
    });
    function observe() {
      const reader=query(".ar-reader");
      if (watching && reader) observer.observe(reader);
    }
    observe();
    function sample(repeat=true) {
      if(!watching) return;
      frames++;
      const view = query(".ar-reader").getBoundingClientRect();
      const visible = [...document.querySelectorAll(".ar-reader-page > img, canvas[data-pdf-transition]")].some(el=>{
        const r=el.getBoundingClientRect();
        return !el.hidden && r.bottom>view.top && r.top<view.bottom && r.left<view.right && r.right>view.left &&
          (el instanceof HTMLImageElement ? decoded(el) : el.width>0 && el.height>0);
      });
      if(!visible) {
        blank++;
        if (missing.length<5) missing.push({phase,t:performance.now(),scroll:query(".ar-reader-scroll")?.scrollTop,
          paint:[...document.querySelectorAll(".ar-reader-page,canvas[data-pdf-transition]")].map(el=>[
            el.dataset.pageIndex??el.dataset.pdfTransition,el.getBoundingClientRect().top,el.clientHeight,
            el.querySelector("img")?.naturalWidth??null,el.hidden])});
      }
      if(repeat) setTimeout(sample,8);
    }
    setTimeout(sample,8);
    try {
      for(let k=0;k<20;k++) {
        const page=[1,2,1,0][k%4], start=performance.now();
        phase="turn "+k+" to "+page;
        const result=await command("reader.page",{value:String(page)});
        check(result.viewport?.pageIndex===page && decoded(activeImage()),"Wrong page or missing raster");
        times.push(performance.now()-start);
      }
      for (const value of ["1.5","1"]) { phase="zoom "+value; await command("reader.zoom",{value}); }
    } finally { watching=false; observer.disconnect(); }
    report.pdf={samples:times.length,pageAckP95Ms:p95(times),sampling:"resize observer and 8ms DOM timer, excludes compositor",frames,blank,missing};

    report.steps.push("pdf");
    for (const mode of ["single","spread","continuous"]) {
      await command("reader.mode",{value:mode});
      for (const i of [2,0,2,0]) {
        const result=await command("reader.page",{value:String(i)});
        check(result.viewport?.pageIndex===i && decoded(activeImage()),"Page failed in "+mode);
      }
      report.steps.push("pages "+mode);
    }
    const shifted=await command("reader.scroll",{delta:"139"});
    check(shifted.viewport?.scrollY>=130 && shifted.viewport.pageIndex===0,"Need a within-page offset");
    await command("reader.page",{value:"2"});
    const nativeDecode=HTMLImageElement.prototype.decode;
    let delayed=0;
    HTMLImageElement.prototype.decode=async function(){
      if(this.closest('.ar-reader-page[data-page-index="0"]')) {delayed++;await sleep(650);}
      return nativeDecode.call(this);
    };
    const back=await command("reader.history",{value:"back"});
    HTMLImageElement.prototype.decode=nativeDecode;
    await sleep(730);
    report.delayed=delayed;
    await sleep(320);
    const again=await command("reader.viewport");
    report.history=[shifted,back,again].map(x=>[x.viewport?.pageIndex,x.viewport?.scrollY]);
    check([back,again].every(r=>r.viewport?.pageIndex===0 &&
      Math.abs(r.viewport.scrollY-shifted.viewport.scrollY)<=1),"History lost page offset");
    report.steps.push("history restores page and offset");
    await command("reader.page",{value:"0"});
    const paper=activeImage().closest(".ar-reader-page");
    const textLayer=await wait(()=>paper.querySelector(".ar-pdf-text")?.textContent && paper.querySelector(".ar-pdf-text"),"PDF selection layer");
    const walker=document.createTreeWalker(textLayer,NodeFilter.SHOW_TEXT);
    let first, last, length=0;
    while (walker.nextNode()) {
      const node=walker.currentNode;
      if (!node.textContent.trim()) continue;
      first??=node;
      last=node;
      length+=node.length;
      if(length>=6) break;
    }
    check(length>=6,"Missing text selection glyphs");
    const range=document.createRange();
    range.setStart(first,0);
    range.setEnd(last,Math.min(last.length,6));
    getSelection().removeAllRanges();
    getSelection().addRange(range);
    const selected=getSelection().toString().replace(/\s/g,"");
    const existing=new Set([...paper.querySelectorAll("[data-excerpt-id]")].map(x=>x.dataset.excerptId));
    paper.dispatchEvent(new KeyboardEvent("keyup",{key:"ArrowRight",shiftKey:true,bubbles:true}));
    const save=await wait(()=>query('.ar-excerpt-content[data-existing="false"] [data-excerpt-action="excerpt"]'),"selection HUD");
    check(selected && query(".ar-excerpt-hud blockquote").textContent.replace(/\s/g,"").includes(selected),"Selected text shifted");
    save.click();
    const mark=await wait(()=>[...paper.querySelectorAll("[data-excerpt-id]")].find(x=>!existing.has(x.dataset.excerptId)),"new PDF excerpt");
    check(mark.getBoundingClientRect().width>0 && mark.getAttribute("aria-label").replace(/\s/g,"").includes(selected),"Excerpt text mismatch");
    report.steps.push("PDF selection and save");
    const doc=data().route.documentId;
    const other=data().documents.find(x=>x.id!==doc&&x.format==="pdf"&&!x.isTrashed);
    for(const documentId of [other.id,doc]) {
      const result=await command("app.open",{documentId,page:"0"});
      check(result.viewport.documentID===documentId && query(".ar-reader").dataset.documentId===documentId,
        "Document switched to stale content");
    }
    report.steps.push("document switch");
    // Return before the debounced position timer fires. The shelf must receive
    // the committed progress even though its reader is already gone.
    await command("reader.page",{value:"2"});
    query('.doc-ws-title [data-reader-glyph="home"]').closest("button").click();
    await wait(()=>query(".al-library") && data().documents.some(d=>d.id===doc &&
      d.currentPage===2 && d.readingProgress===1),"committed progress on shelf");
    check((await api.listDocuments()).some(d=>d.id===doc && d.currentPage===2),"Position was not saved");
    const shelfDoc=data().documents.find(d=>d.id===doc);
    query('[data-control-id="reader.library.doc.more.'+doc+'"]').click();
    const pin=await wait(()=>[...document.querySelectorAll('.al-menu button')].find(button=>
      /^(置顶|取消置顶|Pin|Unpin)$/.test(button.textContent)),"pin menu");
    await api.patchDocumentProgress(doc,1,0.5);
    pin.click();
    await wait(()=>data().documents.some(d=>d.id===doc && d.isPinned!==shelfDoc.isPinned),"shelf pin");
    check((await api.listDocuments()).some(d=>d.id===doc && d.currentPage===1 && d.readingProgress===0.5),
      "Open menu overwrote the more recent reading position");
    report.steps.push("pin keeps newer reader position");
    await scene("library-versions");
    const firstSnapshot = await wait(()=>query('[data-control-id="history.emptyCreateSnapshot"]:enabled'),"document versions");
    firstSnapshot.click();
    await wait(()=>query('[data-control-id="history.restore"]:enabled'),"saved version preview");
    check((await api.listVersions()).some(v=>v.ownerKind==="document"),"Missing document snapshot");
    report.steps.push("shelf progress and document version preview");
    await command("app.open",{documentId:other.id,page:"1"});
    query('.doc-icon.ar-menu-trigger [data-reader-glyph="ellipsis"]').closest("button").click();
    (await wait(()=>query('[data-control-id="document.history"]'),"document history action")).click();
    await wait(()=>query('.av-history[data-ready=true]'),"history opens for current document");
    check(query('[data-control-id="history.notebooks"] [aria-pressed=true]')?.title===other.title,
      "Version browser selected a different notebook");
    query(".av-history > header button").click();
    await wait(()=>query('.doc-ws')?.dataset.activeDocument===other.id,"return to originating document");
    report.steps.push("document history opens and returns to correct owner");
    await scene("study-excerpt-bar");
    check(query(".ar-excerpt-hud blockquote")?.textContent,"No bound excerpt");
    const marker=await wait(()=>query(".ar-highlight-current"),"current excerpt");
    const documentID=marker.closest(".ar-reader").dataset.documentId;
    const excerptID=marker.dataset.excerptId;
    const pageIndex=Number(marker.closest(".ar-reader-page").dataset.pageIndex);
    key(document.activeElement,"Escape");
    await command("reader.page",{value:String(pageIndex===0?1:0)});
    const jump=await command("reader.goto",{documentID,excerptID,pageIndex:String(pageIndex)});
    check(jump.pageIndex===pageIndex && jump.excerptID===excerptID && jump.pulse?.applied &&
      jump.pulse.visibleBounds?.width>0,"Incorrect excerpt return position");
    report.steps.push("excerpt return");
    await scene("study-comparison");
    const bounds = selector => query(selector).getBoundingClientRect();
    const reference=bounds(".study-reference .ar-reader-scroll");
    check(Math.abs(reference.top-bounds(".study-primary .ar-reader-scroll").top)<1 &&
      Math.abs(bounds(".study-primary .ar-study-header").width-bounds(".study-comparison").width)<1,
      "Comparison pages or shared tabs misaligned");
    query(".study-reference .ar-page-counter").click();
    const jumpInput=await wait(()=>query(".study-reference .ar-jump input"),"reference page jump");
    const panel=bounds(".study-reference .ar-jump");
    check(panel.left>=reference.left && panel.right<=reference.right && panel.top>=reference.top &&
      panel.bottom<=reference.bottom && jumpInput.offsetWidth>0,"Clipped reference page jump");
    key(jumpInput,"Escape");
    await wait(()=>!jumpInput.isConnected,"reference page jump dismissal");
    report.steps.push("comparison alignment and reference page jump");
    await scene("outline");
    const rows=()=>document.querySelectorAll(".mm-outline [role=treeitem]");
    const total=rows().length;
    query(".mm-levels button").click();
    await wait(()=>rows().length>1 && rows().length<total && [...rows()].every(row=>Number(row.ariaLevel)<=2),"first outline level");
    query(".mm-levels button:last-child").click();
    await wait(()=>rows().length===total,"expand outline");
    const find=query(".mm-find input");
    find.focus();
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,"value").set.call(find,"FSRS");
    find.dispatchEvent(new InputEvent("input",{bubbles:true,data:"FSRS",inputType:"insertText"}));
    await wait(()=>rows().length<total,"filter outline");
    key(find,"Enter");
    await wait(()=>query(".mm-tree-row[aria-selected=true] strong")?.textContent.includes("FSRS"),"first outline match");
    find.focus();
    key(find,"Escape");
    await wait(()=>rows().length===total,"clear outline search");
    await command("mind.select",{topic:"root"}); // Flush collapse edits before switching layouts.
    report.steps.push("outline levels and keyboard search");
    await scene("study-split-inspector");
    for (const tab of ["map","structure","style"]) {
      const id=tab==="structure"?"skeleton":tab;
      const button=await wait(()=>query('[data-control-id="inspector.tab.'+id+'"]'),tab);
      button.click();
      await wait(()=>query('[data-map-inspector="'+tab+'"]') && button.getAttribute("aria-pressed")==="true",tab);
    }
    report.steps.push("inspector tabs");
    await scene("study-split-livecode","darkBlack");
    const studySetId=data().route.studySetId;
    const read=()=>invoke("get_study_workbook",{studySetId});
    const original=await read(), root=original.workbook.sheets[0].root;
    // Compare the wire projection to the same unabridged layout input.
    const decorated=structuredClone(original.workbook.sheets[0]);
    decorated.root.task={progress:0,start:"2026-04-02",due:"2026-04-05",assignee:"测试"};
    decorated.root.callout="Callout";
    const [projected, full]=await Promise.all([
      api.computeMindmapLayout(decorated,true),
      invoke("compute_mindmap_layout",{sheet:decorated,isDarkHost:true}),
    ]);
    for(const field of ["nodes","edges","callouts","boundaries","relationships","summaries"]) {
      check(JSON.stringify(projected[field])===JSON.stringify(full[field]),"Layout projection changed "+field);
    }
    report.steps.push("task and callout layout");
    const editor=await wait(()=>query('[data-livecode-editor="true"]'),"LiveCode");
    const rootLine=()=>[...editor.querySelectorAll(".lc-line")].find(line=>line.textContent.startsWith("# "));
    const line=await wait(rootLine,"Markdown root heading");
    check(line.textContent.trim()==="# "+root.title,"Different source and canvas titles");
    editor.focus();
    const ime=(name,data)=>editor.dispatchEvent(new CompositionEvent(name,{bubbles:true,data}));
    const text=document.createTextNode("拼");
    ime("compositionstart","");
    line.append(text);
    const input=(marked,data)=>editor.dispatchEvent(new InputEvent("input",{
      bubbles:true,inputType:marked?"insertCompositionText":"insertText",isComposing:marked,data}));
    input(true,text.data);
    await sleep(350);
    check((await read()).revision===original.revision,"Uncommitted marked text saved");
    text.data="拼音𠮷";
    getSelection().collapse(text,text.length);
    ime("compositionend",text.data);
    input(false,text.data);
    const title=root.title+text.data;
    const persisted=async title=>{
      const topic=(await read()).workbook.sheets[0].root;
      return topic.id===root.id && topic.title===title && rootLine()?.textContent.trim()==="# "+title;
    };
    await wait(()=>persisted(title),"IME persistence");
    const mod=/Mac/.test(navigator.platform)?{metaKey:true}:{ctrlKey:true};
    key(editor,"z",mod);
    await wait(()=>persisted(root.title),"source undo");
    key(editor,"z",{...mod,shiftKey:true});
    await wait(()=>persisted(title),"source redo");
    report.steps.push("composition, source undo and redo");
    const canvas=query(".gs-canvas");
    canvas.focus();
    key(canvas,"F2");
    const field=await wait(()=>query(".gs-editor"),"canvas edit");
    check(field.value===title,"Lost source edit");
    const setValue=Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype,"value").set;
    const latency=[];
    let next=title;
    for (let i=0;i<32;i++) {
      const t=performance.now();
      next+="图";
      setValue.call(field,next);
      field.dispatchEvent(new InputEvent("input",{bubbles:true,data:"图",inputType:"insertText"}));
      await Promise.resolve();
      latency.push(performance.now()-t);
      // A fresh event-loop turn without a throttled background timer.
      await new Promise(resolve=>{
        const channel=new MessageChannel();
        channel.port1.onmessage=()=>{ channel.port1.close(); channel.port2.close(); resolve(); };
        channel.port2.postMessage(null);
      });
    }
    report.input={samples:latency.length,handlerP95Ms:p95(latency),maxMs:Math.max(...latency)};
    key(field,"Enter");
    await wait(()=>persisted(next),"canvas to source writeback");
    report.steps.push("canvas writeback");
    const rect=canvas.getBoundingClientRect(), before=canvas.toDataURL();
    const pan=(type,delta)=>canvas.dispatchEvent(new PointerEvent(type,{pointerId:11,pointerType:"mouse",button:1,
      buttons:type==="pointerup"?0:4,bubbles:true,clientX:rect.left+80+delta,clientY:rect.top+80+delta}));
    pan("pointerdown",0);
    for(let i=1;i<50;i++) pan("pointermove",i);
    pan("pointerup",50);
    await wait(()=>canvas.toDataURL()!==before,"canvas pan");
    report.steps.push("pan");
    await command("mind.mode",{value:"map"});
    await command("mind.fit");
    await sleep(420);
    const parent=root.children[0], from=parent.children.at(-1), to=parent.children[0];
    const locateParent=async()=>{
      const tree=(await read()).workbook.sheets[0].root;
      const locate=node=>node.children.some(x=>x.id===from.id) ? node.id :
        node.children.map(locate).find(Boolean);
      return locate(tree);
    };
    check(from.id!==to.id && await locateParent()===parent.id,"Unexpected demo hierarchy");
    await command("mind.gesture",{argvJSON:JSON.stringify(["drag",from.id,to.id])});
    await wait(async()=>await locateParent()===to.id,"drag persisted");
    await command("mind.undo");
    await wait(async()=>await locateParent()===parent.id,"undo restores previous parent");
    await command("mind.redo");
    await wait(async()=>await locateParent()===to.id,"redo restores drop target");
    await command("mind.undo");
    await wait(async()=>await locateParent()===parent.id,"restore original hierarchy");
    report.steps.push("node drag, undo and redo");
    await command("mind.select",{topic:from.id});
    query('.study-toolbar button[aria-label="卡片"],.study-toolbar button[aria-label="Cards"]').click();
    const body=await wait(()=>query('.study-rich-card .study-card-prose[aria-label="编辑正文"],.study-rich-card .study-card-prose[aria-label="Edit body"]'),"card body");
    body.dispatchEvent(new MouseEvent("dblclick",{bubbles:true}));
    const draft=await wait(()=>query('.study-rich-card textarea[aria-label="摘录正文"],.study-rich-card textarea[aria-label="Card body"]'),"card draft");
    setValue.call(draft,"Unsaved draft probe");
    draft.dispatchEvent(new InputEvent("input",{bubbles:true,data:draft.value,inputType:"insertText"}));
    (await wait(()=>query(".study-card-save button:nth-child(2)"),"keep draft")).click();
    await wait(()=>!draft.isConnected,"card dismissal");
    query('.study-toolbar button[aria-label="文库"],.study-toolbar button[aria-label="Library"]').click();
    const retained=await wait(()=>query(".study-rich-card .study-card-save"),"reopen retained card on departure");
    check(data().route.studySetId===studySetId && query(".study-rich-card").textContent.includes("Unsaved draft probe"),
      "Leaving the study lost the parked draft");
    retained.querySelector("button:last-child").click();
    await wait(()=>!retained.isConnected,"explicit discard");
    query(".study-card-close").click();
    await wait(()=>!query(".study-rich-card"),"close clean card");
    report.steps.push("parked card blocks departure and reopens its draft");
    await command("app.open",{review:studySetId});
    const stats=()=>invoke("get_review_stats",{studySetId});
    const previous=await stats();
    const reveal=await wait(()=>query("[data-review-show-answer]:not(:disabled)"),"review front");
    reveal.click();
    const rates=await wait(()=>document.querySelectorAll(".rv-ratings button:enabled").length===4 &&
      document.querySelectorAll(".rv-ratings button:enabled"),"ratings");
    rates[2].click();
    await wait(async()=> (await stats()).totalReviews===previous.totalReviews+1,"one log entry");
    check((await stats()).reviewedToday===previous.reviewedToday+1,"Today count is stale");
    report.steps.push("review");
    query('[data-review-anchor="stats"]').click();
    (await wait(()=>query(".rv-expand-stats"),"review statistics")).click();
    await wait(()=>query(".rv-view-switcher"),"full review views");
    const browserTab=[...document.querySelectorAll('.rv-view-switcher [role=tab]')].find(el=>["卡片浏览","Card browser"].includes(el.textContent.trim()));
    check(browserTab,"Card browser tab missing");
    browserTab.click();
    const searchCards=await wait(()=>query('.rv-browser-controls > input'),"card browser");
    const controls=[...document.querySelectorAll('.rv-browser-controls input[type=checkbox]')];
    controls.at(-1).click();
    const allCards=await wait(()=>query(".rv-browser-batch button:enabled"),"select all cards");
    allCards.click();
    const selection=()=>JSON.parse(query(".rv-browser-batch").dataset.reviewBatchIds).sort();
    const initialIDs=await wait(()=>selection().length>1 && selection(),"selected review IDs");
    const filterCards=value=>{
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,"value").set.call(searchCards,value);
      searchCards.dispatchEvent(new InputEvent("input",{bubbles:true,data:value,inputType:"insertText"}));
    };
    filterCards("FSRS");
    const keptIDs=await wait(()=>selection().length>0 && selection().length<initialIDs.length && selection(),"narrow the selected cards");
    filterCards("");
    await wait(()=>!query(".rv-browser-batch button").disabled && document.querySelectorAll(".rv-browser-line").length>keptIDs.length,"restore full card list");
    check(JSON.stringify(keptIDs)===JSON.stringify(selection()),"Clearing search restored excluded selections");
    for(const row of document.querySelectorAll("[data-review-browser-card]")){
      check(row.querySelector("input").checked===keptIDs.includes(row.dataset.reviewBrowserCard),"Checkbox and batch targets differ");
    }
    report.steps.push("review select all and prune after search");
    allCards.click();
    await wait(()=>selection().length===initialIDs.length,"reselect review cards");
    const batchButtons=query(".rv-browser-batch").querySelectorAll("button");
    const star= !batchButtons[2].disabled;
    batchButtons[star?2:3].click();
    await wait(async()=>{
      const saved=(await api.listFlashcards(studySetId,false)).filter(c=>initialIDs.includes(c.id));
      return saved.length===initialIDs.length && saved.every(c=>c.isStarred===star);
    },"batch stars committed");
    await wait(()=>!batchButtons[star?3:2].disabled,"batch star UI settled");
    report.steps.push("batch star writeback");
    await scene("library-filter");
    const menu=query('[role="menu"][data-library-menu="library-filter"]');
    const box=menu.getBoundingClientRect();
    check(box.left>=0 && box.top>=0 && box.right<=innerWidth && box.bottom<=innerHeight,"Menu clipping");
    key(menu.querySelector('[role="menuitem"]'),"Escape");
    await wait(()=>!menu.isConnected,"filter menu dismissal");
    report.steps.push("menu placement and dismissal");
    await scene("library-new-study-set");
    const dialog=query("dialog[open]");
    check(dialog,"Missing study dialog");
    dialog.dispatchEvent(new Event("cancel",{cancelable:true}));
    await wait(()=>!dialog.open || !dialog.isConnected,"dialog dismissal");
    report.steps.push("dialog");
    await scene("omni-search");
    const search=await wait(()=>query('.ax-head input[type="search"]'),"search input");
    for (const term of ["FSRS","精读"]) {
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,"value").set.call(search,term);
      search.dispatchEvent(new InputEvent("input",{bubbles:true,data:term,inputType:"insertText"}));
      await wait(()=>query('[data-search-query="'+term+'"][data-search-busy="false"]') &&
        [...document.querySelectorAll("[data-search-result]")].some(el=>el.textContent.includes(term)),"search "+term);
    }
    key(search,"Escape");
    await sleep(100);
    check(!data().showOmniSearch,"Search did not close");
    report.steps.push("Latin and Chinese search, dismissal");
    const trashDoc=await api.createBlankNotebook("Trash test","grid",1,null);
    const trashStudy=await api.createStudySet("Trash test",[trashDoc.id],null);
    await api.deleteStudySet(trashStudy.id);
    await api.deleteDocument(trashDoc.id);
    await data().refreshLibrary();
    await command("app.open",{section:"trash"});
    const trashRows=()=>[...document.querySelectorAll(".al-study-table .al-card-open")];
    await wait(()=>trashRows().length===2,"trash document and study");
    for(const row of trashRows()) row.click();
    const restoreSelected=await wait(()=>query('[data-control-id="library.trash.restoreSelected"]:enabled'),"restore selection");
    await wait(()=>trashRows().every(row=>row.getAttribute("aria-pressed")==="true"),"mixed selection");
    restoreSelected.click();
    await wait(()=>query(".al-empty"),"empty trash after restore");
    check((await api.listDocuments()).some(d=>d.id===trashDoc.id) &&
      (await api.listStudySets()).some(s=>s.id===trashStudy.id),"Restore failed");
    report.steps.push("mixed trash selection and restore");
    const parentFolder=await api.createFolder("Parent",null);
    const childFolder=await api.createFolder("Child",parentFolder.id);
    await data().refreshLibrary();
    await command("app.open",{section:"documents"});
    data().setActiveFolderId(childFolder.id);
    await wait(()=>query(".al-scroll")?.dataset.libraryFolder===childFolder.id,"nested folder");
    await api.deleteFolder(childFolder.id);
    await data().refreshLibrary();
    await wait(()=>query(".al-scroll")?.dataset.libraryFolder===parentFolder.id,"return to surviving parent");
    report.steps.push("deleting current folder returns to parent");
    check(report.input.handlerP95Ms<8,"Input handler budget exceeded");
    check(frames>0 && !blank,"Missing PDF paint coverage");
    report.complete=true;
  } catch (error) {
    report.error=String(error);
    report.trace=error.stack;
    report.context=document.body.innerText.slice(0,320);
  }
  await fetch(endpoint,{method:"POST",body:JSON.stringify(report)});
}
