import { ChevronLeft, ChevronRight } from "lucide-react";
import type { ReaderToolMode } from "../../types/aexus";
import { useText } from "../../store/i18n";
import type { useReadingProgress } from "./readerPaging";

type Props = {
  progress: ReturnType<typeof useReadingProgress>;
  turn: (forward: boolean) => void;
  reference: boolean;
  tool: ReaderToolMode;
};

export function ReaderEdgeTurns({progress, turn, reference, tool}: Props) {
  const t = useText();
  if (tool !== "selectText" && tool !== "hand" && tool !== "extendNote") return null;
  return <>
    <button type="button" className="ar-edge-turn ar-edge-turn-prev" disabled={!progress.canPrev}
      data-control-id={reference ? undefined : "reader.edge.prevPage"} aria-label={t("上一页","Previous page")}
      onMouseDown={e=>e.preventDefault()} onClick={()=>turn(false)}><ChevronLeft size={16}/></button>
    <button type="button" className="ar-edge-turn ar-edge-turn-next" disabled={!progress.canNext}
      data-control-id={reference ? undefined : "reader.edge.nextPage"} aria-label={t("下一页","Next page")}
      onMouseDown={e=>e.preventDefault()} onClick={()=>turn(true)}><ChevronRight size={16}/></button>
  </>;
}
