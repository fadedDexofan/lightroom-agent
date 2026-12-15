import { POINT_COLOR } from "../lightroom-tables.js";
import type { ArgumentRule } from "./contract.js";

const SWATCH_RANGE_EDGE = { minimum: 0, maximum: 1 } as const;

const SOURCE_RANGES = { SrcHue: [0, 6], SrcSat: [0, 1], SrcLum: [0, 1] } as const;

export const POINT_COLOR_SOURCE_TEXT = `SrcHue (${SOURCE_RANGES.SrcHue.join("..")}), SrcSat (${SOURCE_RANGES.SrcSat.join("..")}) and SrcLum (${SOURCE_RANGES.SrcLum.join("..")})`;

const swatchNumber = (label: string, minimum: number, maximum: number, fallback?: number) => ({
  type: "number",
  minimum,
  maximum,
  description: `${label}, ${minimum} to ${maximum}${fallback === undefined ? "" : ` (default ${fallback})`}`,
});

const SWATCH_RANGE_EDGE_DESCRIPTIONS: Record<(typeof POINT_COLOR.range_edges)[number], string> = {
  LowerNone: "Outer left limit",
  LowerFull: "Inner left limit",
  UpperFull: "Inner right limit",
  UpperNone: "Outer right limit",
};

const SWATCH_RANGE_DESCRIPTIONS: Record<(typeof POINT_COLOR.ranges)[number], string> = {
  HueRange: "Hue range limits",
  SatRange: "Saturation range limits",
  LumRange: "Luminance range limits",
};

const swatchRange = (description: string) => ({
  type: "object",
  additionalProperties: false,
  properties: Object.fromEntries(
    POINT_COLOR.range_edges.map((edge) => [
      edge,
      { type: "number", ...SWATCH_RANGE_EDGE, description: SWATCH_RANGE_EDGE_DESCRIPTIONS[edge] },
    ]),
  ),
  required: [...POINT_COLOR.range_edges],
  description: `${description}, each ${SWATCH_RANGE_EDGE.minimum} to ${SWATCH_RANGE_EDGE.maximum}`,
});

export const swatchRangesOrderedRule = (consequence: string): ArgumentRule => ({
  text: `each swatch range orders ${POINT_COLOR.range_edges.join(" <= ")} (${consequence})`,
  holds: (args) => {
    const swatch = (args.swatch ?? {}) as Record<string, Record<string, number> | undefined>;
    return POINT_COLOR.ranges.every((name) => {
      const range = swatch[name];
      return (
        range === undefined ||
        POINT_COLOR.range_edges.every(
          (edge, position) => position === 0 || range[POINT_COLOR.range_edges[position - 1]] <= range[edge],
        )
      );
    });
  },
});

const pointColorSwatchProperties = {
  SrcHue: swatchNumber("Source color hue", ...SOURCE_RANGES.SrcHue),
  SrcSat: swatchNumber("Source color saturation", ...SOURCE_RANGES.SrcSat),
  SrcLum: swatchNumber("Source color luminance", ...SOURCE_RANGES.SrcLum),
  HueShift: swatchNumber("Hue shift", -1, 1, POINT_COLOR.added.HueShift),
  SatScale: swatchNumber("Saturation shift", -1, 1, POINT_COLOR.added.SatScale),
  LumScale: swatchNumber("Luminance shift", -1, 1, POINT_COLOR.added.LumScale),
  RangeAmount: swatchNumber("Range amount", 0, 1, POINT_COLOR.added.RangeAmount),
  Variance: swatchNumber("Variance", -1, 1, POINT_COLOR.added.Variance),
  ...Object.fromEntries(POINT_COLOR.ranges.map((name) => [name, swatchRange(SWATCH_RANGE_DESCRIPTIONS[name])])),
};

export const POINT_COLOR_SWATCH_FIELDS = Object.keys(pointColorSwatchProperties)
  .join(", ")
  .replace(/, (\w+)$/, " and $1");

const pointColorSwatchSchema = {
  type: "object",
  additionalProperties: false,
  minProperties: 1,
  properties: pointColorSwatchProperties,
  description: "Swatch fields; add needs SrcHue, SrcSat and SrcLum, update takes any subset",
};

export const pointColorEditRules: ArgumentRule[] = [
  {
    text: "add needs a swatch with SrcHue, SrcSat and SrcLum and no index",
    holds: (args) => {
      const swatch = args.swatch as Record<string, unknown> | undefined;
      return (
        args.action !== "add" ||
        (args.index === undefined && ["SrcHue", "SrcSat", "SrcLum"].every((field) => swatch?.[field] !== undefined))
      );
    },
  },
  {
    text: "update needs index and swatch",
    holds: (args) => args.action !== "update" || (args.index !== undefined && args.swatch !== undefined),
  },
  {
    text: "delete needs index and no swatch",
    holds: (args) => args.action !== "delete" || (args.index !== undefined && args.swatch === undefined),
  },
  {
    text: "clear takes no index or swatch",
    holds: (args) => args.action !== "clear" || (args.index === undefined && args.swatch === undefined),
  },
];

export const pointColorEditProperties = (holder: string) => ({
  action: {
    type: "string",
    enum: ["add", "update", "delete", "clear"],
    description: `What to do with ${holder} Point Color swatches`,
  },
  index: {
    type: "integer",
    minimum: 1,
    maximum: POINT_COLOR.max_swatches,
    description: "Swatch number, from 1; required for update and delete",
  },
  swatch: pointColorSwatchSchema,
});
