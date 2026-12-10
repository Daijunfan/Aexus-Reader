const duration = .20;
const maximumPixels = 16_777_216;
const visibleContent = (root: HTMLElement) => Array.from(root.querySelectorAll<HTMLElement>(":scope > .workbook-home-page, :scope > .workbook-editor:not([hidden])")).filter(node => node.isConnected && node.getClientRects().length);
const reduced = () => matchMedia("(prefers-reduced-motion: reduce)").matches;
const eased = (t: number) => 1 - (1 - t) ** 3;

interface Navigation {
  root: HTMLElement;
  isolated: boolean;
  visible(): Promise<boolean>;
  raster(requestID?: string): Promise<ArrayBuffer>;
  check(): void;
  apply(): void;
  mounted(): Promise<void>;
}

async function captureContent(root: HTMLElement, png: ArrayBuffer, viewport: {width:number;height:number}, bounds: DOMRect, manual: boolean) {
  if (!png.byteLength || viewport.width !== innerWidth || viewport.height !== innerHeight) throw new Error("The outgoing workbook viewport changed before its native capture");
  const image = new Image(), url = URL.createObjectURL(new Blob([png],{type:"image/png"}));
  try {
    image.src = url; await image.decode();
    const sx = image.naturalWidth / viewport.width, sy = image.naturalHeight / viewport.height;
    const x = Math.max(0,bounds.left), y = Math.max(0,bounds.top);
    const width = Math.min(viewport.width,bounds.right)-x, height = Math.min(viewport.height,bounds.bottom)-y;
    const scale = Math.min(manual ? 2 : Math.max(1,Math.min(2,devicePixelRatio)),sx,sy,Math.sqrt(maximumPixels/(width*height)));
    if (!root.isConnected || width <= 1 || height <= 1 || !Number.isFinite(scale) || scale <= 0) throw new Error("The outgoing document has no drawable content bounds");
    const layer = document.createElement("canvas");
    layer.width = Math.floor(width*scale); layer.height = Math.floor(height*scale);
    if (!layer.width || !layer.height || layer.width*layer.height > maximumPixels) throw new Error("Document transition exceeds its bitmap budget");
    const graphics = layer.getContext("2d");
    if (!graphics) throw new Error("Could not allocate the outgoing content bitmap");
    graphics.drawImage(image,x*sx,y*sy,width*sx,height*sy,0,0,layer.width,layer.height);
    layer.setAttribute("aria-hidden","true");
    return layer;
  } finally { URL.revokeObjectURL(url); }
}

/** Both user navigation and isolated replay draw this native snapshot of the outgoing content. */
export class StandaloneNavigationMotion {
  private frame: number | null = null;
  private layer: HTMLCanvasElement | null = null;
  private manual: {id:string;time:number;release():void} | null = null;
  private began: number | null = null;
  private progress = 1;
  private captureMs = 0;
  private mountMs = 0;
  private epoch = 0;
  private busy = false;

  get settled() { return !this.busy; }
  private now() { return this.manual?.time ?? performance.now()/1000; }
  private cancelFrame() { if (this.frame !== null) cancelAnimationFrame(this.frame); this.frame = null; }
  private clear() {
    this.cancelFrame();
    if (this.layer) { this.layer.remove(); this.layer.width = 0; this.layer.height = 0; }
    this.layer = null; this.began = null; this.progress = 1;
  }
  dispose() { this.epoch++; this.manual?.release(); this.manual = null; this.clear(); }
  cancel(id: string) { if (this.manual?.id === id) this.dispose(); }
  private advance(time: number) {
    if (!this.layer || this.began === null) return;
    this.progress = Math.max(0,Math.min(1,(time-this.began)/duration));
    if (this.progress >= 1 || reduced()) { this.clear(); return; }
    this.layer.style.opacity = String(1-eased(this.progress));
  }
  private place(layer: HTMLCanvasElement, holder: HTMLElement, content: HTMLElement) {
    const rect = content.getBoundingClientRect(), parent = holder.getBoundingClientRect();
    Object.assign(layer.style,{left:(rect.left-parent.left)+"px",top:(rect.top-parent.top)+"px",width:rect.width+"px",height:rect.height+"px"});
  }
  private animate() {
    this.cancelFrame();
    if (!this.layer || this.manual) return;
    this.frame = requestAnimationFrame(() => {
      this.frame = null;
      if (document.visibilityState !== "visible") { this.clear(); return; }
      this.advance(this.now()); this.animate();
    });
  }

  async move(nav: Navigation) {
    if (this.busy) throw new Error("Another workbook navigation is in progress");
    this.busy = true;
    const generation = this.epoch, manual = this.manual;
    const valid = () => { if (this.epoch !== generation) throw new Error("Document navigation expired"); nav.check(); };
    try {
      valid();
      const source = visibleContent(nav.root)[0];
      if (manual && (!source || reduced())) throw new Error("The outgoing content presenter is unavailable for manual capture");
      let next: HTMLCanvasElement | null = null;
      if (source && !reduced() && (manual !== null || (!nav.isolated && document.visibilityState === "visible"))) {
        try {
          const visible = await nav.visible(); valid();
          if (manual ? visible : !visible) throw new Error("The document window visibility changed before navigation");
          this.advance(this.now()); this.cancelFrame();
          const began = performance.now(), viewport = {width:innerWidth,height:innerHeight}, bounds = source.getBoundingClientRect();
          const pixels = await nav.raster(manual?.id); valid();
          next = await captureContent(nav.root,pixels,viewport,bounds,manual !== null); valid();
          this.captureMs = Math.max(0,performance.now()-began);
        } catch (error) { if (manual) throw error; valid(); next = null; }
      }
      valid();
      this.clear();
      const holder = nav.root.querySelector<HTMLElement>(":scope > .wb-navigation-layer");
      if (next && source && holder) {
        this.place(next,holder,source); next.style.opacity = "1"; holder.replaceChildren(next); this.layer = next;
      } else if (manual) throw new Error("The real outgoing content bitmap could not be attached");
      const started = performance.now();
      nav.apply();
      await nav.mounted();
      if (generation !== this.epoch || !nav.root.isConnected) throw new Error("Document navigation expired during mount");
      this.mountMs = Math.max(0,performance.now()-started);
      if (!next || !holder || this.layer !== next) return;
      const target = visibleContent(nav.root)[0];
      if (!target) { this.clear(); if (manual) throw new Error("The new document did not mount its content presenter"); return; }
      this.place(next,holder,target);
      this.progress = 0; this.began = this.now(); this.animate();
    } catch (error) {
      if (this.began === null) this.clear();
      throw error;
    } finally {
      this.busy = false;
      if (!this.manual && this.layer && this.frame === null) this.animate();
    }
  }

  begin(root: HTMLElement, id: string, visible: boolean, signal?: AbortSignal) {
    const view = visibleContent(root)[0]?.getBoundingClientRect();
    if (this.manual || this.busy || signal?.aborted || visible || reduced() || !view || view.width <= 1 || view.height <= 1) throw new Error("Cannot start the document presenter's hidden manual clock");
    this.clear(); this.captureMs = 0; this.mountMs = 0;
    const abort = () => this.cancel(id);
    this.manual = {id,time:0,release:() => signal?.removeEventListener("abort",abort)};
    signal?.addEventListener("abort",abort,{once:true});
  }
  sample(id: string, time: number, visible: boolean) {
    if (!this.manual || this.manual.id !== id || this.busy || visible || reduced() || !Number.isFinite(time) ||
        time < this.manual.time || time > 60) throw new Error("The document presenter cannot sample the requested manual time");
    this.manual.time = time; this.advance(time);
  }
  end(id: string) {
    if (!this.manual || this.manual.id !== id) throw new Error("Document motion sampling is not active");
    this.dispose();
  }
  state(root: HTMLElement, visible: boolean) {
    return {manualSampling:Number(!!this.manual),sampleTime:this.now(),transitionAnimating:Number(this.began !== null),
      transitionDuration:duration,transitionProgress:this.progress,transitionEasedProgress:eased(this.progress),
      outgoingOpacity:this.layer ? Number(getComputedStyle(this.layer).opacity) : 0,
      outgoingSnapshotPixels:this.layer ? this.layer.width*this.layer.height : 0,outgoingCaptureMilliseconds:this.captureMs,
      incomingMountMilliseconds:this.mountMs,displayLinkRunning:Number(this.frame !== null),mountedHostCount:visibleContent(root).length,
      windowVisible:Number(visible),reduceMotion:Number(reduced())};
  }
}
