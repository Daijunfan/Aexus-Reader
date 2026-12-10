import { HIGHLIGHT_PALETTE } from "../../types/aexus";
import type { ThemePreset } from "../../types/aexus";

const luminance = ([r,g,b]:number[]) => .2126*r+.7152*g+.0722*b;
const linear = (v:number) => v <= .04045 ? v/12.92 : ((v+.055)/1.055)**2.4;

// Matches AexusTokens.readerHighlightFill. Dark overlays first remove the white
// component of pastel swatches before screen blending over the themed tile.
export function readerHighlight(index:number,theme:ThemePreset,selected=false,alphaLimit=1){
  const base=HIGHLIGHT_PALETTE[((index%16)+16)%16].base;
  let rgb=[1,3,5].map(i=>parseInt(base.slice(i,i+2),16)/255);
  const dark=theme==="darkBlack",gray=theme==="softGray";
  let alpha:number;
  if(dark || gray){
    const lo=Math.min(...rgb),hi=Math.max(...rgb);
    const colorful=hi-lo>.05;
    if(colorful){
      const wash=lo*.92;
      rgb=rgb.map(c=>(c-wash)*.85/(hi-wash));
    }
    const cap=colorful ? (dark ? 0.125 : 0.045) : (dark ? 0.08 : 0.025);
    const y=luminance(rgb.map(linear));
    if(y>cap)rgb=rgb.map(c=>c*(cap/y)**(1/2.2));
    alpha=dark ? (selected ? 0.56 : 0.46) : (selected ? 0.44 : 0.36);
  }else{
    const y=luminance(rgb);
    const normal=theme==="lightWhite" ? (selected ? 0.62 : 0.50):(selected ? 0.60 : 0.48);
    alpha=y<.45?normal*(.5+.5*y/.45):normal;
  }
  return "rgba("+rgb.map(c=>Math.round(255*Math.min(1,Math.max(0,c)))).join(",")+","+Math.min(alpha,alphaLimit)+")";
}
