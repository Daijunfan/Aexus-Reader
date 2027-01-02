import { api } from "../../api/tauri";
import { acquirePdfTileUrl } from "../../api/pdfRaster";
import { useAexusStore } from "../../store/useAexusStore";
import type { CodableRect } from "../../types/aexus";

export const fullPage:CodableRect={x:0,y:0,width:1,height:1,isNormalized:true};
const regions=new Map<string,Promise<CodableRect>>();
useAexusStore.subscribe((state,previous)=>{if(state.dbPath!==previous.dbPath)regions.clear();});
// Analyze the unthemed physical tile so paper colors never affect crop geometry.
export function smartCrop(documentId:string,page:number,fileIdentity:string){
  const key=JSON.stringify([documentId,page,fileIdentity]), cached=regions.get(key);
  if(cached)return cached;
  const work=api.renderPdfPage(documentId,page,.5,"lightWhite",true).then(async tile=>{
    const img=new Image(),lease=acquirePdfTileUrl(tile);
    try { img.src=lease.url;await img.decode(); }
    finally { lease.release(); }
    const w=180,h=Math.min(512,Math.max(120,Math.round(w*tile.pageHeightPt/tile.pageWidthPt)));
    const c=document.createElement("canvas");c.width=w;c.height=h;
    const ctx=c.getContext("2d");if(!ctx)throw new Error("Crop analysis canvas unavailable");
    ctx.drawImage(img,0,0,w,h);
    const rgba=ctx.getImageData(0,0,w,h).data, rows=new Uint16Array(h),cols=new Uint16Array(w);
    for(let y=2;y<h-2;y++)for(let x=2;x<w-2;x++){
      const i=(y*w+x)*4;
      if(.2126*rgba[i]+.7152*rgba[i+1]+.0722*rgba[i+2]<242){rows[y]++;cols[x]++;}
    }
    const first=(v:Uint16Array)=>v.findIndex(x=>x>=2);
    const last=(v:Uint16Array)=>{for(let i=v.length-1;i>=0;i--)if(v[i]>=2)return i;return -1;};
    const x1=first(cols),y1=first(rows),x2=last(cols),y2=last(rows);
    if(x1<0||y1<0||x2<=x1||y2<=y1)return fullPage;
    let x=Math.max(0,x1/w-12/tile.pageWidthPt),right=Math.min(1,(x2+1)/w+12/tile.pageWidthPt);
    let y=Math.max(0,y1/h-12/tile.pageHeightPt),bottom=Math.min(1,(y2+1)/h+12/tile.pageHeightPt);
    if(right-x<.42){x=.14;right=.86;}
    if(bottom-y<.42){y=.11;bottom=.89;}
    return {x,y,width:right-x,height:bottom-y,isNormalized:true};
  });
  regions.set(key,work);
  if(regions.size>128){const oldest=regions.keys().next().value;if(oldest)regions.delete(oldest);}
  void work.catch(()=>{if(regions.get(key)===work)regions.delete(key);});return work;
}
