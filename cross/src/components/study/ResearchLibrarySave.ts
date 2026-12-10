import { dirname, join } from "@tauri-apps/api/path";
import { api } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import { updateStudy } from "./StudyControls";
import type { CategoryFolder } from "../../types/aexus";

export interface ResearchLibrarySave {
  page:string;
  title:string;
  studyID:string|null;
  path?:string;
  captured?:boolean;
  documentID?:string;
  attached?:boolean;
}

export function researchFilename(title:string) {
  const clean=title.replace(/[\\/:*?"<>|\u0000-\u001f]/g,"-").trim().replace(/[. ]+$/,"");
  const chars=Array.from(clean).slice(0,45).join("").replace(/[. ]+$/,"");
  const stem=chars || "Research";
  return (/^(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)/i.test(stem) ? "_"+stem : stem)+".pdf";
}

let creatingFolder:Promise<CategoryFolder>|null=null;
function webDownloads() {
  if (!creatingFolder) {
    creatingFolder=api.listFolders().then(folders=>folders.find(f=>!f.parentID && f.name==="WebDownloads") ?? api.createFolder("WebDownloads",null))
      .finally(()=>{creatingFolder=null;});
  }
  return creatingFolder;
}

// Retain the exported original alongside other research media just as the Swift library does.
// Each successful step can be resumed if a folder, import, study update, or refresh failed.
export async function saveResearchToLibrary(job:ResearchLibrarySave,capture:(path:string)=>Promise<void>) {
  const {dbPath,refreshLibrary}=useAexusStore.getState();
  if (!job.path) {
    if (!dbPath || dbPath===":memory:") throw new Error("The active library has no media directory");
    job.path=await join(await dirname(dbPath),"Media","research",crypto.randomUUID(),researchFilename(job.title));
  }
  if (!job.captured) {await capture(job.path);job.captured=true;}
  if (!job.documentID) {
    const folder=await webDownloads();
    const existing=(await api.listDocuments()).find(d=>d.originalFilePath===job.path && d.folderID===folder.id);
    const doc=existing ?? await api.importDocument(job.path,folder.id);
    job.documentID=doc.id;
  }
  if (job.studyID && !job.attached) {
    const id=job.documentID;
    await updateStudy(job.studyID,study=>({documentIDs:study.documentIDs.includes(id) ? study.documentIDs : [...study.documentIDs,id]}));
    job.attached=true;
  }
  await refreshLibrary();
  return job.documentID;
}
