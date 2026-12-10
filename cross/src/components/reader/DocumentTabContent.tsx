import type { AexusDocument } from "../../types/aexus";
import { isDarkTheme } from "../../types/themePresets";
import { useAexusStore } from "../../store/useAexusStore";
import { MiddleEllipsis } from "../common/MiddleEllipsis";
import { DocumentCover } from "../library/ShelfItem";

/** Standalone documentTab uses its own cover geometry, distinct from Study tabs. */
export function DocumentTabContent({ document, active }: { document:AexusDocument; active:boolean }) {
  const theme=useAexusStore(state=>state.theme),dark=isDarkTheme(theme);
  return <><span className="doc-tab-cover" data-dark={dark||undefined} data-muted={theme==="softGray"||undefined} aria-hidden="true">
    {dark?<svg viewBox="0 0 16 22" width="16" height="22" aria-hidden="true" focusable="false">
      <rect width="16" height="22" rx="2" fill="var(--card-elevated)"/>
      <g fill="var(--secondary-text)">
        <rect x="3" y="6.5" width="8" height="1.5" rx=".75" opacity=".68"/>
        <rect x="3" y="10.5" width="10" height="1.25" rx=".75" opacity=".45"/>
        <rect x="3" y="14.25" width="7" height="1.25" rx=".75" opacity=".45"/>
      </g>
    </svg>:<DocumentCover doc={document}/>}
  </span><span className="doc-tab-title"><MiddleEllipsis key={active?"active":"inactive"} text={document.title}/></span></>;
}

export function DocumentTabCloseGlyph() {
  return <svg viewBox="0 0 100 100" width="9" height="9" fill="none" stroke="currentColor"
    strokeWidth={1.25*100/9} strokeLinecap="round" aria-hidden="true" focusable="false">
    <path d="M23 23L77 77 M77 23L23 77"/>
  </svg>;
}
