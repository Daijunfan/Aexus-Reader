import { useState } from "react";
import { Pencil, RefreshCw, Terminal, Trash2, X } from "lucide-react";
import { confirmAction } from "../../api/confirmAction";
import { useAiAgentStore } from "../../store/useAiAgentStore";
import { useText } from "../../store/i18n";
import { CommonDialog } from "../common/CommonDialog";
import { AxSegmented } from "../common/AxSelect";
import type { AiCustomEngineProfile, AiEngineInfo } from "../../types/aiAgent";

interface AiCustomEngineDialogProps {
  onDismiss: () => void;
}

function makeCustomSlugId(trimmedName: string): string {
  const slug = trimmedName.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "");
  return `custom-${slug || Date.now().toString(36)}`;
}

function formatEnvEntries(env?: Record<string, string> | null): string {
  if (!env) return "";
  return Object.entries(env)
    .filter(([key]) => key.trim().length > 0)
    .map(([key, value]) => `${key}=${value}`)
    .join("\n");
}

function parseEnvText(raw: string): { env: Record<string, string>; invalidLine?: string } {
  const env: Record<string, string> = {};
  for (const line of raw.split(/\r?\n/)) {
    const trimmed = line.trim();
    if (!trimmed || trimmed.startsWith("#")) continue;
    const eqIndex = trimmed.indexOf("=");
    if (eqIndex <= 0) return { env, invalidLine: trimmed };
    const key = trimmed.slice(0, eqIndex).trim();
    if (!key) return { env, invalidLine: trimmed };
    env[key] = trimmed.slice(eqIndex + 1);
  }
  return { env };
}

export function AiCustomEngineDialog({ onDismiss }: AiCustomEngineDialogProps) {
  const t = useText();
  const engines = useAiAgentStore(s => s.engines);
  const customProfilesById = useAiAgentStore(s => s.customProfilesById);
  const enginesLoading = useAiAgentStore(s => s.enginesLoading);
  const testingEngineId = useAiAgentStore(s => s.testingEngineId);
  const saveCustomEngine = useAiAgentStore(s => s.saveCustomEngine);
  const deleteCustomEngine = useAiAgentStore(s => s.deleteCustomEngine);
  const refreshEngines = useAiAgentStore(s => s.refreshEngines);
  const testEngine = useAiAgentStore(s => s.testEngine);
  const updateActiveEngine = useAiAgentStore(s => s.updateActiveEngine);

  const customEngines = engines.filter(e => e.isCustom);
  const [editingId, setEditingId] = useState<string | null>(null);
  const [name, setName] = useState("");
  const [command, setCommand] = useState("");
  const [argsText, setArgsText] = useState("");
  const [promptArgMode, setPromptArgMode] = useState<"arg" | "stdin">("arg");
  const [envText, setEnvText] = useState("");
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const resetForm = () => {
    setEditingId(null);
    setName("");
    setCommand("");
    setArgsText("");
    setPromptArgMode("arg");
    setEnvText("");
    setError(null);
  };

  const beginEdit = (eng: AiEngineInfo) => {
    const saved = eng.customProfile ?? customProfilesById[eng.id] ?? null;
    setEditingId(eng.id);
    setName(saved?.name ?? eng.name);
    setCommand(saved?.command ?? eng.binaryPath ?? "");
    setArgsText(saved?.args?.join(" ") ?? "");
    setPromptArgMode(saved?.promptArgMode === "stdin" ? "stdin" : "arg");
    setEnvText(formatEnvEntries(saved?.env));
    setError(null);
  };

  const handleSave = async (event: React.FormEvent) => {
    event.preventDefault();
    const trimmedName = name.trim();
    const trimmedCmd = command.trim();
    if (!trimmedName || !trimmedCmd) {
      setError(t("请填写引擎名称与可执行命令路径。", "Enter both a name and command path."));
      return;
    }

    const parsedEnv = parseEnvText(envText);
    if (parsedEnv.invalidLine) {
      setError(
        t(
          `环境变量格式无效「${parsedEnv.invalidLine}」，请按每行 KEY=VALUE 填写。`,
          `Invalid environment variable "${parsedEnv.invalidLine}". Use one KEY=VALUE per line.`,
        ),
      );
      return;
    }

    const id = editingId ?? makeCustomSlugId(trimmedName);
    if (!editingId) {
      const existing = engines.find(e => e.id === id);
      if (existing) {
        setError(
          t(
            `已存在同标识引擎「${existing.name}」(${id})，请换一个名称或点击下方“编辑”更新原配置。`,
            `An engine with ID "${id}" (${existing.name}) already exists. Use a different name or edit it below.`,
          ),
        );
        return;
      }
    }

    setSaving(true);
    setError(null);
    try {
      const args = argsText
        .split(/\s+/)
        .map(s => s.trim())
        .filter(Boolean);
      const profile: AiCustomEngineProfile = {
        id,
        name: trimmedName,
        command: trimmedCmd,
        args,
        promptArgMode,
        env: parsedEnv.env,
      };
      await saveCustomEngine(profile);
      await updateActiveEngine(id, null);
      onDismiss();
    } catch (err) {
      setError(err instanceof Error ? err.message : String(err));
    } finally {
      setSaving(false);
    }
  };

  const handleDelete = async (id: string, label: string) => {
    const ok = await confirmAction({
      title: t("移除自定义 CLI 引擎", "Remove custom CLI engine"),
      message: t(`确定要移除自定义引擎「${label}」吗？`, `Remove custom engine "${label}"?`),
      okLabel: t("移除", "Remove"),
      cancelLabel: t("取消", "Cancel"),
      kind: "warning",
    });
    if (!ok) return;
    if (editingId === id) resetForm();
    await deleteCustomEngine(id);
  };

  return (
    <CommonDialog
      title={t("自定义 AI CLI 引擎", "Custom AI CLI Engine")}
      variant="theme-left"
      onDismiss={onDismiss}
    >
      <div className="ax-head">
        <Terminal size={15} aria-hidden="true" />
        <h2>{t("自定义 AI CLI 引擎", "Custom AI CLI Engine")}</h2>
        <button
          type="button"
          className="ax-icon"
          aria-label={t("关闭", "Close")}
          onClick={onDismiss}
        >
          <X size={15} />
        </button>
      </div>

      <form className="ai-custom-form" onSubmit={e => void handleSave(e)}>
        {error && <div className="ai-custom-error" role="alert">{error}</div>}

        {editingId && (
          <div className="ai-custom-editing-banner">
            <span>{t(`正在编辑：${name || editingId}`, `Editing: ${name || editingId}`)}</span>
            <button type="button" className="ai-diag-test-btn" onClick={resetForm}>
              {t("取消编辑", "Cancel edit")}
            </button>
          </div>
        )}

        <label className="ai-custom-field">
          <span>{t("引擎名称", "Display name")}</span>
          <input
            type="text"
            autoFocus
            value={name}
            onChange={e => {
              setName(e.target.value);
              if (error) setError(null);
            }}
            placeholder={t("例如：My Local Agent", "e.g. My Local Agent")}
          />
        </label>

        <label className="ai-custom-field">
          <span>{t("CLI 可执行命令或绝对路径", "CLI executable or path")}</span>
          <input
            type="text"
            value={command}
            onChange={e => setCommand(e.target.value)}
            placeholder={t("例如：/usr/local/bin/my-agent", "e.g. /usr/local/bin/my-agent")}
          />
        </label>

        <label className="ai-custom-field">
          <span>{t("附加参数（空格分隔）", "Extra arguments (space-separated)")}</span>
          <input
            type="text"
            value={argsText}
            onChange={e => setArgsText(e.target.value)}
            placeholder="--non-interactive --json"
          />
        </label>

        <div className="ai-custom-field">
          <span>{t("Prompt 传递方式", "Prompt delivery mode")}</span>
          <AxSegmented<"arg" | "stdin">
            aria-label={t("Prompt 传递方式", "Prompt delivery mode")}
            value={promptArgMode}
            onChange={setPromptArgMode}
            options={[
              { value: "arg", label: t("命令行参数 (argv)", "CLI argument") },
              { value: "stdin", label: t("标准输入 (stdin)", "Standard input (stdin)") },
            ]}
          />
        </div>

        <label className="ai-custom-field">
          <span>{t("环境变量（每行 KEY=VALUE，可选）", "Environment variables (KEY=VALUE per line, optional)")}</span>
          <textarea
            rows={2}
            data-control-id="ai.custom_env_input"
            value={envText}
            onChange={e => {
              setEnvText(e.target.value);
              if (error) setError(null);
            }}
            placeholder={"API_BASE_URL=https://example.invalid/v1\nMODEL_TIER=fast"}
          />
        </label>

        {customEngines.length > 0 && (
          <div className="ai-custom-existing">
            <div className="ai-custom-existing-head">
              <span className="ai-perm-label">{t("已保存的自定义引擎", "Saved custom engines")}</span>
            </div>
            {customEngines.map(eng => {
              const detailText = eng.healthError || eng.binaryPath || eng.id;
              return (
                <div
                  key={eng.id}
                  className={`ai-custom-existing-row${editingId === eng.id ? " is-editing" : ""}`}
                >
                  <div className="ai-custom-existing-info">
                    <span className={`ai-status-dot is-${eng.status}`} aria-hidden="true" />
                    <div>
                      <strong title={eng.name}>{eng.name}</strong>
                      <small title={detailText}>{detailText}</small>
                    </div>
                  </div>
                  <div className="ai-custom-existing-actions">
                    <button
                      type="button"
                      className="ai-icon-btn"
                      aria-label={t(`编辑 ${eng.name}`, `Edit ${eng.name}`)}
                      title={t("编辑", "Edit")}
                      onClick={() => beginEdit(eng)}
                    >
                      <Pencil size={12} />
                    </button>
                    <button
                      type="button"
                      className="ai-diag-test-btn"
                      disabled={testingEngineId === eng.id}
                      onClick={() => void testEngine(eng.id)}
                    >
                      {testingEngineId === eng.id ? t("检测中…", "Testing…") : t("检测", "Test")}
                    </button>
                    <button
                      type="button"
                      className="ai-icon-btn is-danger"
                      aria-label={t(`删除 ${eng.name}`, `Delete ${eng.name}`)}
                      onClick={() => void handleDelete(eng.id, eng.name)}
                    >
                      <Trash2 size={13} />
                    </button>
                  </div>
                </div>
              );
            })}
          </div>
        )}

        <div className="ai-custom-footer">
          <button
            type="button"
            className="pill-btn subtle"
            data-control-id="ai.dialog_rescan_clis"
            disabled={enginesLoading}
            onClick={() => void refreshEngines(true)}
          >
            <RefreshCw size={12} className={enginesLoading ? "ax-spin" : undefined} aria-hidden="true" />
            <span>{t("重新检测本机 CLI", "Re-scan local CLIs")}</span>
          </button>
          <div className="ai-custom-footer-actions">
            <button type="button" className="pill-btn subtle" onClick={onDismiss}>
              {t("取消", "Cancel")}
            </button>
            <button type="submit" className="pill-btn primary" disabled={saving}>
              {saving
                ? t("正在保存…", "Saving…")
                : editingId
                  ? t("更新并启用", "Update & use")
                  : t("保存并启用", "Save & use")}
            </button>
          </div>
        </div>
      </form>
    </CommonDialog>
  );
}
