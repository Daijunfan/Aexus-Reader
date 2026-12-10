import katex from "katex";
import type { Box } from "./GraphSurfaceGeometry";

type Context = CanvasRenderingContext2D;
type Glyph = { type:"glyph"; x:number; y:number; text:string; font:string };
type Rule = { type:"rule"; x:number; y:number; width:number; thickness:number };
type Piece = Glyph | Rule;
type Row = { width:number; ascent:number; descent:number; pieces:Piece[] };
type Placed = { row:Row; x:number; y:number };

const cache = new Map<string,Row>();
const family = '"STIX Two Math","Cambria Math","Times New Roman",serif';

function assemble(children:Placed[], width:number):Row {
  const result:Row = { width, ascent:0, descent:0, pieces:[] };
  for(const {row,x,y} of children){
    result.ascent=Math.max(result.ascent,row.ascent-y);
    result.descent=Math.max(result.descent,row.descent+y);
    for(const piece of row.pieces)result.pieces.push({...piece,x:x+piece.x,y:y+piece.y});
  }
  return result;
}

function glyph(ctx:Context, text:string, size:number, style=""):Row {
  const font=(style?style+" ":"")+size+"px "+family;
  ctx.font=font;
  const m=ctx.measureText(text);
  return {width:m.width,ascent:Math.max(size*.53,m.actualBoundingBoxAscent||0),descent:Math.max(size*.1,m.actualBoundingBoxDescent||0),
    pieces:[{type:"glyph",font,text,x:0,y:0}]};
}

function layout(ctx:Context, node:Element, size:number):Row {
  const children=Array.from(node.children).filter(el=>el.localName!=="annotation" && el.localName!=="annotation-xml");
  const name=node.localName;
  if(name==="mspace"){
    const width=node.getAttribute("width")||"0";
    return {width:Math.max(0,(parseFloat(width)||0)*(width.endsWith("em")?size:1)),ascent:0,descent:0,pieces:[]};
  }
  if(!children.length){
    const value=node.textContent||"",variant=node.getAttribute("mathvariant")||"";
    const italic=variant.includes("italic") || (!variant&&name==="mi"&&[...value].length===1);
    const row=glyph(ctx,value,size,[variant.includes("bold")?"bold":"",italic?"italic":""].filter(Boolean).join(" "));
    if(name==="mo" && /[=+−×÷<>≤≥≈∈∫∑→]/u.test(value)) {
      return assemble([{row,x:size*.1,y:0}],row.width+size*.2);
    }
    return row;
  }
  if(name==="mfrac" && children.length>=2){
    const numerator=layout(ctx,children[0],size*.85),denominator=layout(ctx,children[1],size*.85);
    const width=Math.max(numerator.width,denominator.width)+size*.3,axis=-size*.23;
    const row=assemble([
      {row:numerator,x:(width-numerator.width)/2,y:axis-size*.15-numerator.descent},
      {row:denominator,x:(width-denominator.width)/2,y:axis+size*.15+denominator.ascent},
    ],width);
    if(node.getAttribute("linethickness")!=="0px")row.pieces.push({type:"rule",x:0,y:axis,width,thickness:size*.055});
    return row;
  }
  if(/^(msub|msup|msubsup|mover|munder|munderover)$/.test(name)){
    const base=layout(ctx,children[0],size);
    const both=name==="msubsup" || name==="munderover";
    const under=name==="msub"||name==="munder"||both;
    const over=name==="msup"||name==="mover"||both;
    const low=under&&children[1]?layout(ctx,children[1],size*.7):undefined;
    const high=over&&children[both?2:1]?layout(ctx,children[both?2:1],size*.7):undefined;
    const centered=name.startsWith("mu")||name==="mover";
    const extra=Math.max(low?.width??0,high?.width??0);
    const width=centered?Math.max(base.width,extra):base.width+extra;
    const pieces:Placed[]=[{row:base,x:centered?(width-base.width)/2:0,y:0}];
    if(low)pieces.push({row:low,x:centered?(width-low.width)/2:base.width,y:centered?base.descent+low.ascent+size*.12:Math.max(size*.28,base.descent+low.ascent*.38)});
    if(high)pieces.push({row:high,x:centered?(width-high.width)/2:base.width,y:centered?-base.ascent-high.descent-size*.1:-Math.max(size*.52,base.ascent*.7+high.descent)});
    return assemble(pieces,width);
  }
  if(name==="msqrt"||name==="mroot"){
    const body=name==="mroot"?layout(ctx,children[0],size):sequence(ctx,children,size);
    const index=name==="mroot"&&children[1]?layout(ctx,children[1],size*.55):null;
    const radical=glyph(ctx,"√",Math.max(size,body.ascent+body.descent));
    const start=index?Math.max(0,index.width-radical.width*.4):0;
    const rows:Placed[]=[{row:radical,x:start,y:body.descent-radical.descent},{row:body,x:start+radical.width,y:0}];
    if(index)rows.push({row:index,x:0,y:-body.ascent*.55});
    const result=assemble(rows,start+radical.width+body.width+size*.1);
    result.pieces.push({type:"rule",x:start+radical.width-1,y:-body.ascent-1,width:body.width+size*.1+1,thickness:size*.055});
    result.ascent=Math.max(result.ascent,body.ascent+2);
    return result;
  }
  if(name==="mtable"){
    const rows=children.map(tr=>Array.from(tr.children).map(td=>layout(ctx,td,size)));
    const widths:number[]=[];
    for(const row of rows)row.forEach((cell,i)=>{widths[i]=Math.max(widths[i]??0,cell.width);});
    const placed:Placed[]=[];
    let y=0;
    for(const row of rows){
      const asc=Math.max(0,...row.map(r=>r.ascent)),desc=Math.max(0,...row.map(r=>r.descent));
      let x=0;
      row.forEach((cell,i)=>{placed.push({row:cell,x:x+(widths[i]-cell.width)/2,y:y+asc});x+=widths[i]+size*.4;});
      y+=asc+desc+size*.25;
    }
    for(const item of placed)item.y-=y/2-size*.1;
    return assemble(placed,widths.reduce((sum,w)=>sum+w,0)+size*.4*Math.max(0,widths.length-1));
  }
  return sequence(ctx,children,size);
}

function sequence(ctx:Context, children:Element[], size:number) {
  const parts:Placed[]=[];
  let x=0;
  for(const el of children){const row=layout(ctx,el,size);parts.push({row,x,y:0});x+=row.width;}
  return assemble(parts,x);
}

export function drawMapFormula(ctx:Context,source:string,rect:Box,color:string) {
  if(rect.width<=0||rect.height<=0||!source.trim())return;
  ctx.save();
  let row=cache.get(source);
  if(!row) {
    try{
      const tex=source.trim().replace(/^\$\$([\s\S]+)\$\$$|^\$([^$]+)\$$/,"$1$2");
      const markup=katex.renderToString(tex,{output:"mathml",throwOnError:true,trust:false,strict:"ignore"});
      const math=new DOMParser().parseFromString(markup,"text/html").querySelector("math");
      row=math?layout(ctx,math,24):glyph(ctx,tex,24);
    }catch{row=glyph(ctx,source,24);}
    if(cache.size>=128)cache.delete(cache.keys().next().value as string);
    cache.set(source,row);
  }
  const scale=Math.min(rect.width/Math.max(1,row.width),rect.height/Math.max(1,row.ascent+row.descent));
  ctx.translate(rect.x+(rect.width-row.width*scale)/2,rect.y+(rect.height-(row.ascent+row.descent)*scale)/2+row.ascent*scale);
  ctx.scale(scale,scale);
  ctx.fillStyle=color;ctx.textAlign="left";ctx.textBaseline="alphabetic";
  for(const op of row.pieces){
    if(op.type==="rule")ctx.fillRect(op.x,op.y,op.width,op.thickness);
    else{ctx.font=op.font;ctx.fillText(op.text,op.x,op.y);}
  }
  ctx.restore();
}
