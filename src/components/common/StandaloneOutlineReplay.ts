import { flushSync } from "react-dom";
import { api } from "../../api/tauri";
import type { LiveRequest, LiveResult } from "../../store/liveCommands";
import { waitForLiveValue } from "../../store/liveWait";
import { entries } from "../mindmap/workbookEditing";
import { isObject, requireReplayHost, type ReplayShell } from "./StandaloneReplayTypes";

function equal(a: unknown, b: unknown): boolean {
  if (Object.is(a,b)) return true;
  if (Array.isArray(a) || Array.isArray(b)) return Array.isArray(a) && Array.isArray(b) && a.length === b.length && a.every((v,i)=>equal(v,b[i]));
  if (!isObject(a) || !isObject(b)) return false;
  const fields = Object.keys(a);
  return fields.length === Object.keys(b).length && fields.every(key=>Object.hasOwn(b,key) && equal(a[key],b[key]));
}

export async function performOutlineReplay(request: LiveRequest, shell: ReplayShell): Promise<LiveResult> {
  requireReplayHost(request,shell);
  const text = request.args.text;
  const saveJSON = request.args.saveJSON === "true";
  if (request.command !== "mind.file-outline-replay" || !["true","false"].includes(request.args.saveJSON) ||
      typeof text !== "string" || !text.trim() || text.length > 4096) throw new Error("Invalid outline input replay");
  const status = shell.status(), original = shell.workbook?.();
  const initialRevision = status.revision, selection = status.selection;
  if (status.home !== false || status.mode !== "outline" || status.canUndo !== false || status.canRedo !== false ||
      typeof initialRevision !== "number" || !Array.isArray(selection) || selection.length !== 1 || !original ||
      !shell.commit) throw new Error("Outline replay requires one selected topic in a fresh open document");
  const sheet = original.sheets.find(s=>s.id === status.activeSheetID);
  const originalTopic = sheet && entries(sheet).find(({topic})=>topic.id === selection[0])?.topic;
  if (!sheet || !originalTopic || originalTopic.title === text) throw new Error("The selected Outline title must change");
  if (saveJSON && !shell.prepareOutlineJSON) throw new Error("This file owner has no isolated native JSON destination");
  const expected = structuredClone(original);
  const target = entries(expected.sheets[original.sheets.indexOf(sheet)]).find(({topic})=>topic.id === originalTopic.id);
  if (!target) throw new Error("The selected topic disappeared");
  target.topic.title = text;
  const check = () => {
    requireReplayHost(request,shell);
    const now = shell.status();
    if (now.home !== false || now.mode !== "outline" || now.sessionID !== status.sessionID || now.activeSheetID !== sheet.id) throw new Error("The active Outline session changed");
    return now;
  };
  const activeRow = () => Array.from(shell.host().querySelectorAll<HTMLElement>('[data-standalone-owner]:not([hidden]) .mm-outline [role="treeitem"][aria-selected="true"]')).find(row=>row.getClientRects().length && row.getBoundingClientRect().height > 0);
  const path = saveJSON ? await shell.prepareOutlineJSON!() : undefined;
  if (saveJSON && (typeof path !== "string" || !/\.json$/i.test(path) || path === status.filePath || check().filePath !== path)) throw new Error("The isolated JSON copy did not become the save target");
  const row = activeRow();
  if (!row || row.querySelector(".mm-tree-text strong")?.textContent !== originalTopic.title) throw new Error("The selected Outline row is not mounted");
  check();
  const key = new KeyboardEvent("keydown",{key:"F2",code:"F2",bubbles:true,cancelable:true});
  flushSync(()=>{row.focus({preventScroll:true});row.dispatchEvent(key);});
  if (!key.defaultPrevented) throw new Error("The Outline row did not receive the edit request");
  const input = await waitForLiveValue(()=>{
    check();
    const field = row.querySelector<HTMLInputElement>(".mm-tree-text input");
    return field?.getClientRects().length && field === document.activeElement && field.value === originalTopic.title ? field : null;
  },request.signal);
  const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,"value")?.set;
  if (!setter) throw new Error("No editable Outline title field");
  flushSync(()=>{
    setter.call(input,text);
    input.dispatchEvent(new InputEvent("input",{bubbles:true,inputType:"insertReplacementText",data:text}));
  });
  if (document.activeElement !== input || input.value !== text || !equal(shell.workbook?.(),original) || check().revision !== initialRevision) throw new Error("Input did not remain an uncommitted Outline draft");
  const commit = async () => {
    check();
    if (saveJSON) {
      if (!await shell.save()) throw new Error("The document owner did not complete Save");
    } else await shell.commit!();
    const now = check();
    if (activeRow()?.querySelector(".mm-tree-text input") || !equal(shell.workbook?.(),expected) || !equal(now.selection,selection) ||
        now.revision !== initialRevision + 1 || now.canUndo !== true || now.canRedo !== false) throw new Error("The Outline title did not commit in exactly one undoable revision");
    if (path) {
      const disk = await api.openWorkbookFile(path);
      const fresh = check();
      const expectedDisk = {...expected,metadata:{...expected.metadata,activeSheetId:sheet.foreignID ?? sheet.id}};
      if (fresh.filePath !== path || fresh.isDirty !== false || disk.revision !== fresh.fileRevision ||
          !(equal(disk.workbook,expected) || equal(disk.workbook,expectedDisk))) throw new Error("The complete saved JSON workbook did not match its file revision");
    }
  };
  await commit();
  await commit();
  await shell.dispatch("mind.undo");
  const undone = check();
  if (undone.revision !== initialRevision + 2 || undone.canUndo !== false || undone.canRedo !== true || !equal(undone.selection,selection) ||
      !equal(shell.workbook?.(),original)) throw new Error("One Undo did not restore the original Outline document");
  await shell.dispatch("mind.redo");
  const redone = check();
  if (redone.revision !== initialRevision + 3 || redone.canUndo !== true || redone.canRedo !== false || !equal(redone.selection,selection) ||
      !equal(shell.workbook?.(),expected)) throw new Error("One Redo did not restore the committed Outline title");
  return {
    editorClass:input.constructor.name,topicID:originalTopic.id,originalTitle:originalTopic.title,committedTitle:text,
    commitRevisionDelta:1,totalRevisionDelta:3,idempotentRepeat:true,singleUndoRestoredOriginal:true,singleRedoRestoredCommit:true,
    ...(path ? {usedWorkspaceSave:true,nativeJSONPath:path,firstSaveJSONReadbackMatched:true,repeatedSaveJSONReadbackMatched:true} : {}),
  };
}
