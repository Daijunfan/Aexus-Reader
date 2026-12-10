import { save } from "@tauri-apps/plugin-dialog";
import { api } from "./tauri";
import type { StudySet, ThemePreset } from "../types/aexus";
import { isDarkTheme } from "../types/themePresets";

export function exportFilename(title:string,ext:string) {
  let name=Array.from(title.replace(/[\\/:*?"<>|\u0000-\u001f]/g,"-").trim()).slice(0,100).join("").replace(/[. ]+$/,"")||"Aexus";
  if(/^(con|nul|aux|prn|com[1-9]|lpt[1-9])(?:\.|$)/i.test(name))name="_"+name;
  return name+"."+ext;
}

export async function saveStudyAs(study:Pick<StudySet,"id"|"title">,format:string,theme:ThemePreset) {
  const path=await save({defaultPath:exportFilename(study.title,format),filters:[{name:format.toUpperCase(),extensions:[format]}]});
  if(path) await api.exportStudyFile(study.id,format,path,isDarkTheme(theme));
}
