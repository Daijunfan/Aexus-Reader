import { SquareDashed } from "lucide-react";
import { useText } from "../../store/i18n";
import type { Boundary } from "../../types/aexus";

export interface TopicBoundaryDetailsProps {
  boundaries: readonly Boundary[];
  originalBoundaries: readonly Boundary[];
  available: ReadonlySet<string>;
  disabled?: boolean;
  onChange(id: string, patch: Partial<Pick<Boundary, "title" | "lineStyle">>): void;
}

const choices = [
  ["solid", "实线", "Solid", undefined],
  ["dashed", "虚线", "Dashed", "6 4"],
  ["dotted", "点线", "Dotted", "1 4"],
] as const;
const normalizedStyle = (boundary: Boundary) => (boundary.lineStyle ?? "dashed").trim().toLowerCase();

/** The production sheet edits only the boundaries that contained its source topic when opened. */
export function TopicBoundaryDetails({ boundaries, originalBoundaries, available, disabled, onChange }: TopicBoundaryDetailsProps) {
  const t = useText();
  return <div className="tds-stack tds-boundaries" data-snapshot-id="details.boundaries">
    <div className="tds-heading"><strong>{t("外框样式", "Boundary Style")}</strong>
      <small>{t("编辑包含当前主题的外框。", "Edit the boundaries containing this topic.")}</small></div>
    {!boundaries.length && <div className="tds-card tds-empty">
      <span className="tds-empty-icon"><SquareDashed size={18} strokeWidth={1.45}/></span>
      <h3>{t("此主题暂无外框", "No boundary on this topic")}</h3>
      <p>{t("选中外框内的主题即可编辑其标题和线条样式。", "Select a topic inside a boundary to edit its title and line style.")}</p>
    </div>}
    {boundaries.map(boundary => {
      const exists = available.has(boundary.id), selected = normalizedStyle(boundary);
      const original = originalBoundaries.find(item => item.id === boundary.id);
      return <fieldset key={boundary.id} className="tds-card tds-boundary-card" disabled={disabled || !exists}
        aria-label={boundary.title || t("外框", "Boundary")}>
        <label className="tds-field"><span>{t("标题", "Title")}</span>
          <input aria-label={t("外框标题", "Boundary title")} value={boundary.title}
            placeholder={t("外框标题", "Boundary title")} onChange={event => onChange(boundary.id, { title: event.currentTarget.value })}/></label>
        <div className="tds-row tds-caption"><span>{t("线条样式", "Line Style")}</span>
          {!choices.some(([id]) => id === selected) && <small>{t("自定义", "Custom")}</small>}</div>
        <div className="tds-boundary-lines">{choices.map(([id, zh, en, dash]) =>
          <button key={id} type="button" aria-pressed={id === selected} aria-label={t(zh + "外框", en + " boundary line")}
            onClick={() => {
              if (selected !== id) onChange(boundary.id, { lineStyle: original && normalizedStyle(original) === id ? original.lineStyle : id });
            }}>
            <svg width="32" height="12" viewBox="0 0 32 12" aria-hidden="true">
              <path d="M2 6H30" stroke="currentColor" strokeWidth="1.45" strokeLinecap="round" strokeDasharray={dash} fill="none"/>
            </svg><span>{t(zh, en)}</span>
          </button>)}</div>
        {!exists && <small>{t("此外框已不在导图中。", "This boundary is no longer in the map.")}</small>}
      </fieldset>;
    })}
  </div>;
}
