type Kind="topic"|"subtopic"|"relationship"|"summary"|"boundary"|"callout"|"insert"|"sticker"|"undo"|"redo";

/** Shared 20-point authoring grid from native MindMapIcons.swift. */
export function MapToolbarGlyph({kind,size=15}:{kind:Kind;size?:number}) {
  return <svg width={size} height={size} viewBox="0 0 20 20" fill="none" stroke="currentColor" strokeWidth={1.45} strokeLinecap="round" strokeLinejoin="round" aria-hidden="true" focusable="false" style={{flex:"none"}} data-map-toolbar-glyph={kind}>
    {kind==="topic"&&<><path d="M2.8 5.2V14.8 M2.8 5.2H6.2 M2.8 14.8H6.2"/><rect x="6.2" y="2.7" width="11.4" height="5" rx="1.5" fill="currentColor" stroke="none"/><rect x="6.2" y="12.2" width="11.4" height="5.2" rx="1.5"/></>}
    {kind==="subtopic"&&<><rect x="1.8" y="6.6" width="5.4" height="6.8" rx="1.6" fill="currentColor" stroke="none"/><path d="M7.2 10H11"/><rect x="11" y="6.6" width="7.2" height="6.8" rx="1.6"/></>}
    {kind==="relationship"&&<><circle cx="3.2" cy="11.5" r="1.7" fill="currentColor" stroke="none"/><path d="M3.2 11.5C7.4 3.3 13.3 4 16.5 11.7"/><path d="M13.4 11.3L18.3 10.4L16.8 15.1Z" fill="currentColor" stroke="none"/></>}
    {kind==="boundary"&&<path d="M8 3H5Q3 3 3 5V8 M12 3H15Q17 3 17 5V8 M3 12V15Q3 17 5 17H8 M12 17H15Q17 17 17 15V12 M7 10H13"/>}
    {kind==="summary"&&<><path d="M3.2 2.8Q5.3 2.8 5.3 5.2V7.5Q5.3 10 7.4 10Q5.3 10 5.3 12.5V14.8Q5.3 17.2 3.2 17.2"/><rect x="9.3" y="7.1" width="8.5" height="5.8" rx="1"/></>}
    {kind==="callout"&&<path d="M5.2 3.4H14.8Q17 3.4 17 5.6V11.8Q17 14 14.8 14H9.6L5.5 17.1V14H5.2Q3 14 3 11.8V5.6Q3 3.4 5.2 3.4 M6.5 7.4H13.5 M6.5 10.4H11.2"/>}
    {kind==="insert"&&<path d="M10 2.8V17.2 M2.8 10H17.2"/>}
    {kind==="sticker"&&<><path d="M5.5 3H14.5Q17 3 17 5.5V11.5L11.5 17H5.5Q3 17 3 14.5V5.5Q3 3 5.5 3 M11.5 17V12.5Q11.5 11.5 12.5 11.5H17 M7.2 10.8C8.5 12.6 10.8 12.4 11.6 10.8"/><circle cx="7.5" cy="7.8" r=".85" fill="currentColor" stroke="none"/><circle cx="12.2" cy="7.8" r=".85" fill="currentColor" stroke="none"/></>}
    {(kind==="undo"||kind==="redo")&&<path transform={kind==="redo"?"translate(20 0) scale(-1 1)":undefined} d="M7.2 3.7L2.8 8.2L7.2 12.7 M2.8 8.2H12.2C18.6 8.2 18.6 16.8 12.2 16.8"/>}
  </svg>;
}
