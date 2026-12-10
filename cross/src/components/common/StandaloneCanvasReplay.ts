import type { LiveRequest, LiveResult } from "../../store/liveCommands";
import { deliverEditorReplay, requireReplayHost, type ReplayShell, type ReplayStep } from "./StandaloneReplayTypes";
import { validateCanvasSteps } from "./replayValidation";
export { validateCanvasSteps } from "./replayValidation";

export async function runCanvasReplay(steps: ReplayStep[], shell: ReplayShell, request: LiveRequest): Promise<LiveResult> {
  validateCanvasSteps(steps);
  requireReplayHost(request, shell);
  const root = shell.host();
  const sessionID = shell.status().sessionID;
  function activeCanvas() {
    requireReplayHost(request, shell);
    if (shell.host() !== root || typeof sessionID !== "string" || !sessionID || shell.status().sessionID !== sessionID) {
      throw new Error("The active standalone workbook changed during replay");
    }
    const editors = root.querySelectorAll<HTMLElement>(".workbook-editor[data-standalone-owner]:not([hidden]):not([inert])");
    const editor = editors[0];
    if (editors.length !== 1 || editor.dataset.standaloneOwner !== sessionID) throw new Error("The active document editor did not match its workbook session");
    const canvases = Array.from(editor.querySelectorAll<HTMLCanvasElement>("canvas.gs-canvas")).filter(canvas => {
      const bounds = canvas.getBoundingClientRect();
      return canvas.isConnected && canvas.closest("[data-standalone-owner]") === editor && bounds.width > 0 && bounds.height > 0;
    });
    if (canvases.length !== 1) throw new Error("The active workbook does not have exactly one mounted map canvas");
    return canvases[0];
  }
  const canvas = activeCanvas();
  const report = await deliverEditorReplay("actions", steps, shell, request);
  if (activeCanvas() !== canvas) throw new Error("The standalone canvas changed during replay");
  return report;
}
