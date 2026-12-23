import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join } from 'node:path';
import test from 'node:test';
import { buildSync } from 'esbuild';
import React from 'react';
import { renderToStaticMarkup } from 'react-dom/server';

const root = dirname(import.meta.dirname);
const map = join(root, 'src/components/mindmap');
const read = file => readFileSync(join(map, file), 'utf8');

// Bundle the same TS/TSX modules Vite uses, with one shared React instance.
function load(contents) {
  const { outputFiles } = buildSync({
    stdin: { contents, resolveDir: map, loader: 'tsx' },
    platform: 'node', format: 'cjs', packages: 'external', jsx: 'automatic', bundle: true, write: false,
  });
  const mod = { exports: {} };
  new Function('require', 'module', outputFiles[0].text)(createRequire(import.meta.url), mod);
  return mod.exports;
}

const {
  buildIndex, hitTopic, collapseHandle, quickAddRect, world, screen, topicIndex, intersects, useMapWorkspaceProjection,
  resolveDropTarget, draggedSubtree, dropCue, GraphSurfaceTransient, paintDropCue,
  moveTopic, reorderTopic, newSheet, newTopic, planMapAction,
  buildKeyboardNavigationGraph, useGraphKeyboardNavigation,
  resolveGlobalInsertionMode, GLOBAL_EXCERPT_INSERTION_MODE_KEY, SKELETON_KEYS,
} = load(`
  export * from './GraphKeyboardNavigation';
  export * from './GraphSurfaceGeometry';
  export * from './GraphSurfaceTransient';
  export * from './MapLayoutResources';
  export * from './useMapWorkspaceProjection';
  export * from './workbookEditing';
  export * from './MapLiveActions';
  export * from '../study/excerptInsertionModes';
  export { SKELETON_KEYS } from '../../../contracts/ui.generated';
`);

function rustLayouts() {
  const run = (command, args) => execFileSync(command, args, { cwd: root, encoding: 'utf8', maxBuffer: 16 << 20 });
  const artifacts = run('cargo', ['build', '--locked', '-q', '-p', 'aexus-mind', '--message-format=json'])
    .trim().split('\n').map(JSON.parse);
  const lib = name => artifacts.find(x => x.target?.name === name && x.reason === 'compiler-artifact')
    .filenames.find(path => path.endsWith('.rlib'));
  const dir = mkdtempSync(join(import.meta.dirname, '.layouts-'));
  try {
    const exe = join(dir, process.platform === 'win32' ? 'layouts.exe' : 'layouts');
    run('rustc', ['--edition=2021', 'tests/mindmap_layouts.rs', '-o', exe,
      '-L', 'dependency='+dirname(lib('serde_json')), '--extern', 'serde_json='+lib('serde_json'),
      '--extern', 'aexus_mind='+lib('aexus_mind')]);
    return run(exe, []).trim().split('\n').map(JSON.parse);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

const arrows = ['ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown'];
const center = n => ({ x: n.x+n.width/2, y: n.y+n.height/2 });
const node = (id, x, y, parentId = null, resolvedSkeleton = 'right') =>
  ({ id, x, y, width: 80, height: 36, side: 1, depth: +!!parentId, parentId, resolvedSkeleton });
const topic = (id, ...children) => ({ ...newTopic(id), id, children });
const sheetOf = (root, ...floating) => ({ ...newSheet('Map'), root, floating });

// Mount the actual hook in memory. Every invocation supplies a controlled selection.
function runtime(options, selectedId) {
  let result;
  function Harness() {
    result = useGraphKeyboardNavigation({ ...options, selectedId, selectedIds: new Set(selectedId ? [selectedId] : []) });
    return null;
  }
  renderToStaticMarkup(React.createElement(Harness));
  return result;
}

function checkTraversal(sheet, nodes) {
  const options = { sheet, nodes, topics: topicIndex(sheet) };
  const graph = buildKeyboardNavigationGraph(options);
  const ids = nodes.map(n => n.id), index = buildIndex(nodes);
  assert.equal(graph.edges.size, ids.length);
  assert.deepEqual(new Set(graph.order), new Set(ids));
  const start = ids.includes(sheet.root.id) ? sheet.root.id : ids[0] ?? null;
  assert.equal(graph.entryId, start);
  for (const key of arrows) {
    for (const selection of [null, 'not-visible']) {
      assert.deepEqual(runtime(options, selection).destination(key, true), start ? { id: start, ids: [start] } : null);
    }
  }
  const live = new Map();
  for (const n of nodes) {
    const { destination } = runtime(options, n.id);
    const row = {};
    for (const key of arrows) {
      const next = destination(key, false);
      assert.ok(index.byId.has(next.id));
      assert.deepEqual(next.ids, [next.id]);
      if (ids.length > 1) assert.notEqual(next.id, n.id);
      row[key] = next.id;
    }
    live.set(n.id, row);
    for (const scale of [.02, .5, 1, 4]) {
      const camera = { x: 287, y: -312, scale };
      const at = world(screen(center(n), camera), camera);
      assert.equal(hitTopic(index, at, new Set(), null)?.id, n.id, sheet.title+' hit '+n.id);
    }
  }
  for (const edges of [graph.edges, live]) {
    for (const start of ids) {
      const seen = new Set([start]);
      for (const id of seen) for (const next of Object.values(edges.get(id))) seen.add(next);
      assert.equal(seen.size, ids.length, sheet.title+' from '+start);
    }
  }
  return graph;
}

const layouts = rustLayouts();
test('Rust and frontend skeleton catalogs match', () => {
  assert.equal(SKELETON_KEYS.length, 23);
  assert.deepEqual(layouts.slice(0,-1).map(([s]) => s.skeleton), SKELETON_KEYS);
});
for (const [sheet, {nodes}] of layouts) {
  test(sheet.title+': all-pairs traversal, hook and hit testing on native layout', () => {
    const graph = checkTraversal(sheet, nodes);
    if (sheet.title === 'Mixed') {
      assert.equal(graph.edges.get('tree').ArrowUp, 'org');
      assert.ok(graph.childKeys.get('org').has('ArrowDown'));
      assert.ok(graph.edges.has('south') && graph.edges.has('north'));
    } else assert.ok(!graph.edges.has('root-3-0'));
  });
}

test('placement control is mutually exclusive, preserves overrides and never creates topics', () => {
  const src = read('MindMapWorkspace.tsx');
  const study = read('../study/StudyWorkspace.tsx');
  assert.doesNotMatch(src, /mm-excerpt-placement-split|ReaderGlyph/);
  assert.match(study, /setSetting\(GLOBAL_EXCERPT_INSERTION_MODE_KEY, mode\)/);
  assert.match(study, /onSelectPlacement=\{mode=>\{\s*closeMenu\(\);\s*if\(mode!==insertionMode\)void changeGlobalInsertionMode\(mode\)/);
  assert.equal(resolveGlobalInsertionMode({}), 'sibling');
  assert.equal(resolveGlobalInsertionMode({ [GLOBAL_EXCERPT_INSERTION_MODE_KEY]: 'floating' }), 'floating');
  // Run the actual control and callbacks outside the editor. No creation or
  // history actions are supplied, so accidental calls fail immediately.
  const control = src.slice(src.indexOf('  const [lastBinaryDropMode'), src.indexOf('  const [sceneAppearance'));
  const title = src.slice(src.indexOf('  const nonBinaryPlacement'), src.indexOf('  return <div ref={host}'));
  const group = src.match(/<div\s+className="mm-placement-segments"[\s\S]*?<\/div>/)[0];
  const { render } = load(`
    import {excerptInsertionModes} from '../study/excerptInsertionModes';
    import {MapToolbarGlyph} from './MapToolbarGlyph';
    const t = (zh,en) => en, ChevronDown = 'svg';
    let state;
    function useState(initial) { return [state ?? initial, mode => {state=mode}]; }
    function useEffect(fn) { fn(); }
    export function render(props){ ${control} ${title} return (${group}); }
  `);
  const verify = (props, mode) => {
    const { props: group } = render(props);
    assert.equal(group.role, 'group');
    const buttons = group.children.filter(Boolean).map(el => el.props);
    assert.deepEqual(buttons.filter(b => b['aria-pressed']).map(b => b['data-placement-option']), [mode]);
    return buttons;
  };
  const standalone = verify({}, 'sibling');
  assert.equal(standalone.length, 2);
  standalone[1].onClick();
  verify({}, 'child')[0].onClick();
  verify({}, 'sibling');
  const props = { studySetId:'study', insertionMode:'child', onPickPlacement(){},
    onSelectPlacement(mode) { this.insertionMode = mode; } };
  verify(props, 'child');
  for (const override of ['root','floating']) {
    props.insertionMode = override;
    assert.equal(verify(props, 'child')[2]['data-placement-override'], override);
  }
  verify(props, 'child')[0].onClick();
  assert.equal(props.insertionMode, 'sibling');
  verify(props, 'sibling');
  const css = read('editor.css');
  assert.match(css, /\[data-placement-option\]\[aria-pressed=true\]\{background:var\(--primary-btn-bg\);color:var\(--primary-btn-fg\)/);
  assert.match(css, /button:not\(\[data-placement-option\]\) span/);
});

test('explicit live child/sibling actions still create one topic without modifying the input', () => {
  const sheet = sheetOf(topic('root', topic('a')));
  for (const kind of ['child','sibling']) {
    const result = planMapAction({ sheets:[sheet] }, {sheetId:sheet.id, ids:['a']}, kind, { value:kind });
    const r = result.workbook.sheets[0].root;
    assert.equal((kind === 'child' ? r.children[0].children[0] : r.children[1]).id, result.ids[0]);
    assert.equal(topicIndex(sheet).size, 2);
    assert.equal(topicIndex(result.workbook.sheets[0]).size, 3);
  }
  const canvas = read('GraphSurface.tsx');
  for (const action of ['onAddChild','onAddSibling','onAddSiblingBefore','onAddParent']) assert.ok(canvas.includes('props.'+action));
});

function fixture() {
  const sheet = sheetOf(topic('root', topic('p',topic('a',topic('leaf'))), topic('b'), topic('c')), topic('f'));
  const nodes = [node('root',-350,0), node('p',-160,-120,'root'), node('a',0,-150,'p'),
    node('leaf',200,-150,'a'), node('b',0,0,'root'), node('c',0,150,'root'), node('f',400,0)];
  const index = buildIndex(nodes), topics = topicIndex(sheet);
  const resolve = (id,dropMode,at,options={}) => resolveDropTarget({
    sheet, id, dropMode, at, scale:1, index, shown:index, topics, forbidden:draggedSubtree(id,topics),
    previous:null,capabilities:{reparent:true,reorder:true}, ...options,
  });
  return {sheet,nodes,index,topics,resolve};
}

test('child mode owns all edges, corners and zoom-adjusted halo, expands and clears position', () => {
  const { sheet, topics, resolve } = fixture();
  const b = topics.get('b'), f = topics.get('f');
  b.collapsed = true;
  f.position = {x:440,y:18};
  for (const scale of [.5,1,2,4]) {
    for (const x of [0,40,80,80+32/scale]) for (const y of [0,18,36]) {
      assert.deepEqual(resolve('f','child',{x,y},{scale}), {drop:{target:'b',side:'child'},inTargetHalo:true});
    }
    assert.equal(resolve('f','child',{x:81+32/scale,y:18},{scale}).inTargetHalo, false);
  }
  assert.ok(moveTopic(sheet,'f','b'));
  assert.equal(b.collapsed,false);
  assert.equal(b.children[0],f);
  assert.equal(f.position,null);
  assert.equal(sheet.floating.length,0);
});

test('root fallback, suppressed halos and forbidden subtrees never detach or create cycles', () => {
  const { sheet, resolve, topics } = fixture();
  sheet.options.freePosition = true;
  const suppressed = { drop:null,inTargetHalo:true };
  assert.deepEqual(resolve('a','sibling',{x:-350,y:12}).drop,{side:'child',target:'root'});
  assert.deepEqual(resolve('b','sibling',{x:-370,y:12}),suppressed);
  assert.deepEqual(resolve('a','child',{x:-180,y:-120}),suppressed);
  assert.deepEqual(resolve('p','sibling',{x:45,y:-10}),suppressed);
  for (const mode of ['sibling','child']) {
    assert.deepEqual(resolve('a',mode,{x:30,y:10},{capabilities:{reparent:false,reorder:false}}),suppressed);
    for (const x of [0,200]) assert.equal(resolve('a',mode,{x,y:-150}).drop,null);
    assert.equal(resolve('root',mode,{x:0,y:0}).drop,null);
  }
  assert.deepEqual(draggedSubtree('p',topics),new Set(['p','a','leaf']));
  const before = structuredClone(sheet);
  assert.equal(moveTopic(sheet,'a','leaf'),false);
  assert.equal(reorderTopic(sheet,'a','leaf','after'),false);
  assert.deepEqual(sheet,before);
  assert.match(read('GraphSurface.tsx'),/!inTargetHalo\s*&&\s*!nodeAt\(p\)/);
});

test('direct hit beats sticky previous target; near equidistant halos retain it', () => {
  const {resolve,index} = fixture();
  const shown = buildIndex([index.byId.get('b'),node('c',0,39,'root')]);
  assert.equal(resolve('a','sibling',{x:40,y:39.2},{shown,previous:'b'}).drop.target,'c');
  assert.equal(resolve('a','child',{x:40,y:38},{shown,previous:'b'}).drop.target,'b');
});

test('cross-parent before/centre/after, adjacent suppression and opposite-half swap', () => {
  for (const [y,side] of [[-20,'before'],[0,'before'],[18,'after'],[36,'after'],[60,'after']]) {
    const {sheet,resolve,topics} = fixture();
    const {drop} = resolve('a','sibling',{x:40,y});
    assert.equal(drop.side,side);
    assert.ok(reorderTopic(sheet,'a','b',side));
    const ids=sheet.root.children.map(t=>t.id);
    assert.equal(ids.indexOf('a'),ids.indexOf('b')+(side==='before'?-1:1));
    assert.equal(topics.get('a').position,null);
  }
  const {sheet,resolve}=fixture();
  for (const [id,y,side] of [['p',1,'before'],['c',36,'after']]) {
    assert.deepEqual(resolve(id,'sibling',{x:30,y}),{drop:null,inTargetHalo:true});
    assert.equal(reorderTopic(sheet,id,'b',side),false);
  }
  assert.ok(reorderTopic(sheet,'p','b',resolve('p','sibling',{x:30,y:30}).drop.side));
  assert.deepEqual(sheet.root.children.map(t=>t.id),['b','p','c']);
});

test('all skeleton axes, including reversed centre drops, agree with the painted edge', () => {
  const {resolve,index} = fixture(), b=index.byId.get('b');
  for(const skeleton of SKELETON_KEYS) for(const side of [-1,1]) {
    index.byId.get('root').resolvedSkeleton=skeleton;
    b.side=side;
    const horizontal=/^(organization|timelineHorizontal|fishbone)/.test(skeleton)||['matrix','treeTableVertical'].includes(skeleton);
    const reverse=skeleton==='fishboneRight'||(skeleton==='counterclockwise'?side>0:['clockwise','mindmap'].includes(skeleton)&&side<0);
    for(const d of [-8,0,8]) {
      const {drop}=resolve('a','sibling',{x:40+(horizontal?d:0),y:18+(horizontal?0:d)});
      assert.equal(drop.horizontal,horizontal);
      assert.equal(drop.side,d && (d<0)!==reverse?'before':'after');
      assert.equal(drop.leading,d===0?reverse:d<0);
    }
  }
});

test('floating slots ignore the complete moving subtree, avoid other cards and support re-positioning', () => {
  for(const sign of [-1,1]) {
    const {sheet,resolve,nodes,index,topics}=fixture();
    const at={x:440,y:18+sign};
    const layout=buildIndex([...nodes.filter(n=>n.id!=='leaf'),node('leaf',400,sign*60,'a')]);
    const {drop}=resolve('a','sibling',at,{index:layout});
    assert.deepEqual(drop.floatingPosition,{x:440,y:18+sign*60});
    assert.ok(reorderTopic(sheet,'a','f',drop.side,drop.floatingPosition));
    const crowded=buildIndex([...index.byId.values(),node('obstacle',400,sign*60)]);
    const next=resolve('a','sibling',at,{index:crowded}).drop;
    assert.deepEqual(next.floatingPosition,{x:440,y:18+sign*120});
    assert.ok(reorderTopic(sheet,'a','f',next.side,next.floatingPosition));
    assert.deepEqual(topics.get('a').position,next.floatingPosition);
    assert.deepEqual(sheet.floating.map(t=>t.id),sign<0?['a','f']:['f','a']);
  }
  for(const pos of [null,{x:NaN,y:0},{x:110,y:54}]) {
    const {sheet,topics}=fixture();
    topics.get('f').position=pos;
    topics.get('a').position={x:-777,y:50};
    assert.ok(reorderTopic(sheet,'a','f','before'));
    assert.deepEqual(topics.get('a').position,Number.isFinite(pos?.x)?{x:110,y:-10}:null);
  }
});

test('child preview clears the target, visible children and nearby cards on every outward axis', () => {
  for(const skeleton of ['tree','organizationUp','right','left','mindmap']) {
    const b=node('b',0,0,'r',skeleton);
    const cue=(children,index)=>dropCue(b,{target:'b',side:'child'},undefined,center(b),1,children,index);
    const initial=cue([]), {slot,vertical}=initial;
    const children=[0,1,-1].map(i=>node('child'+i,slot.x-17+(vertical?i*90:0),slot.y-9+(vertical?0:i*46),'b'));
    const shifted=cue(children);
    assert.ok(children.some(n=>intersects(n,slot)));
    for (const n of [b,...children]) assert.ok(!intersects(n,shifted.slot), skeleton);
    assert.equal(shifted.slot.width,46);
    assert.equal(shifted.slot.height,18);
    const other={...shifted.slot,id:'other'};
    const next=cue(children,buildIndex([b,...children,other]));
    for(const n of [b,...children,other]) assert.ok(!intersects(n,next.slot));
    const motion=new GraphSurfaceTransient();
    motion.targets(0,false,null,'a',initial);
    motion.targets(.06,false,null,'a',shifted);
    assert.deepEqual(motion.cue.slot,shifted.slot);
  }
});

test('dwell and cancellation only affect the layout and canvas index, never the workbook', () => {
  const sheet=sheetOf(topic('root',topic('b',topic('nested',topic('leaf')))));
  const b=sheet.root.children[0],nested=b.children[0];
  b.collapsed=nested.collapsed=true;
  const original=structuredClone(sheet);
  function project(springExpanded){
    let result;
    function Harness(){
      result=useMapWorkspaceProjection({sheet,springExpanded,selectedIds:['b'],query:'',search:false,filterIds:null,focusBranch:null});
      return null;
    }
    renderToStaticMarkup(React.createElement(Harness));
    return result;
  }
  const expanded=project(new Set(['b','nested']));
  assert.equal(expanded.selected,b);
  for(const id of ['b','nested']){
    assert.equal(expanded.indexedTopics.get(id).collapsed,false);
    assert.equal(expanded.indexedTopics.get(id),topicIndex(expanded.layoutSheet).get(id));
  }
  const cancelled=project(null);
  assert.equal(cancelled.layoutSheet,sheet);
  assert.equal(cancelled.indexedTopics.get('b').collapsed,true);
  assert.deepEqual(sheet,original);
  const canvas=read('GraphSurface.tsx');
  const dwell=canvas.slice(canvas.indexOf('  useGraphDragMotion({'),canvas.indexOf('  function badgeAt'));
  assert.match(dwell,/onSpringExpandTopic/);
  assert.doesNotMatch(dwell,/onToggleCollapse/);
});

test('a single move edit reveals only the destination path and undo restores both position and collapse', () => {
  // Exercise WorkbookEditor’s actual edit boundary, substituting only the history sink.
  const src=read('MindMapWorkspace.tsx');
  const take=(start,end)=>src.slice(src.indexOf('  function '+start+'('),src.indexOf('  function '+end+'('));
  const {run}=load(`
    import {entries} from './workbookEditing';
    export function run(sheet,move){
      const book={current:{sheets:[sheet]}}, activeSelection={current:{sheetId:sheet.id}}, past=[], selected=[];
      function recordEdit(before,next){past.push(before);book.current=next;}
      function selectMoved(id){selected.push(id);}
      ${take('edit','commitCodeSheet')}
      ${take('revealAncestors','insertTopic')}
      ${take('moveAndSelect','moveFloating')}
      moveAndSelect('a',move,['移动主题','Move Topic']);
      return {past,selected,current:book.current.sheets[0],undo:()=>past.pop().sheets[0]};
    }
  `);
  const sheet=sheetOf(topic('root',topic('p',topic('a')),topic('b',topic('nested',topic('leaf'))),topic('other')));
  for(const id of ['b','nested','other']) topicIndex(sheet).get(id).collapsed=true;
  const original=structuredClone(sheet);
  for(const move of [s=>moveTopic(s,'a','nested'),s=>reorderTopic(s,'a','leaf','after')]){
    const result=run(sheet,move), topics=topicIndex(result.current);
    assert.deepEqual(result.selected,['a']);
    assert.equal(result.past.length,1);
    assert.deepEqual(topics.get('nested').children.map(n=>n.id),['leaf','a']);
    assert.equal(topics.get('b').collapsed,false);
    assert.equal(topics.get('nested').collapsed,false);
    assert.equal(topics.get('other').collapsed,true);
    assert.deepEqual(result.undo(),original);
    assert.equal(result.past.length,0);
  }
  const noop=run(sheet,s=>moveTopic(s,'a','p'));
  assert.equal(noop.current,sheet);
  assert.deepEqual(noop.past,[]);
  assert.deepEqual(noop.selected,[]);
});

test('frame zero cues distinguish child slot from capped sibling bar', () => {
  for (const s of ['tree','treeLeft','timelineVertical','organization']) {
    const n=node('b',0,0,'r',s);
    const cue=dropCue(n,{target:'b',side:'child'},undefined,center(n),1);
    assert.equal(cue.slot.width,46);
    assert.equal(cue.slot.height,18);
    assert.ok(cue.to.y>n.height);
    const motion=new GraphSurfaceTransient();
    motion.targets(0,false,null,'a',cue);
    assert.ok(motion.cue.alpha>=.55);
    assert.equal(motion.telemetry().dragGhostOpacity,.34);
    const bar=dropCue(n,{target:'b',side:'after',leading:false,horizontal:false},undefined,center(n),2);
    motion.targets(.1,false,null,'a',bar);
    assert.equal(motion.cue.slot,null);
    assert.ok(motion.cue.alpha>=.55);
    const dots=[],strokes=[];
    const ctx=new Proxy({arc(x,y,r){dots.push(r)},stroke(){strokes.push([this.strokeStyle,this.lineWidth])},
      save(){this.saved=[this.strokeStyle,this.lineWidth]},restore(){[this.strokeStyle,this.lineWidth]=this.saved}},
      {get:(obj,key)=>obj[key]??(()=>{})});
    paintDropCue(ctx,motion.cue,2,'blue','paper');
    assert.deepEqual(dots,[1.5,1.5]);
    assert.deepEqual(strokes,[['paper',2.25],['blue',1.25],['paper',1],['paper',1],['blue',.75]]);
    motion.targets(.4,false,null,'a',null);
    assert.equal(motion.telemetry().dragGhostOpacity,.65);
  }
});

test('empty, one/two nodes, filtered-out root, wrap and Shift extension', () => {
  const sheet=sheetOf(topic('root',topic('a')));
  const r=node('root',0,0), a=node('a',200,0,'root');
  for(const nodes of [[],[r],[a],[r,a]]) checkTraversal(sheet,nodes);
  const {destination}=runtime({sheet,nodes:[r,a]},'root');
  assert.deepEqual(destination('ArrowRight',true),{id:'a',ids:['root','a']});
  assert.equal(destination('Enter',false),null);
  const b=node('b',400,0);
  sheet.floating.push(topic('b'));
  const {edges}=checkTraversal(sheet,[b,a,r]);
  assert.equal(edges.get('b').ArrowRight,'root');
  assert.equal(edges.get('root').ArrowLeft,'b');
});

test('native matrix interiors, timeline returns, paired ribs and tree precedence', () => {
  const graphFor = skeleton => {
    const [sheet, {nodes}] = layouts.find(([s]) => s.skeleton===skeleton);
    return buildKeyboardNavigationGraph({sheet,nodes}).edges;
  };
  for (const s of ['matrix','matrixColumn']) {
    const edges=graphFor(s);
    const [before,after]=s==='matrix'?['root-3','root-5']:['root-1','root-7'];
    const [above,below]=s==='matrix'?['root-1','root-7']:['root-3','root-5'];
    assert.deepEqual(edges.get('root-4'),{ArrowUp:above,ArrowDown:below,ArrowLeft:before,ArrowRight:after});
    assert.equal(edges.get('root-0')[s==='matrix'?'ArrowUp':'ArrowLeft'],'root');
  }
  const h=graphFor('timelineHorizontal'), v=graphFor('timelineVertical');
  assert.equal(h.get('root-1').ArrowDown,'root');
  assert.equal(h.get('root-0').ArrowUp,'root');
  assert.equal(v.get('root-1').ArrowRight,'root');
  assert.equal(v.get('root-0').ArrowLeft,'root');
  for(const s of ['fishboneLeft','fishboneRight']){
    const edges=graphFor(s);
    assert.equal(edges.get('root-0').ArrowUp,'root-1');
    assert.equal(edges.get('root-1').ArrowDown,'root-0');
    assert.equal(edges.get('root-0')[s==='fishboneLeft'?'ArrowRight':'ArrowLeft'],'root-2');
    assert.equal(edges.get('root-1')[s==='fishboneLeft'?'ArrowLeft':'ArrowRight'],'root');
  }
  for(const s of ['tree','treeLeft']){
    const edges=graphFor(s);
    assert.equal(edges.get('root-1').ArrowDown,'root-2');
    assert.ok(edges.get('root-1')[s==='tree'?'ArrowRight':'ArrowLeft'].startsWith('root-1-'));
  }
});

test('mixed organization inside radial layout uses its own axis before a radial sibling', () => {
  const sheet=sheetOf(topic('root',topic('org',topic('child')),topic('sibling')));
  const nodes=[node('root',0,0,null,'mindmap'),node('org',240,0,'root','organization'),
    node('child',240,180,'org'), node('sibling',240,360,'root')];
  const graph=checkTraversal(sheet,nodes);
  assert.equal(graph.edges.get('org').ArrowDown,'child');
  assert.equal(graph.edges.get('child').ArrowUp,'org');
  assert.deepEqual([...graph.childKeys.get('org')],['ArrowDown']);
});

test('spatial fallback crosses the former cone dead zone and isolated clusters stay connected', () => {
  const sheet=sheetOf(topic('root'),topic('across'),topic('far'));
  const {edges}=buildKeyboardNavigationGraph({sheet,nodes:[node('root',0,0),node('across',.75,100),node('far',600,0)]});
  assert.equal(edges.get('root').ArrowRight,'across');
  const islands=[];
  for(let g=0;g<5;g++) for(let i=0;i<4;i++){
    islands.push(node('island-'+g+'-'+i,g*2500+(i%2)*200,g*1700+Math.floor(i/2)*100));
  }
  checkTraversal(sheetOf(...islands.map(n=>topic(n.id))),islands);
});

test('64-unit bucket padding covers disclosure and add across negative cell boundaries', () => {
  for(const offset of [-400,0,400]){
    const n={...node('card',offset+75,0),childCount:150,descendantCount:150,collapsed:true};
    const index=buildIndex([n]);
    for(const handle of [collapseHandle(n),quickAddRect(n)]){
      assert.ok(index.near({x:handle.x+handle.width+3,y:center(handle).y}).includes(n));
    }
  }
  const a=node('a',0,0),b={...node('b',0,0),depth:2};
  const index=buildIndex([a,b,{...node('large',500,500),width:90000}]);
  assert.deepEqual(index.near({x:Infinity,y:0}),[]);
  assert.deepEqual(index.near({x:5,y:NaN}),[]);
  assert.equal(hitTopic(index,center(a),new Set(),null),b);
  assert.equal(hitTopic(index,center(a),new Set(['a']),'b'),a);
});

test('SCC repair restores the missing incoming edge of a spatially isolated card', () => {
  // With spatial scoring and boundary wrap alone, 1,4,0,3 form a sink.
  // Node 2 can exit to 1 and 3 but cannot be reached from any of them.
  const positions=[[1200,500],[100,100],[500,1000],[1300,1100],[1000,200]];
  const nodes=positions.map(([x,y],i)=>node(String(i),x,y));
  checkTraversal(sheetOf(...nodes.map(n=>topic(n.id))),nodes);
});
