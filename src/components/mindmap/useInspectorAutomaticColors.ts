import { useEffect, useMemo, useState } from "react";
import { InspectorColorError } from "../../api/inspectorColors";
import { api } from "../../api/tauri";
import type { Sheet } from "../../types/aexus";
import type { InspectorAutomaticColors } from "../../types/inspectorColors";

type ColorResult =
  | { colors: InspectorAutomaticColors; error: null }
  | { colors: null; error: InspectorColorError };

// Each workbook edit replaces the sheet. Bound retained colors per immutable
// sheet and share pending calls across inspector remounts and selection changes.
const colorCache = new WeakMap<Sheet,Map<string,Promise<InspectorAutomaticColors>>>();
function automaticColors(sheet:Sheet, topicId:string, dark:boolean) {
  const requests = colorCache.get(sheet) ?? new Map<string,Promise<InspectorAutomaticColors>>();
  colorCache.set(sheet,requests);
  const key = (dark ? "dark:" : "light:") + topicId;
  const previous = requests.get(key);
  if (previous) return previous;
  const pending = api.inspectorAutomaticColors(sheet,topicId,dark);
  requests.set(key,pending);
  if (requests.size > 32) requests.delete(requests.keys().next().value!);
  void pending.catch(() => { if (requests.get(key) === pending) requests.delete(key); });
  return pending;
}

/** Mounted only for the topic inspector. The sheet must include filtered and collapsed siblings. */
export function useInspectorAutomaticColors(sheet: Sheet, topicId: string, darkAdaptationRequested: boolean) {
  const [attempt, setAttempt] = useState(0);
  const owner = useMemo(() => ({sheet, topicId, darkAdaptationRequested, attempt}),
    [sheet, topicId, darkAdaptationRequested, attempt]);
  const [reply, setReply] = useState<({ owner: typeof owner } & ColorResult) | null>(null);

  useEffect(() => {
    let current = true;
    automaticColors(owner.sheet, owner.topicId, owner.darkAdaptationRequested).then(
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
