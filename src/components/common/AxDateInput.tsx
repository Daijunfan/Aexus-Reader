import { useEffect, useId, useLayoutEffect, useMemo, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { Calendar, ChevronLeft, ChevronRight } from "lucide-react";
import { useText } from "../../store/i18n";
import { topLayerPortalHost } from "./AxSelect";
import { trapTabFocus } from "./focusTrap";
import "./AxDateInput.css";

export interface AxDateInputProps {
  value: string;
  onChange: (value: string) => void;
  "aria-label"?: string;
  disabled?: boolean;
  placeholder?: string;
  className?: string;
  id?: string;
  min?: string;
  max?: string;
}

const VIEWPORT_PAD = 8;
const ISO_RE = /^(\d{4})-(\d{2})-(\d{2})$/;
const EN_MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"] as const;

function parseIsoDate(raw: string): { year: number; month: number; day: number } | null {
  const m = ISO_RE.exec(raw.trim());
  if (!m) return null;
  const year = Number(m[1]), month = Number(m[2]), day = Number(m[3]);
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  const d = new Date(year, month - 1, day);
  return d.getFullYear() === year && d.getMonth() === month - 1 && d.getDate() === day
    ? { year, month: month - 1, day } : null;
}

function formatIsoDate(year: number, month: number, day: number): string {
  return `${String(year).padStart(4, "0")}-${String(month + 1).padStart(2, "0")}-${String(day).padStart(2, "0")}`;
}

function localTodayIso(): string {
  const now = new Date();
  return formatIsoDate(now.getFullYear(), now.getMonth(), now.getDate());
}

function isWithinRange(iso: string, min?: string, max?: string): boolean {
  return (!min || !parseIsoDate(min) || iso >= min) && (!max || !parseIsoDate(max) || iso <= max);
}

function buildMonthGrid(year: number, month: number): Array<{ iso: string; day: number; outside: boolean }> {
  const firstDow = new Date(year, month, 1).getDay();
  const daysInMonth = new Date(year, month + 1, 0).getDate();
  const prevMonthDays = new Date(year, month, 0).getDate();
  const cells: Array<{ iso: string; day: number; outside: boolean }> = [];
  for (let i = firstDow - 1; i >= 0; i--) {
    const d = new Date(year, month - 1, prevMonthDays - i);
    cells.push({ iso: formatIsoDate(d.getFullYear(), d.getMonth(), d.getDate()), day: d.getDate(), outside: true });
  }
  for (let day = 1; day <= daysInMonth; day++) cells.push({ iso: formatIsoDate(year, month, day), day, outside: false });
  const trailing = cells.length % 7 === 0 ? 0 : 7 - (cells.length % 7);
  for (let day = 1; day <= trailing; day++) {
    const d = new Date(year, month + 1, day);
    cells.push({ iso: formatIsoDate(d.getFullYear(), d.getMonth(), d.getDate()), day: d.getDate(), outside: true });
  }
  return cells;
}

export function AxDateInput({
  value, onChange, "aria-label": ariaLabel, disabled = false, placeholder, className, id, min, max,
}: AxDateInputProps) {
  const t = useText();
  const [draft, setDraft] = useState(value);
  const [open, setOpen] = useState(false);
  const [pos, setPos] = useState({ left: 0, top: 0 });
  const initialDate = parseIsoDate(value) ?? parseIsoDate(localTodayIso())!;
  const [viewYear, setViewYear] = useState(initialDate.year);
  const [viewMonth, setViewMonth] = useState(initialDate.month);
  const wrapRef = useRef<HTMLSpanElement>(null);
  const triggerRef = useRef<HTMLButtonElement>(null);
  const menuRef = useRef<HTMLDivElement>(null);
  const composingRef = useRef(false);
  const menuId = useId();

  useEffect(() => { setDraft(value); }, [value]);
  useEffect(() => { if (disabled && open) setOpen(false); }, [disabled, open]);

  const close = (restoreFocus = false) => {
    setOpen(false);
    if (restoreFocus) requestAnimationFrame(() => triggerRef.current?.focus({ preventScroll: true }));
  };

  const openPopover = () => {
    if (disabled) return;
    const anchor = parseIsoDate(draft) ?? parseIsoDate(value) ?? parseIsoDate(localTodayIso())!;
    setViewYear(anchor.year);
    setViewMonth(anchor.month);
    setOpen(true);
  };

  const commitDraft = (raw: string) => {
    const trimmed = raw.trim();
    if (!trimmed) {
      setDraft("");
      if (value !== "") onChange("");
      return;
    }
    if (parseIsoDate(trimmed) && isWithinRange(trimmed, min, max)) {
      setDraft(trimmed);
      if (trimmed !== value) onChange(trimmed);
      return;
    }
    setDraft(value);
  };

  const pickDate = (iso: string) => {
    if (iso && !isWithinRange(iso, min, max)) return;
    setDraft(iso);
    if (iso !== value) onChange(iso);
    close(true);
  };

  const stepMonth = (delta: number) => {
    const next = new Date(viewYear, viewMonth + delta, 1);
    setViewYear(next.getFullYear());
    setViewMonth(next.getMonth());
  };

  useLayoutEffect(() => {
    if (!open || !wrapRef.current || !menuRef.current) return;
    const anchor = wrapRef.current.getBoundingClientRect();
    const rect = menuRef.current.getBoundingClientRect();
    const width = rect.width || 248;
    const height = rect.height || 276;
    const spaceBelow = window.innerHeight - anchor.bottom - VIEWPORT_PAD - 4;
    const spaceAbove = anchor.top - VIEWPORT_PAD - 4;
    const openBelow = spaceBelow >= height || spaceBelow >= spaceAbove;
    const top = openBelow
      ? Math.max(VIEWPORT_PAD, Math.min(anchor.bottom + 4, window.innerHeight - height - VIEWPORT_PAD))
      : Math.max(VIEWPORT_PAD, anchor.top - height - 4);
    const left = Math.max(VIEWPORT_PAD, Math.min(anchor.left, window.innerWidth - width - VIEWPORT_PAD));
    setPos({ left, top });
  }, [open, viewYear, viewMonth]);

  useEffect(() => {
    if (!open) return;
    const raf = requestAnimationFrame(() => {
      const target = menuRef.current?.querySelector<HTMLButtonElement>('.ax-date-day[data-selected="true"]:not(:disabled)')
        ?? menuRef.current?.querySelector<HTMLButtonElement>('.ax-date-day[data-today="true"]:not(:disabled)')
        ?? menuRef.current?.querySelector<HTMLButtonElement>('.ax-date-day:not(:disabled)');
      (target ?? menuRef.current)?.focus({ preventScroll: true });
    });
    const onPointerDown = (event: PointerEvent) => {
      const target = event.target as Node | null;
      if (target && (menuRef.current?.contains(target) || wrapRef.current?.contains(target))) return;
      close(false);
    };
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.isComposing || event.keyCode === 229) return;
      if (event.key === "Tab" && menuRef.current) {
        trapTabFocus(menuRef.current, event);
        return;
      }
      if (event.key !== "Escape") return;
      event.preventDefault();
      event.stopPropagation();
      close(true);
    };
    const onScroll = (event: Event) => {
      const target = event.target as Node | null;
      if (target && menuRef.current?.contains(target)) return;
      close(false);
    };
    const onResize = () => close(false);
    window.addEventListener("pointerdown", onPointerDown, true);
    window.addEventListener("keydown", onKeyDown, true);
    window.addEventListener("scroll", onScroll, true);
    window.addEventListener("resize", onResize);
    return () => {
      cancelAnimationFrame(raf);
      window.removeEventListener("pointerdown", onPointerDown, true);
      window.removeEventListener("keydown", onKeyDown, true);
      window.removeEventListener("scroll", onScroll, true);
      window.removeEventListener("resize", onResize);
    };
  }, [open]);

  const today = localTodayIso();
  const cells = useMemo(() => buildMonthGrid(viewYear, viewMonth), [viewYear, viewMonth]);
  const weekdays = [t("日", "Su"), t("一", "Mo"), t("二", "Tu"), t("三", "We"), t("四", "Th"), t("五", "Fr"), t("六", "Sa")];
  const monthLabel = t(`${viewYear}年${viewMonth + 1}月`, `${EN_MONTHS[viewMonth]} ${viewYear}`);

  return (
    <span ref={wrapRef} className={`ax-date-input${className ? ` ${className}` : ""}`} data-open={open || undefined}>
      <input
        id={id} type="text" inputMode="numeric" autoComplete="off" spellCheck={false}
        className="ax-date-field" aria-label={ariaLabel} placeholder={placeholder ?? "YYYY-MM-DD"}
        disabled={disabled} value={draft}
        onCompositionStart={() => { composingRef.current = true; }}
        onCompositionEnd={event => { composingRef.current = false; setDraft(event.currentTarget.value); }}
        onChange={event => setDraft(event.currentTarget.value)}
        onBlur={event => commitDraft(event.currentTarget.value)}
        onKeyDown={event => {
          if (composingRef.current || event.nativeEvent.isComposing || event.keyCode === 229) return;
          if (event.key === "Enter") { event.preventDefault(); commitDraft(event.currentTarget.value); }
        }}
      />
      <button
        ref={triggerRef} type="button" className="ax-date-trigger" disabled={disabled}
        aria-label={t("选择日期", "Choose date")} aria-haspopup="dialog" aria-expanded={open}
        aria-controls={open ? menuId : undefined}
        onClick={event => { event.stopPropagation(); if (open) close(false); else openPopover(); }}
      >
        <Calendar size={13} aria-hidden="true" focusable="false" />
      </button>
      {open && typeof document !== "undefined" ? createPortal(
        <div
          ref={menuRef} id={menuId} role="dialog" aria-label={ariaLabel ?? t("选择日期", "Choose date")}
          className="ax-date-menu" style={{ left: pos.left, top: pos.top }}
          onPointerDown={event => event.stopPropagation()}
        >
          <div className="ax-date-head">
            <button type="button" className="ax-date-nav" aria-label={t("上个月", "Previous month")} onClick={() => stepMonth(-1)}>
              <ChevronLeft size={14} aria-hidden="true" />
            </button>
            <span className="ax-date-month">{monthLabel}</span>
            <button type="button" className="ax-date-nav" aria-label={t("下个月", "Next month")} onClick={() => stepMonth(1)}>
              <ChevronRight size={14} aria-hidden="true" />
            </button>
          </div>
          <div className="ax-date-weekdays" aria-hidden="true">
            {weekdays.map(day => <span key={day}>{day}</span>)}
          </div>
          <div className="ax-date-grid" role="grid">
            {cells.map(cell => {
              const selected = cell.iso === value;
              return (
                <button
                  key={cell.iso} type="button" className="ax-date-day"
                  disabled={!isWithinRange(cell.iso, min, max)} aria-label={cell.iso} aria-pressed={selected}
                  data-outside={cell.outside || undefined} data-today={cell.iso === today || undefined}
                  data-selected={selected || undefined} onClick={() => pickDate(cell.iso)}
                >
                  {cell.day}
                </button>
              );
            })}
          </div>
          <div className="ax-date-foot">
            <button type="button" className="ax-date-action" disabled={!isWithinRange(today, min, max)} onClick={() => pickDate(today)}>
              {t("今天", "Today")}
            </button>
            <button type="button" className="ax-date-action" disabled={!value && !draft} onClick={() => pickDate("")}>
              {t("清除", "Clear")}
            </button>
          </div>
        </div>,
        topLayerPortalHost(),
      ) : null}
    </span>
  );
}
