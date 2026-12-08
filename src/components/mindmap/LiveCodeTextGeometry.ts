import { indexCodeDocument, liveCodeInputSelector } from "./LiveCodeDocument";

type Box = {x:number; y:number; width:number; height:number};
interface VisualRow extends Box {start:number; end:number; tail:string}

const limits = {lines:160, characters:4096, rangeReads:16000, textNodes:8192};
const box = (r:DOMRectReadOnly): Box => ({x:r.x,y:r.y,width:r.width,height:r.height});
const right = (r:Box) => r.x+r.width;
const bottom = (r:Box) => r.y+r.height;
const px = (text:string) => Number.parseFloat(text) || 0;

function intersect(a:Box,b:Box,clipX=true,clipY=true): Box {
  const x=clipX?Math.max(a.x,b.x):a.x, y=clipY?Math.max(a.y,b.y):a.y;
  return {x,y,width:Math.max(0,(clipX?Math.min(right(a),right(b)):right(a))-x),
    height:Math.max(0,(clipY?Math.min(bottom(a),bottom(b)):bottom(a))-y)};
}

function scrollbars(e:HTMLElement,style:CSSStyleDeclaration) {
  return {width:Math.max(0,e.offsetWidth-e.clientWidth-px(style.borderLeftWidth)-px(style.borderRightWidth)),
    height:Math.max(0,e.offsetHeight-e.clientHeight-px(style.borderTopWidth)-px(style.borderBottomWidth))};
}

function clippedBounds(element:HTMLElement,view:Window): Box {
  const vp=view.visualViewport;
  let clip:Box={x:vp?.offsetLeft??0,y:vp?.offsetTop??0,width:vp?.width??view.innerWidth,height:vp?.height??view.innerHeight};
  for(let el:HTMLElement|null=element;el;el=el.parentElement){
    const s=view.getComputedStyle(el);
    if(s.display==="none"||s.visibility==="hidden"||s.visibility==="collapse"||Number(s.opacity)===0)return {x:0,y:0,width:0,height:0};
    const x=s.overflowX!=="visible",y=s.overflowY!=="visible";
    if(x||y){
      const r=el.getBoundingClientRect(),sx=el.offsetWidth?r.width/el.offsetWidth:1,sy=el.offsetHeight?r.height/el.offsetHeight:1;
      const bars=scrollbars(el,s);
      // clientLeft includes a left-side scrollbar in a right-to-left scroll port.
      const left=Math.max(px(s.borderLeftWidth),el.clientLeft);
      const content={x:r.x+left*sx,y:r.y+el.clientTop*sy,
        width:Math.max(0,r.width-(px(s.borderLeftWidth)+px(s.borderRightWidth)+bars.width)*sx),
        height:Math.max(0,r.height-(px(s.borderTopWidth)+px(s.borderBottomWidth)+bars.height)*sy)};
      clip=intersect(clip,content,x,y);
    }
  }
  return clip;
}

function font(s:CSSStyleDeclaration) {
  return {fontFamily:s.fontFamily,fontSize:px(s.fontSize),fontWeight:s.fontWeight,fontStyle:s.fontStyle,
    wordSpacing:s.wordSpacing,fontKerning:s.fontKerning,fontVariantEastAsian:s.fontVariantEastAsian,
    lineHeight:s.lineHeight,lineHeightPx:s.lineHeight.endsWith("px")?px(s.lineHeight):null,letterSpacing:s.letterSpacing,
    textAutospace:s.getPropertyValue("text-autospace"),fontFeatureSettings:s.fontFeatureSettings,
    fontVariantLigatures:s.fontVariantLigatures,tabSize:s.tabSize,whiteSpace:s.whiteSpace,wordBreak:s.wordBreak,
    overflowWrap:s.overflowWrap,hangingPunctuation:s.getPropertyValue("hanging-punctuation")};
}

function utf16PairEnd(node:Text,start:number) {
  const value=node.substringData(start,2);
  return start+(value.length===2&&value.codePointAt(0)!>0xffff?2:1);
}

function locateEditor(root:HTMLElement,view:Window) {
  const own=root.closest<HTMLElement>(".lc-scroll")??root.closest<HTMLElement>(".lc-pane")?.querySelector<HTMLElement>(".lc-scroll");
  const candidates=own?[own]:root.querySelectorAll<HTMLElement>(".lc-pane .lc-scroll");
  let active:HTMLElement|undefined;
  for(const item of candidates){
    const bounds=clippedBounds(item,view);
    if(!item.isConnected||!bounds.width||!bounds.height||!item.getClientRects().length)continue;
    if(active)throw new Error("Several visible Live Code editors match this snapshot root");
    active=item;
  }
  const fields=active?.querySelectorAll<HTMLElement>(liveCodeInputSelector);
  const pane=active?.closest<HTMLElement>(".lc-pane");
  if(!active||!pane||fields?.length!==1)
    throw new Error("One mounted, enabled Live Code text editor is required for geometry");
  const editable=fields[0];
  if(!editable.isContentEditable||!editable.children.length)throw new Error("The Live Code editing surface is read-only or has no mounted lines");
  return {scroll:active,pane,editable};
}

function selectionGeometry(editable:HTMLElement,model:ReturnType<typeof indexCodeDocument>) {
  const s=editable.ownerDocument.getSelection();
  if(!s?.rangeCount||!s.anchorNode||!s.focusNode)return null;
  const anchorInEditor=editable.contains(s.anchorNode),focusInEditor=editable.contains(s.focusNode);
  if(!anchorInEditor&&!focusInEditor)return null;
  const anchor=anchorInEditor?model.offsetOf(s.anchorNode,s.anchorOffset):null;
  const focus=focusInEditor?model.offsetOf(s.focusNode,s.focusOffset):null;
  return {anchor,focus,anchorInEditor,focusInEditor,insideEditor:anchorInEditor&&focusInEditor,
    anchorNodeOffset:s.anchorOffset,focusNodeOffset:s.focusOffset,rangeCount:s.rangeCount,collapsed:s.isCollapsed,
    direction:anchor===null||focus===null?null:s.isCollapsed?"none":anchor>focus?"backward":"forward"};
}

/** Measures the real editing surface without changing its DOM, selection, focus or composition. */
export function readLiveCodeTextGeometry(root:HTMLElement) {
  const doc=root.ownerDocument,view=doc.defaultView;
  if(!view||!root.isConnected)throw new Error("The Live Code snapshot root is detached");
  const {scroll,pane,editable}=locateEditor(root,view);
  const clip=clippedBounds(editable,view),children=editable.children,total=children.length;
  const elementAt=(i:number)=>children.item(i) as HTMLElement;
  const first=elementAt(0).getBoundingClientRect(),last=elementAt(total-1).getBoundingClientRect();
  const content:Box={x:first.left,y:first.top,width:first.width,height:Math.max(0,last.bottom-first.top)};
  const visibleContent=intersect(content,clip);
  if(!visibleContent.width||!visibleContent.height)throw new Error("The Live Code body is clipped from the snapshot");
  const ms=view.getComputedStyle(editable),ss=view.getComputedStyle(scroll),textStyle=font(ms);
  // Use the same logical-line and hard-LF map as editing, including nested syntax/optical spans.
  const model=indexCodeDocument(editable),selection=selectionGeometry(editable,model);
  const paper=editable.closest<HTMLElement>(".lc-paper")??editable,matrix=view.getComputedStyle(paper).transform;
  const yScale=matrix==="none"?1:new DOMMatrixReadOnly(matrix).m22;
  const pitch=Math.abs(yScale)*(px(ms.lineHeight)||px(ms.fontSize));

  let lo=0,hi=total;
  while(lo<hi){
    const mid=Math.floor((lo+hi)/2);
    if(elementAt(mid).getBoundingClientRect().bottom<=clip.y)lo=mid+1;else hi=mid;
  }
  const firstVisible=lo;
  const range=doc.createRange(),styles:ReturnType<typeof font>[]=[];
  const styleIds=new Map<Element,number>(),styleKeys=new Map<string,number>();
  function styleID(element:Element) {
    const found=styleIds.get(element);
    if(found!==undefined)return found;
    const value=font(view!.getComputedStyle(element)),key=JSON.stringify(value);
    let id=styleKeys.get(key);
    if(id===undefined){id=styles.length;styles.push(value);styleKeys.set(key,id);}
    styleIds.set(element,id);
    return id;
  }

  let reads=0,nodeCount=0,characterCount=0;
  let limited:string|null=null;
  function glyph(node:Text,offset:number,end:number) {
    if(++reads>limits.rangeReads){limited="rangeReads";return [];}
    range.setStart(node,offset);range.setEnd(node,end);
    return Array.from(range.getClientRects(),box);
  }
  function addRow(rows:VisualRow[],r:Box,start:number,end:number,tail:string) {
    const center=r.y+r.height/2;
    let row=rows[rows.length-1];
    if(!row||Math.abs(row.y+row.height/2-center)>pitch*.48){
      rows.push({...r,start,end,tail});return;
    }
    const x=Math.min(row.x,r.x),y=Math.min(row.y,r.y);
    row.width=Math.max(right(row),right(r))-x;row.height=Math.max(bottom(row),bottom(r))-y;
    row.x=x;row.y=y;row.start=Math.min(row.start,start);row.end=Math.max(row.end,end);
    row.tail=Array.from(row.tail+tail).slice(-12).join("");
  }

  const onScreen=(b:Box)=>b.height>0&&bottom(b)>clip.y&&b.y<bottom(clip)&&b.x<=right(clip)&&right(b)>=clip.x;
  const lines:{line:number;documentStart:number;sourceLength:number;rect:Box;visualRows:VisualRow[];
    ranges:number[][];ambiguousRowOffsets:number[][];complete:boolean;placeholder:boolean}[]=[];
  for(let i=firstVisible;i<total;i++){
    const element=elementAt(i),r=box(element.getBoundingClientRect());
    if(r.y>=bottom(clip))break;
    if(limited)break;
    if(lines.length>=limits.lines){limited="lines";break;}
    if(!element.classList.contains("lc-line"))throw new Error("Unexpected node in the editable Live Code line tree");
    const documentStart=model.offsetOf(element,0),documentEnd=model.offsetOf(element,element.childNodes.length);
    if(documentStart===null||documentEnd===null||documentEnd<documentStart)
      throw new Error("A visible Live Code line could not be mapped to UTF-16 source offsets");
    const length=documentEnd-documentStart;
    const walker=doc.createTreeWalker(element,4 /* SHOW_TEXT */),rows:VisualRow[]=[],ranges:number[][]=[],ambiguousRowOffsets:number[][]=[];
    // Empty lines have a real BR caret stop. A literal U+200B is regular editable text.
    const emptyBreak=length===0?element.querySelector<HTMLBRElement>("br:not([data-livecode-ignore])"):null;
    const placeholder=!!emptyBreak&&!emptyBreak.closest("[data-livecode-ignore]");
    if(emptyBreak&&placeholder){
      range.selectNode(emptyBreak);
      for(const area of Array.from(range.getClientRects(),box).filter(onScreen))addRow(rows,area,0,0,"");
    }
    for(let leaf=walker.nextNode();leaf&&!limited;leaf=walker.nextNode()){
      if(++nodeCount>limits.textNodes){limited="textNodes";break;}
      const node=leaf as Text,count=node.length;
      if(!count||node.parentElement?.closest("[data-livecode-ignore],script,style"))continue;
      const nodeStart=model.offsetOf(node,0),nodeEnd=model.offsetOf(node,count);
      if(nodeStart===null||nodeEnd===null||nodeStart<documentStart||nodeEnd>documentEnd)
        throw new Error("An inline Live Code text run is outside its logical line");
      const lastStart=count>1&&/[\uDC00-\uDFFF]/.test(node.substringData(count-1,1))&&
        /[\uD800-\uDBFF]/.test(node.substringData(count-2,1))?count-2:count-1;
      if(!glyph(node,lastStart,count).some(b=>bottom(b)>clip.y))continue;
      let start=0;
      // Skip long wrapped prefixes above the viewport without measuring each hidden character.
      if(r.y<clip.y){
        let a=0,b=count;
        while(a<b&&!limited){
          let mid=Math.floor((a+b)/2);
          if(mid>0&&/[\uDC00-\uDFFF]/.test(node.substringData(mid,1))&&/[\uD800-\uDBFF]/.test(node.substringData(mid-1,1)))mid--;
          const end=utf16PairEnd(node,mid);
          if(glyph(node,mid,end).some(rect=>bottom(rect)>clip.y))b=mid;else a=end;
        }
        start=a;
      }
      let pastViewport=false;
      for(let pos=start;pos<count&&!limited;){
        const end=utf16PairEnd(node,pos),rects=glyph(node,pos,end);
        if(rects.length&&rects.every(b=>b.y>=bottom(clip))){pastViewport=true;break;}
        const visible=rects.filter(onScreen);
        if(visible.length){
          if(++characterCount>limits.characters){limited="characters";break;}
          const startOffset=model.offsetOf(node,pos),endOffset=model.offsetOf(node,end);
          if(startOffset===null||endOffset===null)throw new Error("A visible Live Code range has no source offsets");
          const s=startOffset-documentStart,e=endOffset-documentStart,face=styleID(node.parentElement??element);
          for(const area of visible)ranges.push([s,e,area.x,area.y,area.width,area.height,face]);

          // WebKit may return a zero-width upstream caret and the character's real
          // advance on the next row. Resolve before clipping, even when that next row is hidden.
          const advance=rects.filter(area=>area.width>0&&area.height>0);
          const anchors=advance.length?advance:rects.filter(area=>area.height>0).slice(-1);
          const main=anchors.reduce<Box|undefined>((best,area)=>
            !best||area.width*area.height>best.width*best.height?area:best,undefined);
          if(main){
            const center=main.y+main.height/2;
            const assigned=anchors.filter(area=>Math.abs(area.y+area.height/2-center)<=pitch*.48);
            if(assigned.length!==anchors.length)ambiguousRowOffsets.push([s,e]);
            let token=advance.length?model.text.slice(startOffset,endOffset):"";
            for(const area of assigned){
              if(!onScreen(area))continue;
              addRow(rows,area,s,e,token);
              token="";
            }
          }
        }
        pos=end;
      }
      if(pastViewport)break;
    }
    lines.push({line:i+1,documentStart,sourceLength:length,rect:r,visualRows:rows,ranges,ambiguousRowOffsets,complete:limited===null,placeholder});
  }
  return {
    coordinateSpace:"client CSS pixels",offsets:"half-open UTF-16 offsets from the beginning of each logical line",
    rangeColumns:["start","end","x","y","width","height","fontStyleIndex"],
    rangeMeaning:"Raw visible DOM fragments can include zero-width caret boxes on adjacent soft-wrapped rows. Visual rows use positive-width advances when present. Offsets with positive boxes on multiple rows are listed as ambiguous and attributed to the largest box. DOM layout bounds do not measure glyph ink.",
    fontFamilyMeaning:"Resolved CSS family lists; the browser does not expose the selected fallback face per character through DOM Ranges.",
    surface:"contenteditable",pane:box(pane.getBoundingClientRect()),scroll:box(scroll.getBoundingClientRect()),
    editable:box(editable.getBoundingClientRect()),textArea:content,visibleTextArea:visibleContent,clip,
    selection,selectionOffsets:"UTF-16 from document start, including one LF between logical lines",
    editorHasFocus:editable.contains(doc.activeElement),
    dpr:view.devicePixelRatio,fontStatus:doc.fonts.status,computedEditable:textStyle,styles,
    textInsets:{top:px(ms.paddingTop),right:px(ms.paddingRight),bottom:px(ms.paddingBottom),left:px(ms.paddingLeft)},
    paperTransform:matrix,integralPitch:scroll.hasAttribute("data-integral-pitch"),fullClosingCell:scroll.hasAttribute("data-full-closing-cell"),
    scrollbar:{...scrollbars(scroll,ss),scrollTop:scroll.scrollTop,scrollLeft:scroll.scrollLeft,
      clientWidth:scroll.clientWidth,clientHeight:scroll.clientHeight,scrollWidth:scroll.scrollWidth,scrollHeight:scroll.scrollHeight,
      overflowX:ss.overflowX,overflowY:ss.overflowY},
    sourceUnits:model.text.length,totalLogicalLines:total,limited,lines
  };
}
