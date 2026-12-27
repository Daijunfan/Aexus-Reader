// Only rebuild these slices on a preference write. Transient playback, menu and
// workspace notifications return the previous object without allocating arrays.
function selectSettings<const K extends string>(...keys: K[]) {
  let source: Record<string,string> | undefined;
  let selected: Record<K,string> | undefined;
  return (state: {settings: Record<string,string>}): Record<K,string> => {
    const next=state.settings;
    if (source===next && selected) return selected;
    source=next;
    if (selected && keys.every(key=>selected![key]===next[key])) return selected;
    const result={} as Record<K,string>;
    for (const key of keys) result[key]=next[key];
    return selected=result;
  };
}

export const selectPaneSettings=selectSettings(
  "excerpt.bind-ink-to-card","excerpt.continuous","excerpt.recall-mask",
  "reader.brightness","reader.pen-width","reader.highlighter-width","reader.preserve-image-colors",
  "reader.display-mode","reader.display_mode","reader.shows-progress","reader.shows_progress",
  "reader.two-page-continuous","reader.two_page_continuous",
  "reader.extended-note-mode","reader.extended_note_mode",
  "reader.extended-note-margin-width","reader.extended_note_margin_width",
  "reader.epub-font","reader.epub_font","reader.epub-font-size","reader.epub_font_size",
  "reader.epub-line-spacing","reader.epub_line_spacing","reader.epub-margin","reader.epub_margin",
  "reader.epub-paragraph-spacing","reader.epub_paragraph_spacing","reader.epub-justified","reader.epub_justified",
  "reader.markdown-latin-font","reader.markdown_latin_font","reader.markdown-cjk-font","reader.markdown_cjk_font",
  "reader.markdown-code-font","reader.markdown_code_font",
  "reader.markdown-font-fallback","reader.markdown_font_fallback","reader.markdown-width","reader.markdown_width",
);

export const selectPenSettings=selectSettings(
  "reader.pen-dock","reader.pen-width","reader.highlighter-width","reader.stroke-opacity",
  "excerpt.fill-style","excerpt.continuous","excerpt.auto-horizontal-expand",
  "excerpt.bind-ink-to-card","excerpt.recall-mask",
);
