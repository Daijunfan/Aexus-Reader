import { useRef, useState, type FormEvent } from "react";
import { save } from "@tauri-apps/plugin-dialog";
import { api } from "../../api/tauri";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import { LibraryDialog } from "./LibraryControls";

export type PackageOwner = { kind: "document" | "study"; id: string; title: string };

export function LibraryPackageExport({ owner, onClose }: { owner: PackageOwner; onClose: () => void }) {
  const t = useText();
  const showToast = useAexusStore(state => state.showToast);
  const [format, setFormat] = useState(owner.kind === "study" ? "opkg" : "marginpkg");
  const [includeDocuments, setIncludeDocuments] = useState(true);
  const [includeHistory, setIncludeHistory] = useState(true);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const locked = useRef(false);
  async function exportPackage(event: FormEvent) {
    event.preventDefault();
    if (locked.current) return;
    locked.current = true;
    setBusy(true);
    setError("");
    try {
      const fallback = t("笔记本", "Notebook");
      const filename = owner.title.replace(/[\\/:*?"<>|\u0000-\u001f]/g, "-").replace(/[. ]+$/g, "") || fallback;
      const path = await save({
        title: t("导出笔记备份包", "Export notebook package"),
        defaultPath: filename + "." + format,
        filters: [{ name: format.toUpperCase(), extensions: [format] }],
      });
      if (!path) return;
      if (!path.toLowerCase().endsWith("." + format)) {
        throw new Error(t("请选择与格式对应的文件扩展名：.", "Use the selected filename extension: .") + format);
      }
      const outputPath = path;
      const options = { includeDocuments, includeHistory, outputPath };
      if (owner.kind === "document") await api.exportNotebookFile({ ...options, documentId: owner.id });
      else await api.exportNotebookFile({ ...options, studySetId: owner.id });
      showToast(t("已导出至 ", "Exported to ") + outputPath);
      onClose();
    } catch (cause) {
      setError(String(cause));
    } finally {
      locked.current = false;
      setBusy(false);
    }
  }
  return <LibraryDialog title={t("导出笔记备份包", "Export notebook package")} close={onClose} locked={busy}>
    <form onSubmit={exportPackage}>
      <p>{owner.title}</p>
      <label>{t("格式", "Format")}<select disabled={busy} value={format} onChange={event => setFormat(event.target.value)}>
        {owner.kind === "study" && <option value="opkg">{t("学习集交换包", "Study exchange package")} (.opkg)</option>}
        <option value="marginpkg">{t("原生笔记包", "Native notebook package")} (.marginpkg)</option>
        {owner.kind === "document" && <option value="json">{t("单文档笔记 JSON", "Document notebook JSON")} (.json)</option>}
      </select></label>
      <fieldset disabled={busy}><legend>{t("备份内容", "Package contents")}</legend>
        <div className="al-options">
          <label><input type="checkbox" checked={includeDocuments} onChange={event => setIncludeDocuments(event.target.checked)}/>{t("包含原文", "Include source documents")}</label>
          <label><input type="checkbox" checked={includeHistory} onChange={event => setIncludeHistory(event.target.checked)}/>{t("包含历史版本", "Include version history")}</label>
        </div>
      </fieldset>
      {error && <p role="alert" className="al-error">{error}</p>}
      <footer><button type="button" disabled={busy} onClick={onClose}>{t("取消", "Cancel")}</button>
        <button type="submit" className="al-primary" disabled={busy}>{busy ? t("正在导出…", "Exporting…") : t("导出…", "Export…")}</button>
      </footer>
    </form>
  </LibraryDialog>;
}
