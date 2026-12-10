import { useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument } from "../../types/aexus";
import { DocumentPdfExport as ReaderPdfExport } from "../reader/DocumentPdfExport";

export interface DocumentPdfExportProps {
  documentId?: string;
  studySetId?: string;
  title?: string;
  onClose: () => void;
}

export function DocumentPdfExport({ documentId, studySetId, onClose }: DocumentPdfExportProps) {
  const documents = useAexusStore(state => state.documents);
  const studySets = useAexusStore(state => state.studySets);
  const study = studySets.find(item => item.id === studySetId && !item.isTrashed);
  const pdfs = new Map(documents.filter(doc => !doc.isTrashed && doc.format === "pdf").map(doc => [doc.id, doc]));
  const ids = studySetId ? study?.documentIDs ?? [] : documentId ? [documentId] : [];
  const sources = ids.filter(id => !documentId || id === documentId)
    .map(id => pdfs.get(id)).filter((doc): doc is AexusDocument => doc !== undefined);
  const activeId = documentId ?? study?.activeDocumentID;
  const active = sources.find(doc => doc.id === activeId) ?? sources[0];
  return <ReaderPdfExport documents={sources} activeDocumentId={active?.id ?? null} studySetId={studySetId} onClose={onClose}/>;
}
