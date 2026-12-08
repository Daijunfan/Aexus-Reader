import { useText } from "../../store/i18n";

interface Props {
  value?: string;
  disabled?: boolean;
  onChange: (value: string) => void;
}

export function ReviewRetentionSelect({ value, disabled, onChange }: Props) {
  const t = useText();
  const parsed = Number(value);
  const current = Number.isFinite(parsed) && parsed >= .70 && parsed <= .97 ? parsed : .90;
  // Keep imported custom probabilities intact until the user chooses a new preset.
  const values = Array.from(new Set([.85, .90, .93, .95, current])).sort((a, b) => a - b);
  const formatter = new Intl.NumberFormat(t("zh-CN", "en-US"), {
    style: "percent", maximumFractionDigits: 6,
  });
  return <select aria-label={t("目标记忆保持率", "Desired retention")} value={String(current)} disabled={disabled}
    onChange={event => onChange(event.target.value)}>
    {values.map(probability => <option key={probability} value={String(probability)}>{formatter.format(probability)}</option>)}
  </select>;
}
