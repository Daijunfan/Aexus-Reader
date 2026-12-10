/** Normalized sRGB components, including the source's intrinsic alpha. */
export interface RgbaColor {
  readonly r: number;
  readonly g: number;
  readonly b: number;
  readonly a: number;
}

export interface InspectorAutomaticColors {
  readonly fill: RgbaColor;
  readonly border: RgbaColor;
  readonly text: RgbaColor;
}

export type InspectorColorFailure =
  | { code: "topicNotFound" | "ambiguousTopic"; topicId: string; message: string }
  | { code: "invalidPaletteColor"; themeId: string; field: string; message: string }
  | { code: "executionFailed"; message: string };
