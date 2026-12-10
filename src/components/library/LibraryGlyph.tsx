import { readerIconLineWidth } from "../common/readerIconMetrics";

type Glyph = "study" | "document" | "review" | "folder" | "folderPlus" | "help" | "more" | "search" | "import" | "sidebar" | "menu";

export function LibraryGlyph({ name, size = 16.5, lineWidth }: {name:Glyph; size?:number; lineWidth?:number}) {
  const base = {width:size,height:size,style:{width:size,height:size},"aria-hidden":true as const,focusable:false,fill:"currentColor"};
  const stroke = readerIconLineWidth(size, lineWidth);
  switch(name) {
    case "sidebar":
      return <svg {...base} viewBox="0 0 100 100" fill="none" stroke="currentColor" strokeLinecap="round" strokeLinejoin="round">
        <rect x="10" y="16" width="80" height="68" rx={Math.max(220 / size, 14)} strokeWidth={stroke * 100 / size}/>
        <path d={`M35.6 ${16 + 40 / size}V${84 - 40 / size}`} strokeWidth={Math.max(1.15, stroke * .9) * 100 / size}/>
        <path d="M17.6 33H28M17.6 43.2H28M17.6 53.4H28" opacity=".66" strokeWidth={Math.max(.85, stroke * .62) * 100 / size}/>
      </svg>;
    case "menu":
      return <svg {...base} viewBox="0 0 100 100" fill="none" stroke="currentColor" strokeLinecap="round" strokeWidth={stroke * 100 / size}>
        <path d="M10 26.2H88.7M10 49.3H88.7M10 72.3H88.7"/>
      </svg>;
    case "study": return <svg {...base} viewBox="0 0 44 44">
      <path fillRule="evenodd" d="M10 4h20.5Q34 4 34 7.5v29q0 3.5-3.5 3.5H10q-3.5 0-3.5-3.5v-29Q6.5 4 10 4ZM13.8 10q-.8 0-.8.8v4.4q0 .8.8.8h11.4q.8 0 .8-.8v-4.4q0-.8-.8-.8Z"/>
      {[10,16,22,28].map(y=><rect key={y} x="3" y={y} width="10" height="3" rx="1.5"/>)}
      {[9,19,29].map(y=><rect key={y} x="37" y={y} width="3" height="7" rx="1"/>)}
    </svg>;
    case "document": return <svg {...base} viewBox="0 0 44 44">
      <path d="M11 4h16q2 0 2 2v3H18q-5 0-5 6v12h-3q-1 0-1 1t1 1h3v3h-2q-5 0-5-5V10q0-6 5-6Z"/>
      <path fillRule="evenodd" d="M21 11.5h14q4.5 0 4.5 4.5v14q0 4-3.5 4H21q-2 0-2 1.5t2 1.5h17q1.5 0 1.5 1.5T38 40H21q-5 0-5-5V16.5q0-5 5-5Zm1.5 6q-1 0-1 1V20q0 1 1 1h10q1 0 1-1v-1.5q0-1-1-1Z"/>
    </svg>;
    case "review": return <svg {...base} viewBox="0 0 30 30">
      <path fillRule="evenodd" d="M8 5h1.5Q10 7.5 12 7.5h6q2 0 2.5-2.5H22q2 0 2 2v18.5q0 1.5-1.5 1.5h-15Q6 27 6 25.5V7q0-2 2-2Zm.5 6.5H14v2H8.5Zm0 6H14v2H8.5Zm7.8-5.4 2.1 2.1 3.8-3.7-1.2-1.2-2.6 2.6-.9-.9Zm1.2 4.8L19.25 18.65 21 16.9l.6.6-1.75 1.75 1.75 1.75-.6.6-1.75-1.75-1.75 1.75-.6-.6 1.75-1.75-1.75-1.75Z"/>
      <rect x="11" y="2" width="8" height="3.5" rx="1.5"/>
    </svg>;
    case "folder":
    case "folderPlus": {
      const radius = Math.max(200 / size, 13);
      return <svg {...base} viewBox="0 0 100 100" fill="none" stroke="currentColor"
        strokeWidth={stroke * 100 / size} strokeLinecap="round" strokeLinejoin="round">
        {name === "folderPlus" ? <path d="M34.5 57H65.5M50 41.5V72.5"/> : <>
          <rect x="10" y="37" width="80" height="47" rx={radius} fill="currentColor" opacity=".13" stroke="none"/>
          <path d={`M${10 + 60 / size} 37H${90 - 60 / size}`} strokeWidth={Math.max(1.08, stroke * .84) * 100 / size}/>
        </>}
        <path d={`M10 ${17 + radius}Q10 17 ${10 + radius} 17H37C43 17 44 30 49 30H${90 - radius}Q90 30 90 ${30 + radius}V${84 - radius}Q90 84 ${90 - radius} 84H${10 + radius}Q10 84 10 ${84 - radius}Z`}/>
      </svg>;
    }
    case "import": {
      const radius = Math.max(180 / size, 11);
      return <svg {...base} viewBox="0 0 100 100" fill="none" stroke="currentColor" strokeWidth={stroke * 100 / size} strokeLinecap="round" strokeLinejoin="round">
        <path d={"M" + (18 + radius) + " 10H60L82 32V" + (90 - radius) + "Q82 90 " + (82 - radius) + " 90H" + (18 + radius) + "Q18 90 18 " + (90 - radius) + "V" + (10 + radius) + "Q18 10 " + (18 + radius) + " 10Z"}/>
        <path d={"M60 " + (10 + 30 / size) + "V" + (32 - 100 / size) + "Q60 32 " + (60 + 100 / size) + " 32H" + (82 - 30 / size)} strokeWidth={Math.max(1, stroke * .84) * 100 / size}/>
        <path d="M35.5 57H64.5M50 42.5V71.5"/>
      </svg>;
    }
    case "help": return <svg {...base} viewBox="0 0 100 100">
      <path d="M31.5 30C31.5 20 39.5 16.5 50 16.5S68.5 20.5 68.5 30C68.5 37 64 40.5 58.5 44.5S48.2 51 48.2 56" stroke="currentColor" strokeWidth="14.2" fill="none" strokeLinecap="round"/>
      <circle cx="48.2" cy="81.5" r="9"/>
    </svg>;
    case "more": return <svg {...base} viewBox="0 0 100 100">{[23,50,77].map(x=><circle key={x} cx={x} cy="50" r="8.2"/>)}</svg>;
    case "search": return <svg {...base} viewBox="0 0 100 100" fill="none" stroke="currentColor" strokeLinecap="round">
      <circle cx="43" cy="43" r="30" strokeWidth={stroke * 100 / size}/><path d="M64.6 64.6 87 87" strokeWidth={stroke * 1.12 * 100 / size}/>
    </svg>;
  }
}
