// The native artwork is defined on a 20-point marker grid and a 32-point sticker grid.
// Path2D keeps the caller's active canvas path intact during symbol painting.
type Ctx = CanvasRenderingContext2D;
const paths = new Map<string, Path2D>();
function vector(d:string):Path2D {
  let cached=paths.get(d);
  if(!cached){cached=new Path2D(d);paths.set(d,cached);}
  return cached;
}
function paint(ctx:Ctx,d:string,color:string) { ctx.fillStyle=color;ctx.fill(vector(d)); }
function stroke(ctx:Ctx,d:string,color:string,width=1.45) {ctx.strokeStyle=color;ctx.lineWidth=width;ctx.stroke(vector(d));}
function ellipse(x:number,y:number,rx:number,ry=rx,rotation=0){
  const p=new Path2D();p.ellipse(x,y,rx,ry,rotation,0,2*Math.PI);return p;
}
function disc(ctx:Ctx,x:number,y:number,r:number,color:string) {ctx.fillStyle=color;ctx.fill(ellipse(x,y,r));}
function ring(ctx:Ctx,x:number,y:number,rx:number,ry:number,color:string,width:number,rotation=0) {
  ctx.lineWidth=width;ctx.strokeStyle=color;ctx.stroke(ellipse(x,y,rx,ry,rotation));
}
function rounded(x:number,y:number,w:number,h:number,r:number){
  const p=new Path2D();
  const k=Math.min(r,w/2,h/2);
  p.moveTo(x+k,y);p.arcTo(x+w,y,x+w,y+h,k);p.arcTo(x+w,y+h,x,y+h,k);
  p.arcTo(x,y+h,x,y,k);p.arcTo(x,y,x+w,y,k);p.closePath();
  return p;
}
function box(ctx:Ctx,x:number,y:number,w:number,h:number,r:number,color:string){
  ctx.fillStyle=color;ctx.fill(rounded(x,y,w,h,r));
}
function label(ctx:Ctx,value:string,size:number){
  ctx.font="600 "+size+"px system-ui, sans-serif";
  ctx.textAlign="center";ctx.textBaseline="middle";ctx.fillStyle="#FFFFFF";ctx.fillText(value,10,10.1);
}

const tones=["#E94E50","#F38B39","#F5BE3C","#42B77A","#4C91EA","#9C72DF","#8B95A5","#728094","#728094"];
const hues:Record<string,string>={red:tones[0],orange:tones[1],yellow:tones[2],green:tones[3],blue:tones[4],purple:tones[5]};
const progress=["task-start","task-1oct","task-quarter","task-3oct","task-half","task-5oct","task-3quar","task-7oct","task-done"];
const angles=new Map<string,number>([["arrow-right",0],["arrow-up",-90],["arrow-down",90],["arrow-left",180],["arrow-up-right",-45],["arrow-down-right",45]]);
const aliases=new Map<string,string>([
  ["star-yellow","star"],["smiley","smiley-smile"],["question","symbol-question"],["warning","symbol-warning"],
  ["task-3quarter","task-3quar"],["task-three-quarter","task-3quar"],["task-0","task-start"],
  ["task-1","task-quarter"],["task-2","task-half"],["task-3","task-3quar"],["task-4","task-done"],
  ["task-complete","task-done"],["task-completed","task-done"],["task-1eighth","task-1oct"],
  ["task-3eighth","task-3oct"],["task-5eighth","task-5oct"],["task-7eighth","task-7oct"],
  ["symbol-right","symbol-check"],["symbol-wrong","symbol-cross"],
]);
function starData(cx:number,cy:number,outer:number,inner:number,soft:boolean){
  const v=Array.from({length:10},(_,i)=>{
    const a=i*Math.PI/5-Math.PI/2,r=i%2?inner:outer;
    return {x:cx+Math.cos(a)*r,y:cy+Math.sin(a)*r};
  });
  return v.map((point,i)=>{
    const q=v[(i+9)%10],n=v[(i+1)%10];
    return (i?"L":"M")+(soft?
      [point.x+(q.x-point.x)*.11,point.y+(q.y-point.y)*.11,"Q",point.x,point.y,point.x+(n.x-point.x)*.11,point.y+(n.y-point.y)*.11].join(" "):
      [point.x,point.y].join(" "));
  }).join(" ")+" Z";
}
const markerStar=starData(10,10,5.6,2.55,true);
const stickerStar=starData(16,16,10,4.6,false);
const white="#FFFFFF",green="#46B780",blue="#4594E8",yellow="#F5BE3C",red="#E94E50";
const check="M5.8 10.2L8.6 13 14.2 7.2";

function marker(ctx:Ctx,key:string){
  const badge=(color:string)=>disc(ctx,10,10,8.2,color);
  const numeral=/^priority-([1-9])$/.exec(key);
  if(numeral){badge(tones[Number(numeral[1])-1]);label(ctx,numeral[1],12.1);return;}
  const step=progress.indexOf(key);
  if(step>=0){
    if(step===8){badge(green);stroke(ctx,check,white,1.8);return;}
    disc(ctx,10,10,7.3,"#46B7800F");
    if(step===0)paint(ctx,"M8.2 6.5L13.1 10 8.2 13.5Z",green);
    else {
      const sector=new Path2D();sector.moveTo(10,10);sector.arc(10,10,6.1,-Math.PI/2,-Math.PI/2+step*Math.PI/4);sector.closePath();
      ctx.fillStyle=green;ctx.fill(sector);
    }
    ring(ctx,10,10,7.3,7.3,green,1.45);return;
  }
  if(/^flag-(red|orange|yellow|green|blue|purple)$/.test(key)){
    badge(hues[key.slice(5)]);
    paint(ctx,"M6.4 5.2Q8.4 4.6 10.2 5.6Q12.2 6.2 14 5.2V11.2Q12.2 12.2 10.2 11.6Q8.4 10.6 6.4 11.2Z",white);
    stroke(ctx,"M6.1 5V15.1",white,1.25);return;
  }
  if(key==="star"||/^star-(red|blue|green|purple)$/.test(key)){
    badge(hues[key.slice(5)]??yellow);paint(ctx,markerStar,white);return;
  }
  const angle=angles.get(key);
  if(angle!==undefined){
    ctx.translate(10,10);ctx.rotate(angle*Math.PI/180);ctx.translate(-10,-10);
    paint(ctx,"M2.7 8H10.3V4.6Q10.3 3.8 11.2 4.2L17.2 9.4Q18 10 17.2 10.6L11.2 15.8Q10.3 16.2 10.3 15.4V12H2.7Z","#4C91EA");return;
  }
  if(/^smiley-(smile|laugh|neutral|sad|angry|surprise)$/.test(key)){
    const ink="#694D22";badge(yellow);disc(ctx,6.4,7.3,.9,ink);disc(ctx,13.6,7.3,.9,ink);
    if(key==="smiley-angry")stroke(ctx,"M5.1 5.6L7.7 6.6M12.3 6.6L14.9 5.6",ink,1.1);
    if(key==="smiley-laugh")paint(ctx,"M5.7 10.8H14.3Q10 19 5.7 10.8Z",ink);
    else if(key==="smiley-surprise"){ctx.fillStyle=ink;ctx.fill(ellipse(10,12.55,1.6,2.15));}
    else stroke(ctx,key==="smiley-smile"?"M6.5 11.2Q10 16.4 13.5 11.2":key==="smiley-neutral"?"M6.8 12.7H13.2":"M6.7 13.8Q10 9.5 13.3 13.8",ink,1.35);
    return;
  }
  switch(key){
    case "symbol-check": badge(green);stroke(ctx,check,white,1.8);break;
    case "symbol-cross": badge(red);stroke(ctx,"M6.8 6.8L13.2 13.2M13.2 6.8L6.8 13.2",white,1.8);break;
    case "symbol-question": badge(blue);label(ctx,"?",12.6);break;
    case "symbol-info": badge(blue);disc(ctx,10,5.6,.9,white);stroke(ctx,"M10 8.5V14",white,1.7);break;
    case "important": badge(red);disc(ctx,10,14.2,.9,white);stroke(ctx,"M10 5.6V10.9",white,1.7);break;
    case "symbol-warning":
      paint(ctx,"M8.8 3Q10 .8 11.2 3L17.8 14.9Q19 17 16.5 17H3.5Q1 17 2.2 14.9Z",yellow);
      stroke(ctx,"M10 6.8V11.3","#493A20",1.65);disc(ctx,10,14.1,.9,"#493A20");break;
    case "idea":
      paint(ctx,"M7.4 13.7V12.5Q4.7 9.7 4.7 7.3Q4.7 2 10 2Q15.3 2 15.3 7.3Q15.3 9.7 12.6 12.5V13.7Z",yellow);
      stroke(ctx,"M7.7 15.6H12.3M8.7 17.5H11.3","#718096");break;
    case "people":
      disc(ctx,13.9,6.3,2.5,"#8FB7EB");paint(ctx,"M10.5 16.6H17.8Q17.8 9.5 14.2 9.5Q10.5 9.5 10.5 16.6Z","#8FB7EB");
      disc(ctx,7.35,6.15,3.25,"#4C91EA");paint(ctx,"M1.8 17H12.9Q12.9 10.1 7.35 10.1Q1.8 10.1 1.8 17Z","#4C91EA");break;
    case "heart": paint(ctx,"M10 17.3C4.5 13.1 1.2 10.1 2.5 6.4C4 1.7 8 2 10 5.4C12 2 16 1.7 17.5 6.4C18.8 10.1 15.5 13.1 10 17.3Z",red);break;
    case "clock": disc(ctx,10,10,7.3,"#4594E814");ring(ctx,10,10,7.3,7.3,blue,1.45);stroke(ctx,"M10 5.8V10L13.2 11.7",blue);break;
    case "lock": stroke(ctx,"M6.1 8.6V6C6.1 .8 13.9 .8 13.9 6V8.6","#718096",1.6);box(ctx,3.7,7.7,12.6,9.7,2.2,"#718096");disc(ctx,10,11.7,1,white);stroke(ctx,"M10 12.2V14.1",white,1.1);break;
    case "lightning": paint(ctx,"M11.6 1.8L3 11.5H8.8L8.1 18.2L17 8.4H11.2Z",yellow);break;
    default: paint(ctx,"M3 3.2H11.1L17.4 9.5Q18.2 10.3 17.4 11.1L11.1 17.4Q10.4 18.2 9.6 17.4L3 10.8Z","#8291A8");disc(ctx,6.25,6.45,1.25,white);
  }
}

function sticker(ctx:Ctx,key:string){
  const badge=(background:string,border:string)=>{
    disc(ctx,16,16,15,background);ring(ctx,16,16,14.5,14.5,border+"59",1.2);
  };
  const circle=(x:number,y:number,r:number,color:string)=>disc(ctx,x,y,r,color);
  const rect=(x:number,y:number,w:number,h:number,r:number,color:string)=>box(ctx,x,y,w,h,r,color);
  switch(key){
    case "rocket":
      badge("#EEF4FF","#3B82F6");
      paint(ctx,"M16 5Q21 9 21 15L19.5 22H12.5L11 15Q11 9 16 5Z","#3B82F6");
      paint(ctx,"M11.5 17L7.5 22.5 12.5 21ZM20.5 17L24.5 22.5 19.5 21Z","#EF4444");
      circle(16,13.5,2.6,white);circle(16,13.5,1.5,"#93C5FD");
      paint(ctx,"M13.5 22.5L16 27.5 18.5 22.5Z","#F59E0B");break;
    case "trophy":
      badge("#FEF3C7","#F59E0B");rect(11,7,10,9.5,3,"#F59E0B");
      ring(ctx,9.75,11.25,2.25,2.75,"#D97706",1.6);ring(ctx,22.25,11.25,2.25,2.75,"#D97706",1.6);
      rect(14.5,16,3,5,1,"#D97706");rect(10.5,21,11,3.5,1.5,"#B45309");break;
    case "lightbulb": case "idea":
      badge("#FEF9C3","#EAB308");circle(16,13,6.8,"#FACC15");rect(12.8,18.5,6.4,3.5,1.2,"#FACC15");
      rect(12.5,22.2,7,2.2,1,"#64748B");rect(13.5,24.8,5,1.8,.9,"#475569");circle(14,11,1.8,"#FFFFFFB3");break;
    case "target":
      badge("#FEE2E2","#EF4444");circle(16,16,10.5,"#EF4444");circle(16,16,7.2,white);circle(16,16,4.2,"#EF4444");circle(16,16,1.8,white);break;
    case "chart":
      badge("#ECFDF5","#10B981");rect(7.5,17,4,7.5,1.2,"#3B82F6");rect(14,12.5,4,12,1.2,"#10B981");
      rect(20.5,8.5,4,16,1.2,"#F59E0B");stroke(ctx,"M6.5 25H25.5","#047857",1.5);break;
    case "briefcase":
      badge("#EDE9FE","#7C3AED");ctx.lineWidth=1.8;ctx.strokeStyle="#6D28D9";ctx.stroke(rounded(12.5,8,7,4,1.5));
      rect(7,11.5,18,12.5,2.5,"#7C3AED");rect(7,15.5,18,2,.5,"#5B21B6");rect(14.5,14.8,3,3.4,.8,"#FDE047");break;
    case "calendar":
      badge("#E0F2FE","#0284C7");rect(7.5,9,17,15.5,2.5,white);rect(7.5,9,17,5,2.5,"#EF4444");
      rect(11,7,2.2,4,1,"#334155");rect(18.8,7,2.2,4,1,"#334155");
      for(let row=0;row<2;row++)for(let col=0;col<3;col++)rect(10+col*4.5,16+row*3.8,2.8,2.4,.6,"#0284C7");
      break;
    case "clock":
      badge("#F3E8FF","#9333EA");circle(16,16,10,white);ring(ctx,16,16,10,10,"#9333EA",2);
      stroke(ctx,"M16 10V16L20.5 18.5","#581C87",1.8);circle(16,16,1.5,"#9333EA");break;
    case "checklist":
      badge("#DCFCE7","#16A34A");rect(8.5,7,15,18.5,2.5,white);
      for(let row=0;row<3;row++){const y=11.5+5*row;stroke(ctx,"M11 "+y+"l1.5 1.5 2.5-3M17 "+y+"h4.5","#16A34A",1.6);}break;
    case "book":
      badge("#FEF2F2","#DC2626");rect(7.5,9,8.5,14.5,1.8,"#3B82F6");rect(16,9,8.5,14.5,1.8,"#2563EB");
      rect(9,10.8,5.5,10.5,1,white);rect(17.5,10.8,5.5,10.5,1,"#F8FAFC");break;
    case "gradcap": case "graduation":
      badge("#E0E7FF","#4F46E5");paint(ctx,"M16 8L26 13.5 16 19 6 13.5Z","#312E81");
      rect(11,17,10,5.5,2,"#4338CA");stroke(ctx,"M24 14.5V22","#F59E0B",1.5);circle(24,22.5,1.5,"#F59E0B");break;
    case "atom":
      badge("#ECFEFF","#0891B2");
      for(const r of [0,Math.PI/3,-Math.PI/3])ring(ctx,16,16,10,4.2,"#06B6D4",1.5,r);
      circle(16,16,2.6,"#0E7490");break;
    case "smile":
      circle(16,16,13.5,"#FACC15");circle(11.5,13,1.8,"#422006");circle(20.5,13,1.8,"#422006");
      stroke(ctx,"M10.5 18.5Q16 24.5 21.5 18.5","#422006",2);break;
    case "fire":
      badge("#FFF7ED","#EA580C");paint(ctx,"M16 5.5Q24 11 23.5 18Q23 25 16 26Q9 25 8.5 18Q8.5 11 16 5.5Z","#F97316");circle(16,20.5,4,"#FDE047");break;
    case "heart":
      badge("#FCE7F3","#EC4899");paint(ctx,"M16 25C9 20 5.5 16.5 6.5 13C8 7.5 13.5 7.5 16 11.5C18.5 7.5 24 7.5 25.5 13C26.5 16.5 23 20 16 25Z","#EC4899");break;
    case "thumbsup":
      badge("#DBEAFE","#2563EB");rect(8,15,4.5,9,1.5,"#1D4ED8");rect(13,14,10,10,2.5,"#3B82F6");rect(14.5,8.5,4,7,2,"#3B82F6");break;
    case "crown":
      badge("#FEF3C7","#D97706");paint(ctx,"M7 22.5V12.5L12 16.5 16 9.5 20 16.5 25 12.5V22.5Z","#F59E0B");circle(16,18.5,1.8,"#EF4444");break;
    case "diamond":
      badge("#E0F2FE","#0EA5E9");paint(ctx,"M11 9H21L25.5 14.5 16 25 6.5 14.5Z","#38BDF8");stroke(ctx,"M6.5 14.5H25.5","#FFFFFFB3",1.2);break;
    case "megaphone":
      badge("#FFE4E6","#E11D48");paint(ctx,"M8 14L22 8.5V22.5L8 18Z","#E11D48");rect(10.5,18,3.2,6,1.2,"#475569");break;
    case "arrow-up":
      badge("#DCFCE7","#16A34A");paint(ctx,"M16 7L24 16H19V24.5H13V16H8Z","#16A34A");break;
    case "bolt":
      badge("#FFF7E0","#EA580C");paint(ctx,"M18 5.5L9.5 17H15.5L14 26.5 22.5 15H16.5Z","#EA580C");break;
    case "pencil":
      badge("#FDF2F8","#DB2777");paint(ctx,"M20.5 7.5L24.5 11.5 13 23 9 19Z","#DB2777");paint(ctx,"M9 19L13 23 7.5 24.5Z","#F59E0B");break;
    case "sparkles": {
      badge("#F3EEFF","#8B5CF6");
      for(const [cx,cy,r,color] of [[14.5,16.5,8.5,"#8B5CF6"],[22.5,10,4.2,"#A78BFA"],[22,22,3,"#C4B5FD"]] as const){
        const p=new Path2D();p.moveTo(cx,cy-r);p.quadraticCurveTo(cx,cy,cx+r,cy);p.quadraticCurveTo(cx,cy,cx,cy+r);
        p.quadraticCurveTo(cx,cy,cx-r,cy);p.quadraticCurveTo(cx,cy,cx,cy-r);p.closePath();ctx.fillStyle=color;ctx.fill(p);
      }break;
    }
    case "shield":
      badge("#EBF3FF","#2B7DE9");paint(ctx,"M16 6.5L24 9.8V16.5Q24 22.5 16 25.5Q8 22.5 8 16.5V9.8Z","#2B7DE9");
      stroke(ctx,"M12.2 16.2L15 19 20.2 13.4",white,2.2);break;
    case "next":
      badge("#EBF3FF","#2B7DE9");circle(16,16,10.5,"#2B7DE9");paint(ctx,"M11 14H16.5V11L22.5 16 16.5 21V18H11Z",white);break;
    case "cycle": {
      badge("#E6F8FA","#0891B2");const p=new Path2D();
      p.arc(16,16,8.2,-Math.PI*.85,-Math.PI*.15);
      p.moveTo(16+8.2*Math.cos(.15*Math.PI),16+8.2*Math.sin(.15*Math.PI));p.arc(16,16,8.2,Math.PI*.15,Math.PI*.85);
      ctx.strokeStyle="#0891B2";ctx.lineWidth=2.4;ctx.stroke(p);paint(ctx,"M24.5 12.5H20.5L23.5 8.5ZM7.5 19.5H11.5L8.5 23.5Z","#0891B2");break;
    }
    case "branch":
      badge("#F3EEFF","#7C3AED");stroke(ctx,"M11 24V9.5M11 18.5Q18 18.5 21 11.5","#7C3AED",2.2);
      circle(11,23,2.6,"#7C3AED");circle(11,9.5,2.6,"#7C3AED");circle(21,11.5,2.6,"#9333EA");break;
    case "pin":
      badge("#FFEDE9","#DC2626");rect(11.5,7,9,4.5,2,"#DC2626");paint(ctx,"M13 11.5H19L21.5 18H10.5Z","#EF4444");stroke(ctx,"M16 18V25.5","#64748B",2);break;
    default: badge("#FEF3C7","#F59E0B");paint(ctx,stickerStar,"#F59E0B");
  }
}

function draw(ctx:Ctx,x:number,y:number,size:number,units:number,key:string,render:(ctx:Ctx,key:string)=>void){
  if(!Number.isFinite(x)||!Number.isFinite(y)||!Number.isFinite(size)||size<=0)return;
  ctx.save();
  try {
    ctx.translate(x,y);ctx.scale(size/units,size/units);
    ctx.lineCap="round";ctx.lineJoin="round";ctx.setLineDash([]);
    render(ctx,key);
  } finally {ctx.restore();}
}
export function drawMapMarker(ctx:CanvasRenderingContext2D,id:string,x:number,y:number,size:number):void {
  const key=id.toLowerCase();
  draw(ctx,x,y,size,20,aliases.get(key)??key,marker);
}
export function drawMapSticker(ctx:CanvasRenderingContext2D,id:string,x:number,y:number,size:number):void {
  const key=id.trim().toLowerCase().replace(/^sticker-/,"");
  draw(ctx,x,y,size,32,key,sticker);
}
