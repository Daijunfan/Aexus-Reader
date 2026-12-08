import type { LiveRequest } from "../../store/liveCommands";
import { deliverEditorReplay, isObject, type ReplayShell, type ReplayStep, validateFields } from "./StandaloneReplayTypes";
import { validateExpect } from "./StandaloneReplayState";

const workspaceRoutes = new Set([
  "assert","map","show-map","outline","show-outline","code","show-code","pitch","show-pitch",
  "zen","show-zen","tasks","show-tasks","close-mode","marker","markers","inspector","find",
  "insert","details","notes","boundary-style","boundary-details","minimap","zoom-in","zoom-out",
  "zoom-reset","focus","fit","child","sibling","undo","redo","escape","outline-edit-commit","outline-save-json",
]);
const assertions = [
  "mode","selection","selectedTitle","selectedParent","topicCount","revisionDelta","canUndo","canRedo",
  "editing","dirty","minimap","focused","focus","zoom","visible","absent","geometry",
  "unchangedDocument","unchangedSelection","routerHandled",
];

export function validateWorkspaceSteps(steps: ReplayStep[]) {
  if (!steps.length || steps.length > 200) throw new Error("Expected 1–200 workspace steps");
  for (const [index,step] of steps.entries()) {
    try {
      const action = step.action;
      if (typeof action !== "string" || !workspaceRoutes.has(action)) throw new Error("Unknown workspace action");
      const outline = action === "outline-edit-commit" || action === "outline-save-json";
      validateFields(step,["action","label","expect",...(outline ? ["text"] : []),...(action === "escape" ? ["responderFallback"] : [])]);
      if (step.label !== undefined && typeof step.label !== "string") throw new Error("Expected a text label");
      if (outline && (typeof step.text !== "string" || !step.text.trim() || step.text.length > 4096)) throw new Error("Expected 1–4096 UTF-16 units of nonblank Outline text");
      if (step.responderFallback !== undefined && typeof step.responderFallback !== "boolean") throw new Error("Expected a Boolean responderFallback");
      if (step.expect !== undefined || action === "assert") {
        validateExpect(step.expect,assertions);
        if (action !== "escape" && isObject(step.expect) && Object.hasOwn(step.expect,"routerHandled")) throw new Error("routerHandled requires Escape");
      }
    } catch (error) { throw new Error("Workspace step " + (index + 1) + ": " + String(error)); }
  }
}

export async function runWorkspaceReplay(steps: ReplayStep[], shell: ReplayShell, request: LiveRequest) {
  validateWorkspaceSteps(steps);
  return deliverEditorReplay("workspaceActions",steps,shell,request);
}
