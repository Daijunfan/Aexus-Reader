import { useRef, useState, type FormEvent } from "react";
import { save } from "@tauri-apps/plugin-dialog";
import { api } from "../../api/tauri";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import { AxSegmented } from "../common/AxSelect";
import { LibraryDialog } from "./LibraryControls";
import "./LibraryDialogChrome.css";

export type PackageOwner = { kind: "document" | "study"; id: string; title: string };

type PackageFormat = "opkg" | "marginpkg" | "json";

export function LibraryPackageExport({ owner, onClose }: { owner: PackageOwner; onClose: () => void }) {
  const t = useText();
  const showToast = useAexusStore(state => state.showToast);
  const [format, setFormat] = useState<PackageFormat>(owner.kind === "study" ? "opkg" : "marginpkg");
  const [includeDocuments, setIncludeDocuments] = useState(true);
  const [includeHistory, setIncludeHistory] = useState(true);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const locked = useRef(false);

  const formatOptions: Array<{ value: PackageFormat; label: string }> = owner.kind === "study"
    ? [
        { value: "opkg", label: t("学习集交换包 (.opkg)", "Study package (.opkg)") },
        { value: "marginpkg", label: t("原生笔记包 (.marginpkg)", "Native package (.marginpkg)") },
      ]
    : [
        { value: "marginpkg", label: t("原生笔记包 (.marginpkg)", "Native package (.marginpkg)") },
        { value: "json", label: t("单文档 JSON (.json)", "Document JSON (.json)") },
      ];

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
      <p className="al-pkg-owner">{owner.title}</p>
      <div className="al-pkg-field">
        <span className="al-pkg-field-label">{t("格式", "Format")}</span>
        <AxSegmented
          aria-label={t("格式", "Format")}
          value={format}
          options={formatOptions}
          disabled={busy}
          onChange={setFormat}
        />
      </div>
      <section className="al-dialog-section" aria-label={t("备份内容", "Package contents")}>
        <div className="al-dialog-section-title">{t("备份内容", "Package contents")}</div>
        <div className="al-pkg-options">
          <label><input type="checkbox" disabled={busy} checked={includeDocuments} onChange={event => setIncludeDocuments(event.target.checked)}/>{t("包含原文", "Include source documents")}</label>
          <label><input type="checkbox" disabled={busy} checked={includeHistory} onChange={event => setIncludeHistory(event.target.checked)}/>{t("包含历史版本", "Include version history")}</label>
        </div>
      </section>
      {error && <p role="alert" className="al-error">{error}</p>}
      <footer>
        <button type="button" disabled={busy} onClick={onClose}>{t("取消", "Cancel")}</button>
        <button type="submit" className="al-primary" disabled={busy}>{busy ? t("正在导出…", "Exporting…") : t("导出…", "Export…")}</button>
      </footer>
    </form>
  </LibraryDialog>;
}
