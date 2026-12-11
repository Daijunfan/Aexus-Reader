// Match PDFPulseOverlayNSView. Geometry belongs to the jump, feedback to its first visible hit.
const durationMs = 2150;
const clocks = new WeakMap<object, { source: string; start: number }>();

/** All slices of one sheet share a clock; remounting a slice cannot restart a consumed jump. */
export function readerSourcePulse(owner: object, source: string) {
  const markers = new Set<HTMLSpanElement>();
  const motion = window.matchMedia("(prefers-reduced-motion: reduce)");
  let frame = 0, timer = 0;

  function stop() {
    window.cancelAnimationFrame(frame);
    window.clearTimeout(timer);
    document.removeEventListener("visibilitychange", refresh);
    window.removeEventListener("pageshow", refresh);
    motion.removeEventListener("change", refresh);
  }

  function paint() {
    const clock = clocks.get(owner);
    if (!clock || clock.source !== source || !markers.size) return;
    const elapsed = performance.now() - clock.start;
    if (elapsed >= durationMs) {
      for (const node of markers) node.style.removeProperty("opacity");
      stop();
      return;
    }
    const envelope = motion.matches ? 1 : 1 - (elapsed / durationMs) ** 2.2;
    const breathing = motion.matches ? 1 : .75 + .25 * Math.cos(elapsed / 1000 * 9);
    for (const node of markers) {
      node.style.opacity = String(envelope);
      node.style.setProperty("--pulse-fill", 18 * breathing + "%");
    }
    if (!motion.matches) frame = window.requestAnimationFrame(paint);
  }

  // Hidden WebKit windows can suspend animation frames. Keep a real deadline even without motion.
  function refresh() {
    stop();
    const clock = clocks.get(owner);
    if (!clock || clock.source !== source || !markers.size) return;
    document.addEventListener("visibilitychange", refresh);
    window.addEventListener("pageshow", refresh);
    motion.addEventListener("change", refresh);
    timer = window.setTimeout(refresh, Math.ceil(clock.start + durationMs - performance.now()));
    paint();
  }

  return {
    expired() {
      const clock = clocks.get(owner);
      return !!clock && (clock.source !== source || performance.now() - clock.start >= durationMs);
    },
    begin() {
      if (!clocks.has(owner)) clocks.set(owner, { source, start: performance.now() });
      refresh();
    },
    attach(node: HTMLSpanElement | null) {
      if (!node) return;
      markers.add(node);
      refresh();
      return () => {
        node.style.removeProperty("opacity");
        node.style.removeProperty("--pulse-fill");
        markers.delete(node);
        if (!markers.size) stop();
      };
    },
  };
}
