import { useEffect, useMemo, useState } from "react";
import { InspectorColorError } from "../../api/inspectorColors";
import { api } from "../../api/tauri";
import type { Sheet } from "../../types/aexus";
import type { InspectorAutomaticColors } from "../../types/inspectorColors";

type ColorResult =
  | { colors: InspectorAutomaticColors; error: null }
  | { colors: null; error: InspectorColorError };

/** Mounted only for the topic inspector. The sheet must include filtered and collapsed siblings. */
export function useInspectorAutomaticColors(sheet: Sheet, topicId: string, darkAdaptationRequested: boolean) {
  const [attempt, setAttempt] = useState(0);
  const owner = useMemo(() => ({sheet, topicId, darkAdaptationRequested, attempt}),
    [sheet, topicId, darkAdaptationRequested, attempt]);
  const [reply, setReply] = useState<({ owner: typeof owner } & ColorResult) | null>(null);

  useEffect(() => {
    let current = true;
    api.inspectorAutomaticColors(owner.sheet, owner.topicId, owner.darkAdaptationRequested).then(
      colors => { if (current) setReply({owner, colors, error:null}); },
      (cause: unknown) => {
        if (!current) return;
        const error = cause instanceof InspectorColorError ? cause : new InspectorColorError(cause);
        setReply({owner, colors:null, error});
      },
    );
    return () => { current = false; };
  }, [owner]);

  // Hide the previous reply during render, before the old effect's cleanup can run.
  const result = reply?.owner === owner ? reply : null;
  const fallbackStatus: "pending" | "error" | undefined = !result ? "pending" : result.error ? "error" : undefined;
  return {
    colors: result?.colors ?? null,
    error: result?.error ?? null,
    fallbackStatus,
    retry: () => setAttempt(previous => previous + 1),
  };
}
