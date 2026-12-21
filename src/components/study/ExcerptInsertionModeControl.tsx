import { useText } from "../../store/i18n";
import type { ExcerptInsertionMode } from "../../types/aexus";
import { excerptInsertionModes } from "./excerptInsertionModes";
import "./ExcerptInsertionModeControl.css";

interface Props {
  value: ExcerptInsertionMode;
  onChange: (mode: ExcerptInsertionMode) => void;
  disabled?: boolean;
  label?: string;
}

export function ExcerptInsertionModeControl({ value, onChange, disabled, label }: Props) {
  const t = useText();
  const caption = label ?? t("新摘录归位", "New excerpt placement");
  return <div className="excerpt-placement" role="group" aria-label={caption}>
    <span>{caption}</span>
    <div>{excerptInsertionModes.map(mode =>
      <button type="button" key={mode.id} disabled={disabled} aria-pressed={value === mode.id}
        title={t(...mode.subtitle)} onClick={() => { if (value !== mode.id) onChange(mode.id); }}>
        {t(...mode.shortLabel)}
      </button>
    )}</div>
  </div>;
}
