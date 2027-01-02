import { useEffect, useRef, useState } from "react";
import { Minus, Plus } from "lucide-react";

interface Props {
  value: number;
  min: number;
  max: number;
  step?: number;
  ariaLabel?: string;
  stepper?: boolean;
  onCommit: (value: number) => void;
}

function clampFinite(raw: string, min: number, max: number, step: number): number | null {
  const trimmed = raw.trim();
  if (!trimmed) return null;
  const parsed = Number(trimmed);
  if (!Number.isFinite(parsed)) return null;
  const clamped = Math.min(max, Math.max(min, parsed));
  if (step > 0 && step < 1) {
    const decimals = Math.max(0, (String(step).split(".")[1] ?? "").length);
    return Number(clamped.toFixed(Math.max(2, decimals)));
  }
  return clamped;
}

export function NumberSettingInput({ value, min, max, step = 1, ariaLabel, stepper = false, onCommit }: Props) {
  const [draft, setDraft] = useState(() => String(value));
  const focused = useRef(false);
  const draftRef = useRef(draft);
  draftRef.current = draft;

  useEffect(() => {
    if (!focused.current) {
      const next = String(value);
      draftRef.current = next;
      setDraft(next);
    }
  }, [value]);

  const commitValue = (raw: string, updateState: boolean) => {
    const next = clampFinite(raw, min, max, step);
    if (next === null) {
      if (updateState) {
        const reset = String(value);
        draftRef.current = reset;
        setDraft(reset);
      }
      return;
    }
    if (updateState) {
      const formatted = String(next);
      draftRef.current = formatted;
      setDraft(formatted);
    }
    if (next !== value) onCommit(next);
  };

  const commitRef = useRef((raw: string) => commitValue(raw, false));
  commitRef.current = (raw: string) => commitValue(raw, false);

  useEffect(() => () => {
    if (focused.current) {
      focused.current = false;
      commitRef.current(draftRef.current);
    }
  }, []);

  const stepBy = (delta: number) => {
    const base = clampFinite(draftRef.current, min, max, step) ?? value;
    commitValue(String(base + delta), true);
  };

  const input = (
    <input
      type="number"
      min={min}
      max={max}
      step={step}
      aria-label={ariaLabel}
      value={draft}
      onFocus={() => { focused.current = true; }}
      onChange={e => {
        focused.current = true;
        draftRef.current = e.target.value;
        setDraft(e.target.value);
      }}
      onBlur={() => {
        focused.current = false;
        commitValue(draftRef.current, true);
      }}
      onKeyDown={e => {
        if (e.nativeEvent.isComposing || e.nativeEvent.keyCode === 229) return;
        if (e.key === "Enter") {
          e.preventDefault();
          commitValue(draftRef.current, true);
        } else if (e.key === "Escape") {
          focused.current = false;
          const reset = String(value);
          draftRef.current = reset;
          setDraft(reset);
        }
      }}
    />
  );

  if (!stepper) return input;
  return (
    <span className="ar-number-stepper">
      <button type="button" aria-label={ariaLabel ? `${ariaLabel} -` : "-"} disabled={value <= min} onClick={() => stepBy(-step)}><Minus size={12} /></button>
      {input}
      <button type="button" aria-label={ariaLabel ? `${ariaLabel} +` : "+"} disabled={value >= max} onClick={() => stepBy(step)}><Plus size={12} /></button>
    </span>
  );
}
