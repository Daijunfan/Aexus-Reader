import { useEffect, useId, useLayoutEffect, useMemo, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { Check, ChevronDown } from "lucide-react";
import "./AxSelect.css";

export interface AxSelectOption {
  value: string;
  label: string;
  group?: string;
  disabled?: boolean;
  swatch?: string;
}

export interface AxSelectProps {
  value: string;
  options: readonly AxSelectOption[];
  onChange: (value: string) => void;
  "aria-label"?: string;
  "data-control-id"?: string;
  "data-scene-element"?: string;
  "data-review-export-study"?: boolean;
  title?: string;
  placeholder?: string;
  disabled?: boolean;
  className?: string;
  triggerClassName?: string;
  size?: "sm" | "md";
}

const VIEWPORT_PAD = 8;

const FLOATING_OVERLAY_SELECTOR = '.ax-select-menu,[role="listbox"],.ax-ctx-menu,[role="menu"],dialog[open]:not([aria-modal="false"]),[role="alertdialog"],.ax-confirm-scrim,.ax-date-menu';

export function isInsideFloatingOverlay(target: EventTarget | null): boolean {
  return target instanceof Element && Boolean(target.closest(FLOATING_OVERLAY_SELECTOR));
}

export function hasOpenFloatingOverlay(): boolean {
  return typeof document !== "undefined" && Boolean(
    document.querySelector('.ax-select-menu,[role="listbox"],.ax-ctx-menu,[role="menu"],.ax-confirm-scrim,.ax-date-menu,[role="alertdialog"]'),
  );
}

export function topLayerPortalHost(): HTMLElement {
  try {
    const modalDialogs = document.querySelectorAll<HTMLElement>("dialog[open]:modal");
    if (modalDialogs.length) return modalDialogs[modalDialogs.length - 1];
  } catch {
    const modalDialogs = Array.from(document.querySelectorAll<HTMLElement>("dialog[open]"))
      .filter(dialog => dialog.getAttribute("aria-modal") !== "false");
    if (modalDialogs.length) return modalDialogs[modalDialogs.length - 1];
  }
  return document.body;
}

export function AxSelect({
  value,
  options,
  onChange,
  "aria-label": ariaLabel,
  "data-control-id": controlId,
  "data-scene-element": sceneElement,
  "data-review-export-study": reviewExportStudy,
  title,
  placeholder,
  disabled = false,
  className,
  triggerClassName,
  size = "md",
}: AxSelectProps) {
  const [open, setOpen] = useState(false);
  const [activeIndex, setActiveIndex] = useState(-1);
  const [pos, setPos] = useState<{ left: number; top: number; minWidth: number; maxHeight: number }>({
    left: 0, top: 0, minWidth: 140, maxHeight: 280,
  });
  const triggerRef = useRef<HTMLButtonElement>(null);
  const menuRef = useRef<HTMLDivElement>(null);
  const listboxId = useId();

  const selected = useMemo(() => options.find(opt => opt.value === value), [options, value]);
  const enabledIndices = useMemo(
    () => options.flatMap((opt, i) => (opt.disabled ? [] : [i])),
    [options],
  );

  const close = (restoreFocus = true) => {
    setOpen(false);
    if (restoreFocus) {
      requestAnimationFrame(() => triggerRef.current?.focus({ preventScroll: true }));
    }
  };

  const commitRef = useRef((next: string) => {
    setOpen(false);
    if (next !== value) onChange(next);
    requestAnimationFrame(() => triggerRef.current?.focus({ preventScroll: true }));
  });
  commitRef.current = (next: string) => {
    setOpen(false);
    if (next !== value) onChange(next);
    requestAnimationFrame(() => triggerRef.current?.focus({ preventScroll: true }));
  };
  const commit = (next: string) => commitRef.current(next);

  const wasOpenRef = useRef(false);

  useEffect(() => {
    if (disabled && open) setOpen(false);
  }, [disabled, open]);

  useLayoutEffect(() => {
    if (!open || !triggerRef.current || !menuRef.current) {
      wasOpenRef.current = false;
      return;
    }
    const tr = triggerRef.current.getBoundingClientRect();
    const menuRect = menuRef.current.getBoundingClientRect();
    const width = Math.max(tr.width, Math.min(Math.max(menuRect.width, 148), window.innerWidth - VIEWPORT_PAD * 2));
    const spaceBelow = window.innerHeight - tr.bottom - VIEWPORT_PAD - 4;
    const spaceAbove = tr.top - VIEWPORT_PAD - 4;
    const preferredHeight = Math.min(menuRect.height || 260, 280);
    const openBelow = spaceBelow >= Math.min(preferredHeight, 140) || spaceBelow >= spaceAbove;
    const maxHeight = Math.max(108, Math.min(280, openBelow ? spaceBelow : spaceAbove));
    const actualHeight = Math.min(menuRect.height || preferredHeight, maxHeight);
    const top = openBelow
      ? Math.min(tr.bottom + 4, window.innerHeight - actualHeight - VIEWPORT_PAD)
      : Math.max(VIEWPORT_PAD, tr.top - actualHeight - 4);
    const left = Math.max(VIEWPORT_PAD, Math.min(tr.left, window.innerWidth - width - VIEWPORT_PAD));
    setPos({ left, top, minWidth: Math.round(tr.width), maxHeight: Math.round(maxHeight) });

    if (!wasOpenRef.current) {
      wasOpenRef.current = true;
      const currentIdx = options.findIndex(opt => opt.value === value && !opt.disabled);
      const initial = currentIdx >= 0 ? currentIdx : (enabledIndices[0] ?? -1);
      setActiveIndex(initial);
      menuRef.current.focus({ preventScroll: true });
    }
  }, [open, options, value, enabledIndices]);

  useEffect(() => {
    if (!open) return;
    const onPointerDown = (event: PointerEvent) => {
      const target = event.target as Node | null;
      if (target && (menuRef.current?.contains(target) || triggerRef.current?.contains(target))) return;
      close(false);
    };
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.isComposing || event.keyCode === 229) return;
      if (event.key === "Escape") {
        event.preventDefault();
        event.stopPropagation();
        close(true);
        return;
      }
      if (event.key === "Tab") {
        close(false);
        return;
      }
      if (!enabledIndices.length) return;
      if (event.key === "ArrowDown" || event.key === "ArrowUp") {
        event.preventDefault();
        event.stopPropagation();
        const posInEnabled = enabledIndices.indexOf(activeIndex);
        const delta = event.key === "ArrowDown" ? 1 : -1;
        const nextPos = posInEnabled < 0
          ? (delta > 0 ? 0 : enabledIndices.length - 1)
          : (posInEnabled + delta + enabledIndices.length) % enabledIndices.length;
        const nextIdx = enabledIndices[nextPos];
        setActiveIndex(nextIdx);
        menuRef.current?.querySelector<HTMLElement>(`[data-ax-option-index="${nextIdx}"]`)?.scrollIntoView({ block: "nearest" });
        return;
      }
      if (event.key === "Home" || event.key === "End") {
        event.preventDefault();
        event.stopPropagation();
        const nextIdx = event.key === "Home" ? enabledIndices[0] : enabledIndices[enabledIndices.length - 1];
        setActiveIndex(nextIdx);
        menuRef.current?.querySelector<HTMLElement>(`[data-ax-option-index="${nextIdx}"]`)?.scrollIntoView({ block: "nearest" });
        return;
      }
      if (event.key === "Enter" || event.key === " ") {
        event.preventDefault();
        event.stopPropagation();
        const target = options[activeIndex];
        if (target && !target.disabled) commitRef.current(target.value);
      }
    };
    const onDismiss = () => close(false);
    const onScroll = (event: Event) => {
      const target = event.target as Node | null;
      if (target && menuRef.current?.contains(target)) return;
      close(false);
    };
    window.addEventListener("pointerdown", onPointerDown, true);
    window.addEventListener("keydown", onKeyDown, true);
    window.addEventListener("resize", onDismiss);
    window.addEventListener("scroll", onScroll, true);
    return () => {
      window.removeEventListener("pointerdown", onPointerDown, true);
      window.removeEventListener("keydown", onKeyDown, true);
      window.removeEventListener("resize", onDismiss);
      window.removeEventListener("scroll", onScroll, true);
    };
  }, [open, activeIndex, enabledIndices, options]);

  const rows = useMemo(() => {
    const out: Array<{ kind: "group"; label: string } | { kind: "option"; opt: AxSelectOption; index: number }> = [];
    let lastGroup: string | undefined;
    options.forEach((opt, index) => {
      if (opt.group && opt.group !== lastGroup) {
        out.push({ kind: "group", label: opt.group });
        lastGroup = opt.group;
      }
      out.push({ kind: "option", opt, index });
    });
    return out;
  }, [options]);

  return (
    <span className={`ax-select ax-select-${size}${className ? ` ${className}` : ""}`}>
      <button
        ref={triggerRef}
        type="button"
        role="combobox"
        aria-haspopup="listbox"
        aria-expanded={open}
        aria-controls={open ? listboxId : undefined}
        aria-label={ariaLabel}
        data-control-id={controlId}
        data-scene-element={sceneElement}
        data-review-export-study={reviewExportStudy || undefined}
        title={title ?? selected?.label}
        disabled={disabled}
        className={`ax-select-trigger${triggerClassName ? ` ${triggerClassName}` : ""}`}
        onClick={event => {
          event.stopPropagation();
          if (!disabled) setOpen(prev => !prev);
        }}
        onKeyDown={event => {
          if (disabled || event.nativeEvent.isComposing || event.keyCode === 229) return;
          if (event.key === "ArrowDown" || event.key === "ArrowUp") {
            event.preventDefault();
            setOpen(true);
          }
        }}
      >
        {selected?.swatch ? <i className="ax-select-swatch" style={{ background: selected.swatch }} aria-hidden="true" /> : null}
        <span className="ax-select-label">{selected?.label ?? placeholder ?? ""}</span>
        <ChevronDown size={12} className="ax-select-chevron" aria-hidden="true" focusable="false" />
      </button>
      {open && typeof document !== "undefined" ? createPortal(
        <div
          ref={menuRef}
          id={listboxId}
          role="listbox"
          aria-label={ariaLabel}
          tabIndex={-1}
          className="ax-select-menu"
          style={{ left: pos.left, top: pos.top, minWidth: pos.minWidth, maxHeight: pos.maxHeight }}
          onPointerDown={e => e.stopPropagation()}
        >
          {rows.map((row, idx) =>
            row.kind === "group" ? (
              <div key={`grp-${idx}-${row.label}`} className="ax-select-group" role="presentation">{row.label}</div>
            ) : (
              <button
                key={`${row.index}-${row.opt.value}`}
                type="button"
                role="option"
                aria-selected={row.opt.value === value}
                disabled={row.opt.disabled}
                data-ax-option-index={row.index}
                data-active={row.index === activeIndex || undefined}
                className="ax-select-option"
                onMouseEnter={() => { if (!row.opt.disabled) setActiveIndex(row.index); }}
                onClick={event => {
                  event.stopPropagation();
                  if (!row.opt.disabled) commit(row.opt.value);
                }}
              >
                <span className="ax-select-check" aria-hidden="true">
                  {row.opt.value === value ? <Check size={12} strokeWidth={2.3} /> : null}
                </span>
                {row.opt.swatch ? <i className="ax-select-swatch" style={{ background: row.opt.swatch }} aria-hidden="true" /> : null}
                <span className="ax-select-option-label">{row.opt.label}</span>
              </button>
            ),
          )}
        </div>,
        topLayerPortalHost(),
      ) : null}
    </span>
  );
}

export interface AxSegmentedOption<T extends string> {
  value: T;
  label: string;
  disabled?: boolean;
  title?: string;
}

export function AxSegmented<T extends string>({
  value,
  options,
  onChange,
  "aria-label": ariaLabel,
  disabled = false,
  className,
}: {
  value: T;
  options: readonly AxSegmentedOption<T>[];
  onChange: (value: T) => void;
  "aria-label"?: string;
  disabled?: boolean;
  className?: string;
}) {
  return (
    <div className={`ax-segmented${className ? ` ${className}` : ""}`} role="radiogroup" aria-label={ariaLabel}>
      {options.map(opt => (
        <button
          key={opt.value}
          type="button"
          role="radio"
          data-value={opt.value}
          aria-checked={opt.value === value}
          title={opt.title ?? opt.label}
          disabled={disabled || opt.disabled}
          className="ax-segmented-btn"
          onClick={() => { if (opt.value !== value) onChange(opt.value); }}
        >
          {opt.label}
        </button>
      ))}
    </div>
  );
}
