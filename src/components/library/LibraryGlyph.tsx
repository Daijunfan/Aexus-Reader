type Glyph = "study" | "document" | "review" | "folder" | "help" | "more" | "search";

export function LibraryGlyph({ name, size = 16.5 }: {name:Glyph; size?:number}) {
  const base = {width:size,height:size,style:{width:size,height:size},"aria-hidden":true as const,focusable:false,fill:"currentColor"};
  switch(name) {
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
    case "folder": return <svg {...base} viewBox="0 0 16 16" fill="none" stroke="currentColor" strokeLinecap="round" strokeLinejoin="round">
      <rect x="1.6" y="5.92" width="12.8" height="7.52" rx="2" fill="currentColor" opacity=".13" stroke="none"/>
      <path strokeWidth="1.5" d="M1.6 4.72q0-2 2-2h2.32c.96 0 1.12 2.08 1.92 2.08h4.56q2 0 2 2v4.64q0 2-2 2H3.6q-2 0-2-2Z"/>
      <path strokeWidth="1.26" d="M2.2 5.92h11.6"/>
    </svg>;
    case "help": return <svg {...base} viewBox="0 0 100 100">
      <path d="M31.5 30C31.5 20 39.5 16.5 50 16.5S68.5 20.5 68.5 30C68.5 37 64 40.5 58.5 44.5S48.2 51 48.2 56" stroke="currentColor" strokeWidth="14.2" fill="none" strokeLinecap="round"/>
      <circle cx="48.2" cy="81.5" r="9"/>
    </svg>;
    case "more": return <svg {...base} viewBox="0 0 100 100">{[23,50,77].map(x=><circle key={x} cx={x} cy="50" r="8.2"/>)}</svg>;
    case "search": return <svg {...base} viewBox="0 0 100 100" fill="none" stroke="currentColor" strokeLinecap="round">
      <circle cx="43" cy="43" r="30" strokeWidth="8.1"/><path d="M64.6 64.6 87 87" strokeWidth="9"/>
    </svg>;
  }
}
