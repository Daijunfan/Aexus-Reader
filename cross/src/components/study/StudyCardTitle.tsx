import { useLayoutEffect, useRef } from "react";

interface Props {
  value: string;
  label: string;
  placeholder: string;
  disabled: boolean;
  onChange: (value: string, composing?: boolean) => void;
  onCommit: () => void;
  onFocus?: () => void;
  onBlur?: () => void;
}

/** Native vertical title field: wrap to three lines without truncating its value. */
export function StudyCardTitle({value,label,placeholder,disabled,onChange,onCommit,onFocus,onBlur}:Props) {
  const input=useRef<HTMLTextAreaElement>(null),composing=useRef(false);
  useLayoutEffect(()=>{
    const field=input.current;
    if(!field)return;
    function measure() {
      if(!field)return;
      const line=Number.parseFloat(getComputedStyle(field).lineHeight)||18;
      field.style.height="auto";
      const height=Math.max(line,Math.min(line*3,field.scrollHeight));
      field.style.height=height+"px";
      field.style.overflowY=field.scrollHeight>height+.5?"auto":"hidden";
    }
    measure();
    let width=field.getBoundingClientRect().width;
    const observer=new ResizeObserver(()=>{
      const next=field.getBoundingClientRect().width;
      if(next!==width){width=next;measure();}
    });
    observer.observe(field);
    return()=>observer.disconnect();
  },[value]);
  return <textarea ref={input} rows={1} className="study-card-title" data-card-title
    aria-label={label} placeholder={placeholder} value={value} disabled={disabled}
    onChange={event=>onChange(event.target.value,composing.current)}
    onFocus={onFocus} onBlur={()=>{if(!composing.current)onBlur?.();}}
    onCompositionStart={event=>{composing.current=true;onChange(event.currentTarget.value,true);}}
    onCompositionEnd={event=>{
      composing.current=false;onChange(event.currentTarget.value,false);
      if(document.activeElement!==event.currentTarget)onBlur?.();
    }}
    onKeyDown={event=>{
      if(event.key!=="Enter"||event.shiftKey||composing.current||event.nativeEvent.isComposing||event.nativeEvent.keyCode===229)return;
      event.preventDefault();
      onCommit();
    }}/>;
}
