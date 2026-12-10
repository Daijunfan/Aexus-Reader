/** Wire options shared by standalone Anki and Anki-in-OPKG export.
 * Omitted booleans retain the core service's native defaults.
 */
export interface AnkiStudyExportOptions {
  deckName?: string | null;
  filterDeckName?: string | null;
  rootNodeID?: string | null;
  selectedNodeIDs?: string[] | null;
  includeSchedulingProgress?: boolean;
  includeReviewHistory?: boolean;
  includeMediaImages?: boolean;
  includeSourceCitationFooter?: boolean;
}
