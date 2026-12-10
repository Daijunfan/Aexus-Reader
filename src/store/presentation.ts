import { finishPresentation, nativePresentationPending } from "./presentationAck";
import { api } from "../api/tauri";
import type { Topic } from "../types/aexus";
import { navigateThen } from "./workspaceNavigation";
import { useAexusStore, type AppRoute } from "./useAexusStore";
import { textFor } from "./i18n";
import { isPresentationRequest, type PresentationRequest } from "../types/presentation";

let requestNumber = 0;

function sameID(value: unknown, id: string) {
  if (value === id) return true;
  return typeof value === "string" && /^[\da-f]{8}(?:-[\da-f]{4}){3}-[\da-f]{12}$/i.test(id)
    && value.toLowerCase() === id.toLowerCase();
}

function containsTopic(topics: Topic[], id: string) {
  const pending = [...topics];
  while (pending.length) {
    const topic = pending.pop()!;
    if ([topic.id, topic.foreignID, topic.extras?.["aexus.margin.legacyNodeID"], topic.extras?.aexusLegacyNodeID]
      .some(value => sameID(value, id))) return true;
    for (const child of topic.children) pending.push(child);
  }
  return false;
}

export async function requestPresentation(payload: unknown) {
  const number = ++requestNumber;
  const state = useAexusStore.getState();
  const t = textFor(state.settings.language ?? state.settings["ui.language"]);
  if (!isPresentationRequest(payload)) {
    state.showToast(t("无法识别界面请求", "Invalid presentation request"));
    return;
  }
  const request = payload;
  const native = nativePresentationPending(request);
  const { surface, isPresented, documentID, studySetID, folderID, nodeID } = request;
  const current = state.route;
  const reject = (message: string) => {
    finishPresentation(request, false, message);
    state.showToast(message);
  };
  if (isPresented) {
    let study = studySetID ? state.studySets.find(s => s.id === studySetID && !s.isTrashed) : null;
    const doc = documentID ? state.documents.find(d => d.id === documentID && !d.isTrashed) : null;
    if ((studySetID && !study) || (documentID && !doc)
      || (study && doc && !study.documentIDs.includes(doc.id))
      || (folderID && !state.folders.some(f => f.id === folderID))) {
      reject(t("找不到指定的文库项目", "The requested library item is unavailable"));
      return;
    }
    const invalidTarget = (nodeID && surface !== "card-editor")
      || (folderID && !surface.startsWith("library-"))
      || (["library-new-folder", "library-rename-folder", "library-sort", "library-filter"].includes(surface) && (study || doc))
      || (surface === "library-new-studyset" && study)
      || (surface === "library-document-info" && (study || folderID))
      || (surface === "library-studyset-info" && (doc || folderID))
      || ((surface === "study-navigator" || surface.startsWith("review-")) && doc);
    if (invalidTarget) {
      reject(t("该面板与指定项目不匹配", "The supplied item does not belong to this panel"));
      return;
    }
    if (surface === "card-editor" && nodeID) {
      // A node-only request may arrive while the library is visible. Resolve its real owner.
      const candidates = study ? [study] : state.studySets.filter(s =>
        !s.isTrashed && (!doc || s.documentIDs.includes(doc.id)));
      let found = false;
      try {
        const cards = await api.listFlashcards(study?.id ?? null, false);
        if (number !== requestNumber || (native && !nativePresentationPending(request)) || useAexusStore.getState().route !== current) {
          finishPresentation(request, false, t("界面请求已被替代", "Presentation was superseded"));
          return;
        }
        const owners = new Set(cards.filter(card =>
          (!doc || card.documentID === doc.id) && [card.id, card.sourceNodeID, card.sourceExcerptID].some(value => sameID(value, nodeID))
        ).map(card => card.studySetID));
        const linked = candidates.find(candidate => owners.has(candidate.id));
        if (linked) {
          study = linked;
          found = true;
        }
        for (const candidate of (linked ? [] : candidates)) {
          const {workbook} = await api.getStudyWorkbook(candidate.id);
          if (number !== requestNumber || (native && !nativePresentationPending(request)) || useAexusStore.getState().route !== current) {
            finishPresentation(request, false, t("界面请求已被替代", "Presentation was superseded"));
            return;
          }
          if (workbook.sheets.some(sheet => containsTopic([sheet.root, ...sheet.floating], nodeID))) {
            study = candidate;
            found = true;
            break;
          }
        }
      } catch (error) {
        if (number === requestNumber) reject(String(error));
        else finishPresentation(request, false, String(error));
        return;
      }
      if (!found) {
        reject(t("未找到这个脑图节点", "The mind-map topic could not be found"));
        return;
      }
    }
    let route: AppRoute = current;
    if (surface.startsWith("library-")) {
      let section: "documents" | "studySets" = current.kind === "library" && current.section === "studySets"
        ? "studySets" : "documents";
      if (study || surface === "library-new-studyset" || surface === "library-studyset-info") section = "studySets";
      if (doc && surface !== "library-new-studyset") section = "documents";
      if ((surface === "library-rename-folder" && !folderID)
        || (surface === "library-document-info" && !doc)
        || (surface === "library-studyset-info" && !study)
        || (surface === "library-move" && [study, doc, folderID].filter(Boolean).length !== 1)) {
        reject(t("请指定要操作的项目", "Choose an item for this action"));
        return;
      }
      route = {kind: "library", section};
    } else if (surface.startsWith("review-")) {
      const owner = study?.id ?? (current.kind === "review" || current.kind === "study" ? current.studySetId : null);
      route = {kind: "review", studySetId: owner};
    } else if (study) {
      route = {kind: "study", studySetId: study.id, initialDocId: doc?.id};
    } else if (doc) {
      route = {kind: "document", documentId: doc.id};
    }
    const needsStudy = ["mindmap-filter", "mindmap-style", "study-navigator", "card-editor"].includes(surface);
    if ((surface === "appearance" && (route.kind === "review" || route.kind === "workbook"))
      || (needsStudy && route.kind !== "study" && !(surface.startsWith("mindmap-") && route.kind === "workbook"))
      || (surface === "card-editor" && !nodeID)
      || (surface === "reader-pen-box" && route.kind !== "document" && route.kind !== "study")) {
      reject(t("请先打开对应的学习集或文档", "Open the relevant study set or document first"));
      return;
    }
    const present = () => {
      if (native && !nativePresentationPending(request)) return;
      if (surface.startsWith("library-") && folderID && !["library-move", "library-rename-folder"].includes(surface)) {
        state.setActiveFolderId(folderID);
      }
      deliver(request);
    };
    if (route !== current) navigateThen(route, present, error => reject(error.message));
    else present();
    return;
  }
  if (!surface.startsWith("library-") && (
    (studySetID && !((current.kind === "study" || current.kind === "review") && current.studySetId === studySetID))
    || (documentID && current.kind === "document" && current.documentId !== documentID))) {
    reject(t("当前面板不属于指定项目", "The active panel belongs to another item"));
    return;
  }
  deliver(request);
}

function deliver(request: PresentationRequest) {
  if (request.surface === "omni-search") useAexusStore.getState().setShowOmniSearch(request.isPresented);
  window.dispatchEvent(new CustomEvent<PresentationRequest>("aexus-presentation", {detail: request}));
}
