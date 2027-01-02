import { useState } from "react";
import { Terminal, Trash2, X } from "lucide-react";
import { confirmAction } from "../../api/confirmAction";
import { useAiAgentStore } from "../../store/useAiAgentStore";
import { useText } from "../../store/i18n";
import { CommonDialog } from "../common/CommonDialog";
import { AxSegmented } from "../common/AxSelect";
import type { AiCustomEngineProfile } from "../../types/aiAgent";

interface AiCustomEngineDialogProps {
  onDismiss: () => void;
}

export function AiCustomEngineDialog({ onDismiss }: AiCustomEngineDialogProps) {
  const t = useText();
  const engines = useAiAgentStore(s => s.engines);
  const testingEngineId = useAiAgentStore(s => s.testingEngineId);
  const saveCustomEngine = useAiAgentStore(s => s.saveCustomEngine);
  const deleteCustomEngine = useAiAgentStore(s => s.deleteCustomEngine);
  const testEngine = useAiAgentStore(s => s.testEngine);
  const updateActiveEngine = useAiAgentStore(s => s.updateActiveEngine);

  const customEngines = engines.filter(e => e.isCustom);
  const [name, setName] = useState("");
  const [command, setCommand] = useState("");
  const [argsText, setArgsText] = useState("");
  const [promptArgMode, setPromptArgMode] = useState<"arg" | "stdin">("arg");
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const handleSave = async (event: React.FormEvent) => {
    event.preventDefault();
    const trimmedName = name.trim();
    const trimmedCmd = command.trim();
    if (!trimmedName || !trimmedCmd) {
      setError(t("请填写引擎名称与可执行命令路径。", "Enter both a name and command path."));
      return;
    }
    setSaving(true);
    setError(null);
    try {
      const id = `custom-${trimmedName.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "") || Date.now().toString(36)}`;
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

        <label className="ai-custom-field">
          <span>{t("引擎名称", "Display name")}</span>
          <input
            type="text"
            autoFocus
            value={name}
            onChange={e => setName(e.target.value)}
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

        {customEngines.length > 0 && (
          <div className="ai-custom-existing">
            <span className="ai-perm-label">{t("已保存的自定义引擎", "Saved custom engines")}</span>
            {customEngines.map(eng => (
              <div key={eng.id} className="ai-custom-existing-row">
                <div className="ai-custom-existing-info">
                  <span className={`ai-status-dot is-${eng.status}`} aria-hidden="true" />
                  <div>
                    <strong>{eng.name}</strong>
                    <small>{eng.healthError || eng.binaryPath || eng.id}</small>
                  </div>
                </div>
                <div className="ai-custom-existing-actions">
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
            ))}
          </div>
        )}

        <div className="ai-custom-footer">
          <button type="button" className="pill-btn subtle" onClick={onDismiss}>
            {t("取消", "Cancel")}
          </button>
          <button type="submit" className="pill-btn primary" disabled={saving}>
            {saving ? t("正在保存…", "Saving…") : t("保存并启用", "Save & use")}
          </button>
        </div>
      </form>
    </CommonDialog>
  );
}
