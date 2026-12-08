import type { LiveRequest, LiveResult } from "../../store/liveCommands";
import { useAexusStore } from "../../store/useAexusStore";
import type { Workbook } from "../../types/aexus";

export type ReplayStep = Record<string,unknown>;
export interface ReplayShell {
  dispatch(command: string, args?: Record<string,string>): Promise<LiveResult>;
  commit?(): Promise<void>;
  home(): Promise<void>;
  resume(): Promise<void>;
  save(): Promise<boolean>;
  prepareOutlineJSON?(): Promise<string>;
  status(): LiveResult;
  host(): HTMLElement;
  workbook?(): Workbook | undefined;
  documentAction?(action: string, step: ReplayStep): Promise<LiveResult>;
}

export function isObject(value: unknown): value is ReplayStep {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

export function requireReplayHost(req: LiveRequest, shell: ReplayShell) {
  const state = useAexusStore.getState();
  const root = shell.host();
  if (req.signal?.aborted || !state.headlessHost || state.route.kind !== "workbook" ||
      !root?.isConnected || !root.getClientRects().length) {
    throw new Error("The isolated standalone editor is no longer available");
  }
}

export function readReplaySteps(raw: unknown, limit: number): ReplayStep[] {
  const value: unknown = typeof raw === "string" ? JSON.parse(raw) : raw;
  const list = Array.isArray(value) ? value : isObject(value) && (value.version === undefined || value.version === 1) ? value.steps : undefined;
  if (!Array.isArray(list) || !list.length || list.length > limit || !list.every(isObject)) throw new Error("Invalid or oversized replay step list");
  return list as ReplayStep[];
}

export function validateFields(object: ReplayStep, fields: readonly string[]) {
  for (const key of Object.keys(object)) if (!fields.includes(key)) throw new Error("Unexpected replay field: " + key);
}

export async function deliverEditorReplay(
  kind: "actions" | "workspaceActions", steps: ReplayStep[], shell: ReplayShell, request: LiveRequest,
): Promise<LiveResult> {
  requireReplayHost(request, shell);
  if (shell.status().home === true) throw new Error("Open the document before replaying editor actions");
  const report = await shell.dispatch("mind.editor-replay", {kind, stepsJSON:JSON.stringify(steps)});
  requireReplayHost(request, shell);
  const rows = report.steps;
  if (report.passed !== true || report.stepCount !== steps.length || !Array.isArray(rows) ||
      rows.length !== steps.length || !isObject(report.initial) || !isObject(report.final) ||
      !Number.isSafeInteger(report.actionCount) || !Number.isSafeInteger(report.assertionCount) ||
      Number(report.actionCount) < 0 || Number(report.assertionCount) < 0 ||
      rows.some((row, i) => !isObject(row) || row.passed !== true || row.step !== i + 1 ||
        row.action !== steps[i].action || !isObject(row.before) || !isObject(row.after))) {
    throw new Error("Incomplete or out-of-order editor replay receipt: " + kind);
  }
  return report;
}
