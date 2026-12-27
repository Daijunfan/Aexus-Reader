import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { createRequire } from 'node:module';
import test from 'node:test';
import { buildSync } from 'esbuild';
import { chromium } from 'playwright-core';

const reader=join(import.meta.dirname,'../src/components/reader');
const bundle=(contents,options={})=>buildSync({
  bundle:true,write:false,jsx:'automatic',loader:{'.css':'empty'},external:['node:worker_threads'],
  define:{'process.env.NODE_ENV':'"production"'},stdin:{resolveDir:reader,loader:'tsx',contents},...options,
}).outputFiles[0].text;
const module={exports:{}};
new Function('require','module',bundle('export {readerStackWidth} from "./readerDisplay";',
  {platform:'node',packages:'external',format:'cjs'}))(createRequire(import.meta.url),module);
const {readerStackWidth}=module.exports;

test('reading widths respect narrow split panes, fit text columns and shrink EPUB below 80%',()=>{
  for(const width of [360,480,1100])for(const zoom of [.25,.5,.75,1,1.5,2.5]){
    for(const mode of ['single','continuous','spread']){
      const stack=format=>readerStackWidth({format},width,mode,false,0,zoom);
      assert.equal(stack('markdown'),'100%');
      assert.equal(stack('image'),width*zoom);
      assert.equal(stack('epub'),mode==='spread'?'100%':width===360?360:
        Math.min(width===480?460:1064,Math.max(240,820*zoom)));
    }
  }
  assert.equal(readerStackWidth({format:'epub'},0,'single',false,0,.5),'100%');
});

const executablePath=process.env.CHROME_PATH || (process.platform==='darwin'
  ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' : chromium.executablePath());
const options={skip:!existsSync(executablePath)&&'Set CHROME_PATH to run headless DOM tests'};
const harness=bundle(`
  import {useRef} from 'react';
  import {createRoot} from 'react-dom/client';
  import {flushSync} from 'react-dom';
  import {DocumentReaderPane} from './DocumentReaderPane';
  import {ReadingAppearancePanel} from '../common/ReadingAppearancePanel';
  import {dispatchLiveCommand} from '../../store/liveCommands';
  import {deliverRouteAction} from '../../store/workspaceNavigation';
  import {desktopCommand} from '../../store/desktopCommands';
  import {ReaderFindBar} from './ReaderFindBar';
  import {ReaderArticle} from './ReaderArticle';
  import {ReaderSheet,useContinuousSheets} from './ReaderSheet';
  import {PdfPageTransition} from './PdfPageTransition';
  import {readerStackWidth,useTextPageWheel,moveTextViewport} from './readerDisplay';
  import {useReaderZoom} from './readerZoom';
  import {useReaderSelection} from './readerSelection';
  import {epubViewport} from './epubPagination';
  import {api} from '../../api/tauri';
  import {useAexusStore} from '../../store/useAexusStore';
  const root=createRoot(document.querySelector('main'));
  const empty=[],scope={},folds=new Set(),notes=new Map();
  const image=document.createElement('canvas');
  image.width=120;image.height=60;
  image.getContext('2d').fillRect(0,0,120,60);
  window.url=image.toDataURL();
  window.writes=[];
  api.setSetting=async(key,value)=>{writes.push([key,value]);return value};
  window.init=({format,mode,width,chapters,reference=false,workspace=false,study=false})=>{
    const plainText=format==='txt';
    const doc={format:plainText?'markdown':format,id:'doc',filePath:'book.'+format,fileSize:42,pageCount:chapters.length};
    const route=study?{kind:'study',studySetId:'study'}:{kind:'document',documentId:'doc'};
    useAexusStore.setState({ready:true,route,platform:study?'macos':'windows',documents:[doc]});
    const content=chapters.map(ch=>ch.replaceAll('IMAGE',url));
    if(workspace){
      Object.assign(doc,{title:'Reading',currentPage:0,updatedAt:1,bookmarks:[]});
      api.getEpubContent=async()=>({chapters:content.map((html,index)=>({index,html,href:index+'.xhtml',plainText:'Reading',title:'Reading'}))});
      api.listExcerpts=api.listAnnotations=api.listExtendedNotes=async()=>[];
      api.getEffectiveToc=async()=>content.map((_,pageIndex)=>({id:'chapter-'+pageIndex,pageIndex,children:[],
        title:pageIndex===2?'3. Pressure and depth':'Chapter '+(pageIndex+1)}));
      window.live=(command,args)=>dispatchLiveCommand({id:crypto.randomUUID(),command:'reader.'+command,args,documentID:doc.id});
      api.patchDocumentProgress=async()=>doc;
      api.createExcerpt=async input=>{
        window.saved=input;
        return {excerpt:{...input,id:'live',studySetID:'',documentID:doc.id},linkedTopicId:null};
      };
      window.menu=desktopCommand;
      window.renderPanel=open=>flushSync(()=>root.render(<div style={{width,height:600}}>
        <DocumentReaderPane document={doc} toolMode="selectText" activeColorIndex={1} studySetId=""/>
        {open&&<ReadingAppearancePanel onClose={()=>renderPanel(false)}/>}
      </div>));
      renderPanel(false);
      deliverRouteAction(useAexusStore.getState().route);
      return;
    }
    const state={mode,excerpts:empty,annotations:empty,tool:'selectText',width};
    function Reader({mode,width,tool,draft,annotations,excerpts,find,justified}){
      const spread=mode==='spread',continuous=mode==='continuous'&&format==='epub';
      const port=useRef(null),selectionOwner=useReaderSelection(doc.id);
      const {zoom,setZoom}=useReaderZoom({document:doc,studySetID:study?'study':'',scopeKey:doc.id,primary:!reference,port,page:0,paperWidth:0,allowWheel:()=>true});
      useTextPageWheel(port,spread,forward=>moveTextViewport(port.current,forward?1:-1));
      window.scale=setZoom;
      const layoutSig=[mode,width,zoom,justified].join('|');
      const sheets=useContinuousSheets(port,continuous?content.length:0,()=>{},doc,'none',folds,notes,false);
      const render=i=><ReaderSheet key={i} index={i} doc={doc} study="" activePage={true} selectionOwner={selectionOwner}
        excerpts={excerpts} annotations={annotations} notes={empty} tool={tool} color={1} penWidth={2} rowsGeneration={0}
        onDraft={value=>{show({draft:value});return true}} onInk={mark=>show({annotations:[mark]})}
        onError={error=>{throw error}} layoutSig={layoutSig} zoom={zoom} epubSpread={spread} continuous={continuous}
        pageMargin="none" draft={draft} imageUrl={format==='image'?url:undefined}>
        {format!=='image'&&<ReaderArticle source={content[i]} index={i} markdown={doc.format==='markdown'} plainText={plainText}
          zoom={zoom} justified={justified} fontSize={16*zoom} lineHeight={1.5} onNavigate={()=>{}}/>}
      </ReaderSheet>;
      return <div className="ar-reader" data-reader-format={doc.format} data-zoom={zoom} style={{width,height:600}}>
        <div className="ar-reader-body"><div className="ar-reader-scroll" ref={port}>
          <PdfPageTransition enabled={false} mode={mode} scope={scope} pages={[0]} layoutKey={mode} target={layoutSig}
            epubLayout={format==='epub'?layoutSig:undefined} reflowLayout={doc.format==='markdown'?layoutSig:undefined}
            className={'ar-page-stack ar-mode-'+mode+(spread?' ar-epub-spread':'')}
            style={{width:readerStackWidth(doc,width,mode,false,0,zoom)}}>
            {continuous?sheets(0,render):render(0)}
          </PdfPageTransition>
        </div></div>
        {find&&<ReaderFindBar doc={doc} source={content[0]} port={port} generation={0} onLocate={()=>{}} onClose={()=>{}}/>}
      </div>;
    }
    window.show=patch=>{Object.assign(state,patch);flushSync(()=>root.render(<Reader {...state}/>))};
    window.state=state;show({});
    window.port=document.querySelector('.ar-reader-scroll');
    window.article=document.querySelector('article');
    window.spreadView=()=>epubViewport(port);
    window.tick=(x,y,delta=-30)=>port.dispatchEvent(new WheelEvent('wheel',{ctrlKey:true,deltaY:delta,clientX:x,clientY:y,cancelable:true,bubbles:true}));
  };
`);

const frames=page=>page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(()=>done()))));
async function mount(t,{format='epub',mode='single',width=1100,chapters,reference,workspace,study}){
  const browser=await chromium.launch({executablePath,headless:true,args:['--mute-audio','--disable-background-networking']});
  t.after(()=>browser.close());
  const page=await browser.newPage({viewport:{width:1200,height:800},reducedMotion:'reduce'});
  page.setDefaultTimeout(4000);
  const errors=[];
  page.on('pageerror',error=>errors.push(error.stack));
  t.after(()=>assert.deepEqual(errors,[]));
  await page.route('https://reader.test/**',route=>route.fulfill({contentType:'text/html',body:
    '<!doctype html><style>*{box-sizing:border-box}body{margin:0;--reader-paper-bg:white;--reader-paper-ink:#222;--accent:#2466db}</style><main></main><input><div class="study-map"><button class="outline">Outline</button></div><button class="gs-surface">Map</button><button class="study-toolbar" data-doc-popover-toggle>Tools</button>'}));
  await page.goto('https://reader.test/');
  await page.addStyleTag({content:readFileSync(join(reader,'../../../node_modules/katex/dist/katex.min.css'),'utf8').replace(/@font-face\{[^}]+\}/g,'')});
  for(const file of ['ReaderPane.css','ReaderTocEditor.css','EpubPagination.css','ReaderFindBar.css','../common/readingAppearance.css'])await page.addStyleTag({content:readFileSync(join(reader,file),'utf8')});
  await page.addScriptTag({content:harness});
  await page.evaluate(args=>init(args),{format,mode,width,chapters,reference,workspace,study});
  await page.evaluate(()=>Promise.all([...document.images].map(img=>img.decode())));
  await frames(page);
  assert.deepEqual(errors,[]);
  return page;
}
const settled=async page=>{
  await page.waitForFunction(()=>!port.dataset.readerWheelZoom);
  await frames(page);
};
const passage='Reading anchors should stay with the selected line as the article reflows. ';
const chapter=Array.from({length:70},(_,i)=>'<p>Passage '+i+' '+passage.repeat(2)+'</p>').join('');
const metrics=page=>page.evaluate(()=>{
  const style=getComputedStyle(article),img=article.querySelector('img')?.getBoundingClientRect();
  return {font:parseFloat(style.fontSize),line:parseFloat(style.lineHeight),width:img?.width,height:img?.height,
    zoom:Number(document.querySelector('[data-zoom]').dataset.zoom),overflow:port.scrollWidth-port.clientWidth};
});
for(const [format,mode] of [['epub','continuous'],['epub','single'],['epub','spread'],['markdown','continuous'],['txt','single']]){
  test(format+' '+mode+' scales type, leading and images via pinch and primary shortcuts',options,async t=>{
    const source=format==='epub'?'<img src="IMAGE">'+chapter:format==='txt'?passage.repeat(80):'![](IMAGE)\n\n'+passage.repeat(80);
    const page=await mount(t,{format,mode,width:480,chapters:[source]});
    const start=await metrics(page);
    assert.equal(start.font,16);
    const check=async()=>{
      const m=await metrics(page);
      assert.ok(Math.abs(m.font/m.zoom-16)<.01);
      assert.ok(Math.abs(m.line/start.line-m.zoom)<.01);
      if(format!=='txt'){
        assert.ok(Math.abs(m.width-120*m.zoom)<1,JSON.stringify(m));
        assert.ok(Math.abs(m.height-60*m.zoom)<1);
      }
      if(mode!=='spread')assert.equal(m.overflow,0);
      return m.zoom;
    };
    await page.evaluate(()=>tick(96,90));
    await settled(page);
    assert.ok(await check()>1);
    await page.locator('.study-toolbar').focus();
    for(const [key,zoom] of [['0',1],['=',1.2],['-',1],['=',1.2],['9',1],['=',1.2],['Shift+0',1]]){
      await page.keyboard.press('Control+'+key);await settled(page);
      assert.equal(await check(),zoom);
    }
    for(const selector of ['input','.gs-surface']){
      await page.locator(selector).focus();
      await page.keyboard.press('Control+=');
      assert.equal(await check(),1);
    }
  });
}

const setScale=async(page,value)=>{
  await page.evaluate(value=>scale(value),value);
  await page.waitForFunction(value=>Number(document.querySelector('[data-zoom]').dataset.zoom)===value,value);
  await frames(page);
};
for(const [format,mode] of [['epub','continuous'],['epub','single'],['markdown','continuous'],['txt','single']]){
  test(format+' '+mode+' keeps the reading line stable through rapid pinch and layout commits',options,async t=>{
    const source=format==='epub'?'<img src="IMAGE">'+chapter:passage.repeat(200);
    const page=await mount(t,{format,mode,chapters:mode==='continuous'&&format==='epub'?[source,chapter]:[source]});
    await page.evaluate(()=>{port.scrollTop=port.scrollHeight*.25});
    await frames(page);
    const tickCount=await page.evaluate(async()=>{
      const caret=document.caretPositionFromPoint(410,175);
      const range=new Range();
      range.setStart(caret.offsetNode,caret.offset);range.setEnd(caret.offsetNode,caret.offset+1);
      window.lineDelta=()=>Math.abs(range.getBoundingClientRect().top-topBefore);
      const topBefore=range.getBoundingClientRect().top;
      const img=article.querySelector('img'),url=img?.src;
      window.lostImage=false;
      if(img)new MutationObserver(records=>{if(!img.isConnected||img.src!==url||records.length)lostImage=true})
        .observe(img,{attributes:true,attributeFilter:['src']});
      let count=0;
      for(let i=0;i<12;i++){
        if(!tick(410,175,-6))count++;
        await new Promise(requestAnimationFrame);
      }
      return count;
    });
    assert.equal(tickCount,12);
    await settled(page);
    const delta=await page.evaluate(()=>lineDelta());
    assert.ok(delta<=4,'pinch drift '+delta);
    assert.deepEqual(await page.evaluate(()=>[writes.length,lostImage,article.isConnected]),[1,false,true]);
    await page.evaluate(()=>{
      const range=document.createRange();
      const x=article.getBoundingClientRect().left+parseFloat(getComputedStyle(article).paddingLeft)+2;
      let node=null;
      for(const y of [8,20,32,44]){
        const hit=document.caretPositionFromPoint(x,y);
        if(!hit||!(hit.offsetNode instanceof Text)||hit.offset>=hit.offsetNode.length)continue;
        range.setStart(hit.offsetNode,hit.offset);range.setEnd(hit.offsetNode,hit.offset+1);
        const r=range.getBoundingClientRect();
        if(r.width>0&&r.bottom>0){node=hit;break;}
      }
      if(!node){
        node=document.caretPositionFromPoint(x,8);
        range.setStart(node.offsetNode,node.offset);range.setEnd(node.offsetNode,node.offset+1);
      }
      const top=range.getBoundingClientRect().top;
      window.drift=()=>Math.abs(range.getBoundingClientRect().top-top);
    });
    await setScale(page,1.6);
    const diff=await page.evaluate(()=>drift());
    assert.ok(diff<=4,'committed anchor drift '+diff);
    t.diagnostic('pinch / commit drift '+delta+' / '+diff+' px');
    if(format==='epub'&&mode==='continuous'){
      await page.evaluate(()=>{
        window.endLine=new Range();
        endLine.setStart(article.lastElementChild.firstChild,0);
        endLine.setEnd(article.lastElementChild.firstChild,1);
        port.scrollTop+=endLine.getBoundingClientRect().top-4;
      });
      await frames(page);
      const old=await page.evaluate(()=>{
        const rect=document.querySelector('[data-reader-sheet="1"]').getBoundingClientRect();
        return [rect.top,endLine.getBoundingClientRect().top];
      });
      assert.ok(old[0]>0&&old[0]<300);
      await setScale(page,1.3);
      const after=await page.evaluate(()=>endLine.getBoundingClientRect().top);
      t.diagnostic('chapter boundary drift '+Math.abs(after-old[1])+' px');
      assert.ok(Math.abs(after-old[1])<=4);
    }
  });
}

const markSpreadStart=page=>page.evaluate(()=>{
  port.scrollLeft=spreadView().stride*3;
  const walk=document.createTreeWalker(article,NodeFilter.SHOW_TEXT);
  const range=new Range();
  while(walk.nextNode()){
    const node=walk.currentNode;
    range.selectNodeContents(node);
    if(![...range.getClientRects()].some(r=>r.left>=0&&r.left<port.clientWidth))continue;
    for(let i=0;i<node.length;i++){
      if(!node.data[i].trim())continue;
      range.setStart(node,i);range.setEnd(node,i+1);
      const r=range.getBoundingClientRect();
      if(r.width&&r.left>=0&&r.left<port.clientWidth){
        window.visibleGlyph=()=>range.getBoundingClientRect().left;
        return;
      }
    }
  }
  throw Error('No visible passage');
});

test('facing pages preserve a visible passage on the first and later spreads and contain wide blocks',options,async t=>{
  const blocks='<figure><img src="IMAGE"></figure><table><tr><td>'+('column</td><td>'.repeat(20))+'</td></tr></table>'+
    '<pre>'+'longcode'.repeat(60)+'</pre><p>$$x+y=z$$</p>';
  const page=await mount(t,{mode:'spread',width:480,chapters:[chapter+blocks]});
  const start=await page.evaluate(()=>spreadView());
  await setScale(page,1.5);
  assert.equal(await page.evaluate(()=>spreadView().step),0);
  const enlarged=await page.evaluate(()=>spreadView().pages);
  assert.ok(enlarged>start.pages);
  await setScale(page,1);
  await markSpreadStart(page);
  for(const scale of [1.5,.75,1]){
    await setScale(page,scale);
    const details=await page.evaluate(()=>{
      const {stride,maximum}=spreadView(),origin=article.getBoundingClientRect().left;
      const width=stride/2-parseFloat(getComputedStyle(article).columnGap);
      const blocks=[...article.querySelectorAll('table,figure,img,pre,.katex-display')];
      const spills=blocks.filter(el=>[...el.getClientRects()].some(r=>{
        const x=(r.left-origin)%(stride/2);
        return x+r.width>width+1||r.bottom>600;
      })).map(el=>el.tagName);
      const scrollable=blocks.filter(el=>getComputedStyle(el).overflow.includes('auto'));
      return {x:visibleGlyph(),count:blocks.length,spills,scrolls:scrollable.length,extra:port.scrollWidth-port.clientWidth-maximum};
    });
    assert.ok(details.x>=0&&details.x<480,JSON.stringify(details));
    assert.equal(details.count,5);
    assert.equal(details.scrolls,0);
    assert.deepEqual(details.spills,[]);
    assert.ok(Math.abs(details.extra)<=1,'phantom overflow '+details.extra);
  }
  t.diagnostic('leaves at 100% / 150%: '+start.pages+' / '+enlarged);
});

test('narrow columns preserve image aspect inside a padded blockquote at high zoom',options,async t=>{
  const page=await mount(t,{width:360,chapters:['<blockquote><img src="IMAGE"></blockquote>']});
  for(const scale of [2.5,.5,1]){
    await setScale(page,scale);
    const {width,height,overflow}=await metrics(page);
    assert.equal(overflow,0);
    assert.ok(width>0&&Math.abs(width-2*height)<.1,JSON.stringify({width,height}));
  }
});

test('image-only spreads retain their first visible figure during reflow',options,async t=>{
  const page=await mount(t,{mode:'spread',width:480,chapters:['<figure><img src="IMAGE"></figure>'.repeat(56)]});
  const i=await page.evaluate(()=>{
    port.scrollLeft=spreadView().stride;
    return [...document.images].findIndex(img=>img.getBoundingClientRect().left>0);
  });
  assert.ok(i>0);
  await setScale(page,1.5);
  const x=await page.evaluate(i=>document.images[i].getBoundingClientRect().left,i);
  assert.ok(x>=0&&x<480,'lost image '+i+' at '+x);
});

test('image zoom previews commit width, reference panes do not intercept primary keyboard commands',options,async t=>{
  const page=await mount(t,{format:'image',width:480,chapters:[''],reference:true});
  await page.keyboard.press('Control+=');
  assert.equal(await page.locator('img').evaluate(img=>img.clientWidth),480);
  await page.evaluate(()=>tick(100,100));
  await settled(page);
  assert.ok(await page.locator('img').evaluate(img=>img.clientWidth)>480);
  assert.equal(await page.evaluate(()=>writes.length),0);
});

test('EPUB ink, saved spatial excerpts, a live lasso and text highlights follow the same glyph',options,async t=>{
  const page=await mount(t,{width:480,chapters:['<p>'+passage+'</p><p>Anchor phrase</p>'+chapter]});
  const point=await page.evaluate(()=>{
    const range=new Range();
    range.setStart(article.children[1].firstChild,0);
    range.setEnd(article.children[1].firstChild,1);
    window.glyph=()=>range.getBoundingClientRect();
    return {x:glyph().left+1,y:glyph().top+1};
  });
  async function draw(tool){
    await page.evaluate(tool=>show({tool,draft:null}),tool);
    const {x,y}=point;
    await page.mouse.move(x,y);await page.mouse.down();
    if(tool==='lassoExcerpt'){
      await page.mouse.move(x+80,y,{steps:8});
      await page.mouse.move(x+80,y+22,{steps:4});
      await page.mouse.move(x,y+22,{steps:8});
    }else await page.mouse.move(x+80,y+22,{steps:6});
    await page.mouse.up();
    await page.waitForFunction(()=>state.draft||state.annotations.length&&state.tool==='shapeRect');
  }
  await draw('shapeRect');
  await draw('rectExcerpt');
  await page.evaluate(()=>{window.rectangle=state.draft});
  await draw('lassoExcerpt');
  const anchors=await page.evaluate(()=>{
    const marks=[rectangle,state.draft,state.annotations[0]];
    show({excerpts:[{...rectangle,id:'rect',colorIndex:1},{...state.draft,id:'lasso',colorIndex:2},
      {kind:'text',text:'Anchor phrase',id:'text',rects:rectangle.rects,colorIndex:3}]});
    return marks.map(m=>m.textGeometryAnchor?.points.length);
  });
  assert.ok(anchors.every(n=>n>0),JSON.stringify(anchors));
  const offsets=()=>page.evaluate(()=>['[data-excerpt-id=text]','[data-excerpt-id=rect]','[data-excerpt-id=lasso]',
    '[data-ink-id] rect','[data-draft-selection=lasso]'].map(selector=>{
      const rect=document.querySelector(selector).getBoundingClientRect();
      return [rect.left-glyph().left,rect.top-glyph().top];
    }));
  const before=await offsets();
  for(const zoom of [1.6,.75,1]){
    await setScale(page,zoom);
    const after=await offsets();
    const drift=Math.max(...after.flatMap(([x,y],i)=>[Math.abs(x-before[i][0]),Math.abs(y-before[i][1])]));
    t.diagnostic('selection drift at '+zoom+'x: '+drift+' px');
    assert.ok(drift<=4,JSON.stringify({before,after}));
  }
});

for(const format of ['markdown','txt'])test(format+' short document refreshes quotes and search hits without a resize',options,async t=>{
  const page=await mount(t,{format,width:360,chapters:['Visible phrase']});
  await page.evaluate(()=>show({find:true,excerpts:[{id:'text',text:'Visible phrase',kind:'text',rects:[{x:0,y:0,width:.1,height:.1}],colorIndex:1}]}));
  await page.locator('input[type=search]').fill('Visible phrase');
  await page.locator('.ar-find-highlights i').first().waitFor();
  const size=await page.locator('.ar-reader-page').boundingBox();
  for(const zoom of [1.6,.75,1]){
    await setScale(page,zoom);
    const diff=await page.evaluate(()=>{
      const range=new Range();
      range.selectNodeContents(article.querySelector('p')??article);
      const text=range.getBoundingClientRect();
      return Math.max(...['.ar-highlight','.ar-find-highlights i'].map(selector=>{
        const mark=document.querySelector(selector).getBoundingClientRect();
        return Math.max(Math.abs(text.top-mark.top),Math.abs(text.left-mark.left),Math.abs(text.width-mark.width));
      }));
    });
    assert.ok(diff<4,'quote drift '+diff);
    assert.deepEqual(await page.locator('.ar-reader-page').boundingBox(),size);
  }
});

test('macOS study split routes animated zoom from the outline to the reader, leaving graph keys alone',options,async t=>{
  const page=await mount(t,{study:true,width:360,chapters:[chapter]});
  await page.emulateMedia({reducedMotion:'no-preference'});
  await page.locator('.outline').focus();
  await page.keyboard.press('Meta+=');
  await settled(page);
  assert.equal((await metrics(page)).font,19.2);
  await page.locator('.gs-surface').focus();
  await page.keyboard.press('Meta+0');
  await settled(page);
  assert.equal((await metrics(page)).font,19.2);
  await page.locator('.study-toolbar').focus();
  await page.keyboard.press('Meta+0');
  await settled(page);
  assert.equal((await metrics(page)).font,16);
  assert.deepEqual(await page.evaluate(()=>writes),[['reader.zoom','1.2'],['reader.zoom','1']]);
});

test('reader menu and visible appearance controls use physical scale and respect graph focus',options,async t=>{
  const page=await mount(t,{chapters:[chapter],workspace:true,width:480});
  await page.locator('article').first().waitFor();
  const font=points=>page.waitForFunction(points=>Math.abs(parseFloat(getComputedStyle(document.querySelector('article')).fontSize)-points)<.01,points);
  await font(16);
  await page.locator('.gs-surface').focus();
  await page.evaluate(()=>menu('view.zoom_in'));
  await frames(page);
  assert.equal(await page.evaluate(()=>writes.length),0);
  await page.locator('.study-toolbar').focus();
  for(const [id,points] of [['in',19.2],['out',16],['in',19.2],['reset',16]]){
    await page.evaluate(id=>menu('view.zoom_'+id),id);
    await font(points);await frames(page);
  }
  await page.evaluate(()=>renderPanel(true));
  const controls=page.locator('.ax-read-zoom button');
  await controls.first().waitFor({state:'visible'});
  assert.equal(await page.locator('#ax-reading-more').count(),0);
  await controls.last().click();
  await font(18.4);
  await controls.nth(1).click();
  await font(16);
  await controls.first().click();
  await font(13.6);
});

const stations=Array.from({length:30},(_,i)=>'<h3>Station '+(i+1)+'</h3><p>  '+('Pressure at depth.   '+passage+'    ').repeat(6)+'</p>').join('');

test('successive spread zooms retain the first visible glyph across collapsed whitespace',options,async t=>{
  const page=await mount(t,{width:662,chapters:[stations],mode:'spread'});
  await markSpreadStart(page);
  const steps=[];
  const start=await page.evaluate(()=>port.scrollLeft);
  for(const zoom of [1,1.15,1.30,1.45,1.6,1.8]){
    await setScale(page,zoom);
    const {x,step}=await page.evaluate(()=>({x:visibleGlyph()-port.getBoundingClientRect().left,step:spreadView().step}));
    assert.ok(x>=0&&x<662,zoom+'x glyph left '+x);
    steps.push(step);
  }
  assert.equal(steps[0],3);
  assert.ok(steps.at(-1)>=4&&await page.evaluate(()=>port.scrollLeft)>start);
  assert.deepEqual(steps,[...steps].sort((a,b)=>a-b));
  t.diagnostic('same passage through spreads '+steps.join(' → '));
});

test('duplicate EPUB sentence stays at its original occurrence across a spread round trip',options,async t=>{
  const page=await mount(t,{width:662,chapters:[stations],mode:'continuous'});
  await page.evaluate(()=>{
    const first=article.querySelector('p').firstChild;
    const range=new Range();
    range.setStart(first,2);range.setEnd(first,20);
    const r=range.getClientRects()[0],box=article.parentElement.getBoundingClientRect();
    show({excerpts:[{id:'dup',kind:'text',text:'Pressure at depth.',colorIndex:2,rects:[{
      x:(r.left-box.left)/box.width,y:(r.top-box.top)/box.height,width:r.width/box.width,height:r.height/box.height}]}]});
    window.errorY=()=>{
      const line=new Range();
      line.selectNodeContents(document.querySelector('article p'));
      return Math.abs(document.querySelector('[data-excerpt-id=dup]').getBoundingClientRect().top-
        [...line.getClientRects()].find(r=>r.width>0).top);
    };
  });
  for(const mode of ['continuous','spread','continuous']){
    await page.evaluate(mode=>show({mode}),mode);
    await setScale(page,mode==='spread'?1.45:1);
    const delta=await page.evaluate(()=>errorY());
    assert.ok(delta<1,mode+' duplicate offset '+delta);
    if(mode==='spread')assert.ok((await page.locator('[data-excerpt-id=dup]').first().boundingBox()).x<330);
  }
});

test('EPUB spread confines legacy and anchored spatial excerpts to individual leaves',options,async t=>{
  const page=await mount(t,{width:820,chapters:[stations],mode:'continuous'});
  await page.evaluate(()=>show({tool:'rectExcerpt'}));
  await page.mouse.move(80,75);
  await page.mouse.down();
  await page.mouse.move(720,140,{steps:5});
  await page.mouse.up();
  await page.waitForFunction(()=>state.draft?.textGeometryAnchor);
  await page.evaluate(()=>show({width:480,mode:'spread',draft:null,excerpts:[
    {...state.draft,id:'anchored',colorIndex:1},
    {id:'legacy',kind:'rectImage',colorIndex:2,rects:[{x:.13,y:.36,width:.72,height:.12,isNormalized:true}]}
  ]}));
  for(const zoom of [1,1.45,.75]){
    await setScale(page,zoom);
    const boxes=await page.evaluate(()=>{
      const leaves=[...document.querySelectorAll('.ar-epub-leaf[data-blank=false]')];
      return ['legacy','anchored'].map(id=>{
        const index=id==='legacy'?Math.floor(.36*leaves.length):0;
        const {left,right}=leaves[index].getBoundingClientRect();
        const r=document.querySelector('[data-excerpt-id='+id+']').getBoundingClientRect();
        return {id,left,right,x:r.left,end:r.right,width:r.width};
      });
    });
    for(const b of boxes)assert.ok(b.width>0&&b.x>=b.left-.5&&b.end<=b.right+.5,JSON.stringify(b));
    t.diagnostic(zoom+'x legacy / anchored / leaf width '+boxes.map(b=>b.width).join(' / ')+' / '+(boxes[0].right-boxes[0].left));
  }
});

test('CLI text with only a normalized region draws and jumps to the same single EPUB leaf',options,async t=>{
  const page=await mount(t,{workspace:true,width:662,chapters:[stations]});
  await page.locator('article').first().waitFor();
  await page.evaluate(()=>live('mode',{value:'twoPage'}));
  await page.evaluate(()=>live('highlight',{text:'Spread Rect Confinement',rect:'0.18,0.30,0.58,0.16',autoAdd:'false'}));
  for(const zoom of [1,1.45,1.6]){
    const {kind,anchored,leaf,mark,pulse}=await page.evaluate(async value=>{
      await live('zoom',{value});
      const {pulse}=await live('jump',{excerptID:'live'});
      const leaves=document.querySelectorAll('[data-epub-leaf][data-blank=false]');
      const leaf=leaves[Math.floor(.30*leaves.length)].getBoundingClientRect();
      const mark=document.querySelector('[data-excerpt-id=live]').getBoundingClientRect();
      return {kind:saved.kind,anchored:!!saved.textGeometryAnchor,leaf,mark,pulse:pulse.visibleBounds};
    },String(zoom));
    assert.equal(kind,'text');
    assert.equal(anchored,false);
    assert.ok(mark.left>=leaf.left&&mark.right<=leaf.right&&mark.top>=leaf.top-.5&&mark.bottom<=leaf.bottom+.5);
    assert.ok(Math.abs(mark.width-.58*leaf.width)<.5);
    for(const key of ['x','y','width','height'])assert.ok(Math.abs(mark[key]-pulse[key])<.5,key);
    t.diagnostic(zoom+'x highlight and pulse '+mark.width+' px in '+leaf.width+' px leaf');
  }
});

const narrowBlocks='<p>Depth in the ocean depends on pressure and density.</p>'+
  '<table><tr><th>Time</th><th>Depth</th><th>Velocity</th><th>Status</th></tr>'+
  '<tr><td>06:00</td><td>1500</td><td>12.5</td><td>Stable</td></tr></table><pre><code>(9.81*h)**0.5</code></pre>';

test('narrow study spreads visibly paint intact table and code tokens without nested scrolling',options,async t=>{
  const page=await mount(t,{study:true,mode:'spread',chapters:[narrowBlocks],width:662});
  for(const [width,zoom] of [[662,1],[662,1.45],[662,1.5],[360,1.45],[1100,1.45]]){
    await page.evaluate(width=>show({width,justified:true}),width);
    await setScale(page,zoom);
    const png=await page.screenshot({clip:{x:0,y:0,width,height:600}});
    const result=await page.evaluate(async png=>{
      const bitmap=await createImageBitmap(new Blob([png],{type:'image/png'}));
      const ctx=new OffscreenCanvas(bitmap.width,bitmap.height).getContext('2d');
      ctx.drawImage(bitmap,0,0);
      const ink=[...article.querySelectorAll('th,td,code')].filter(el=>{
        const range=new Range();
        range.selectNodeContents(el);
        const [r,...rest]=[...range.getClientRects()].filter(box=>box.width>0);
        if(!r||rest.length)return false;
        const pixels=ctx.getImageData(r.left,r.top,r.width,r.height).data;
        return pixels.filter((v,i)=>i%4===0&&v<128).length>5;
      }).map(el=>el.textContent);
      const leaves=[...document.querySelectorAll('[data-epub-leaf]')].map(el=>el.getBoundingClientRect());
      const table=article.querySelector('table'),pre=article.querySelector('pre');
      const inside=[table,pre].every(el=>{
        const r=el.getBoundingClientRect();
        return r.width>0&&r.height>0&&leaves.some(l=>r.left>=l.left&&r.right<=l.right&&r.top>=l.top&&r.bottom<=l.bottom);
      });
      return {ink,inside,align:getComputedStyle(article.querySelector('p')).textAlign,
        table:[getComputedStyle(table).display,getComputedStyle(table).overflow],
        pre:[getComputedStyle(pre).whiteSpace,getComputedStyle(pre).overflow]};
    },new Uint8Array(png));
    assert.deepEqual(result,{ink:['Time','Depth','Velocity','Status','06:00','1500','12.5','Stable','(9.81*h)**0.5'],
      inside:true,align:width===1100?'justify':'start',table:['table','visible'],pre:['pre-wrap','visible']},width+' px at '+zoom+'x');
  }
});

test('single and continuous pages wrap table descriptions and scroll oversized source locally',options,async t=>{
  const source='<table><tr><td>Velocity depends on the density of the surrounding fluid.</td></tr></table>'+
    '<pre><code>'+passage.repeat(4)+'</code></pre>';
  const page=await mount(t,{width:360,chapters:[source]});
  for(const mode of ['single','continuous']){
    await page.evaluate(mode=>show({mode}),mode);
    await frames(page);
    const cell=page.locator('td');
    assert.ok(await cell.evaluate(el=>{
      const range=new Range();range.selectNodeContents(el);
      return range.getClientRects().length>1&&el.scrollWidth<=el.clientWidth;
    }));
    const block=page.locator('pre');
    await block.hover();
    await page.mouse.wheel(300,0);
    await page.waitForFunction(()=>document.querySelector('pre').scrollLeft>0);
    assert.equal(await page.evaluate(()=>port.scrollLeft),0);
  }
});

test('first continuous outline click waits for the preceding EPUB chapter to replace its spacer',options,async t=>{
  const page=await mount(t,{workspace:true,width:1050,chapters:[chapter,stations,chapter]});
  await page.locator('article').first().waitFor();
  await page.evaluate(()=>live('sidebar',{value:'toc'}));
  await frames(page);
  assert.equal(await page.locator('[data-reader-sheet="1"] article').count(),0);
  await page.evaluate(()=>{
    const reader=document.querySelector('.ar-reader');
    window.visited=[];
    new MutationObserver(()=>visited.push(reader.dataset.committedPageIndex))
      .observe(reader,{attributes:true,attributeFilter:['data-committed-page-index']});
  });
  await page.locator('.ar-toc-target').filter({hasText:'Pressure and depth'}).click();
  await page.locator('[data-reader-sheet="2"] article').waitFor({state:'attached'});
  await frames(page);await frames(page);
  const top=await page.evaluate(()=>document.querySelector('[data-reader-sheet="2"]').getBoundingClientRect().top-
    document.querySelector('.ar-reader-scroll').getBoundingClientRect().top);
  assert.ok(Math.abs(top)<1,'chapter top '+top);
  assert.deepEqual(await page.evaluate(()=>[...new Set(visited)]),['2']);
  t.diagnostic('chapter top '+top+' px');
  assert.match(await page.locator('.ar-toc-target[aria-current=location]').innerText(),/Pressure and depth/);
});

test('live EPUB highlights persist the matched UTF-16 start and chapter digest',options,async t=>{
  const page=await mount(t,{workspace:true,chapters:['<p>水深🌊 Pressure at depth.</p><p>Pressure at depth.</p>']});
  await page.locator('article').first().waitFor();
  await page.evaluate(()=>live('highlight',{text:'Pressure at depth.',autoAdd:'false'}));
  const anchor=await page.evaluate(()=>saved.textGeometryAnchor);
  assert.equal(anchor.points[0].utf16Offset,'水深🌊 '.length);
  assert.match(anchor.sourceTextDigest,/^[a-f0-9]{64}$/);
  assert.equal(anchor.sectionIndex,0);
});

test('continuous EPUB cross-chapter links preserve the fragment after mounting the target',options,async t=>{
  const page=await mount(t,{workspace:true,chapters:[
    '<p><a href="2.xhtml#pressure">Read further</a></p>'+chapter,stations,
    chapter+'<h3 id="pressure">Pressure and depth</h3>'+chapter,
  ]});
  await page.getByText('Read further').click();
  const heading=page.locator('#reader-anchor-pressure');
  await heading.waitFor({state:'attached'});
  await frames(page);await frames(page);
  const y=await heading.evaluate(el=>el.getBoundingClientRect().top-el.closest('.ar-reader-scroll').getBoundingClientRect().top);
  assert.ok(y>=-1&&y<550,'fragment top '+y);
});
