import { useEffect, useMemo, useState, type FormEvent } from "react";
import { api } from "../../api/tauri";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import type { LibraryCategory } from "../../types/aexus";
import { LibraryDialog } from "./LibraryControls";
import { categoryDescendants, libraryCategories } from "./LibrarySidebar";
import { normalizeLibraryTag } from "./libraryFiltering";

export type CategoryEditMode = "renameTag" | "moveTag" | "deleteTag";

interface Props {
  mode: CategoryEditMode;
  tagName: string;
  signature: string;
  close: () => void;
  completed: () => void;
}

export function LibraryCategoryEdit({ mode, tagName, signature, close, completed }: Props) {
  const t = useText();
  const [name, setName] = useState(tagName);
  const [catalog, setCatalog] = useState<LibraryCategory[] | null>(null);
  const [loadAttempt, setLoadAttempt] = useState(0);
  const [selectedParent, setSelectedParent] = useState<string | null | undefined>(undefined);
  const [recursive, setRecursive] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  useEffect(() => {
    if (mode === "renameTag") return;
    let live = true;
    setError("");
    void api.listLibraryCategories().then(list => {
      if (live) setCatalog(list);
    }).catch(cause => {
      if (live) setError(String(cause));
    });
    return () => { live = false; };
  }, [mode, loadAttempt]);

  const tree = useMemo(() => libraryCategories(catalog ?? [], {}), [catalog]);
  const descendants = useMemo(() => categoryDescendants(tagName, tree.children), [tagName, tree.children]);
  const currentParent = useMemo(
    () => catalog?.find(c => c.name === tagName)?.parentName ?? null,
    [catalog, tagName],
  );
  const hasChildren = (tree.children.get(tagName)?.length ?? 0) > 0;
  const moveTargets = useMemo(
    () => tree.tags.filter(item => !descendants.has(item.name)),
    [tree.tags, descendants],
  );

  const normalized = normalizeLibraryTag(name);
  const ready = mode === "renameTag" || catalog !== null;

  const title = mode === "renameTag"
    ? t("重命名标签", "Rename tag")
    : mode === "moveTag"
      ? t("移动标签", "Move tag")
      : t("删除标签？", "Delete tag?");

  async function submit(event: FormEvent) {
    event.preventDefault();
    if (busy || !ready) return;
    setBusy(true);
    setError("");
    try {
      const store = useAexusStore.getState();
      if (mode === "renameTag") {
        if (!normalized) return;
        await api.editLibraryCategory(tagName, { action: "rename", newName: normalized });
        if (store.activeTag === tagName) store.setActiveTag(normalized);
      } else if (mode === "moveTag") {
        if (selectedParent === undefined || selectedParent === currentParent) return;
        await api.editLibraryCategory(tagName, { action: "move", parentName: selectedParent });
      } else {
        await api.editLibraryCategory(tagName, { action: "delete", recursive });
        if (store.activeTag && (store.activeTag === tagName || (recursive && descendants.has(store.activeTag)))) {
          store.setActiveTag(null);
        }
      }
      await store.refreshLibrary();
      completed();
    } catch (cause) {
      setError(String(cause));
    } finally {
      setBusy(false);
    }
  }

  const submitDisabled = busy || !ready
    || (mode === "renameTag" && (!normalized || normalized === tagName))
    || (mode === "moveTag" && (selectedParent === undefined || selectedParent === currentParent));

  return (
    <LibraryDialog title={title} close={close} locked={busy}>
      <form data-control-id={`library.category.${mode}`} data-library-sheet={signature} data-library-sheet-ready={ready} onSubmit={submit}>
        {mode === "renameTag" && (
          <label>
            {t("标签名称", "Tag name")}
            <input
              data-control-id="library.category.rename.name"
              autoFocus
              required
              value={name}
              disabled={busy}
              onChange={e => { setName(e.target.value); setError(""); }}
              onKeyDown={e => {
                if (e.key === "Enter" && (e.nativeEvent.isComposing || e.keyCode === 229)) e.preventDefault();
              }}
            />
          </label>
        )}

        {mode === "moveTag" && (
          <fieldset disabled={!ready || busy}>
            <legend>{t(`将 #${tagName} 移动到`, `Move #${tagName} under`)}</legend>
            {catalog === null && !error && <p role="status">{t("正在读取标签…", "Loading tags…")}</p>}
            {ready && (
              <div className="al-checklist">
                <label>
                  <input
                    type="radio"
                    name="target-parent-tag"
                    disabled={currentParent === null}
                    checked={selectedParent === null}
                    onChange={() => { setSelectedParent(null); setError(""); }}
                  />
                  <span>{t("标签根目录", "Tag root")}</span>
                  {currentParent === null && <small>{t("当前位置", "Current")}</small>}
                </label>
                {moveTargets.map(item => (
                  <label key={item.name} style={{ paddingLeft: Math.min(item.depth, 6) * 12 }}>
                    <input
                      type="radio"
                      name="target-parent-tag"
                      disabled={currentParent === item.name}
                      checked={selectedParent === item.name}
                      onChange={() => { setSelectedParent(item.name); setError(""); }}
                    />
                    <span>#{item.name}</span>
                    {currentParent === item.name && <small>{t("当前位置", "Current")}</small>}
                  </label>
                ))}
              </div>
            )}
          </fieldset>
        )}

        {mode === "deleteTag" && (
          <>
            <p>{t(`将从所有文档、学习集与卡片中移除标签 #${tagName}，但不会删除项目本身。`, `Removes #${tagName} from all documents, study sets, and cards without deleting the items themselves.`)}</p>
            {hasChildren && (
              <label className="al-options">
                <input
                  type="checkbox"
                  checked={recursive}
                  disabled={busy}
                  onChange={e => setRecursive(e.target.checked)}
                />
                <span>{t("同时删除所有子标签", "Also delete all subtags")}</span>
              </label>
            )}
          </>
        )}

        {error && (
          <div className="al-controls">
            <p role="alert" className="al-error">{error}</p>
            {catalog === null && mode !== "renameTag" && (
              <button type="button" onClick={() => setLoadAttempt(n => n + 1)}>{t("重试", "Retry")}</button>
            )}
          </div>
        )}

        <footer>
          <button type="button" onClick={close} disabled={busy}>{t("取消", "Cancel")}</button>
          <button className={mode === "deleteTag" ? "al-danger-btn" : "al-primary"} disabled={submitDisabled}>
            {mode === "deleteTag"
              ? (busy ? t("正在删除…", "Deleting…") : t("删除标签", "Delete tag"))
              : (busy ? t("正在保存…", "Saving…") : t("保存", "Save"))}
          </button>
        </footer>
      </form>
    </LibraryDialog>
  );
}
