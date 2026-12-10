import type { ReactNode } from "react";

interface Props {
  label: string;
  edit: () => void;
  recall: boolean;
  disabled?: boolean;
  empty?: boolean;
  children: ReactNode;
}

export function StudyCardProse({label,edit,recall,disabled=false,empty=false,children}:Props) {
  return <div className={"study-card-prose"+(recall?" study-card-recall":"")}
    tabIndex={disabled?-1:0} aria-label={label} aria-disabled={disabled||undefined}
    onDoubleClick={event=>{
      if(disabled||(event.target instanceof Element&&event.target.closest("button,a,input,textarea,select")))return;
      edit();
    }}
    onClick={event=>{if(empty&&!disabled&&event.target===event.currentTarget)edit();}}
    onKeyDown={event=>{
      if(event.target!==event.currentTarget||disabled||event.nativeEvent.isComposing||event.nativeEvent.keyCode===229)return;
      if(event.key==="Enter"||event.key===" "){event.preventDefault();edit();}
    }}>
    {children}
    {recall&&<button type="button" disabled={disabled} onClick={edit}>{label}</button>}
  </div>;
}
