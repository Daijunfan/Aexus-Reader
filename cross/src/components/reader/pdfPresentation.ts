/** Resolve after the browser has finished a rendering update for a mounted PDF surface.
 * A timer can reject a stalled/hidden owner; it can never acknowledge a presentation.
 */
export function afterPdfPaint(element: Element, signal: AbortSignal | undefined, deadline: number): Promise<void> {
  return new Promise((resolve, reject) => {
    if (signal?.aborted || !element.isConnected || performance.now() >= deadline) {
      reject(new Error("PDF presentation expired or its surface was detached"));
      return;
    }
    let frame = 0, posted = false;
    const task = new MessageChannel();
    const size = typeof ResizeObserver === "undefined" ? null : new ResizeObserver(rendering);
    const timer = window.setTimeout(abort, Math.max(0, deadline - performance.now()));
    function clean() {
      size?.disconnect();
      window.cancelAnimationFrame(frame);
      window.clearTimeout(timer);
      task.port1.close();
      task.port2.close();
      signal?.removeEventListener("abort", abort);
    }
    function abort() {
      clean();
      reject(new Error("PDF presentation expired or its surface was detached"));
    }
    function rendering() {
      if (posted) return;
      if (!element.isConnected || signal?.aborted || performance.now() >= deadline) { abort(); return; }
      posted = true;
      // Both callbacks run inside a rendering update. The posted task can only run after it.
      size?.disconnect();
      window.cancelAnimationFrame(frame);
      task.port2.postMessage(null);
    }
    task.port1.onmessage = () => {
      if (!element.isConnected || signal?.aborted || performance.now() >= deadline) { abort(); return; }
      clean();
      resolve();
    };
    signal?.addEventListener("abort", abort, { once: true });
    size?.observe(element);
    frame = window.requestAnimationFrame(rendering);
  });
}
