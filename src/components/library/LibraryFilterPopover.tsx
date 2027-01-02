import { useLayoutEffect, useRef, type KeyboardEvent, type RefObject } from "react";
import { useText } from "../../store/i18n";

export type FilterGroup = {
  kind: "scope" | "format" | "status" | "tags";
  title: string;
  choices: { label: string; active: boolean; count?: number; run: () => void }[];
};

type FilterProps = {
  anchor: DOMRect;
  trigger: RefObject<HTMLButtonElement | null>;
  groups: FilterGroup[];
  reset?: () => void;
  close: () => void;
};

export function LibraryFilterPopover({ anchor, trigger, groups, reset, close }: FilterProps) {
  const t = useText();
  const panel = useRef<HTMLDivElement>(null);
  const width = Math.min(t("zh", "en") === "en" ? 356 : 288, window.innerWidth - 12);
  const center = anchor.left + anchor.width / 2;
  const left = Math.max(6, Math.min(center - width / 2, window.innerWidth - width - 6));
  const top = Math.max(6, Math.min(anchor.bottom + 8, window.innerHeight - 100));

  function focusScope() {
    const target = panel.current?.querySelector<HTMLElement>(".al-filter-scope .al-active")
      ?? panel.current?.querySelector<HTMLElement>("button")
      ?? panel.current;
    target?.focus({ preventScroll: true });
  }

  useLayoutEffect(() => {
    focusScope();
    function outside(event: PointerEvent) {
      const target = event.target;
      if (target instanceof Node && !panel.current?.contains(target) && !trigger.current?.contains(target)) close();
    }
    document.addEventListener("pointerdown", outside, true);
    window.addEventListener("resize", close);
    return () => {
      document.removeEventListener("pointerdown", outside, true);
      window.removeEventListener("resize", close);
    };
  }, [close, trigger]);

  function keys(event: KeyboardEvent<HTMLDivElement>) {
    if (event.key === "Escape" || event.key === "Tab") {
      if (event.key === "Escape") event.preventDefault();
      event.stopPropagation();
      trigger.current?.focus({ preventScroll: true });
      close();
      return;
    }
    if (!["ArrowRight", "ArrowLeft", "ArrowUp", "ArrowDown", "Home", "End"].includes(event.key)) return;
    event.preventDefault();
    event.stopPropagation();
    const items = Array.from(event.currentTarget.querySelectorAll("button"));
    const index = items.findIndex(item => item === document.activeElement);
    const step = event.key === "ArrowUp" || event.key === "ArrowLeft" ? -1 : 1;
    const next = event.key === "Home" ? 0 : event.key === "End" ? items.length - 1 : (index + step + items.length) % items.length;
    items[next]?.focus();
  }

  return <div className="al-filter-popover" ref={panel} tabIndex={-1} role="menu" aria-label={t("筛选条件", "Filters")}
    data-library-menu="library-filter" data-control-id="reader.library.filterPopover"
    style={{ left, top, width }} onKeyDown={keys}>
    <i aria-hidden="true" style={{ left: Math.max(12, Math.min(center - left, width - 12)) }}/>
    <div className="al-filter-body" style={{ maxHeight: Math.max(64, window.innerHeight - top - 13) }}>
      <div className="al-filter-heading">
        {t("筛选条件", "Filters")}
        {reset && <button type="button" role="menuitem" tabIndex={-1}
          onClick={() => { focusScope(); reset(); }}>{t("重置", "Reset")}</button>}
      </div>
      {groups.map(group => <div key={group.kind} role="group" aria-label={group.title}>
        <div className="al-filter-title">{group.title}</div>
        {group.choices.length ? <div className={"al-filter-options al-filter-" + group.kind}>
          {group.choices.map(choice => <button type="button" role="menuitem" tabIndex={-1} key={choice.label}
            title={choice.label} className={choice.active ? "al-active" : undefined}
            aria-current={choice.active || undefined} onClick={choice.run}>
            <span>{choice.label}</span>{choice.count !== undefined && <small>{choice.count}</small>}
          </button>)}
        </div> : <div className="al-filter-empty">{t("暂无标签，右键项目选择「设置标签…」添加", "No tags yet. Right-click an item and choose Set Tags…")}</div>}
      </div>)}
    </div>
  </div>;
}
