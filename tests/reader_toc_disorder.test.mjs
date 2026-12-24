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
const virtual = bundle('export * from "./readerTocVirtualizer";','esm');
const {tocIndent, estimateTocRowHeight, rememberCollapsed, collapsedChapters} =
  await import('data:text/javascript;base64,' + Buffer.from(virtual.contents).toString('base64'));

test('narrow outlines preserve text space, measure CJK and remember collapse by document and role',()=>{
  const height=title=>estimateTocRowHeight({depth:4,item:{pageIndex:342,title}},205,false,false);
  assert.ok(height('中文图书与知识结构'.repeat(5))>height('Contents'.repeat(5)));
  assert.ok(tocIndent(6,205,false)>tocIndent(1,205,false));
  assert.ok(tocIndent(60,205,false)<=205-96-80);
  rememberCollapsed('primary',new Set(['part']));
  assert.equal(collapsedChapters('reference').size,0);
  assert.ok(collapsedChapters('primary').has('part'));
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
  await page.setContent(`<!doctype html><style>*{box-sizing:border-box}body{margin:0;--font-sans:sans-serif;--accent:#2466db;--divider:#ddd;--selection-fill:#deecff;--subtle-surface:#eee}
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


test('deep duplicate mixed-script outlines survive resizing, editing, filtering and scope changes', browserOptions, async t => {
  const page=await openOutline(t,`
    const state={page:0,format:'pdf',scope:'primary'};
    window.show=patch=>{
      Object.assign(state,patch);
      const {items,page,format,scope}=state;
      flushSync(()=>root.render(<ReaderNavigator tab={0} setTab={()=>{}} page={page} doc={{id:format,format,pageCount:3000}}
        toc={{items,status:'ready'}} tocEditing={{}} tocChapters={{}} tocScope={format+scope} collapseScope={format+scope}
        go={page=>show({page})} excerpts={empty} ink={empty} notes={empty}/>));
    };
  `);
  const list=page.locator('.ar-nav-list'), toggle=page.locator('.ar-toc-toggle');
  const errors=[];
  page.on('console',msg=>{if(msg.type()==='error')errors.push(msg.text());});
  const rows=Array.from({length:140},(_,i)=>{
    let children=[];
    for(let level=6;level>=0;level--){
      children=[{id:level===6&&i<2?'same':'n'+i+'-'+level,pageIndex:(i*13+level*7)%987,
        title:(i===8&&level===6?'Unique ':'')+'混合中文标题与 English reference '+i+'-'+level,children}];
    }
    if(!i){
      const branch=children[0].children[0];
      branch.children.unshift({id:'subsection',title:'Subsection',pageIndex:2,children:[]});
      children[0].children.unshift({id:'section',title:'Section',pageIndex:1,children:[]});
    }
    return children[0];
  });
  async function geometry(){
    await settle(page);
    const stats=await list.evaluate(host=>{
      const rows=[...host.querySelectorAll('.ar-toc-row')];
      const boxes=rows.map(row=>row.getBoundingClientRect());
      return {width:Math.min(...rows.map(r=>r.querySelector('.ar-toc-target>span').getBoundingClientRect().width)),
        count:boxes.length,
        gap:boxes[0].top-host.getBoundingClientRect().top,
        ordered:boxes.every((b,i)=>!i||boxes[i-1].bottom<=b.top+.5)};
    });
    assert.ok(stats.width>=72 && stats.ordered && stats.gap<=36 && stats.count>0,JSON.stringify(stats));
    return stats;
  }
  for(const format of ['pdf','epub','markdown']){
    await page.evaluate(({items,format})=>show({items,format,page:2980,scope:'primary'}),{items:rows,format});
    await settle(page);
    for(const width of [205,264]){
      await list.evaluate((el,n)=>new Promise(resolve=>requestAnimationFrame(()=>{
        el.closest('.ar-reader-nav').style.width=n+'px';
        el.scrollTop=0;
        resolve();
      })),width);
      await geometry();
      assert.equal(await list.evaluate(el=>el.scrollTop),0,JSON.stringify({format,width}));
      const labels=await list.locator('.ar-toc-target>span').evaluateAll(nodes=>nodes.slice(0,4).map(el=>el.getBoundingClientRect().left));
      assert.ok(labels[1]-labels[0]>=9 && labels[2]===labels[1] && labels[3]-labels[2]>=9,JSON.stringify({format,width,labels}));
      if(format==='pdf'){
        const edit=page.locator('[data-control-id="reader.drawer.toc.edit"]');
        await edit.click();
        await geometry();
        await edit.click();
      }
      await list.evaluate(el=>el.scrollTop=5200);
      await settle(page);
      assert.ok(await list.evaluate(el=>el.scrollTop)>2000);
      const search=page.locator('.ar-toc-search-line input');
      await search.fill('Unique');
      assert.equal((await geometry()).count,1);
      await search.fill('');
      await settle(page);
      await toggle.click();
      await geometry();
      const first=page.locator('button.ar-toc-disclosure').first();
      assert.equal(await first.getAttribute('aria-expanded'),'false');
      await page.evaluate(()=>show({scope:'reference'}));
      await geometry();
      assert.equal(await first.getAttribute('aria-expanded'),'true');
      await page.evaluate(()=>show({scope:'primary'}));
      await settle(page);
      assert.equal(await first.getAttribute('aria-expanded'),'false');
      await toggle.click();
      await geometry();
    }
  }
  assert.deepEqual(errors,[]);
});

test('a collapsed Markdown outline tracks the visible ancestor as the passage scrolls',browserOptions,async t=>{
  const page=await openOutline(t,`
    import {useRef} from 'react';
    import {useReadingProgress} from './readerPaging';
    import {jumpToMarkdownHeading} from './readerToc';
    const headings=['Chapter 5','Chapter 6','6.1 Passage','6.2 Reading','6.2.4 Detail','Chapter 7'];
    const row=(i,children=[])=>({id:'chapter-'+i,title:headings[i],pageIndex:0,children});
    const items=[row(0),row(1,[row(2),row(3,[row(4)])]),row(5)];
    function Split(){
      const port=useRef(null);
      const progress=useReadingProgress(port,{mode:'single',format:'markdown',page:0,count:1},items);
      const jumpToHeading=item=>jumpToMarkdownHeading(port.current,items,item,()=>{});
      return <><ReaderNavigator tab={0} setTab={()=>{}} page={0} doc={{id:'notes',format:'markdown',pageCount:1}}
        toc={{items,status:'ready',headingID:progress.headingID,jumpToHeading}} tocEditing={{}} tocChapters={{}}
        tocScope="notes" collapseScope="notes" go={()=>{}} excerpts={empty} ink={empty} notes={empty}/>
        <div ref={port} className="ar-reader-scroll" style={{height:700}}>
          <div data-reader-sheet="0" className="ar-reader-article">
            {headings.map(title=><section key={title} style={{height:790}}><h2>{title}</h2></section>)}
          </div>
        </div></>;
    }
    flushSync(()=>root.render(<Split/>));
  `);
  const chapter=page.locator('.ar-toc-row').filter({hasText:'Chapter 6'});
  const current=page.locator('.ar-toc-row[data-active=true] .ar-toc-target[aria-current=location] span');
  const toggle=page.locator('.ar-toc-toggle');
  await toggle.click();
  await chapter.locator('.ar-toc-target').click();
  await page.locator('.ar-reader-article h2').nth(1).waitFor();
  for(const i of [2,4]){
    await page.locator('.ar-reader-article h2').nth(i).evaluate(el=>el.scrollIntoView());
    await settle(page);
    assert.equal(await current.innerText(),'Chapter 6');
    assert.equal(await chapter.locator('.ar-toc-disclosure').getAttribute('aria-expanded'),'false');
  }
  await chapter.locator('.ar-toc-disclosure').click();
  await current.filter({hasText:'6.2 Reading'}).waitFor();
  await page.locator('.ar-toc-row').filter({hasText:'6.2 Reading'}).locator('.ar-toc-disclosure').click();
  await current.filter({hasText:'6.2.4 Detail'}).waitFor();
  await page.locator('.ar-reader-article h2').nth(5).evaluate(el=>el.scrollIntoView());
  await current.filter({hasText:'Chapter 7'}).waitFor();
});
