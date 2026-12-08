export type Range=[number,number];
export function parseRanges(text:string,total:number):Range[]|null {
  const clean=text.normalize("NFKC").replace(/[、;]/g,",").replace(/[–—−]/g,"-");
  const ranges:Range[]=[];
  for (const part of clean.split(",")) {
    const match=/^\s*(\d+)\s*(?:-\s*(\d+)\s*)?$/.exec(part);
    if (!match) return null;
    const start=Number(match[1]),end=Number(match[2] ?? start);
    if (!Number.isSafeInteger(start) || !Number.isSafeInteger(end) || start<1 || start>end || (total>0 && end>total)) return null;
    ranges.push([start,end]);
  }
  return merge(ranges);
}
export function merge(ranges:Range[]) {
  const result:Range[]=[];
  for (const [start,end] of [...ranges].sort((a,b)=>a[0]-b[0])) {
    const previous=result.at(-1);
    if (previous && start<=previous[1]+1) previous[1]=Math.max(previous[1],end);
    else result.push([start,end]);
  }
  return result;
}
export const rangeText=(ranges:Range[])=>ranges.map(([a,b])=>a===b?String(a):a+"-"+b).join(", ");

export function toggleRange(ranges:Range[],first:number,last:number):Range[] {
  if(!ranges.some(([a,b])=>a<=first&&b>=last))return merge([...ranges,[first,last]]);
  const result:Range[]=[];
  for(const [a,b] of ranges){
    if(b<first||a>last)result.push([a,b]);
    else {if(a<first)result.push([a,first-1]);if(b>last)result.push([last+1,b]);}
  }
  return result;
}
