import { POINT_COLOR } from "../lightroom-tables.js";
import type { ArgumentRule } from "./contract.js";

const swatchNumber = (description: string, minimum: number, maximum: number) => ({
  type: "number",
  minimum,
  maximum,
  description,
});

const SWATCH_RANGE_EDGE_DESCRIPTIONS: Record<(typeof POINT_COLOR.range_edges)[number], string> = {
  LowerNone: "Outer left limit",
  LowerFull: "Inner left limit",
  UpperFull: "Inner right limit",
  UpperNone: "Outer right limit",
};

const SWATCH_RANGE_DESCRIPTIONS: Record<(typeof POINT_COLOR.ranges)[number], string> = {
  HueRange: "Hue range limits, each 0 to 1",
  SatRange: "Saturation range limits, each 0 to 1",
  LumRange: "Luminance range limits, each 0 to 1",
};

const swatchRange = (description: string) => ({
  type: "object",
  additionalProperties: false,
  properties: Object.fromEntries(
    POINT_COLOR.range_edges.map((edge) => [edge, swatchNumber(SWATCH_RANGE_EDGE_DESCRIPTIONS[edge], 0, 1)]),
  ),
  required: [...POINT_COLOR.range_edges],
  description,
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
  SrcHue: swatchNumber("Source color hue, 0 to 6", 0, 6),
  SrcSat: swatchNumber("Source color saturation, 0 to 1", 0, 1),
  SrcLum: swatchNumber("Source color luminance, 0 to 1", 0, 1),
  HueShift: swatchNumber("Hue shift, -1 to 1 (default 0)", -1, 1),
  SatScale: swatchNumber("Saturation shift, -1 to 1 (default 0)", -1, 1),
  LumScale: swatchNumber("Luminance shift, -1 to 1 (default 0)", -1, 1),
  RangeAmount: swatchNumber("Range amount, 0 to 1 (default 0.5)", 0, 1),
  Variance: swatchNumber("Variance, -1 to 1 (default 0)", -1, 1),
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
