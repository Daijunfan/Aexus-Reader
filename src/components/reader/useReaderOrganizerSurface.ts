import { useLayoutEffect, useRef, type RefObject } from "react";
import { readerNavigatorTab, readerOrganizerTab } from "./readerOrganizerRows";
import type { ReaderOrganizerHost } from "./useReaderOrganizer";

interface Options {
  host?: ReaderOrganizerHost;
  root: RefObject<HTMLElement | null>;
  port: RefObject<HTMLElement | null>;
  navTab: number;
  setTab: (tab: number) => void;
  showNavigator: () => void;
  prepare: () => boolean;
}

/** Keep the same reader mounted; do not turn a temporary workspace layout into a reading preference. */
export function useReaderOrganizerSurface({host, root, port, navTab, setTab, showNavigator, prepare}: Options) {
  const expanded = !!host?.expanded;
  const restore = useRef<{left: number; top: number} | null>(null);
  const returning = useRef(false);
  const previous = useRef(expanded);

  function expand() {
    const view = port.current;
    if (!view || !host?.enabled || !host.owns(null) || !prepare()) return;
    restore.current = {left: view.scrollLeft, top: view.scrollTop};
    host.show(readerOrganizerTab(navTab));
  }
  function collapse() {
    if (!host?.tab) return;
    setTab(readerNavigatorTab(host.tab));
    showNavigator();
    returning.current = true;
    host.close();
  }
  useLayoutEffect(() => {
    const wasExpanded = previous.current;
    previous.current = expanded;
    if (!wasExpanded || expanded) return;
    const position = restore.current, view = port.current;
    restore.current = null;
    if (view && position) view.scrollTo({...position, behavior: "instant"});
    if (returning.current) {
      returning.current = false;
      root.current?.querySelector<HTMLButtonElement>('[data-control-id="reader.drawer.organizePages"]')?.focus({preventScroll: true});
    }
  }, [expanded, port, root]);
  return {expanded, expand: host?.enabled ? expand : undefined, collapse};
}
