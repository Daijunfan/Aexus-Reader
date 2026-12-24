import { useEffect, useRef, useState, type ChangeEvent, type PointerEvent } from "react";

export function useRangeDrag(commit: (fraction: number) => void, maximum = 1) {
  const [scrub, setScrub] = useState<number | null>(null);
  const drag = useRef<AbortController | null>(null);
  useEffect(() => () => drag.current?.abort(), []);

  function onPointerDown(event: PointerEvent<HTMLInputElement>) {
    if (event.button !== 0 || drag.current) return;
    const {currentTarget:input,pointerId} = event;
    const controller = new AbortController();
    drag.current = controller;
    const options = { capture: true, signal: controller.signal };
    function release(end: Event) {
      if (end instanceof window.PointerEvent && end.pointerId !== pointerId) return;
      controller.abort();
      drag.current = null;
      setScrub(null);
      commit(input.valueAsNumber / maximum);
    }
    window.addEventListener("pointerup", release, options);
    window.addEventListener("pointercancel", release, options);
    window.addEventListener("blur", release, { signal: controller.signal });
  }
  function onChange(event: ChangeEvent<HTMLInputElement>) {
    const value = event.currentTarget.valueAsNumber / maximum;
    if (drag.current) setScrub(value);
    else commit(value);
  }
  return {scrub, onPointerDown, onChange};
}

export function useCoalescedRange(value: number, commit: (next:number) => Promise<void | boolean>) {
  const [draft,setDraft]=useState(value);
  const pending=useRef<number|null>(null),writing=useRef(false),mounted=useRef(true),persisted=useRef(value);
  useEffect(()=>{mounted.current=true;return ()=>{mounted.current=false;};},[]);
  useEffect(()=>{persisted.current=value;if(!writing.current)setDraft(value);},[value]);
  async function change(next:number) {
    setDraft(next);
    pending.current=next;
    if(writing.current)return;
    writing.current=true;
    try {
      while(pending.current!==null) {
        const current=pending.current;
        pending.current=null;
        const saved=await commit(current).catch(()=>false);
        if(saved!==false)persisted.current=current;
        else if(mounted.current && pending.current===null)setDraft(persisted.current);
      }
    } finally { writing.current=false; }
  }
  return {draft,change};
}
