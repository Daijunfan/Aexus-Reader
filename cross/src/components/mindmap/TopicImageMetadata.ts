import type { Topic } from "../../types/aexus";

export interface TopicImageSize { width: number; height: number }
type Fields = Record<string, unknown>;
const record = (value: unknown): Fields | null =>
  value !== null && typeof value === "object" && !Array.isArray(value) ? value as Fields : null;

/** Native image replacement resets display sizing while retaining unrelated imported metadata. */
export function imageReplacementExtras(topic: Topic, size: TopicImageSize | null): Fields {
  const extras = { ...topic.extras }, image = record(extras.image), existingApp = record(extras.aexus);
  if (image && (Object.hasOwn(image, "width") || Object.hasOwn(image, "height"))) {
    const next = { ...image }; delete next.width; delete next.height;
    if (Object.keys(next).length) extras.image = next; else delete extras.image;
  }
  // Opaque imported values are not an empty object. Preserve them instead of replacing unrelated data.
  if (extras.aexus == null || existingApp) {
    const app = { ...existingApp };
    if (size && Number.isFinite(size.width) && Number.isFinite(size.height) && size.width > 0 && size.height > 0) {
      app.imageIntrinsicSize = { width: size.width, height: size.height };
    } else delete app.imageIntrinsicSize;
    if (Object.keys(app).length) extras.aexus = app; else delete extras.aexus;
  }
  return extras;
}
