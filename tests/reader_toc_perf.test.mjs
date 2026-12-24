import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { buildSync } from 'esbuild';
import { chromium } from 'playwright-core';

const reader = join(import.meta.dirname, '../src/components/reader');
const bundle = (contents, format) => buildSync({
  bundle: true, write: false, format, jsx: 'automatic', loader: { '.css': 'empty' }, external: ['node:worker_threads'],
  define: { 'process.env.NODE_ENV': '"production"' }, stdin: { resolveDir: reader, loader: 'tsx', contents },
}).outputFiles[0];
const logic = bundle('export * from "./readerTocVirtualizer"; export * from "./readerTocTree";', 'esm');
const { TocHeightIndex, buildActiveTocIndex, lookupActiveTocID, activeReaderTocID, shouldRevealActiveTocRow } =
  await import('data:text/javascript;base64,' + Buffer.from(logic.contents).toString('base64'));

function chapters(total) {
  const item = i => ({ id: 'h'+i, pageIndex: i, title: 'Chapter '+i+' · Quantifying memory and spaced retrieval across sessions', children: [] });
  const result = [];
  for (let i=0; i<total; i++) {
    if (i%43 === 0) result.push(item(i));
    else result.at(-1).children.push(item(i));
  }
  return result;
}

test('outline index resolves page ties and hidden descendants, variable slots compensate only preceding changes', t => {
  for (const count of [516, 2000]) {
    const items = chapters(count);
    const visible = new Set(items.flatMap((parent, i) => [parent.id, ...(i%2 ? [] : parent.children.map(c=>c.id))]));
    const index = buildActiveTocIndex(items, visible);
    const start = performance.now();
    const results = Array.from({length:count}, (_,i) => lookupActiveTocID(index,i));
    t.diagnostic(count+' lookups '+(performance.now()-start).toFixed(2)+' ms');
    for (let i=0; i<count; i++) {
      const parent = Math.floor(i/43);
      assert.equal(results[i], 'h'+(parent%2 ? parent*43 : i));
      assert.equal(activeReaderTocID(items,i,visible),results[i]);
    }
    const slots = new TocHeightIndex(Array(count).fill(30));
    const first = 27, top = slots.rowTop(first)+4;
    const {delta} = slots.measure(new Map([[15,60],[26,44],[27,76],[30,44]]),first);
    assert.equal(delta,48);
    assert.equal(slots.rowTop(first)-(top+delta),-4);
    assert.equal(slots.window(top+delta,600).totalHeight,count*30+112);
    assert.equal(slots.indexAtOffset(top+delta),first);
    assert.equal(shouldRevealActiveTocRow(slots,100,top,600,true).shouldScroll,false);
  }
  const root = {id:'a',pageIndex:1,children:[{id:'b',pageIndex:1,children:[]}]};
  const rows = buildActiveTocIndex([root],new Set(['a','b']));
  assert.deepEqual([0,1,2].map(p=>lookupActiveTocID(rows,p)),[undefined,'a','b']);
});

const executablePath = process.env.CHROME_PATH || (process.platform === 'darwin'
  ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' : chromium.executablePath());

const browserOptions={skip:!existsSync(executablePath)&&'Set CHROME_PATH to run the headless DOM test'};
const settle=page=>page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(()=>resolve()))));

async function openOutline(t,fixture) {
  const browser = await chromium.launch({ executablePath, headless:true, args:['--mute-audio','--disable-background-networking'] });
  t.after(()=>browser.close());
  const page = await browser.newPage({viewport:{width:900,height:760}});
  page.setDefaultTimeout(3500);
  const errors = [];
  t.after(()=>assert.deepEqual(errors,[]));
  page.on('pageerror',e=>errors.push(e.message));
  await page.setContent(`<style>*{box-sizing:border-box}body{margin:0;--font-sans:sans-serif;--accent:#2466db;--divider:#ddd;--selection-fill:#deecff;--subtle-surface:#eee}
    .ar-reader-nav{height:720px}</style><div class="ar-reader"></div>`);
  for (const file of ['ReaderPane.css','ReaderTocEditor.css']) await page.addStyleTag({content:readFileSync(join(reader,file),'utf8')});
  await page.addScriptTag({content:bundle(`
    import {createRoot} from 'react-dom/client';
    import {flushSync} from 'react-dom';
    import {ReaderNavigator} from './ReaderNavigator';
    const root=createRoot(document.querySelector('.ar-reader'));
    const empty=[];
    ${fixture}
  `,'iife').text});
  return page;
}

test('real navigator virtualizes wrapped headings, preserves manual scroll, collapse and keyboard focus', browserOptions, async t => {
  const page=await openOutline(t,`
    const options={tab:0,page:0,role:'primary',format:'pdf',reload:0};
    window.jumps=[];
    window.show=patch=>{
      Object.assign(options,patch);
      const {items,tab,page,format,role,reload}=options;
      const id=format+items.length;
      const toc={items,status:'ready',headingID:options.headingID,
        jumpToHeading:format==='markdown'?item=>{jumps.push(item.id);show({headingID:item.id})}:undefined};
      flushSync(()=>root.render(<ReaderNavigator tab={tab} setTab={tab=>show({tab})} page={page} doc={{id,format,pageCount:2000}}
        toc={toc} tocEditing={{}} tocChapters={{}} tocScope={[id,reload,role].join()} collapseScope={JSON.stringify(['db',id,role])}
        go={page=>{jumps.push(page);show({page})}} excerpts={empty} ink={empty} notes={empty}/>));
    };
    window.toggleTime=()=>{
      const start=performance.now();
      flushSync(()=>document.querySelector('.ar-toc-toggle').click());
      return performance.now()-start;
    };
  `);
  const target=page.locator('.ar-toc-target').first();
  const disclosure=page.locator('button.ar-toc-disclosure').first();
  const expanded=()=>disclosure.getAttribute('aria-expanded');
  const metrics=()=>target.evaluate(el=>[el,el.parentElement].map(node=>[getComputedStyle(node).fontWeight,node.getBoundingClientRect().height]));
  for(const count of [516,2000]){
    await page.evaluate(items=>show({items,page:0}),chapters(count));
    await settle(page);
    const before=await metrics();
    assert.ok(before[0][1]>30);
    await page.evaluate(()=>show({page:1}));
    assert.deepEqual(await metrics(),before);
    await page.evaluate(()=>show({page:0}));
    const box=await disclosure.boundingBox();
    assert.ok(box.width===18 && box.height===before[1][1]);
    const toggle=await page.locator('.ar-toc-toggle').boundingBox();
    assert.equal(toggle.width,24);
    assert.equal(toggle.height,24);
    const collapse=await page.evaluate(()=>toggleTime());
    assert.match(await page.locator('.ar-nav-footer>span').innerText(),new RegExp(String(Math.ceil(count/43))));
    const expand=await page.evaluate(()=>toggleTime());
    assert.ok((await page.locator('.ar-nav-footer>span').innerText()).includes(String(count)));
    const mounted=await page.evaluate(async()=>{
      const list=document.querySelector('.ar-nav-list');
      const numbers=[];
      for(const fraction of [0,.25,.5,.9,1,0]){
        list.scrollTop=fraction*list.scrollHeight;
        await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(()=>resolve())));
        numbers.push(list.querySelectorAll('.ar-toc-row').length);
      }
      return numbers;
    });
    t.diagnostic(count+' headings, mounted '+mounted.join('/')+', collapse '+collapse.toFixed(2)+' ms, expand '+expand.toFixed(2)+' ms');
    assert.ok(mounted.every(n=>n>0&&n<=45));
    if(count===516)assert.ok(collapse<16);
  }
  const delta=await page.evaluate(async()=>{
    const wait=()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(()=>resolve())));
    const list=document.querySelector('.ar-nav-list');
    list.scrollTop=4200;
    await wait();
    await wait();
    const row=[...list.querySelectorAll('.ar-toc-row')].find(el=>el.getBoundingClientRect().top>=list.getBoundingClientRect().top);
    const before=row.getBoundingClientRect().top;
    const above=row.previousElementSibling.previousElementSibling;
    above.style.height=(above.offsetHeight+48)+'px';
    await wait();
    const change=row.getBoundingClientRect().top-before;
    list.scrollTop=0;
    await wait();
    return change;
  });
  assert.equal(delta,0);
  t.diagnostic('48px overscan resize, visible anchor displacement '+delta+'px');
  await settle(page);
  await target.dblclick();
  assert.equal(await expanded(),'false');
  assert.deepEqual(await page.evaluate(()=>jumps),[]);
  await page.locator('[data-reader-nav-tab="2"]').click();
  await page.locator('[data-reader-nav-tab="0"]').click();
  await page.evaluate(()=>show({page:12,reload:1}));
  assert.equal(await expanded(),'false');
  await page.evaluate(()=>show({role:'reference',page:0}));
  assert.equal(await expanded(),'true');
  await page.evaluate(()=>show({role:'primary'}));
  assert.equal(await expanded(),'false');
  await target.press('ArrowRight');
  assert.equal(await expanded(),'true');
  await target.press('ArrowLeft');
  assert.equal(await expanded(),'false');
  await target.press('ArrowRight');
  await target.press('ArrowRight');
  await page.keyboard.press('ArrowLeft');
  assert.equal(await target.evaluate(el=>el===document.activeElement),true);
  for(let i=0;i<32;i++)await page.keyboard.press('ArrowDown');
  await page.keyboard.press('ArrowUp');
  assert.equal(await page.evaluate(()=>document.activeElement.dataset.tocIndex),'31');
  const manual=await page.evaluate(()=>{
    const list=document.querySelector('.ar-nav-list'),top=list.scrollTop;
    show({page:1200});
    return top>0 && top===list.scrollTop;
  });
  assert.ok(manual);
  await page.evaluate(()=>show({page:0,format:'markdown'}));
  await target.click();
  assert.equal(await expanded(),'true');
  await target.click();
  assert.equal(await expanded(),'false');
  assert.deepEqual(await page.evaluate(()=>jumps),['h0']);
  await page.evaluate(()=>show({format:'epub',page:2}));
  await target.click();
  await page.waitForTimeout(470);
  await target.dispatchEvent('click',{detail:2});
  assert.equal(await expanded(),'false');
  assert.deepEqual(await page.evaluate(()=>jumps),['h0',0]);
  const long=chapters(516);
  for(const chapter of long)for(const item of chapter.children)item.title='跨书目精读及分类学习中的数据结构与控制算法练习'.repeat(2);
  await page.evaluate(items=>show({items,format:'pdf',page:0,reload:2}),long);
  await settle(page);
  await page.evaluate(()=>show({page:414}));
  await settle(page);
  const inView=await page.locator('[aria-current="location"]').evaluate(el=>{
    const view=el.closest('.ar-nav-list').getBoundingClientRect(),rect=el.getBoundingClientRect();
    return rect.top>=view.top && rect.bottom<=view.bottom;
  });
  assert.ok(inView);
});

test('bulk outline actions reveal chapter 7 and progress saves preserve the loaded chapter 12 viewport',browserOptions,async t=>{
  const page=await openOutline(t,`
    import {useReaderToc} from './readerToc';
    import {savePosition} from './readerPersistence';
    import {api} from '../../api/tauri';
    import {useAexusStore as store} from '../../store/useAexusStore';
    const doc={id:'book',filePath:'sample.pdf',fileSize:10,format:'pdf',updatedAt:1,pageCount:1061};
    store.setState({documents:[doc]});
    window.requests=[];
    api.getEffectiveToc=id=>new Promise(resolve=>requests.push(resolve));
    api.patchDocumentProgress=async(id,currentPage,progress)=>({...doc,currentPage,progress,updatedAt:2});
    window.save=()=>savePosition(doc.id,969,.91);
    function Outline({page,generation}){
      const book=store(state=>state.documents[0]);
      const toc=useReaderToc(book,generation,true);
      return <div data-updated={book.updatedAt}>
        <ReaderNavigator tab={0} page={page} doc={book} toc={toc} tocScope={book.id+generation}
          collapseScope={book.id} tocEditing={{}} tocChapters={{}} go={()=>{}} excerpts={empty} ink={empty} notes={empty}/>
      </div>;
    }
    window.show=(page,generation=0)=>flushSync(()=>root.render(<Outline page={page} generation={generation}/>));
    show(23);
  `);
  const items=chapters(516);
  for(const [i,chapter] of items.entries()){
    chapter.title='Chapter '+(i+1);
    for(const row of [chapter,...chapter.children])row.pageIndex=row.pageIndex*2+23;
  }
  await page.evaluate(items=>requests[0](items),items);
  await page.locator('[data-toc-status=ready]').waitFor();
  const active=page.locator('.ar-toc-target[aria-current="location"]');
  async function expectActive(id) {
    await settle(page);
    const result=await active.evaluate(item=>{
      const view=item.closest('.ar-nav-list').getBoundingClientRect(),rect=item.getBoundingClientRect();
      return [item.dataset.controlId,rect.top>=view.top&&rect.bottom<=view.bottom];
    });
    assert.deepEqual(result,['reader.drawer.toc.item.'+id,true]);
  }
  await expectActive('h0');
  const all=page.locator('.ar-toc-toggle');
  await all.click();
  await page.evaluate(()=>show(539));
  await expectActive('h258');
  await all.click();
  await expectActive('h258');
  await all.click();
  await expectActive('h258');
  await all.click();
  await expectActive('h258');
  await page.evaluate(()=>show(969));
  await expectActive('h473');
  const top=await page.evaluate(()=>{
    window.list=document.querySelector('.ar-nav-list');
    window.flashes=[];
    new MutationObserver(records=>{
      for(const record of records)for(const node of record.addedNodes)
        if(node.nodeType===1 && (node.matches('[role=status]')||node.querySelector('[role=status]')))flashes.push(node.textContent);
    }).observe(document.body,{subtree:true,childList:true});
    return list.scrollTop;
  });
  assert.ok(top>0);
  const snapshot=()=>page.evaluate(()=>[requests.length,list.isConnected,list.scrollTop,document.querySelector('aside').dataset.tocStatus,flashes]);
  await page.evaluate(()=>save());
  await page.locator('[data-updated="2"]').waitFor();
  await settle(page);
  assert.deepEqual(await snapshot(),[1,true,top,'ready',[]]);
  await page.evaluate(()=>show(969,1));
  await page.waitForFunction(()=>requests.length===2);
  await settle(page);
  assert.deepEqual(await snapshot(),[2,true,top,'ready',[]]);
  await page.evaluate(items=>requests[1](items),items);
  await settle(page);
  assert.deepEqual(await snapshot(),[2,true,top,'ready',[]]);
  await expectActive('h473');
  t.diagnostic('progress save: 0 extra TOC requests, 0 loading flashes, scrollTop held at '+top+'px through revalidation');
});
