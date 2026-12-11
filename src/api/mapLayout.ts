import { invoke } from "@tauri-apps/api/core";
import type { Sheet, SheetLayout, Topic, TopicStyle } from "../types/aexus";

// Layout reads dimensions only (aexus-mind/image_asset.rs). The original sheet
// and archive resources must still reach the canvas, save and export unchanged.
function imageHeader(encoded: string): string {
  if (encoded.length <= 64) return encoded;
  if (encoded.startsWith("iVBORw0KGgo")) return encoded.slice(0, 64);
  if (!encoded.startsWith("/9j/") || encoded.length <= 4096) return encoded;
  // A JPEG may have long EXIF/ICC segments before its frame header. Shorten
  // only if the frame is wholly measurable within the first 4096 characters.
  const prefix = encoded.slice(0, 4096);
  let bytes: string;
  try { bytes = atob(prefix); } catch { return encoded; }
  let offset = 2;
  while (bytes.charCodeAt(offset) === 0xff) {
    while (bytes.charCodeAt(offset) === 0xff) offset++;
    const marker = bytes.charCodeAt(offset++);
    if (!marker || marker === 0xd9 || marker === 0xda) break;
    if (marker === 1 || (marker >= 0xd0 && marker <= 0xd7)) continue;
    const size = bytes.charCodeAt(offset) * 256 + bytes.charCodeAt(offset + 1);
    if (!(size >= 2)) break;
    if (marker >= 0xc0 && marker <= 0xcf && marker !== 0xc4 && marker !== 0xc8 && marker !== 0xcc) {
      if (size >= 8 && offset + 8 <= bytes.length) return prefix;
      break;
    }
    offset += size;
  }
  return encoded;
}

function layoutImage(image: Topic["image"]): Topic["image"] {
  if (typeof image !== "string" || image.length <= 64) return image;
  const header = /^data:image\/(?:png|jpe?g);base64,/i.exec(image)?.[0];
  if (header) return header + imageHeader(image.slice(header.length));
  // Native strings may also be resource paths. Respect Rust's complete
  // base64 validation and leave malformed strings untouched.
  if ((image.startsWith("iVBORw0KGgo") || image.startsWith("/9j/")) && image.length % 4 === 0 &&
      /^[A-Za-z0-9+/]+={0,2}$/.test(image) && !image.endsWith("\n")) {
    const tail = image.slice(-4);
    try { if (btoa(atob(tail)) === tail) return imageHeader(image); } catch { return image; }
  }
  return image;
}

// Only omit serde defaults. Explicit false for optional bold/italic, a null
// image masking an archive reference, and notes used by word_count all matter.
function styleFields(style: TopicStyle) {
  const result: Record<string, unknown> = Object.create(null);
  for (const key of Object.keys(style) as (keyof TopicStyle)[]) {
    const value = style[key];
    if (value == null || (key === "shape" && value === "rounded") ||
        (key === "lineWidth" && value === 2) || (key === "lineStyle" && value === "curve") ||
        ((key === "tapered" || key === "handDrawn") && value === false)) continue;
    result[key] = value;
  }
  return result;
}

type LayoutTopic = Topic & { attachmentName?: string; attachmentResource?: string };

function layoutTopic(topic: LayoutTopic): Record<string, unknown> {
  const out: Record<string, unknown> = { id: topic.id, title: topic.title };
  if (topic.children?.length) out.children = topic.children.map(layoutTopic);
  if (topic.style) out.style = styleFields(topic.style);
  if (topic.collapsed) out.collapsed = true;
  if (topic.notes) out.notes = topic.notes;
  if (topic.labels?.length) out.labels = topic.labels;
  if (topic.markers?.length) out.markers = topic.markers;
  if (topic.image !== undefined) out.image = layoutImage(topic.image);
  if (topic.imagePlacement !== undefined) out.imagePlacement = topic.imagePlacement;
  if (topic.attachmentName) out.attachmentName = topic.attachmentName;
  if (topic.attachmentResource) out.attachmentResource = topic.attachmentResource;
  if (topic.skeleton) out.skeleton = topic.skeleton;
  if (topic.position) out.position = topic.position;
  if (topic.link != null) out.link = topic.link;
  if (topic.equation != null) out.equation = topic.equation;
  // Dates and assignees also affect task height and callout clearance.
  if (topic.task) out.task = topic.task;
  if (topic.sticker) out.sticker = topic.sticker;
  if (topic.callout != null) out.callout = topic.callout;
  if (topic.calloutOffset) out.calloutOffset = topic.calloutOffset;
  if (topic.calloutStyle) out.calloutStyle = styleFields(topic.calloutStyle);

  // Keep source aliases and their precedence for Topic::has_source. Other
  // extras can contain entire rich cards or embedded files unrelated to layout.
  const extras = topic.extras;
  if (extras && Object.keys(extras).length) {
    const { image, aexus, aexusExcerptID, excerptID, aexusDocumentID, documentID,
      aexusMergedExcerptIDs, mergedExcerptIDs, aexusSources } = extras;
    out.extras = { image, aexus, aexusExcerptID, excerptID, aexusDocumentID, documentID,
      "aexus.margin.excerptIDs": extras["aexus.margin.excerptIDs"], aexusMergedExcerptIDs, mergedExcerptIDs, aexusSources };
  }
  return out;
}

export async function computeMindmapLayout(
  sheet: Sheet, isDarkHost: boolean, resources?: Record<string, string>, hostPaper?: string, hostInk?: string,
): Promise<SheetLayout> {
  const { id, root, floating, skeleton, theme, options, relationships, boundaries, summaries,
    numberingStyle, globalFont, allowOverlap, showLegend, taperedDefault } = sheet;
  const projected = { id, root: layoutTopic(root), floating: floating?.map(layoutTopic), skeleton, theme, options,
    relationships, boundaries, summaries, numberingStyle, globalFont, allowOverlap, showLegend, taperedDefault };
  const headers = resources && Object.fromEntries(Object.entries(resources).map(([name, data]) => [name, imageHeader(data)]));
  return invoke<SheetLayout>("compute_mindmap_layout", {
    sheet: projected, isDarkHost, resources: headers, hostPaper, hostInk,
  });
}
