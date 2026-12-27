import {spawnSync} from 'node:child_process';
import {tmpdir} from 'node:os';
import assert from 'node:assert/strict';
import {copyFileSync,existsSync,mkdirSync,mkdtempSync,readFileSync,rmSync,symlinkSync,writeFileSync} from 'node:fs';
import {join} from 'node:path';
import test from 'node:test';
import {buildSync} from 'esbuild';
import {chromium} from 'playwright-core';

const reader=join(import.meta.dirname,'../src/components/reader');
function bundle(contents,format='iife'){
  return buildSync({bundle:true,write:false,format,jsx:'automatic',loader:{'.css':'empty'},external:['node:worker_threads'],
    define:{'process.env.NODE_ENV':'"production"'},stdin:{resolveDir:reader,loader:'tsx',contents}}).outputFiles[0];
}
const core=bundle('export * from "./readerPaging"','esm');
const {stepReaderPage,canStepReaderPage,inspectViewportWheelEdge,createWheelTurnController} =
  await import('data:text/javascript;base64,'+Buffer.from(core.contents).toString('base64'));

test('turns land on adjacent spread starts from either leaf, never on the same pair',()=>{
  for(const count of [1,2,7,30]){
    for(const mode of ['single','continuous','spread']){
      for(const continuousSpread of [false,true]){
        for(let page=0;page<count;page++)for(const forward of [false,true]){
          const input={mode,count,page,continuousSpread,format:'pdf'};
          const paired=mode==='spread'||continuousSpread;
          const next=paired?page-page%2+(forward?2:-2):page+(forward?1:-1);
          const valid=next>=0&&next<count;
          assert.equal(stepReaderPage(input,forward),valid?next:null);
          assert.equal(canStepReaderPage(input,forward),valid);
          assert.equal(stepReaderPage({...input,format:'epub'},forward),
            forward?page<count-1?page+1:null:page>0?page-1:null);
        }
      }
    }
  }
});

test('wheel momentum, external mouse notches and zoomed pan boundaries are independent',()=>{
  const port={scrollWidth:900,clientWidth:400,scrollHeight:900,clientHeight:600,scrollTop:300,scrollLeft:498};
  assert.equal(inspectViewportWheelEdge(port,0,0),null);
  assert.equal(inspectViewportWheelEdge(port,0,6).atBoundary,true);
  assert.equal(inspectViewportWheelEdge(port,50,1).atBoundary,false);
  const c=createWheelTurnController();
  const input=(now,delta,discreteNotch=false,overflows=false,atBoundary=true)=>c.feed({now,delta,discreteNotch,overflows,atBoundary});
  assert.equal(input(0,31,false,true,false),'pan');
  assert.equal(input(60,35,false,true),'ignore');
  assert.equal(input(360,8,false,true),'ignore');
  assert.equal(input(660,30,false,true),'turn-forward');
  assert.equal(input(690,40),'ignore');
  assert.equal(input(990,10),'ignore');
  assert.equal(input(1020,-26),'turn-backward');
  c.reset();
  assert.deepEqual([0,75,150].map(t=>input(t,100,true)),Array(3).fill('turn-forward'));
  assert.equal(input(165,100,true),'ignore');
  // Rapid Windows mouse wheel ticks must keep turning once cooldown elapses instead of locking up.
  assert.equal(input(215,100,true),'turn-forward');
  assert.equal(input(255,100,true),'ignore');
  assert.equal(input(295,100,true),'turn-forward');
});

const executablePath=process.env.CHROME_PATH || (process.platform==='darwin'
  ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' : chromium.executablePath());
const options={skip:!existsSync(executablePath)&&'Set CHROME_PATH to run headless Chromium'};
const harness=bundle(`
  import {createRoot} from 'react-dom/client';
  import {flushSync} from 'react-dom';
  import {useState} from 'react';
  import {DocumentToolbar} from './DocumentToolbar';
  import {DocumentWorkspace} from './DocumentWorkspace';
  import {setStandaloneReaderTabs} from './DirectReaderControls';
  import {ReadingAppearancePanel} from '../common/ReadingAppearancePanel';
  import {StudyWorkspace} from '../study/StudyWorkspace';
  import {newSheet} from '../mindmap/workbookEditing';
  import {DocumentReaderPane} from './DocumentReaderPane';
  import {ReaderPenBox} from './ReaderPenBox';
  import {canRestoreReaderViewportFocus} from './readerPaging';
  import {api} from '../../api/tauri';
  import {useAexusStore} from '../../store/useAexusStore';
  import {deliverRouteAction} from '../../store/workspaceNavigation';
  const root=createRoot(document.querySelector('main'));
  const canvas=document.createElement('canvas');
  canvas.width=400;canvas.height=160;
  const ctx=canvas.getContext('2d');
  ctx.fillStyle='#34495e';ctx.fillRect(0,0,400,400);
  const pngBlob=new Promise(resolve=>canvas.toBlob(resolve));
  api.renderPdfPage=async(_,pageIndex)=>({pageIndex,widthPx:400,heightPx:160,pageWidthPt:400,pageHeightPt:160,pngBlob:await pngBlob});
  api.getPdfTextSpans=async()=>[];
  api.listExcerpts=api.listAnnotations=api.listExtendedNotes=api.getEffectiveToc=async()=>[];
  api.getMarkdownContent=async()=>('A paragraph of text in a long chapter.\\n\\n').repeat(500);

  api.getEpubContent=async()=>({chapters:[{index:0,title:"Reading",href:"chapter.xhtml",
    html:'<p>Reading text from a chapter. This passage spans many pages.</p>'.repeat(180),plainText:'Reading'.repeat(180)}]});
  window.writes=[];
  window.setLayout=mode=>useAexusStore.getState().setSetting('reader.display-mode',mode==='spread'?'twoPage':mode==='continuous'?'continuous':'singlePage');
  useAexusStore.setState({setSetting:async(key,value)=>{
    await new Promise(resolve=>setTimeout(resolve,80));
    writes.push([key,value]);
    useAexusStore.setState(state=>({settings:{...state.settings,[key]:value}}));
    return true;
  }});
  api.setSetting=async(key,value)=>value;
  window.restore=el=>canRestoreReaderViewportFocus(el,document.querySelector('.ar-reader'));
  function Reader({doc,immersive,toolbar}){
    const [appearance,setAppearance]=useState(false);
    const noop=()=>{};
    return <>
      <DocumentReaderPane key={doc.id} document={doc} immersive={immersive} toolMode="selectText" activeColorIndex={1} studySetId=""
        directToolbar={toolbar?actions=><DocumentToolbar format={doc.format} actions={actions} tool="selectText" onTool={noop}
          appearance={appearance} onAppearance={()=>setAppearance(!appearance)} onImmersive={noop} research={false}
          captureSelection={noop} onResearch={noop}/>:undefined}/>
      {appearance&&<ReadingAppearancePanel reading={{documentId:doc.id,continuousPdfSpread:true,markdownPaging:true}} onClose={()=>setAppearance(false)}/>}
    </>;
  }
  function Workspace(){
    const id=useAexusStore(state=>state.route.documentId);
    return <DocumentWorkspace documentId={id}/>;
  }
  window.mount=({format='pdf',count=7,immersive=false,pen=false,toolbar=false,chapters=0,study=false,tabs=false,layout='singlePage'})=>{
    if(chapters){
      const items=Array.from({length:chapters},(_,i)=>({id:'h'+i,title:'Chapter '+(i+1),level:1,pageIndex:0,children:[]}));
      api.getEffectiveToc=async()=>items;
      api.getMarkdownContent=async()=>items.map(h=>'## '+h.title+'\\n\\n'+
        ('Section notes on reading, time, memory and reflections. '.repeat(6)+'\\n\\n').repeat(9)).join('\\n');
    }
    const doc={format,id:'book'+count,title:'Reading',filePath:'book.'+format,fileSize:42,pageCount:count,bookmarks:[],currentPage:0,updatedAt:1};
    api.patchDocumentProgress=async()=>doc;
    const documents=tabs?[doc,{...doc,id:'notes',title:'Notes',format:'markdown',filePath:'Notes.md',pageCount:1}]:[doc];
    const set={id:'study',title:'Study',documentIDs:documents.map(d=>d.id),viewMode:'splitDocAndMindMap',tags:[]};
    const route=study?{kind:'study',studySetId:set.id}:{kind:'document',documentId:doc.id};
    useAexusStore.setState({ready:true,route,platform:'macos',documents,studySets:study?[set]:[],settings:{'reader.display-mode':layout}});
    deliverRouteAction(route,null);
    if(study){
      api.getExcerptAnchor=async()=>null;
      api.openStudyHistory=async()=>'session';
      api.closeStudyHistory=async()=>{};
      api.getStudyWorkbook=async()=>({revision:0,workbook:{sheets:[newSheet('Notes')],metadata:{},manifest:{}}});
      flushSync(()=>root.render(<StudyWorkspace studySetId={set.id}/>));
      return;
    }
    if(tabs){
      setStandaloneReaderTabs(set.documentIDs);
      flushSync(()=>root.render(<Workspace/>));
      return;
    }
    const noop=()=>{};
    flushSync(()=>root.render(pen?<div className="ar-reader"><ReaderPenBox tool="pen" tools={['pen']} color={0}
      onTool={noop} onColor={noop} close={noop} layers={null} doc={doc} page={0} bindInk={noop} toggleRule={noop}/></div>:
      <Reader doc={doc} immersive={immersive} toolbar={toolbar}/>));
  };
`).text;

async function mount(t,params={}){
  const browser=await chromium.launch({executablePath,headless:true,args:['--mute-audio','--disable-background-networking']});
  t.after(()=>browser.close());
  const page=await browser.newPage({viewport:{width:1050,height:740}});
  const errors=[];
  page.on('pageerror',e=>errors.push(e.message));
  t.after(()=>assert.deepEqual(errors,[]));
  page.setDefaultTimeout(4200);
  await page.route('https://reader.test/**',r=>r.fulfill({contentType:'text/html',body:
    '<!doctype html><style>*{box-sizing:border-box}body{margin:0;--card-bg:white;--primary-text:#111;--accent:blue;--reader-paper-bg:white}main{height:650px;display:flex}</style><main></main><input id="field"><button class="gs-surface">Graph</button>'}));
  await page.goto('https://reader.test/');
  for(const file of ['ReaderPane.css','EpubPagination.css','ReaderImmersiveLocator.css','ReaderPenBox.css'])await page.addStyleTag({content:readFileSync(join(reader,file),'utf8')});
  if(params.study)for(const file of ['StudyWorkspace.css','StudyPopup.css','StudyComparison.css'])
    await page.addStyleTag({content:readFileSync(join(reader,'../study',file),'utf8')});
  if(params.tabs&&!params.study)await page.addStyleTag({content:readFileSync(join(reader,'DocumentWorkspace.css'),'utf8')});
  await page.addScriptTag({content:harness});
  await page.evaluate(props=>mount(props),params);
  return page;
}
const pageAt=(page,n)=>page.waitForFunction(n=>document.querySelector('.ar-reader')?.dataset.committedPageIndex===String(n),n);
const port='.ar-reader-scroll',slider='.ar-page-track input';

async function openDisplay(page){
  await page.locator('.ar-reader-header .ar-menu-trigger:has(svg.lucide-book-open)').click();
}
async function changeLayout(page,mode){
  await page.evaluate(next=>window.setLayout(next),mode);
}
test('PDF viewport, toolbar mode changes, paired edges and focus exclusions',options,async t=>{
  const page=await mount(t);
  await pageAt(page,0);
  await page.locator(port+':focus').waitFor();
  await page.mouse.move(350,300);
  await page.waitForFunction(()=>document.querySelector('.ar-reader-page>img')?.naturalWidth>0);
  await page.mouse.wheel(85,0);
  await pageAt(page,1);
  await page.waitForTimeout(130);
  await page.mouse.wheel(0,100);
  await pageAt(page,2);
  await page.locator('[data-control-id="reader.rail.nextPage"]').click();
  await pageAt(page,3);
  await page.locator('[data-control-id="reader.edge.prevPage"]').click();
  await pageAt(page,2);
  await page.locator(port).focus();
  await page.keyboard.press('Space');
  await pageAt(page,3);
  await page.keyboard.press('Shift+Space');
  await pageAt(page,2);
  await changeLayout(page,'spread');
  await page.waitForSelector('.ar-mode-spread');
  assert.ok(await page.locator(port).evaluate(e=>e===document.activeElement));
  for(const [key,n] of [['ArrowRight',4],['ArrowLeft',2],['PageDown',4],['PageUp',2],['Space',4],['Shift+Space',2]]){
    await page.keyboard.press(key);
    await pageAt(page,n);
  }
  await openDisplay(page);
  assert.equal(await page.locator('.ar-reader-settings select').count(),0,'reader actions menu must not duplicate page layout selector');
  await page.locator('.ar-reader-settings button').first().press('Escape');
  assert.ok(await page.locator(port).evaluate(e=>e===document.activeElement));
  await openDisplay(page);
  await page.locator('#field').click();
  assert.ok(await page.locator('#field').evaluate(e=>e===document.activeElement));
  const eligible=await page.evaluate(()=>['body','.ar-reader-header button','#field','.gs-surface'].map(selector=>restore(document.querySelector(selector))));
  assert.deepEqual(eligible,[true,true,false,false]);
  await page.locator('#field').press('ArrowRight');
  await page.locator('.gs-surface').press('PageDown');
  await pageAt(page,2);
  await page.evaluate(()=>{const modal=document.createElement('dialog');document.body.append(modal);modal.showModal()});
  assert.equal(await page.evaluate(()=>restore(document.body)),false);
});

async function drag(page,locator,vertical=false){
  const {x,y,width,height}=await locator.boundingBox();
  const move=f=>page.mouse.move(x+width*(vertical ? .5 : f),y+height*(vertical ? f : .5));
  await move(0);
  await page.mouse.down();
  await move(.58);
  await move(1.1);
  await page.mouse.up();
}

test('native rail previews without seeking until release, track click, odd and even endpoints',options,async t=>{
  const page=await mount(t);
  for(const count of [7,30]){
    if(count===30)await page.evaluate(()=>mount({count:30}));
    await pageAt(page,0);
    await page.locator(port).focus();
    const rail=page.locator(slider);
    const {x,y,width,height}=await rail.boundingBox();
    await page.mouse.move(x+4,y+height/2);
    await page.mouse.down();
    await page.mouse.move(x+width*.65,y+height/2,{steps:6});
    await page.locator('.ar-rail-preview').waitFor();
    await pageAt(page,0);
    await page.mouse.move(x+width+35,y+height/2);
    await page.mouse.up();
    await pageAt(page,count-1);
    await page.mouse.click(x+width/2,y+height/2);
    await pageAt(page,Math.round((count-1)/2));
    await page.mouse.click(x+2,y+height/2);
    await pageAt(page,0);
  }
});

test('window cancellation and focus loss release the scrub without retaining stale drag state',options,async t=>{
  const page=await mount(t);
  await pageAt(page,0);
  const rail=page.locator(slider);
  for(const [type,value] of [['pointercancel',2],['blur',4]]){
    await rail.evaluate((element,{type,value})=>{
      element.dispatchEvent(new PointerEvent('pointerdown',{bubbles:true,pointerId:57}));
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set.call(element,String(value));
      element.dispatchEvent(new Event('input',{bubbles:true}));
      window.dispatchEvent(type==='blur'?new Event(type):new PointerEvent(type,{pointerId:57}));
    },{type,value});
    await pageAt(page,value);
    await rail.press('ArrowRight');
    await pageAt(page,value+1);
  }
});

for(const [layout,step] of [['singlePage',1],['twoPage',2]]){
  test('Study Split More transfers focus to the immersive PDF for arrows, Space and Cmd+F in '+layout,options,async t=>{
    const page=await mount(t,{study:true,layout});
    await pageAt(page,0);
    const more=page.locator('.study-toolbar').getByRole('button',{name:/^(更多|More)$/});
    await more.click();
    await page.locator('.study-popup button').filter({hasText:/沉浸阅读|Immersive reading/}).click();
    await page.locator('.study-exit-immersive-btn').waitFor();
    await page.waitForFunction(()=>document.activeElement?.matches('.ar-reader-scroll'));
    await page.keyboard.press('ArrowRight');
    await pageAt(page,step);
    await page.keyboard.press('Space');
    await pageAt(page,2*step);
    await page.keyboard.press('Meta+f');
    await page.locator('.ar-find-bar input:focus').waitFor();
    await page.keyboard.press('Escape');
    await page.waitForFunction(()=>document.activeElement?.matches('.ar-reader-scroll'));
  });
}

test('continuous PDF Space and Shift+Space move a viewport while a hand drag cancels the tap',options,async t=>{
  const page=await mount(t,{layout:'continuous',count:30});
  const viewport=page.locator(port);
  await page.waitForSelector('.ar-mode-continuous .ar-reader-page>img');
  await viewport.focus();
  const top=()=>viewport.evaluate(el=>el.scrollTop);
  const stride=await viewport.evaluate(el=>Math.round(el.clientHeight*.88));
  await page.keyboard.press('Space');
  assert.equal(await top(),stride);
  await page.keyboard.press('Shift+Space');
  assert.equal(await top(),0);
  await page.keyboard.down('Space');
  await page.waitForSelector('.ar-reader-scroll[data-space-pan]');
  const paper=await page.locator('.ar-reader-page').first().boundingBox();
  const x=paper.x+paper.width/2,y=paper.y+paper.height*.7;
  await page.mouse.move(x,y);
  await page.mouse.down();
  await page.mouse.move(x,y-80,{steps:5});
  await page.mouse.up();
  const dragged=await top();
  assert.ok(Math.abs(dragged-80)<2,String(dragged));
  await page.keyboard.up('Space');
  await page.waitForSelector('.ar-reader-scroll:not([data-space-pan])');
  assert.equal(await top(),dragged);
});

test('immersive vertical locator reaches the last page outside the track',options,async t=>{
  const page=await mount(t,{count:30,immersive:true});
  await drag(page,page.locator('.reader-immersive-locator input'),true);
  await pageAt(page,29);
});

test('pen brush sliders retain fast final drafts across delayed preference writes',options,async t=>{
  const page=await mount(t,{pen:true});
  await page.locator('[data-pen-action="brush"]').click();
  const sliders=page.locator('.ar-pen-panel input[type="range"]');
  assert.equal(await sliders.count(),3);
  for(const input of await sliders.all()){
    await drag(page,input);
    assert.equal(await input.inputValue(),await input.getAttribute('max'));
  }
  await page.waitForFunction(()=>writes.some(([k,v])=>k==='reader.stroke-opacity'&&v==='1'));
});

test('Markdown viewport turns and progress update after async text mount',options,async t=>{
  const page=await mount(t,{format:'markdown',count:1});
  await page.waitForFunction(()=>!document.querySelector('.ar-page-track input')?.disabled);
  await page.locator('[data-control-id="reader.rail.nextPage"]').click();
  await page.waitForFunction(()=>document.querySelector('.ar-reader-scroll').scrollTop>100);
  await page.waitForFunction(()=>document.querySelector('.ar-page-track input').valueAsNumber>0);
  await page.locator('[data-control-id="reader.rail.prevPage"]').click();
  await page.waitForFunction(()=>document.querySelector('.ar-reader-scroll').scrollTop===0);
  await page.mouse.move(310,310);
  await page.mouse.wheel(0,100);
  await page.waitForFunction(()=>document.querySelector('.ar-reader-scroll').scrollTop>100);
  await page.locator(port).press('PageUp');
  await page.waitForFunction(()=>document.querySelector('.ar-reader-scroll').scrollTop===0);
});

test('PDF overflow pans natively, absorbs the tail and requires a new swipe at the boundary',options,async t=>{
  const page=await mount(t);
  await pageAt(page,0);
  await page.addStyleTag({content:'.ar-reader-scroll .ar-page-stack{width:150%!important}'});
  await page.mouse.move(380,320);
  await page.mouse.wheel(1200,0);
  await page.waitForFunction(()=>{const p=document.querySelector('.ar-reader-scroll');return p.scrollLeft>0 && p.scrollLeft>=p.scrollWidth-p.clientWidth-1;});
  await page.mouse.wheel(98,0);
  await page.waitForTimeout(270);
  await page.mouse.wheel(7,0);
  await page.waitForTimeout(80);
  await pageAt(page,0);
  await page.waitForTimeout(280);
  await page.mouse.wheel(100,0);
  await pageAt(page,1);
});

test('range ownership gate detects direct, named and ref capture but permits independent button capture',()=>{
  const fixture=`
    function Board(){
      const slider=useRef(null);
      function fail(e){e.currentTarget.setPointerCapture(e.pointerId)}
      const good=e=>e.currentTarget.setPointerCapture(e.pointerId);
      function activate(){slider.current?.setPointerCapture(1)}
      return <><button onPointerDown={good}/><input type="range" ref={slider} onPointerDown={fail}/>
        <input type={"range"} onPointerDown={e=>e.currentTarget.setPointerCapture(e.pointerId)}/></>;
    }
  `;
  const root=join(reader,'../../..'), dir=mkdtempSync(join(tmpdir(),'reader-gate-'));
  try {
    for(const sub of ['src','scripts','tests','Docs'])mkdirSync(join(dir,sub));
    symlinkSync(join(root,'node_modules'),join(dir,'node_modules'),'junction');
    for(const name of ['scripts/check-engineering-hygiene.mjs','Docs/DEV_MISTAKES.tsv'])
      copyFileSync(join(root,name),join(dir,name));
    writeFileSync(join(dir,'tests/index.js'),'');
    writeFileSync(join(dir,'src/Board.tsx'),fixture);
    const result=spawnSync(process.execPath,['scripts/check-engineering-hygiene.mjs'],{cwd:dir,encoding:'utf8',windowsHide:true});
    assert.equal(result.status,1,result.stderr);
    const errors=result.stderr.split(/\r?\n/).filter(line=>line.includes('Board.tsx'));
    assert.equal(errors.length,3,result.stderr);
    assert.ok(errors.every(line=>line.includes('WKWebView')));
  } finally { rmSync(dir,{recursive:true,force:true}); }
});

test('EPUB turns within one chapter and restores the passage across reading layouts',options,async t=>{
  const page=await mount(t,{format:'epub',count:1});
  const progress=page.locator(slider);
  await page.waitForFunction(()=>document.querySelector('.ar-reader-article')?.offsetHeight>1500);
  await page.locator('[data-control-id="reader.edge.nextPage"]').click();
  await page.waitForFunction(()=>document.querySelector('.ar-reader-scroll').scrollTop>250);
  await page.locator('[data-control-id="reader.rail.nextPage"]').click();
  await page.waitForFunction(()=>document.querySelector('.ar-reader-scroll').scrollTop>800);
  await changeLayout(page,'spread');
  await page.waitForFunction(()=>document.querySelector('.ar-reader-scroll').scrollLeft>0);
  await page.waitForFunction(()=>document.querySelector('.ar-page-track input').valueAsNumber>0);
  const before=Number(await progress.inputValue());
  await page.mouse.move(320,350);
  await page.mouse.wheel(90,0);
  await page.waitForFunction(before=>document.querySelector('.ar-page-track input').valueAsNumber>before,before);
  await changeLayout(page,'single');
  await page.waitForFunction(()=>{const host=document.querySelector('.ar-reader-scroll');return host.scrollLeft===0&&host.scrollTop>800});
});

test('Markdown Study Split follows Chapter 6 through outline dismissal and live divider resizes',options,async t=>{
  const page=await mount(t,{format:'markdown',count:1,chapters:12});
  await page.addStyleTag({content:'main{width:511px}.ar-reader-body>.ar-reader-nav{width:254px}'});
  const nav=page.locator('.ar-reader-header button[aria-expanded]').first();
  const target=page.locator('.ar-toc-target').filter({hasText:'Chapter 6'});
  const heading=page.locator('.ar-reader-article h2').nth(5);
  const width=()=>page.locator(port).evaluate(el=>el.clientWidth);
  const top=()=>heading.evaluate(el=>el.getBoundingClientRect().top-el.closest('.ar-reader-scroll').getBoundingClientRect().top);
  const settle=()=>page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(()=>requestAnimationFrame(()=>resolve())))));
  await heading.waitFor();
  await nav.click();
  await target.waitFor();
  await settle();
  assert.equal(await width(),257);
  await target.click();
  await settle();
  const y=await top();
  assert.ok(Math.abs(y)<3,String(y));
  const chapterPage=()=>target.locator('small').evaluate(el=>Number(el.innerText));
  const counter=page.locator('.ar-page-counter');
  const narrow=await chapterPage();
  assert.ok(narrow>1);
  assert.equal(parseInt(await counter.textContent()),narrow);
  assert.equal(await target.getAttribute('aria-current'),'location');
  await nav.click();
  await settle();
  assert.equal(await width(),511);
  assert.ok(Math.abs(await top()-y)<3,String(await top()));
  await counter.click();
  const chapter=page.locator('.ar-jump-chapters [aria-current=page]');
  assert.match(await chapter.innerText(),/Chapter 6/);
  const wide=Number(await chapter.locator('small').innerText());
  assert.ok(wide>1 && wide<narrow,JSON.stringify({narrow,wide}));
  assert.equal(parseInt(await counter.textContent()),wide);
  const entry=page.locator('.ar-jump-entry input');
  assert.equal(await entry.inputValue(),String(wide));
  await entry.fill('2');
  await entry.press('Enter');
  await page.waitForFunction(()=>parseInt(document.querySelector('.ar-page-counter').textContent)===2);
  await counter.click();
  await page.locator('.ar-jump-chapters button').filter({hasText:'Chapter 6'}).click();
  await settle();
  await nav.click();
  for(const w of [511,580,647,731,830]){
    await page.locator('main').evaluate((host,n)=>host.style.width=n+'px',w);
    await settle();
    assert.ok(Math.abs(await top()-y)<3,JSON.stringify({w,top:await top(),y}));
    assert.equal(await target.getAttribute('aria-current'),'location');
    assert.equal(await chapterPage(),parseInt(await counter.textContent()));
  }
  await page.locator('.ar-reader-article h2').nth(7).evaluate(el=>el.scrollIntoView());
  await page.locator('.ar-toc-target[aria-current=location]').filter({hasText:'Chapter 8'}).waitFor();
});

test('appearance panel is the single layout entry and restores focus to the viewport',options,async t=>{
  const page=await mount(t,{toolbar:true,layout:'continuous',count:30});
  const toggle=page.locator('[data-doc-popover-toggle]'),viewport=page.locator(port);
  await page.waitForSelector('.ar-mode-continuous .ar-reader-page>img');
  assert.equal(await page.locator('.doc-reading-mode').count(),0,'toolbar must not duplicate reading mode dropdown');
  await toggle.click();
  await page.locator('dialog[open]').waitFor();
  await page.getByRole('button',{name:/翻页阅读|Paged/}).click();
  await page.waitForSelector('.ar-mode-single');
  await page.keyboard.press('Escape');
  await page.locator('dialog[open]').waitFor({state:'detached'});
  await page.locator(port+':focus').waitFor();
});

for(const study of [false,true]){
  test('document tabs transfer pointer activation to the viewport in '+(study?'Study Split':'Standalone'),options,async t=>{
    const page=await mount(t,{tabs:true,study});
    const tabs=page.locator(study?'.study-doc-tabs':'.doc-ws-tabs').getByRole('tab');
    await pageAt(page,0);
    await page.locator(port+':focus').waitFor();
    await tabs.nth(1).click();
    await page.locator('.ar-reader[data-reader-format="markdown"] '+port+':focus').waitFor();
    await tabs.first().click();
    await pageAt(page,0);
    await page.locator('.ar-reader[data-reader-format="pdf"] '+port+':focus').waitFor();
    await tabs.first().click();
    assert.ok(await page.locator(port).evaluate(el=>el===document.activeElement),'active tab keeps paging focus');
    for(const [key,n] of [['Space',1],['Shift+Space',0],['PageDown',1]]){
      await page.keyboard.press(key);
      await pageAt(page,n);
    }
    if(study)return;
    await tabs.first().focus();
    assert.equal(await tabs.first().evaluate(el=>restore(el)),false);
    for(const [key,i] of [['ArrowRight',1],['ArrowLeft',0]]){
      await page.keyboard.press(key);
      await tabs.nth(i).and(page.locator('[aria-selected=true]:focus')).waitFor();
    }
  });
}

test('Facing Pages in appearance panel and jump/appearance exclude each other',options,async t=>{
  const page=await mount(t,{toolbar:true});
  await pageAt(page,0);
  const toggle=page.locator('[data-doc-popover-toggle]'),counter=page.locator('.ar-page-counter');
  await toggle.click();
  await page.locator('dialog[open]').waitFor();
  await page.getByRole('switch',{name:/双页模式|Two-page spread/}).click();
  await page.waitForFunction(()=>writes.some(([key,value])=>key==='reader.display-mode'&&value==='twoPage'));
  await page.keyboard.press('Escape');
  await page.locator('dialog[open]').waitFor({state:'detached'});
  await counter.click();
  await page.locator('.ar-jump').waitFor();
  await toggle.click();
  await page.locator('dialog[open]').waitFor();
  assert.equal(await page.locator('.ar-jump').count(),0);
  await counter.evaluate(el=>el.click());
  await page.locator('.ar-jump').waitFor();
  await page.locator('dialog[open]').waitFor({state:'detached'});
});
