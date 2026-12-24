import { Plus } from "lucide-react";
import { useText } from "../../store/i18n";
import { adoptCommittedStudy, useAexusStore } from "../../store/useAexusStore";
import type { AexusDocument, ReaderInkLayerState } from "../../types/aexus";
import { updateStudy } from "../study/StudyControls";

export function useReaderInkLayerControls(docID:string, study:string, activeInkLayers:ReaderInkLayerState,
  change:(edit:(doc:AexusDocument)=>AexusDocument)=>Promise<boolean>, report:(error:unknown)=>void) {
  const t=useText(), db=useAexusStore(s=>s.dbPath);
  const {activeID:activeLayerID,referenceID:referenceLayerID}=activeInkLayers;
  function saveStudyRule(patch:Parameters<typeof updateStudy>[1]) {
    void updateStudy(study,patch).then(saved=>{
      if(!adoptCommittedStudy(saved,db))return useAexusStore.getState().refreshLibrary();
    }).catch(report);
  }
  const updateInkLayers = (mutateLayers: (prev: ReaderInkLayerState | null | undefined) => ReaderInkLayerState) => {
    if (study) {
      saveStudyRule(latest => ({
        inkLayersByDocument: {
          ...(latest.inkLayersByDocument ?? {}),
          [docID]: mutateLayers(latest.inkLayersByDocument?.[docID]),
        },
      }));
      return;
    }
    void change(d => ({ ...d, inkLayers: mutateLayers(d.inkLayers) }));
  };
  const layerControls=<>
    <label>{t("活动图层","Active layer")}<select value={activeLayerID} onChange={e=>{
      const nextActive=e.target.value;
      updateInkLayers(prev=>({customLayers:[],bindsTextboxes:false,...prev,activeID:nextActive,referenceID:prev?.referenceID===nextActive?null:prev?.referenceID??null}));
    }}><option value="default">{t("默认手写层","Default layer")}</option>{(activeInkLayers?.customLayers??[]).map(l=><option key={l.id} value={l.id}>{l.name}</option>)}</select></label>
    <label>{t("参考图层（35%）","Reference layer (35%)")}<select value={referenceLayerID??""} onChange={e=>{
      const nextRef=e.target.value||null;
      updateInkLayers(prev=>({customLayers:[],bindsTextboxes:false,activeID:"default",...prev,referenceID:nextRef===activeLayerID?null:nextRef}));
    }}><option value="">{t("无","None")}</option>{[{id:"default",name:t("默认手写层","Default layer")},...(activeInkLayers?.customLayers??[])].filter(l=>l.id!==activeLayerID).map(l=><option key={l.id} value={l.id}>{l.name}</option>)}</select></label>
    <label className="ar-setting-check"><input type="checkbox" checked={Boolean(activeInkLayers?.bindsTextboxes)} onChange={e=>{
      const bindsTextboxes=e.target.checked;
      updateInkLayers(prev=>({customLayers:[],activeID:"default",...prev,bindsTextboxes}));
    }}/><span>{t("文本框绑定当前图层","Bind textboxes to active layer")}</span></label>
    <form onSubmit={e=>{e.preventDefault();const f=e.currentTarget,name=String(new FormData(f).get("layer")??"").trim();if(!name)return;
      const id=crypto.randomUUID();updateInkLayers(prev=>({bindsTextboxes:false,...prev,activeID:id,referenceID:prev?.referenceID===id?null:prev?.referenceID??null,customLayers:[...(prev?.customLayers??[]),{id,name,visible:true}]}));f.reset();
    }}><input aria-label={t("新图层名称","New layer name")} name="layer" placeholder={t("新图层","New layer")} maxLength={120} required/><button title={t("添加图层","Add layer")}><Plus size={13}/></button></form>
  </>;
  return { layerControls, saveStudyRule };
}
