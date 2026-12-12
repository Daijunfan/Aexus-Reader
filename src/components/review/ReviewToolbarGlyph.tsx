import { readerIconLineWidth } from "../common/readerIconMetrics";

type Glyph = "back" | "star" | "queue" | "undo" | "flip" | "stats" | "filter" | "sort" | "pencil" | "speech" | "pause";

// ReviewVisualPrimitives and ReaderIcons draw in a 100-unit square with point strokes.
const paths = {
  back: "M64 20L32 50L64 80",
  star: "M50 12L59.9 38.4 88 39.6 66 57.2 73.5 84.4 50 68.8 26.5 84.4 34 57.2 12 39.6 40.1 38.4Z",
  undo: "M22 42H58A18 18 0 0 1 58 78H34M38 26L20 42L38 58",
  flip: "M41 37H77M64 25L77 37L64 49M59 63H23M36 51L23 63L36 75",
  stats: "M14 84H86M28 84V52M50 84V24M72 84V40",
  filter: "M13 17H87L58 50V74L42 84V50Z",
  sort: "M25.5 18V82M13 67L25.5 82L38 67M49 24H88M49 50H77M49 76H65",
  pencil: "M16 84L24 59L68 15L85 32L41 76ZM57 26L74 43",
  speech: "M16 40H32L54 22V78L32 60H16Z",
};

export function ReviewToolbarGlyph({ kind }: { kind: Glyph }) {
  const size = kind === "back" ? 13 : kind === "speech" ? 15.5 : 16;
  const stroke = readerIconLineWidth(size, kind === "back" ? 1.55 : 1.5) * 100 / size;
  if (kind === "pause") return <svg width={9} height={12} fill="currentColor" aria-hidden="true">
    <rect width={3} height={12} rx={1}/><rect x={6} width={3} height={12} rx={1}/>
  </svg>;
  return <svg viewBox="0 0 100 100" width={size} height={size} fill="none" stroke="currentColor"
    strokeWidth={stroke} strokeLinecap="round" strokeLinejoin="round" aria-hidden="true" focusable="false">
    {kind === "queue" ? [23,50,77].map(y => <g key={y}>
      <rect x={10.75} y={y-7.75} width={15.5} height={15.5} fill="currentColor" stroke="none"/>
      <path d={`M36.5 ${y}H87.5`}/>
    </g>) : <path d={paths[kind]}/>}
    {kind === "flip" && <rect x={9} y={9} width={82} height={82} rx={60/size}/>}
    {kind === "speech" && <path strokeWidth={stroke*.9} d="M67.89 39.29A16 16 0 0 1 67.89 60.71M77.55 30.59A29 29 0 0 1 77.55 69.41"/>}
  </svg>;
}
