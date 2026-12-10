import type { LiveRequest, LiveResult } from "../../store/liveCommands";
import { readReplaySteps, requireReplayHost, type ReplayShell } from "./StandaloneReplayTypes";
import { runCanvasReplay, validateCanvasSteps } from "./StandaloneCanvasReplay";
import { runWorkspaceReplay, validateWorkspaceSteps } from "./StandaloneWorkspaceReplay";
import { runDocumentReplay, validateDocumentSteps } from "./StandaloneDocumentReplay";

export async function runStandaloneReplay(request: LiveRequest, shell: ReplayShell): Promise<LiveResult> {
  requireReplayHost(request,shell);
  const { actionsJSON, workspaceActionsJSON, documentActionsJSON } = request.args;
  if (documentActionsJSON !== undefined && (actionsJSON !== undefined || workspaceActionsJSON !== undefined)) {
    throw new Error("Document replay requires a separate document session");
  }
  const canvas = actionsJSON === undefined ? undefined : readReplaySteps(actionsJSON,1000);
  const workspace = workspaceActionsJSON === undefined ? undefined : readReplaySteps(workspaceActionsJSON,200);
  const documents = documentActionsJSON === undefined ? undefined : readReplaySteps(documentActionsJSON,200);
  if (canvas) validateCanvasSteps(canvas);
  if (workspace) validateWorkspaceSteps(workspace);
  if (documents) validateDocumentSteps(documents);
  const receipt: LiveResult = {};
  if (canvas) receipt.actions = await runCanvasReplay(canvas,shell,request);
  if (workspace) receipt.workspaceActions = await runWorkspaceReplay(workspace,shell,request);
  if (documents) receipt.documentActions = await runDocumentReplay(documents,shell,request);
  requireReplayHost(request,shell);
  return receipt;
}
