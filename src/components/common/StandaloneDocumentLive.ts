import type { LiveRequest, LiveResult } from "../../store/liveCommands";
import { requireReplayHost, type ReplayShell } from "./StandaloneReplayTypes";

const noArgs = new Set("status ping home show-home resume-document close-document next-document previous-document showcase templates close-templates parent clear collapse expand undo redo fit inspector find marker insert close-insert close-mode minimap details outline tasks code pitch zen".split(" "));
const optional = new Set("new child sibling sheet-add callout query zoom child-map center".split(" "));
const required = new Set("rename sheet theme skeleton map-skeleton branch-skeleton template template-sheet select focus focus-branch view set-view".split(" "));

function parse(words: string[]) {
  const [name, ...args] = words;
  if (noArgs.has(name) && !args.length) return {name:name === "ping" ? "status" : name === "show-home" ? "home" : name, args:{}};
  if (optional.has(name) && args.length <= 1) return {name, args:args.length ? {value:args[0]} : {}};
  if (required.has(name) && args.length === 1 && args[0].trim()) {
    if (["view","set-view"].includes(name)) return {name:"mode",args:{value:args[0]}};
    if (["select","focus","focus-branch"].includes(name)) return {name:name === "select" ? "select" : "focus",args:{topic:args[0]}};
    return {name,args:{value:args[0]}};
  }
  if ((name === "open" && args.length === 1 || name === "save" && args.length <= 1) && (!args.length || args[0].trim())) return {name,args:args.length ? {path:args[0]} : {}};
  if (["delete","boundary","summary","merge-sources"].includes(name)) return {name,args:args.length ? {topics:JSON.stringify(args)} : {}};
  if (name === "relationship" && [0,2,3].includes(args.length)) {
    const parameters: Record<string,string> = {};
    for (const [i,key] of ["source","target","title"].entries()) if (args[i] !== undefined) parameters[key] = args[i];
    return {name,args:parameters};
  }
  throw new Error("Invalid arguments or unavailable document live command: " + name);
}

export async function replayDocumentLive(words: string[], shell: ReplayShell, request: LiveRequest): Promise<LiveResult> {
  requireReplayHost(request,shell);
  let liveResponse: LiveResult;
  try {
    const call = parse(words);
    if (call.name === "templates" && shell.documentAction) await shell.documentAction("home",{section:"templates"});
    else if (call.name === "close-templates" && shell.status().home === true) {
      if (!shell.status().documentCount) return {liveOK:true,liveMode:"templates",liveMessage:"No document to resume",liveResponse:{ok:true,mode:"templates",message:"No document to resume"}};
      await shell.resume();
    } else {
      const visual = ["mode","outline","pitch","zen","inspector","close-mode","tasks","details","marker","insert","close-insert","minimap"];
      if (shell.status().home === true && visual.includes(call.name)) await shell.resume();
      const args: Record<string,string> = {};
      for (const [key,value] of Object.entries(call.args)) if (typeof value === "string") args[key] = value;
      const result = await shell.dispatch("mind." + call.name,args);
      if (result.result === false) throw new Error(call.name === "close-document" ? "Document close canceled" : "Document operation canceled");
    }
    requireReplayHost(request,shell);
    const status = shell.status(); liveResponse = {...status,ok:true,message:"OK"};
  } catch (cause) {
    requireReplayHost(request,shell);
    liveResponse = {ok:false,message:cause instanceof Error ? cause.message : String(cause)};
  }
  return {liveOK:liveResponse.ok,liveMessage:liveResponse.message,liveMode:liveResponse.mode,liveResponse,liveArgs:words};
}
