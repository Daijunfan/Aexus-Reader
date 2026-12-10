import type { LiveRequest } from "../../store/liveCommands";
import { deliverEditorReplay, type ReplayShell, type ReplayStep } from "./StandaloneReplayTypes";
import { validateWorkspaceSteps } from "./replayValidation";
export { validateWorkspaceSteps } from "./replayValidation";

export async function runWorkspaceReplay(steps: ReplayStep[], shell: ReplayShell, request: LiveRequest) {
  validateWorkspaceSteps(steps);
  return deliverEditorReplay("workspaceActions",steps,shell,request);
}
