import { useCallback, useEffect, useRef, useState } from "react";
import { open, save } from "@tauri-apps/plugin-dialog";
import { join } from "@tauri-apps/api/path";
import { api } from "../../api/tauri";
import { useAexusFields } from "../../store/useAexusStore";
import type { BackupManifest, BackupScheduleConfig, NotebookVersionInfo } from "../../types/aexus";
import { LibraryDialog } from "./LibraryControls";

type Translate = (zh: string, en: string) => string;
type Job = () => Promise<void>;

function useJob() {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const lock = useRef(false);
  const run = useCallback(async (job: Job) => {
    if (lock.current) return;
    lock.current = true; setBusy(true); setError("");
    try { await job(); } catch (err) { setError(String(err)); }
    finally { lock.current = false; setBusy(false); }
  }, []);
  return { busy, error, run };
}

export function VersionLibrary({ t }: { t: Translate }) {
  const { studySets, refreshLibrary, showToast } = useAexusFields("studySets", "refreshLibrary", "showToast");
  const studies = studySets.filter(study => !study.isTrashed);
  const [owner, setOwner] = useState("");
  const [note, setNote] = useState("");
  const [versions, setVersions] = useState<NotebookVersionInfo[]>([]);
  const [storage, setStorage] = useState<{uniqueObjectCount: number; dedupedBytes: number}>();
  const [selectedId, setSelectedId] = useState("");
  const [diff, setDiff] = useState("");
  const [previewOwner,setPreviewOwner] = useState<string | null>(null);
  const [previewError,setPreviewError] = useState("");
  const [confirm, setConfirm] = useState<"restore" | "delete" | null>(null);
  const { busy, error, run } = useJob();
  const load = useCallback(async () => {
    const [list, stats] = await Promise.all([api.listVersions(), api.getVersionStorage()]);
    setVersions(list); setStorage(stats);
  }, []);
  useEffect(() => { void run(load); }, [load, run]);
  const visible = versions.filter(v => !owner || v.ownerId === owner);
  const selected = visible.find(v => v.id === selectedId) ?? visible[0];
  const id = selected?.id;
  useEffect(() => {
    let live = true; setDiff(""); setPreviewOwner(null); setPreviewError("");
    if (id) void api.previewVersion(id).then(v => { if (live) { setDiff(v.summary); setPreviewOwner(id); } }).catch(e => { if (live) setPreviewError(String(e)); });
    return () => { live = false; };
  }, [id]);
  return <div className="al-utility" data-ready={!!storage && !busy && !error && (!id || previewOwner === id)}>
    <div className="al-controls"><select data-control-id="history.notebooks" aria-label={t("学习集","Study set")} value={owner} onChange={e => setOwner(e.target.value)}>
      <option value="">{t("全部学习集","All study sets")}</option>{studies.map(s => <option key={s.id} value={s.id}>{s.title}</option>)}
    </select><button data-control-id="history.compact" disabled={busy} onClick={() => void run(async () => { await api.compactVersions(); await load(); })}>{t("整理磁盘空间","Compact storage")}</button></div>
    {previewError && <p role="alert" className="al-error">{previewError}</p>}
    {error && <p className="al-error" role="alert">{error} <button onClick={() => void run(load)}>{t("重试","Retry")}</button></p>}
    <p>{visible.length} {t("个版本","versions")} · {storage?.uniqueObjectCount ?? 0} {t("个去重对象","unique objects")} · {Math.round((storage?.dedupedBytes ?? 0) / 1024)} KB</p>
    <div className="al-version-grid"><div className="al-listbox">{visible.map(v => <button key={v.id} className={v.id === id ? "al-active" : ""} onClick={() => setSelectedId(v.id)}>{v.ownerTitle}<small>{new Date(v.createdAt).toLocaleString()} · {v.note}</small></button>)}</div>
    <section>{selected ? <><h3>{selected.ownerTitle}</h3><p>{new Date(selected.createdAt).toLocaleString()} · {selected.recordCount} {t("条记录","records")}</p><p>{selected.note}</p><p aria-live="polite">{diff || t("正在比较…","Comparing…")}</p>
      <div className="al-controls"><button data-control-id="history.restore" disabled={busy} onClick={() => setConfirm("restore")}>{t("恢复此版本","Restore version")}</button><button data-control-id="history.remove" disabled={busy} className="al-danger" onClick={() => setConfirm("delete")}>{t("删除版本","Delete version")}</button></div></> : <p>{busy ? t("正在读取版本…","Loading versions…") : t("尚无版本","No saved versions")}</p>}</section></div>
    <form className="al-controls" onSubmit={e => { e.preventDefault(); void run(async () => {
      if (!owner) return;
      const v = await api.saveVersion(owner, note.trim()); setNote(""); await load(); setSelectedId(v.id); showToast(t("已保存版本","Version saved"));
    }); }}><input value={note} onChange={e => setNote(e.target.value)} placeholder={t("版本说明（可选）","Version note (optional)")}/><button className="al-primary" data-control-id="history.save" disabled={!owner || busy}>{t("保存当前版本","Save version")}</button></form>
    {confirm && selected && <LibraryDialog locked={busy} close={() => setConfirm(null)} title={confirm === "restore" ? t("恢复历史版本？","Restore this version?") : t("删除历史版本？","Delete this version?")}>
      <p>{selected.ownerTitle} · {new Date(selected.createdAt).toLocaleString()}</p>{error && <p className="al-error">{error}</p>}
      <footer><button disabled={busy} onClick={() => setConfirm(null)}>{t("取消","Cancel")}</button><button disabled={busy} className="al-primary" onClick={() => void run(async () => {
        if (confirm === "restore") { await api.restoreVersion(selected.id); await refreshLibrary(); } else await api.deleteVersion(selected.id);
        setConfirm(null); await load();
      })}>{t("确认","Confirm")}</button></footer></LibraryDialog>}
  </div>;
}

export function BackupLibrary({ t }: { t: Translate }) {
  const { showToast } = useAexusFields("showToast");
  const [config, setConfig] = useState<BackupScheduleConfig>();
  const [history, setHistory] = useState<{path: string; manifest: BackupManifest}[]>([]);
  const [inspectedPath,setInspectedPath] = useState("");
  const [verified, setVerified] = useState<{path:string; manifest:BackupManifest; packageDigest:string}>();
  const [restoreDir,setRestoreDir] = useState("");
  const [confirmRestore,setConfirmRestore] = useState(false);
  const [tab, setTab] = useState<"create" | "restore" | "schedule">("create");
  const { busy, error, run } = useJob();
  const load = useCallback(async () => {
    const [conf, list] = await Promise.all([api.getBackupSchedule(), api.listBackups()]);
    setConfig(conf); setHistory(list);
  }, []);
  useEffect(() => { void run(load); }, [load, run]);
  const modes: Record<BackupScheduleConfig["mode"], string> = { full:t("完整文库","Entire library"), studyDocuments:t("学习集原文与笔记","Study documents and notes"), notesAndHistory:t("笔记与历史","Notes and history"), notesOnly:t("仅笔记","Notes only") };
  const frequencies: Record<BackupScheduleConfig["frequency"], string> = {manual:t("手动","Manual"), hourly:t("每小时","Hourly"), "6h":t("每 6 小时","Every 6 hours"), "12h":t("每 12 小时","Every 12 hours"), daily:t("每天","Daily"), weekly:t("每周","Weekly")};
  async function create(custom: boolean) {
    if (!config) return;
    const filename = "Aexus-" + new Date().toISOString().replace(/[:.]/g, "-") + ".aexusbackup";
    const path = custom ? await save({ defaultPath: filename }) : await join(config.folder, filename);
    if (path) { await api.exportBackup(config.mode, path); await load(); showToast(t("已创建备份","Backup created")); }
  }
  async function inspect(path: string) {
    setTab("restore"); setInspectedPath(path); setConfirmRestore(false); setVerified(undefined);
    if (path !== inspectedPath) setRestoreDir("");
    const inspected = await api.inspectBackupWithDigest(path);
    if (!/^[0-9a-f]{64}$/i.test(inspected.packageDigest)) throw new Error(t("备份包摘要无效，请重新检查","The backup digest is invalid. Inspect the package again."));
    setVerified({path,manifest:inspected.manifest,packageDigest:inspected.packageDigest});
  }
  return <div className="al-utility" data-ready={!!config && !busy && !error}>
    <div className="al-controls">{(["create","restore","schedule"] as const).map((key, i) => <button key={key} className={tab === key ? "al-active" : ""} onClick={() => setTab(key)}>{[t("创建备份","Create backup"),t("恢复备份","Restore backup"),t("定时计划","Schedule")][i]}</button>)}</div>
    {error && !confirmRestore && <p role="alert" className="al-error">{error} <button disabled={busy} onClick={() => void run(tab === "restore" && inspectedPath ? () => inspect(inspectedPath) : load)}>{tab === "restore" && inspectedPath ? t("重新检查","Inspect again") : t("重试","Retry")}</button></p>}
    {!config ? <p>{busy ? t("正在读取…","Loading…") : t("备份配置不可用","Backup settings unavailable")}</p> : <>
      {tab === "create" && <section><h3>{t("备份内容","Backup contents")}</h3><div className="al-options">{(Object.keys(modes) as Array<keyof typeof modes>).map(mode => <label key={mode}><input type="radio" name="backupMode" checked={config.mode === mode} disabled={busy} onChange={() => void run(async () => setConfig(await api.saveBackupSchedule({...config, mode})))}/>{modes[mode]}</label>)}</div>
        <footer><button disabled={busy} onClick={() => void run(() => create(true))}>{t("另存备份包…","Save backup as…")}</button><button className="al-primary" data-control-id="backup.create" disabled={busy} onClick={() => void run(() => create(false))}>{t("立即备份","Back up now")}</button></footer></section>}
      {tab === "restore" && <section><h3>{t("检查与恢复","Inspect and restore")}</h3><button data-control-id="backup.inspect" disabled={busy} onClick={() => void run(async () => { const path = await open({ directory:true }); if (typeof path === "string") await inspect(path); })}>{t("选择备份包…","Choose backup…")}</button>
        {inspectedPath && <p>{inspectedPath}</p>}
        {verified && <><p>{new Date(verified.manifest.createdAt).toLocaleString()} · {modes[verified.manifest.mode]} · {verified.manifest.entries.length} {t("个文件","files")}</p><button data-control-id="backup.restore" disabled={busy} onClick={() => void run(async () => {
          const dir = await open({directory:true,defaultPath:restoreDir || undefined,title:t("选择恢复目标空目录","Choose an empty destination folder")});
          if (typeof dir === "string") { setRestoreDir(dir); setConfirmRestore(true); }
        })}>{t("恢复到独立目录…","Restore to a separate folder…")}</button></>}</section>}
      {tab === "schedule" && <section><h3>{t("本地备份计划","Local backup schedule")}</h3><label>{t("频率","Frequency")} <select data-control-id="backup.schedule.frequency" disabled={busy} value={config.frequency} onChange={e => { const frequency = e.target.value as BackupScheduleConfig["frequency"]; void run(async () => setConfig(await api.saveBackupSchedule({...config, frequency}))); }}>{(Object.keys(frequencies) as Array<keyof typeof frequencies>).map(f => <option key={f} value={f}>{frequencies[f]}</option>)}</select></label>
        <p>{config.folder}</p><button disabled={busy} onClick={() => void run(async () => { const folder = await open({directory:true}); if (typeof folder === "string") { setConfig(await api.saveBackupSchedule({...config, folder})); await load(); } })}>{t("更改备份目录…","Change backup folder…")}</button>
        <h3>{t("备份历史","Backup history")}</h3>{history.length ? history.map(item => <div className="al-detail-row" key={item.path}><span>{new Date(item.manifest.createdAt).toLocaleString()} · {modes[item.manifest.mode]}</span><button disabled={busy} onClick={() => void run(() => inspect(item.path))}>{t("检查","Inspect")}</button></div>) : <p>{t("暂无备份","No backups yet")}</p>}</section>}
    </>}
    {confirmRestore && verified && <LibraryDialog title={t("恢复此备份？","Restore this backup?")} close={()=>setConfirmRestore(false)} locked={busy}>
      <p>{verified.path}</p><p>SHA-256 <code style={{overflowWrap:"anywhere"}}>{verified.packageDigest}</code></p>
      <p>{t("目标目录","Destination")} · {restoreDir}</p>
      {error && <p className="al-error" role="alert">{error}</p>}
      <footer><button disabled={busy} onClick={()=>setConfirmRestore(false)}>{t("取消","Cancel")}</button>
        {error && <button disabled={busy} onClick={()=>void run(()=>inspect(verified.path))}>{t("重新检查","Inspect again")}</button>}
        <button className="al-primary" data-control-id="backup.restore.confirm" disabled={busy} onClick={()=>void run(async()=>{
          const result=await api.restoreBackupIfPackage(verified.path,restoreDir,verified.packageDigest);
          setConfirmRestore(false); showToast(t("已恢复至 ","Restored to ")+result);
        })}>{t("确认恢复","Restore")}</button></footer>
    </LibraryDialog>}
  </div>;
}
