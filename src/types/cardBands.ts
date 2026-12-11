import { HIGHLIGHT_PALETTE } from "./highlightPalette";

// Compatibility arrays share the palette's stable native indices and pigment records.
export const lightBands = HIGHLIGHT_PALETTE.map(swatch => swatch.headerBandLight);
export const darkBands = HIGHLIGHT_PALETTE.map(swatch => swatch.headerBandDark);
