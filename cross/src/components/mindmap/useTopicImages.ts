import { useEffect, useMemo, useState } from "react";
import type { Sheet, Topic } from "../../types/aexus";
import { cachedTopicImage, resolveTopicImageSources, topicImageSources } from "./GraphSurfaceImages";

type Sources = ReadonlyMap<string, string>;
type Images = Map<string, HTMLImageElement>;

interface ImageSnapshot {
  sheetId: string;
  sources: Sources;
  images: Images;
}

interface ImageProjection {
  images: Images;
  pending: Sources;
}

const noPendingImages: Sources = new Map();

function sameSources(a: Sources, b: Sources): boolean {
  if (a === b) return true;
  if (a.size !== b.size) return false;
  for (const [id, src] of a) if (b.get(id) !== src) return false;
  return true;
}

function matches(snapshot: ImageSnapshot | null, sheetId: string, sources: Sources): boolean {
  return snapshot?.sheetId === sheetId && sameSources(snapshot.sources, sources);
}

function projectImages(sheetId: string, sources: Sources, snapshot: ImageSnapshot | null): ImageProjection {
  if (snapshot && matches(snapshot, sheetId, sources)) return { images: snapshot.images, pending: noPendingImages };
  const images: Images = new Map();
  const pending = new Map<string, string>();
  for (const [id, src] of sources) {
    // Never reuse pixels merely because a topic ID survived an edit or sheet switch.
    if (snapshot?.sheetId === sheetId && snapshot.sources.get(id) === src) {
      const image = snapshot.images.get(id);
      if (image) images.set(id, image);
      continue; // A missing image in a completed snapshot is a completed decode failure.
    }
    const cached = cachedTopicImage(src);
    if (cached === undefined) pending.set(id, src);
    else if (cached) images.set(id, cached);
  }
  return { images, pending };
}

/** Keep unchanged media visible without treating an unfinished input as capture-ready. */
export function useTopicImages(
  sheet: Sheet,
  resources: Record<string, string> | undefined,
  topics: ReadonlyMap<string, Topic>,
): { images: Images; mediaReady: boolean } {
  const sources = useMemo(() => topicImageSources(topics, resources), [topics, resources]);
  const [snapshot, setSnapshot] = useState<ImageSnapshot | null>(null);
  const projection = useMemo(() => projectImages(sheet.id, sources, snapshot), [sheet.id, sources, snapshot]);

  useEffect(() => {
    if (matches(snapshot, sheet.id, sources)) return;
    const { images, pending } = projection;
    if (!pending.size) {
      setSnapshot({ sheetId: sheet.id, sources, images });
      return;
    }
    const controller = new AbortController();
    void resolveTopicImageSources(pending, controller.signal).then(decoded => {
      if (controller.signal.aborted) return;
      const ready = new Map(images);
      for (const [id, image] of decoded) ready.set(id, image);
      setSnapshot({ sheetId: sheet.id, sources, images: ready });
    });
    return () => controller.abort();
  }, [sheet.id, sources, snapshot, projection]);

  return { images: projection.images, mediaReady: projection.pending.size === 0 };
}
