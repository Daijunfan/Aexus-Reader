import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { buildSync } from 'esbuild';
import { chromium } from 'playwright-core';

const reader = join(import.meta.dirname, '../src/components/reader');
const cache = buildSync({bundle:true, format:'esm', write:false, entryPoints:[join(reader,'pdfTileCache.ts')]}).outputFiles[0];
const {pdfGeometryCache,sheetAspectCache,clearPdfCache,cachePdfTile,getCachedPdfTile,findFallbackCachedTile,pdfSourceKey} =
  await import('data:text/javascript;base64,'+Buffer.from(cache.contents).toString('base64'));

test('bounded PDF raster leases and independent raw geometry and displayed sheet ratios', () => {
  const released=[];
  const put=(i,size=1024)=>cachePdfTile({paint:String(i),source:'doc',theme:'lightWhite',preserve:true,tile:{pngBlob:{size}}},
    {release(){released.push(i)}});
  for(let i=0;i<36;i++)put(i);
  assert.equal(getCachedPdfTile('0').paint,'0');
  put(36);
  assert.deepEqual(released,[1]);
  assert.equal(findFallbackCachedTile('doc','lightWhite',true).paint,'36');
  assert.ok(!findFallbackCachedTile('doc','dark',true));
  assert.ok(!findFallbackCachedTile('doc','lightWhite',false));
  put(37,64*1024*1024);
  assert.equal(released.length,37);
  put(38);
  assert.equal(released.at(-1),37);
  put(39,64*1024*1024+1);
  assert.ok(!getCachedPdfTile('39'));
  clearPdfCache();
  assert.equal(released.at(-1),38);
  assert.equal(new Set(released).size,released.length);
  const doc={id:'id',filePath:'a.pdf',fileSize:9}, source={sourceId:'id',sourcePage:2};
  const key=pdfSourceKey('db',doc,2,source);
  const raw={w:612,h:792,matrix:[1,0,0,1,0,0]};
  pdfGeometryCache.set(key,raw);
  sheetAspectCache.set(key,1.77);
  assert.deepEqual(pdfGeometryCache.get(key),raw);
  assert.equal(sheetAspectCache.get(key),1.77);
  assert.equal(pdfGeometryCache.get(pdfSourceKey('other',doc,2,source)),undefined);
  for(let i=0;i<4096;i++){
    pdfGeometryCache.set(String(i),raw);
    sheetAspectCache.set(String(i),1.2);
  }
  assert.equal(pdfGeometryCache.get(key),undefined);
  assert.equal(sheetAspectCache.get(key),undefined);
});

const executablePath=process.env.CHROME_PATH || (process.platform==='darwin'
  ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' : chromium.executablePath());
const browserOptions={skip:!existsSync(executablePath)&&'Set CHROME_PATH to run the headless DOM test'};
const harness=buildSync({
  bundle:true,write:false,jsx:'automatic',loader:{'.css':'empty'},external:['node:worker_threads'],
  define:{'process.env.NODE_ENV':'"production"'},
  stdin:{resolveDir:reader,loader:'tsx',contents:`
    import {useRef,useLayoutEffect} from 'react';
    import {createRoot} from 'react-dom/client';
    import {flushSync} from 'react-dom';
    import {ReaderSheet,useContinuousSheets} from './ReaderSheet';
    import {PdfPageTransition} from './PdfPageTransition';
    import {scrollToReaderSheet,releaseContinuousAnchor} from './readerContinuousViewport';
    import {useExcerptToolbar} from './excerptToolbar';
    import {api} from '../../api/tauri';
    const root=createRoot(document.querySelector('.ar-reader'));
    const scope={}, empty=[], previewed=new Set(), notes=new Map(), count=100;
    const doc={id:'sample',format:'pdf',pageCount:count,filePath:'fixture.pdf',fileSize:42};
    const pending=new Map();
    Object.assign(window,{requests:[],positions:[],failures:[],hold:i=>{
      let done;
      const task=new Promise(resolve=>done=resolve);
      pending.set(i,{task,done});
    },resume:i=>{pending.get(i).done();pending.delete(i)}});
    api.getPdfTextSpans=async()=>[];
    api.renderPdfPage=async(id,i,scale)=>{
      requests.push([i,scale]);
      await pending.get(i)?.task;
      const canvas=document.createElement('canvas');
      canvas.width=400;canvas.height=i%2?320:480;
      const ctx=canvas.getContext('2d');
      ctx.fillStyle=['#4658cd','#2c7a62','#953754'][i%3];
      ctx.fillRect(0,0,400,canvas.height);
      ctx.font='bold 28px sans-serif';ctx.fillStyle='white';ctx.fillText('Page '+i,22,80);
      return {pageIndex:i,widthPx:400,heightPx:canvas.height,pageWidthPt:400,pageHeightPt:canvas.height,
        pngBlob:await new Promise(resolve=>canvas.toBlob(resolve))};
    };
    const state={index:0,width:400,continuous:false,spread:false};
    const focus=i=>positions.push(i);
    function Reader({index,width,continuous,spread,source,selection,renderHit=true,margin='none'}){
      const port=useRef(null),host=useRef(document.querySelector('.ar-reader')),hud=useRef(null);
      useExcerptToolbar(host,hud,selection);
      const sheets=useContinuousSheets(port,continuous?count:0,focus,doc,margin,previewed,notes,spread);
      const render=(p,priority=false)=><ReaderSheet key={p} index={p} doc={doc} study="" selectionOwner={scope} annotations={empty}
        notes={empty} excerpts={renderHit&&selection?.pageIndex===p?[selection]:empty} activePage={index===p||priority} continuous={continuous} rowsGeneration={0}
        tool="selectText" pageMargin={margin} focus={p===index?source:undefined} onError={e=>failures.push(String(e))}/>;
      useLayoutEffect(()=>{if(!continuous)port.current.scrollTo(0,0)},[index]);
      return <><div className="ar-reader-scroll" ref={port}>
        <PdfPageTransition enabled={!continuous} scope={scope} target={index+':'+width} layoutKey={String(index)} pages={[index]}
          className={'ar-page-stack '+(continuous?'ar-mode-continuous':'ar-mode-single')+(spread?' ar-pdf-continuous-spread':'')} style={{width}}>
          {continuous?sheets(index,render):render(index)}
        </PdfPageTransition>
      </div>
      {selection&&<section ref={hud} className="ar-reader-pop ar-excerpt-hud" style={{height:36}}>Excerpt actions</section>}</>
    }
    window.pauseJump=()=>scrollToReaderSheet(document.querySelector('.ar-reader-scroll'),state.index,'source');
    window.finishJump=()=>releaseContinuousAnchor(document.querySelector('.ar-reader-scroll'),state.index,true);
    window.show=patch=>{Object.assign(state,patch);flushSync(()=>root.render(<Reader {...state}/>))};
    window.jump=(index,source=false)=>{
      scrollToReaderSheet(document.querySelector('.ar-reader-scroll'),index,source?'source':'sheet');
      show({index,source:source?{nonce:index,pulseOwner:{},rects:[{x:.2,y:.72,width:.3,height:.04,isNormalized:true}]}:undefined});
    };
  `},
}).outputFiles[0].text;
async function openReader(t,options){
  const browser=await chromium.launch({executablePath,headless:true,args:['--mute-audio','--disable-background-networking']});
  t.after(()=>browser.close());
  const page=await browser.newPage({viewport:{width:900,height:700}});
  const errors=[];
  page.on('pageerror',e=>errors.push(e.message));
  t.after(()=>assert.deepEqual(errors,[]));
  page.setDefaultTimeout(4000);
  await page.setContent('<style>body{margin:0}.ar-reader{--reader-backdrop:#eee;--reader-paper-bg:white;--font-sans:sans-serif}</style><div class="ar-reader" style="height:440px" data-reader-format="pdf"></div>');
  for(const file of ['ReaderPane.css','ReaderExcerptMenu.css','ReaderExcerptActions.css'])
    await page.addStyleTag({content:readFileSync(join(reader,file),'utf8')});
  await page.addScriptTag({content:harness});
  await page.evaluate(options=>show(options),options);
  await painted(page,0);
  return page;
}
const painted=(page,index)=>page.waitForFunction(i=>!!document.querySelector('[data-reader-sheet="'+i+'"] img[data-pdf-paint-ready]'),index);
const frames=page=>page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(()=>resolve()))));

test('visible snapshot survives rapid target replacement, warm revisit and scale upgrade retain an image',browserOptions,async t=>{
  const page=await openReader(t,{});
  const url=await page.evaluate(()=>{
    const src=document.querySelector('img').src;
    hold(1);hold(2);
    show({index:1});
    window.held=document.querySelector('.ar-pdf-transition');
    window.hiddenFrames=[];
    new MutationObserver(records=>hiddenFrames.push(...records.map(r=>r.attributeName))).observe(held,{attributes:true,attributeFilter:['hidden']});
    show({index:2});resume(1);
    return src;
  });
  await frames(page);
  assert.ok(await page.evaluate(()=>held.isConnected&&!held.hidden&&held===document.querySelector('.ar-pdf-transition')));
  await page.evaluate(()=>{
    const port=document.querySelector('.ar-reader-scroll');
    port.addEventListener('aexus-pdf-painted',({target})=>{
      window.unsettled=target;
      delete target.dataset.pdfPaintReady;
    },{once:true});
    resume(2);
  });
  await page.waitForFunction(()=>window.unsettled);
  await frames(page);
  assert.ok(await page.evaluate(()=>held.isConnected&&!held.hidden));
  await page.evaluate(()=>{unsettled.dataset.pdfPaintReady=unsettled.dataset.pdfPaintKey;});
  await painted(page,2);
  await page.waitForFunction(()=>!held.isConnected);
  assert.deepEqual(await page.evaluate(()=>hiddenFrames),[]);
  await page.waitForTimeout(130);
  const warm=await page.evaluate(()=>{
    show({index:0});
    window.previous=document.querySelector('img');
    return [previous?.src,requests.filter(([p])=>p===0).length,!!document.querySelector('[role=status]')];
  });
  assert.deepEqual(warm,[url,1,false]);
  await painted(page,0);
  await page.evaluate(()=>{
    window.lost=[];
    new MutationObserver(rows=>{for(const row of rows){
      if(row.type==='attributes'&&(!row.oldValue||!previous.getAttribute('src')))lost.push('src');
      if([...row.removedNodes].includes(previous))lost.push('removed');
    }}).observe(previous.parentNode,{subtree:true,attributes:true,attributeOldValue:true,attributeFilter:['src'],childList:true});
    hold(0); show({width:620});
  });
  await page.waitForFunction(()=>requests.filter(([i])=>i===0).length===2);
  assert.ok(await page.evaluate(()=>previous.isConnected&&!!previous.src));
  await page.evaluate(()=>resume(0));
  await page.waitForFunction(old=>previous.src!==old&&!!previous.dataset.pdfPaintReady,url);
  assert.deepEqual(await page.evaluate(()=>[lost,failures]),[[],[]]);
  t.diagnostic('warm mount reused the Blob URL with zero additional raster requests');
});

for(const spread of [false,true])test('continuous '+(spread?'spread':'single')+' waits for neighbors and centers a source only once',browserOptions,async t=>{
  const page=await openReader(t,{continuous:true,spread});
  await frames(page);
  const prev=spread?58:59, next=spread?62:61;
  await page.evaluate(([prev,next])=>{
    window.port=document.querySelector('.ar-reader-scroll');
    window.scrolls=[];
    port.addEventListener('scroll',()=>scrolls.push(port.scrollTop));
    hold(prev);hold(next);
    jump(60);
  },[prev,next]);
  await painted(page,60);
  await frames(page);
  assert.deepEqual(await page.evaluate(([prev,next])=>[prev,60,next].map(i=>!!document.querySelector('[data-reader-sheet="'+i+'"] .ar-reader-page')),[prev,next]),[true,true,true]);
  assert.equal(await page.evaluate(()=>port.scrollTop),0);
  await page.evaluate(i=>resume(i),prev);
  await painted(page,prev);
  if(spread)assert.equal(await page.evaluate(()=>port.scrollTop),0);
  await page.evaluate(i=>resume(i),next);
  await page.waitForFunction(()=>port.scrollTop>0);
  await frames(page);
  const geometry=await page.evaluate(()=>{
    const sheet=document.querySelector('[data-reader-sheet="60"]').getBoundingClientRect();
    return [Math.abs(sheet.top-port.getBoundingClientRect().top),sheet.height/sheet.width];
  });
  assert.ok(geometry[0]<1);
  await page.evaluate(()=>{scrolls.length=0;jump(12,true)});
  await page.waitForFunction(()=>document.querySelector('[data-reader-sheet="12"]')?.dataset.readerFocus==='12');
  await frames(page);
  const result=await page.evaluate(()=>{
    const hit=document.querySelector('[data-reader-pulse="12"]').getBoundingClientRect();
    const sheet=document.querySelector('[data-reader-sheet="60"]').getBoundingClientRect();
    return {scrolls,center:Math.abs(hit.top+hit.height/2-port.clientHeight/2),ratio:sheet.height/sheet.width,failures};
  });
  t.diagnostic(JSON.stringify(result));
  assert.deepEqual(result.failures,[]);
  assert.ok(result.center<1);
  assert.equal(result.scrolls.length,1);
  assert.ok(Math.abs(result.ratio-geometry[1])<.001);
});

for(const continuous of [true,false])test('spatial excerpt HUD waits for '+(continuous?'continuous source alignment':'PDF transition paint'),browserOptions,async t=>{
  const page=await openReader(t,{continuous});
  const hud=page.locator('.ar-excerpt-hud');
  const visibility=()=>hud.evaluate(el=>[el.dataset.hudWaiting,getComputedStyle(el).visibility,getComputedStyle(el).pointerEvents]);
  const waiting=['true','hidden','none'];
  await page.evaluate(()=>{
    const selection={id:'excerpt',kind:'rectImage',colorIndex:1,pageIndex:12,text:'source',
      rects:[{x:.2,y:.72,width:.3,height:.04,isNormalized:true}]};
    hold(12);
    jump(12,true);
    show({selection});
    window.tops=[];
    const bar=document.querySelector('.ar-excerpt-hud');
    function sample(){
      if(getComputedStyle(bar).visibility==='visible')tops.push(bar.getBoundingClientRect().top);
      window.frame=requestAnimationFrame(sample);
    }
    sample();
  });
  await frames(page);
  assert.equal(await page.locator('[data-excerpt-id="excerpt"]').count(),1);
  assert.deepEqual(await visibility(),waiting);
  if(!continuous)assert.equal(await page.locator('.ar-pdf-transition').count(),1);
  await page.evaluate(()=>resume(12));
  await painted(page,12);
  await hud.waitFor({state:'visible'});
  await frames(page);
  const result=await page.evaluate(()=>{
    cancelAnimationFrame(window.frame);
    const bar=document.querySelector('.ar-excerpt-hud').getBoundingClientRect();
    const hit=document.querySelector('[data-excerpt-id="excerpt"]').getBoundingClientRect();
    return {frames:tops.length,delta:Math.max(...tops)-Math.min(...tops),gap:hit.top-bar.bottom};
  });
  assert.ok(result.frames>=2);
  assert.equal(result.delta,0);
  assert.ok(Math.abs(result.gap-17)<1);
  t.diagnostic('visible HUD displacement '+result.delta+'px, excerpt gap '+result.gap+'px');
  if(continuous){
    await page.evaluate(()=>pauseJump());
    await frames(page);
    assert.deepEqual(await visibility(),waiting);
    await page.evaluate(()=>finishJump());
    await hud.waitFor({state:'visible'});
  }
  await page.evaluate(()=>show({renderHit:false}));
  await frames(page);
  assert.deepEqual(await visibility(),waiting);
  await page.evaluate(()=>show({renderHit:true}));
  await hud.waitFor({state:'visible'});
  await page.evaluate(()=>show({selection:{kind:'mediaClip',page:0,rects:[]}}));
  assert.equal((await visibility())[1],'visible');
  assert.equal(await hud.getAttribute('data-anchored'),null);
});
