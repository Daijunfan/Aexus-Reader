import { useLayoutEffect, useRef, useState, type RefObject } from "react";
import { save } from "@tauri-apps/plugin-dialog";
import { api } from "../../api/tauri";
import { FoldJobError } from "../../api/foldExport";
import { useText } from "../../store/i18n";
import { useAexusStore, type AppRoute } from "../../store/useAexusStore";
import type { AexusDocument, PdfReadingFold } from "../../types/aexus";
import type { FoldExportOutcome } from "../../types/foldExport";
import type { ReaderFoldExportActions } from "./ReaderPDFFoldControls";

interface Options {
  document: AexusDocument;
  studySetID: string | null;
  scopeKey: string;
  host: RefObject<HTMLElement | null>;
  canStart?: () => boolean;
}
interface Operation {
  owner: object;
  dbPath: string;
  originRoute: AppRoute;
  phase: "choosing" | "starting" | "waiting" | "unconfirmed";
  outputPath: string | null;
  jobID: string | null;
  cancelRequested: boolean;
  cancelPending: boolean;
  cancelAcknowledged: boolean;
  waiting: boolean;
  finished: boolean;
  lastNotice: string | null;
}
const messageOf = (reason: unknown) => reason instanceof Error ? reason.message : String(reason);
const filename = (path: string) => path.split(/[\\/]/).at(-1) || path;

function suggestedName(title: string, suffix: string, kind: "pdf" | "png", windows: boolean) {
  let stem = (title + " · " + suffix).replace(/[/:]/g, "-");
  if (windows) stem = stem.replace(/[\\<>:"|?*\u0000-\u001f]/g, "-").replace(/[. ]+$/, "");
  return stem + "." + kind;
}

/** One real background job, with its original source and an independently confirmed outcome. */
export function useReaderFoldExport(options: Options): ReaderFoldExportActions {
  const t = useText(), dbPath = useAexusStore(state => state.dbPath), route = useAexusStore(state => state.route);
  const latest = useRef({ options, t }), scope = useRef<object | null>(null), active = useRef<Operation | null>(null);
  const [shown, setShown] = useState<{ owner: object; running: boolean } | null>(null);
  useLayoutEffect(() => { latest.current = { options, t }; });
  useLayoutEffect(() => {
    const owner = {};
    scope.current = owner; active.current = null; setShown(null);
    return () => {
      if (scope.current === owner) { scope.current = null; active.current = null; }
      // An accepted job owns its frozen database independently. Leaving this reader
      // suppresses local UI updates; it does not turn an export into a cancellation.
    };
  }, [dbPath, route, options.scopeKey, options.document.id, options.studySetID]);

  function ownsView(operation: Operation) {
    const current = useAexusStore.getState();
    return scope.current === operation.owner && current.dbPath === operation.dbPath && current.route === operation.originRoute;
  }
  function publish(operation: Operation) {
    if (ownsView(operation) && active.current === operation)
      setShown({ owner: operation.owner, running: operation.phase !== "choosing" && !operation.finished });
  }
  function notify(operation: Operation, message: string) {
    if (!ownsView(operation) || operation.lastNotice === message) return;
    operation.lastNotice = message;
    useAexusStore.getState().showToast(message);
  }
  function finish(operation: Operation) {
    operation.finished = true;
    if (active.current === operation) { active.current = null; if (ownsView(operation)) setShown(null); }
  }
  function uncertain(operation: Operation, reason: unknown) {
    const text = latest.current.t;
    notify(operation, text("导出结果尚未确认：", "The export result is unconfirmed: ") + messageOf(reason)
      + text("\n请检查所选输出文件：", "\nCheck the selected output file: ") + operation.outputPath);
  }
  function accept(operation: Operation, outcome: FoldExportOutcome) {
    if (operation.finished) return;
    const text = latest.current.t;
    let message: string;
    if (outcome.status === "committed") {
      if (!outcome.summary?.outputPath) throw new FoldJobError("ipc", text("未收到完整的导出回执", "The export receipt is incomplete"));
      message = text("已导出 ", "Exported ") + filename(outcome.summary.outputPath);
    } else if (outcome.status === "cancelled") {
      message = text("已取消折叠导出", "Fold export cancelled");
    } else {
      const evidence = outcome.publication === "committed"
        ? text("\n文件已写入，但完整导出回执不可用；请检查：", "\nThe file was published, but its complete receipt is unavailable. Check: ")
        : outcome.publication === "unknown"
          ? text("\n输出文件可能已生成；请检查：", "\nThe output file may have been written. Check: ") : "";
      message = outcome.error.message + (evidence ? evidence + operation.outputPath : "");
    }
    finish(operation); notify(operation, message);
  }
  async function observe(operation: Operation): Promise<void> {
    if (!operation.jobID || operation.finished || operation.waiting) return;
    operation.waiting = true;
    try {
      accept(operation, await api.waitFoldExport(operation.jobID));
    } catch (reason) {
      if (operation.finished) return;
      operation.phase = "unconfirmed";
      // A temporary transport failure retains the same handle for an explicit
      // cancellation and another wait. It never starts another export.
      if (reason instanceof FoldJobError && (reason.kind === "jobUnavailable" || reason.kind === "hostUnavailable"))
        finish(operation);
      else publish(operation);
      uncertain(operation, reason);
    } finally { operation.waiting = false; }
  }
  async function requestCancel(operation: Operation): Promise<void> {
    if (!operation.jobID || operation.finished || operation.cancelPending || operation.cancelAcknowledged) return;
    operation.cancelPending = true;
    try {
      const reply = await api.cancelFoldExport(operation.jobID);
      if (!operation.finished) {
        // cancelRequested, tooLate and finished all require the actual wait result.
        operation.cancelAcknowledged = reply.status === "cancelRequested" || reply.status === "tooLate" || reply.status === "finished";
      }
    } catch (reason) {
      if (!operation.finished) notify(operation, latest.current.t("取消请求尚未确认：", "The cancellation request is unconfirmed: ") + messageOf(reason));
    } finally {
      operation.cancelPending = false;
      if (!operation.finished && !operation.waiting) void observe(operation);
    }
  }

  function choose(kind: "pdf" | "png", fold?: PdfReadingFold) {
    if (active.current) return;
    const initial = latest.current.options, owner = scope.current, state = useAexusStore.getState();
    const originRoute = state.route, host = initial.host.current, documentID = initial.document.id, studySetID = initial.studySetID;
    const ownsSource = () => {
      const current = latest.current.options, now = useAexusStore.getState();
      const study = studySetID ? now.studySets.find(item => item.id === studySetID && !item.isTrashed) : null;
      const inRoute = studySetID ? now.route.kind === "study" && now.route.studySetId === studySetID
        : now.route.kind === "document" && now.route.documentId === documentID;
      return !!owner && scope.current === owner && now.ready && !now.headlessHost && now.dbPath === dbPath
        && now.route === originRoute && inRoute && current.scopeKey === initial.scopeKey
        && current.document.id === documentID && current.document.format === "pdf" && !current.document.isTrashed
        && current.studySetID === studySetID && (!studySetID || !!study?.documentIDs.includes(documentID))
        && now.documents.some(item => item.id === documentID && !item.isTrashed && item.format === "pdf")
        && !!host?.isConnected && host === current.host.current && host.dataset.readerDocumentId === documentID
        && host.getClientRects().length > 0 && (current.canStart?.() ?? true)
        && (!fold || current.document.pdfReadingFolds?.some(item => item.id === fold.id) === true);
    };
    if (!ownsSource() || !owner) return;
    const operation: Operation = { owner, dbPath, originRoute, phase: "choosing", outputPath: null, jobID: null,
      cancelRequested: false, cancelPending: false, cancelAcknowledged: false, waiting: false, finished: false, lastNotice: null };
    active.current = operation;
    void (async () => {
      try {
        const chooser = { filters: [{ name: kind.toUpperCase(), extensions: [kind] }] };
        let outputPath = await save({ ...chooser, defaultPath: suggestedName(initial.document.title,
          fold?.title ?? latest.current.t("折叠版", "Folded"), kind, state.platform === "windows") });
        while (outputPath && ownsSource() && !outputPath.toLowerCase().endsWith("." + kind)) {
          // Obtain the native chooser's overwrite approval for the exact final path.
          outputPath = await save({ ...chooser, defaultPath: outputPath + "." + kind });
        }
        if (!outputPath || !ownsSource()) { finish(operation); return; }
        operation.outputPath = outputPath; operation.phase = "starting"; publish(operation);
        const job = await api.startFoldExport({ documentID, studySetID, foldID: fold?.id ?? null, outputPath });
        if (!job || typeof job.jobId !== "string" || !job.jobId.trim())
          throw new FoldJobError("ipc", latest.current.t("未收到折叠导出任务编号", "No fold export job identifier was returned"));
        operation.jobID = job.jobId; operation.phase = "waiting"; publish(operation);
        if (operation.cancelRequested) void requestCancel(operation);
        await observe(operation);
      } catch (reason) {
        const mayHaveStarted = operation.phase !== "choosing"
          && (!(reason instanceof FoldJobError) || reason.kind === "ipc" || reason.kind === "internal");
        finish(operation);
        if (mayHaveStarted) uncertain(operation, reason);
        else notify(operation, messageOf(reason));
      }
    })();
  }
  function cancel() {
    const operation = active.current;
    if (!operation || operation.finished || operation.phase === "choosing" || operation.cancelPending) return;
    operation.cancelRequested = true;
    if (operation.jobID) {
      if (operation.cancelAcknowledged) { if (!operation.waiting) void observe(operation); }
      else void requestCancel(operation);
    }
  }
  return { running: Boolean(shown && shown.owner === scope.current && shown.running), choose, cancel };
}
