import { useLayoutEffect, useRef, useState, type DragEvent, type RefObject } from "react";
import { useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument } from "../../types/aexus";
import { virtualSourceKey } from "./virtualPageOrder";
import type { ReaderOrganizerTab } from "./readerOrganizerRows";
import "./readerOrganizerHost.css";

const batchType = "application/x-aexus-reader-page-selection";
type Target = string | null;
type Drag = { nonce: string; submit: (target: Target) => void };

interface Options {
  host: RefObject<HTMLElement | null>;
  source?: AexusDocument;
  tabs: readonly AexusDocument[];
  study: string;
  available: boolean;
}

/** The workspace owns expansion across PDF tabs. A drag belongs to one mounted source only. */
export function useReaderOrganizer({host, source, tabs, study, available}: Options) {
  const db = useAexusStore(state => state.dbPath);
  const owner = JSON.stringify([db, study]);
  const [session, setSession] = useState<{owner: string; tab: ReaderOrganizerTab} | null>(null);
  const drag = useRef<Drag | null>(null);
  const enabled = available && source?.format === "pdf" && !source.isTrashed;
  const expanded = enabled && session?.owner === owner;
  const tab = expanded ? session.tab : null;
  const targets = tabs.filter(item => item.format === "pdf" && !item.isTrashed);
  const sourceKey = expanded && source ? virtualSourceKey(source) : null;
  const route = useAexusStore(state => state.route);
  const current = useRef<typeof targets>([]);
  useLayoutEffect(() => { current.current = targets; });
  useLayoutEffect(() => {
    if (!enabled || session && session.owner !== owner) setSession(null);
  }, [enabled, owner, session]);
  useLayoutEffect(() => () => { drag.current = null; }, [owner, sourceKey, route, tab]);

  function owns(target: Target) {
    const state = useAexusStore.getState();
    if (!host.current?.isConnected || state.dbPath !== db || state.route !== route) return false;
    if (study ? route.kind !== "study" || route.studySetId !== study
      : route.kind !== "document" || route.documentId !== source?.id) return false;
    return target === null || current.current.some(item => item.id === target);
  }

  function over(event: DragEvent<HTMLElement>, target: Target) {
    if (!event.dataTransfer.types.includes(batchType)) return false;
    if (expanded && drag.current && owns(target)) {
      event.preventDefault();
      event.dataTransfer.dropEffect = "copy";
    }
    return true;
  }
  function drop(event: DragEvent<HTMLElement>, target: Target) {
    if (!over(event, target)) return false;
    const batch = drag.current;
    drag.current = null;
    if (batch && expanded && owns(target) && event.dataTransfer.getData(batchType) === batch.nonce) {
      event.stopPropagation();
      batch.submit(target);
    }
    return true;
  }

  return {
    expanded, enabled, tab, targets, owns, over, drop,
    show(next: ReaderOrganizerTab) {
      if (enabled && owns(null)) setSession({owner, tab: next});
    },
    close() { drag.current = null; setSession(null); },
    start(event: DragEvent<HTMLElement>, submit: Drag["submit"]) {
      if (!expanded || !owns(null)) { event.preventDefault(); return; }
      const nonce = crypto.randomUUID();
      event.dataTransfer.effectAllowed = "copy";
      event.dataTransfer.setData(batchType, nonce);
      drag.current = {nonce, submit};
    },
    end() { drag.current = null; },
    createDrop: {
      onDragOver: (event: DragEvent<HTMLElement>) => { over(event, null); },
      onDrop: (event: DragEvent<HTMLElement>) => { drop(event, null); },
    },
  };
}

export type ReaderOrganizerHost = ReturnType<typeof useReaderOrganizer>;
