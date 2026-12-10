import { useRef, useState, useSyncExternalStore } from "react";
import { save } from "@tauri-apps/plugin-dialog";
import { writeTextFile } from "@tauri-apps/plugin-fs";
import { useText } from "../../store/i18n";
import type { Workbook } from "../../types/aexus";
import { WorkbookSession } from "./WorkbookSession";

type BrowserFile = { createWritable: () => Promise<{write: (content: string) => Promise<void>; close: () => Promise<void>}> };
type FileWindow = Window & {
  showSaveFilePicker?: (options: {suggestedName: string}) => Promise<BrowserFile>;
};

async function saveDraft(book: Workbook, id: string, description: string): Promise<boolean> {
  const suffix = id.replace(/[^A-Za-z0-9_-]/g, "_");
  const timestamp = new Date().toISOString().replace(/[:.]/g, "-");
  const filename = "aexus-draft-" + suffix + "-" + timestamp + ".json";
  // The JSON file includes every stored topic, attachment entry and unknown workbook field.
  const content = JSON.stringify(book);
  if ("__TAURI_INTERNALS__" in window) {
    const path = await save({ defaultPath:filename, filters:[{name:description, extensions:["json"]}] });
    if (!path) return false;
    await writeTextFile(path, content);
    return true;
  }
  const browser = window as FileWindow;
  if (!browser.showSaveFilePicker) throw new Error("workbook-save-unavailable");
  try {
    const file = await browser.showSaveFilePicker({suggestedName:filename});
    const stream = await file.createWritable();
    await stream.write(content);
    await stream.close();
    return true;
  } catch (reason) {
    if (reason instanceof DOMException && reason.name === "AbortError") return false;
    throw reason;
  }
}

export function WorkbookRecovery({session}:{session: WorkbookSession}) {
  const t = useText();
  const state = useSyncExternalStore(session.subscribe, session.snapshot);
  const [busy,setBusy] = useState(false);
  const [message,setMessage] = useState("");
  const active = useRef(false);
  if (!state.error && !state.conflict && !state.blocked) return null;
  const backup = async (restore: boolean) => {
    if (active.current) return;
    const {book,conflict,blocked,dirty} = session.snapshot();
    const owns = session.captureOwner();
    if (!book || (!conflict && !blocked) || !owns()) return;
    active.current = true; setBusy(true); setMessage("");
    try {
      const saved = await saveDraft(dirty ? book : blocked?.draft ?? book,session.id,t("工作簿草稿","Workbook draft"));
      if (!saved || !owns()) return;
      if (!restore) { setMessage(t("草稿已保存。","Draft saved.")); return; }
      const restored = await session.restoreRemoteAfterBackup(book,conflict,blocked);
      if (!restored && owns()) setMessage(t("草稿已保存，当前编辑仍然保留。请核对后再次操作。","The draft was saved and your current edits are retained. Review them before trying again."));
    } catch (reason) {
      setMessage(reason instanceof Error && reason.message === "workbook-save-unavailable"
        ? t("浏览器无法确认已写入文件。请在桌面应用中保存草稿。","This browser cannot confirm a file write. Save the draft in the desktop app.")
        : String(reason));
    } finally {
      active.current = false; setBusy(false);
    }
  };
  return <div className="mm-error" role="alert">
    <span>{state.blocked ? state.error : state.conflict ? t("工作簿已由其他窗口或命令行更新，本地编辑已保留。","The workbook changed in another window or the CLI. Your local edits are retained.") : state.error}</span>
    {state.blocked && <span>{state.blocked.commit ?
      t("已保存，但编辑器未确认采用。请先备份草稿。","Saved, but the editor did not adopt the result. Back up your draft first.") :
      t("已暂停自动保存。请备份草稿后加载最新版本。","Autosave is paused. Back up the draft before loading the latest version.")}</span>}
    {state.conflict || state.blocked ? <><button disabled={busy || state.saving} onClick={()=>void backup(false)}>{t("导出本地草稿","Export local draft")}</button>
      <button disabled={busy || state.saving} onClick={()=>void backup(true)}>{t("备份草稿并加载新版本","Back up draft and load latest")}</button></> :
      <button disabled={state.saving} onClick={()=>{setMessage(""); void (state.dirty ? session.flush() : session.load());}}>{t("重试","Retry")}</button>}
    {message && <span role="status">{message}</span>}
  </div>;
}
