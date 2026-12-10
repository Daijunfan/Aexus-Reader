import type { SheetLayout } from "../../types/aexus";
import type { Point } from "./GraphSurfaceGeometry";

const cache=new WeakMap<SheetLayout,{width:number;height:number;anchor:Point}>();

function bound(sorted:number[],value:number,inclusive:boolean) {
  let start=0,end=sorted.length;
  while (start<end) {
    const middle=Math.floor((start+end)/2);
    if (sorted[middle]<value || (inclusive && sorted[middle]===value)) start=middle+1;
    else end=middle;
  }
  return start;
}

// The Swift self-test considers sampled node centers in layout order. A sweep
// counts the intersecting rectangles at exactly those centers outside timed paint.
export function denseBenchmarkAnchor(layout:SheetLayout,width:number,height:number):Point {
  const previous=cache.get(layout);
  if(previous?.width===width && previous.height===height)return previous.anchor;
  const nodes=layout.nodes, stride=Math.max(1,Math.floor(nodes.length/4096));
  const candidates:Array<Point & {order:number}>=[];
  for(let i=0;i<nodes.length;i+=stride){
    const n=nodes[i],x=n.x+n.width/2,y=n.y+n.height/2;
    if(Number.isFinite(x)&&Number.isFinite(y))candidates.push({x,y,order:i});
  }
  if(!candidates.length)throw new Error("No measured topic can anchor the benchmark viewport");
  const ordinates=[...new Set(candidates.map(point=>point.y))].sort((a,b)=>a-b);
  const halfWidth=width/2,halfHeight=height/2;
  const intervals=nodes.filter(n=>[n.x,n.y,n.width,n.height].every(Number.isFinite)).map(n=>({
    left:n.x-halfWidth,right:n.x+n.width+halfWidth,
    low:bound(ordinates,n.y-halfHeight,false),end:bound(ordinates,n.y+n.height+halfHeight,true)
  }));
  const starts=intervals.slice().sort((a,b)=>a.left-b.left),ends=intervals.slice().sort((a,b)=>a.right-b.right);
  const tree=new Int32Array(ordinates.length+1);
  function add(index:number,change:number){
    for(let i=index+1;i<tree.length;i+=i&-i)tree[i]+=change;
  }
  function count(index:number){
    let total=0;
    for(let i=index+1;i>0;i-=i&-i)total+=tree[i];
    return total;
  }
  let starting=0,ending=0,bestCount=-1,best=candidates[0];
  for(const p of candidates.sort((a,b)=>a.x-b.x)){
    while(starting<starts.length && starts[starting].left<=p.x){
      const item=starts[starting++];add(item.low,1);add(item.end,-1);
    }
    while(ending<ends.length && ends[ending].right<p.x){
      const item=ends[ending++];add(item.low,-1);add(item.end,1);
    }
    const visible=count(bound(ordinates,p.y,false));
    if(visible>bestCount||(visible===bestCount&&p.order<best.order)){best=p;bestCount=visible;}
  }
  const anchor={x:best.x,y:best.y};
  cache.set(layout,{width,height,anchor});return anchor;
}
