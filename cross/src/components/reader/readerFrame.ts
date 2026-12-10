// WKWebView may suspend animation frames while its desktop window is in the background.
export function readerFrame(signal?:AbortSignal,deadline=Infinity):Promise<void> {
  return new Promise<void>((resolve,reject)=>{
    if (signal?.aborted || performance.now()>=deadline) {
      reject(new Error("Reader command expired"));
      return;
    }
    let raf:number, timer:number;
    function cleanup() {
      window.cancelAnimationFrame(raf);
      window.clearTimeout(timer);
      signal?.removeEventListener("abort",abort);
    }
    function abort() {
      cleanup();
      reject(new Error("Reader command expired"));
    }
    function wake() {
      if (signal?.aborted || performance.now()>=deadline) { abort(); return; }
      cleanup();
      resolve();
    }
    raf=window.requestAnimationFrame(wake);
    timer=window.setTimeout(wake,Math.min(40,Math.max(0,deadline-performance.now())));
    signal?.addEventListener("abort",abort,{once:true});
  });
}
