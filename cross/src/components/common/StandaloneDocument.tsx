import { useMemo, useRef, type ComponentRef } from "react";
import { StandaloneOwnerContext, type StandaloneDocumentOwner } from "../../store/standaloneOwner";
import type { StandaloneFileStatus } from "../../store/useAexusStore";
import type { Workbook } from "../../types/aexus";
import { StandaloneMapEditor } from "../mindmap/StandaloneMapEditor";
import { newSheet, newTopic } from "../mindmap/workbookEditing";
import { useAexusStore } from "../../store/useAexusStore";

export interface WorkbookDocument {
  id: string;
  path: string | null;
  name: string;
  book: Workbook;
  saved: Workbook;
  fileRevision: string | null;
  revision: number;
  generation: number;
}

export function blankWorkbook(title = "Central Topic"): Workbook {
  const {settings, skeletons} = useAexusStore.getState();
  const sheet = newSheet("Sheet 1");
  const skeleton = skeletons.find(item => item.key === settings["aexus.defaultSkeleton"]);
  sheet.skeleton = skeleton?.key ?? "mindmap";
  sheet.root.title = title;
  sheet.root.style.fontSize = 28;
  sheet.root.children = Array.from({length:4}, (_, i) => {
    const topic = newTopic("Main Topic " + (i + 1)); topic.style.fontSize = 18; return topic;
  });
  const font = settings["aexus.defaultGlobalFont"]?.trim();
  if (font && font.toLowerCase() !== "system") sheet.globalFont = font;
  if (settings["aexus.defaultTapered"]) sheet.taperedDefault = /^(true|1)$/i.test(settings["aexus.defaultTapered"]);
  return {sheets:[sheet],metadata:{},manifest:{}};
}

export function fileStatus(doc: WorkbookDocument): StandaloneFileStatus {
  return { standalone: true, sessionID: doc.id, filePath: doc.path, fileRevision: doc.fileRevision,
    revision: doc.revision, isDirty: doc.book !== doc.saved };
}

export type DocumentEditor = ComponentRef<typeof StandaloneMapEditor>;
const fileControllers = new WeakMap<HTMLElement, StandaloneDocumentOwner>();
export const documentController = (host: HTMLElement) => fileControllers.get(host);
interface Props {
  document: WorkbookDocument;
  active: boolean;
  busy: boolean;
  current(id: string): WorkbookDocument | undefined;
  isActive(id: string): boolean;
  bind(id: string, editor: DocumentEditor | null): void;
  change(id: string, book: Workbook): void;
  input(id: string, kind: "start" | "end" | "input"): void;
}

export function StandaloneDocument(props: Props) {
  const latest = useRef(props);
  latest.current = props;
  const owner = useMemo(() => ({ active: () => latest.current.isActive(latest.current.document.id),
    status: () => fileStatus(latest.current.current(latest.current.document.id) ?? latest.current.document) }), []);
  const bindHost = useMemo(() => (element: HTMLDivElement | null) => { if (element) fileControllers.set(element, owner); }, [owner]);
  const { document: doc, active, busy, input } = props;
  const binding = useMemo(() => (editor: DocumentEditor | null) => latest.current.bind(latest.current.document.id, editor), []);
  return <div ref={bindHost} className="workbook-editor" data-standalone-owner={doc.id} data-shell-element="documents.content"
    hidden={!active} inert={!active || busy}
    onCompositionStartCapture={() => input(doc.id, "start")} onCompositionEndCapture={() => input(doc.id, "end")}
    onInputCapture={() => input(doc.id, "input")}>
    <StandaloneOwnerContext.Provider value={owner}>
      <StandaloneMapEditor key={doc.generation} ref={binding} workbook={doc.book}
        onChange={(book) => latest.current.change(doc.id, book)} filePath={doc.path ?? undefined}
        isDirty={() => latest.current.document.book !== latest.current.document.saved} />
    </StandaloneOwnerContext.Provider>
  </div>;
}
