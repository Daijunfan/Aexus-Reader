import { useEffect, useRef } from "react";
import { isTauri } from "@tauri-apps/api/core";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { useAexusStore } from "./useAexusStore";
import { textFor } from "./i18n";
import { themeColorScheme } from "../types/themePresets";

/** Keep the system caption/menu appearance in the same family as the reader. */
export function useNativeWindowTheme() {
  const ready=useAexusStore(state=>state.ready);
  const theme=useAexusStore(state=>state.theme);
  const pending=useRef(Promise.resolve());
  const scheme=themeColorScheme(theme);
  useEffect(()=>{
    if(!ready||!isTauri())return;
    let current=true;
    // OS changes cannot be canceled once dispatched. Serializing them ensures
    // an earlier dark request cannot arrive after a later light selection.
    pending.current=pending.current.catch(()=>{}).then(async()=>{
      if(current)await getCurrentWindow().setTheme(scheme);
    }).catch(error=>{
      if(!current)return;
      const state=useAexusStore.getState(),t=textFor(state.settings.language??state.settings["ui.language"]);
      state.showToast(t("窗口主题未能更新","Could not update the window theme")+" · "+String(error));
    });
    return()=>{current=false;};
  },[ready,scheme]);
}
