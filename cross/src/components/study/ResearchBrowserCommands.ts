import { dispatchLiveCommand, type LiveRequest, type LiveResult } from "../../store/liveCommands";

const actions = ["search","back","forward","reload","stop","status","print","save-pdf"] as const;
type BrowserAction = typeof actions[number];
export interface ResearchCommand {
  id:string;
  action:BrowserAction;
  query?:string;
  outputPath?:string;
  signal?:AbortSignal;
}

export function browserCommand(req:LiveRequest):ResearchCommand {
  const {args}=req;
  const action=actions.find(a=>a===args.action);
  if (!action) throw new Error("Unknown research browser action");
  const query=args.query ?? args.value;
  const outputPath=args.outputPath ?? args.out;
  if (action==="search" ? !query?.trim() : query!==undefined) throw new Error("Only browser search accepts a nonempty query");
  if (action==="save-pdf") {
    if (!outputPath || !/^(?:\/|[A-Za-z]:[\\/]|\\\\[^\\]+\\[^\\]+\\)/.test(outputPath) || !/\.pdf$/i.test(outputPath) || /\0/.test(outputPath))
      throw new Error("Saving a browser page requires an explicit absolute PDF destination");
  } else if (outputPath!==undefined) throw new Error("Only save-pdf accepts an output path");
  if (args.wait!==undefined && (!Number.isFinite(Number(args.wait)) || Number(args.wait)<0 || Number(args.wait)>10)) throw new Error("Invalid browser wait interval");
  if (req.signal?.aborted) throw new Error("Research browser request expired");
  return {id:req.id,action,query,outputPath,signal:req.signal};
}

// The document/study owner opens its inspector before handing off to its mounted drawer.
export async function runResearchBrowser(req:LiveRequest,openDrawer:()=>void|Promise<void>):Promise<LiveResult> {
  browserCommand(req);
  await openDrawer();
  const deadline=performance.now()+2200;
  for (;;) {
    if (req.signal?.aborted) throw new Error("Research browser request expired");
    const drawer=document.querySelector<HTMLElement>(".study-research[data-browser-owner]");
    if (drawer?.getClientRects().length) {
      return dispatchLiveCommand({...req,command:"research.browser.execute"});
    }
    if (performance.now()>=deadline) throw new Error("The research drawer did not open");
    await new Promise<void>(done=>window.setTimeout(done,16));
  }
}
