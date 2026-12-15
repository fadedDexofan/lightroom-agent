import type { JSONObject } from "@modelcontextprotocol/server";
import {
  CURVE_LEVELS,
  POINT_CURVE_MAX_PAIRS,
  POINT_CURVE_MIN_PAIRS,
  TONE_CURVE_CHANNELS,
} from "../tools/lightroom-tables.js";

type Bounds = readonly [number, number];

type WrittenWith = { key: string; value: string };

type Removes = { value: string | number | boolean; keys: readonly string[]; on: string };

export type DevelopKey = {
  name: string;
  note?: string;
  writtenBy?: string;
  writtenWith?: WrittenWith;
  derives?: readonly string[];
  removes?: readonly Removes[];
} & (
  | { kind: "number"; range: Bounds | "photo"; precision?: number; photo?: true }
  | { kind: "enum"; values: readonly (string | number)[]; labels?: readonly string[]; photo?: true }
  | { kind: "boolean"; photo?: true }
  | { kind: "text" }
  | { kind: "curve"; extended: string }
);

const SLIDER: Bounds = [-100, 100];
const AMOUNT: Bounds = [0, 100];

const slider = (name: string, range: Bounds = SLIDER, precision = 1): DevelopKey => ({
  name,
  kind: "number",
  range,
  precision,
});
const photoSlider = (name: string, range: Bounds, precision = 1): DevelopKey => ({
  name,
  kind: "number",
  range,
  precision,
  photo: true,
});
const HUE: Bounds = [0, 360];
const B_AND_W_DEFRINGE = "While the photo is black and white, Defringe reads back but renders nothing";
const LENS_PROFILE_SCALE =
  "100 is the lens profile's full correction. An enabled lens profile is resolved when get_photo_metadata lens_profile shows a name or filename; Lightroom resolves it only when it renders the photo, and an unresolved profile's scale renders nothing. set_develop_settings, set_develop_settings_batch, copy_develop_settings, apply_develop_preset and render_photo's temporary copy have Lightroom render a photo they turn the profile on for, or set a scale for while it is on and unresolved, and wait for the profile; a scale other than 100 given with the turn-on is written after it (a preset's is written again after it). Their result warns for a photo whose profile then stays unresolved, unless the same write sets LensProfileEnable 0";
const COLORS = ["Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta"];
const COLOR_SLIDERS = ["Vibrance", "Saturation"];
const HSL = ["Saturation", "Hue", "Luminance"].flatMap((part) => COLORS.map((color) => `${part}Adjustment${color}`));
export const TREATMENT_KEYS = {
  color: [...COLOR_SLIDERS, ...HSL],
  black_and_white: COLORS.map((color) => `GrayMixer${color}`),
};
const CUSTOM_WHITE_BALANCE: WrittenWith = { key: "WhiteBalance", value: "Custom" };
const WHITE_BALANCE_INCREMENTS: readonly DevelopKey[] = [
  slider("IncrementalTemperature", [-150, 100]),
  slider("IncrementalTint"),
].map((key) => ({ ...key, photo: true, writtenWith: CUSTOM_WHITE_BALANCE }));
const INCREMENT_NAMES = WHITE_BALANCE_INCREMENTS.map((key) => key.name);
const CURVE_NAME = ["ToneCurveName2012"];
const hdrSlider = (name: string, range: Bounds, effect: string): DevelopKey => ({
  name,
  kind: "number",
  range,
  photo: true,
  note: `Acts only on an HDR-edited photo (HDREditMode 1): ${effect}`,
});
const EXTENDED_CURVES = TONE_CURVE_CHANNELS.map(({ extended }) => extended);
const SDR_SLIDERS = ["Brightness", "Contrast", "Clarity", "Highlights", "Shadows", "Whites", "Blend"];

export const WHITE_BALANCE_KEYS = ["WhiteBalance", "Temperature", "Tint"] as const;

export const PRESET_KEYS: readonly DevelopKey[] = [
  {
    name: "WhiteBalance",
    kind: "enum",
    photo: true,
    values: ["As Shot", "Auto", "Daylight", "Cloudy", "Shade", "Tungsten", "Fluorescent", "Flash", "Custom"],
    derives: INCREMENT_NAMES,
  },
  {
    name: "Temperature",
    kind: "number",
    range: "photo",
    precision: 1,
    photo: true,
    note: "Range depends on the photo: kelvin 1500 to 50000 on a raw (Lightroom 16.0)",
    writtenWith: CUSTOM_WHITE_BALANCE,
    derives: INCREMENT_NAMES,
  },
  {
    name: "Tint",
    kind: "number",
    range: "photo",
    precision: 1,
    photo: true,
    note: "Range depends on the photo",
    writtenWith: CUSTOM_WHITE_BALANCE,
    derives: INCREMENT_NAMES,
  },
  photoSlider("Exposure2012", [-5, 5], 0.01),
  ...[
    "Contrast2012",
    "Highlights2012",
    "Shadows2012",
    "Whites2012",
    "Blacks2012",
    "Texture",
    "Clarity2012",
    "Dehaze",
    ...COLOR_SLIDERS,
  ].map((name) => slider(name)),
  {
    name: "HDREditMode",
    kind: "enum",
    photo: true,
    values: [0, 1],
    labels: ["off", "on"],
    note: `HDR editing of this photo. Turning it off can remove the four extended tone curves (${EXTENDED_CURVES.join(", ")})`,
    removes: [{ value: 0, keys: EXTENDED_CURVES, on: "the switch of HDREditMode to 0" }],
  },
  hdrSlider(
    "HDRMaxValue",
    [1, 8],
    "its HDR headroom limit, on Lightroom's stored scale (default 2.3; the panel shows 0 to 100)",
  ),
  ...SDR_SLIDERS.map((name) => hdrSlider(`SDR${name}`, SLIDER, "adjusts its SDR rendition, not the HDR one")),
  ...HSL.map((name) => slider(name)),
  ...["ParametricShadows", "ParametricDarks", "ParametricLights", "ParametricHighlights"].map((name) => slider(name)),
  slider("ParametricShadowSplit", [10, 70]),
  slider("ParametricMidtoneSplit", [20, 80]),
  slider("ParametricHighlightSplit", [30, 90]),
  ...TONE_CURVE_CHANNELS.map(({ stored, extended }): DevelopKey => ({
    name: stored,
    kind: "curve",
    extended,
    derives: CURVE_NAME,
  })),
  { name: "ToneCurveName2012", kind: "text" },
  slider("CurveRefineSaturation", AMOUNT),
  {
    name: "ConvertToGrayscale",
    kind: "boolean",
    writtenBy: "set_treatment",
    removes: [
      { value: true, keys: TREATMENT_KEYS.color, on: "the switch to black and white" },
      { value: false, keys: TREATMENT_KEYS.black_and_white, on: "the switch to color" },
    ],
  },
  ...TREATMENT_KEYS.black_and_white.map((name) => slider(name)),
  photoSlider("Sharpness", [0, 150]),
  photoSlider("SharpenRadius", [0.5, 3], 0.1),
  ...[
    "SharpenDetail",
    "SharpenEdgeMasking",
    "LuminanceSmoothing",
    "LuminanceNoiseReductionDetail",
    "LuminanceNoiseReductionContrast",
    "ColorNoiseReduction",
    "ColorNoiseReductionDetail",
    "ColorNoiseReductionSmoothness",
  ].map((name) => photoSlider(name, AMOUNT)),
  { name: "LensProfileEnable", kind: "enum", values: [0, 1], labels: ["off", "on"], photo: true },
  ...["LensProfileDistortionScale", "LensProfileVignettingScale"].map((name): DevelopKey => ({
    ...photoSlider(name, [0, 200]),
    note: LENS_PROFILE_SCALE,
  })),
  { name: "AutoLateralCA", kind: "enum", values: [0, 1], labels: ["off", "on"], photo: true },
  { ...photoSlider("DefringePurpleAmount", [0, 20]), note: B_AND_W_DEFRINGE },
  photoSlider("DefringePurpleHueLo", [0, 60]),
  photoSlider("DefringePurpleHueHi", [40, 100]),
  { ...photoSlider("DefringeGreenAmount", [0, 20]), note: B_AND_W_DEFRINGE },
  photoSlider("DefringeGreenHueLo", [0, 50]),
  photoSlider("DefringeGreenHueHi", [50, 100]),
  photoSlider("LensManualDistortionAmount", SLIDER),
  photoSlider("VignetteAmount", SLIDER),
  { ...photoSlider("VignetteMidpoint", AMOUNT), note: "Renders nothing while VignetteAmount is 0" },
  photoSlider("PerspectiveVertical", SLIDER),
  photoSlider("PerspectiveHorizontal", SLIDER),
  photoSlider("PerspectiveRotate", [-10, 10], 0.1),
  photoSlider("PerspectiveScale", [50, 150]),
  photoSlider("PerspectiveAspect", SLIDER),
  photoSlider("PerspectiveX", SLIDER, 0.1),
  photoSlider("PerspectiveY", SLIDER, 0.1),
  {
    name: "PerspectiveUpright",
    kind: "enum",
    photo: true,
    values: [0, 1, 2, 3, 4],
    labels: ["off", "auto", "full", "level", "vertical"],
    note: "Inspect the render after an Upright write: on an image without real structure Lightroom rotated the frame by about 35 degrees",
  },
  photoSlider("ReshapeAmount", AMOUNT),
  slider("PostCropVignetteAmount"),
  slider("PostCropVignetteMidpoint", AMOUNT),
  slider("PostCropVignetteRoundness"),
  slider("PostCropVignetteFeather", AMOUNT),
  {
    ...slider("PostCropVignetteHighlightContrast", AMOUNT),
    note: "Renders nothing while PostCropVignetteAmount is 0 or PostCropVignetteStyle is 3 (Paint Overlay)",
  },
  { name: "PostCropVignetteStyle", kind: "enum", values: [1, 2, 3] },
  ...["GrainAmount", "GrainSize", "GrainFrequency"].map((name) => slider(name, AMOUNT)),
  slider("SplitToningShadowHue", HUE),
  slider("SplitToningShadowSaturation", AMOUNT),
  slider("SplitToningHighlightHue", HUE),
  slider("SplitToningHighlightSaturation", AMOUNT),
  slider("SplitToningBalance"),
  slider("ColorGradeShadowLum"),
  slider("ColorGradeHighlightLum"),
  slider("ColorGradeMidtoneHue", HUE),
  slider("ColorGradeMidtoneSat", AMOUNT),
  slider("ColorGradeMidtoneLum"),
  slider("ColorGradeGlobalHue", HUE),
  slider("ColorGradeGlobalSat", AMOUNT),
  slider("ColorGradeGlobalLum"),
  slider("ColorGradeBlending", AMOUNT),
  slider("Glow", AMOUNT),
  {
    name: "GlowStyle",
    kind: "enum",
    values: [0, 1, 2, 3, 4],
    labels: ["diffusion", "bloom", "halation", "motion", "streak"],
  },
  slider("GlowRange", AMOUNT),
  slider("GlowSpread", AMOUNT),
  slider("GlowWarmth"),
  slider("GlowDirection", [-180, 180]),
  ...["ShadowTint", "RedHue", "RedSaturation", "GreenHue", "GreenSaturation", "BlueHue", "BlueSaturation"].map((name) =>
    slider(name),
  ),
  ...["CropTop", "CropLeft", "CropBottom", "CropRight"].map((name) => photoSlider(name, [0, 1], 0.000001)),
  photoSlider("CropAngle", [-45, 45], 0.0001),
];

export const DEVELOP_KEYS: readonly DevelopKey[] = [...PRESET_KEYS, ...WHITE_BALANCE_INCREMENTS];

export interface LocalKey {
  name: string;
  range: Bounds;
  stored: string;
  scale: number;
  storedDecimals?: number;
  neutral?: number;
}

const local = (name: string, stored: string, range: Bounds = SLIDER, scale = 100): LocalKey => ({
  name,
  range,
  stored,
  scale,
});
const STORED_WHOLE_NUMBER = 0;
const grade = (name: string, stored: string, range: Bounds): LocalKey => ({
  ...local(name, stored, range, 1),
  storedDecimals: STORED_WHOLE_NUMBER,
});
const GRADE_WHEELS = ["Shadow", "Midtone", "Highlight", "Global"];

export const LOCAL_KEYS: readonly LocalKey[] = [
  { name: "local_Exposure", range: [-4, 4], stored: "LocalExposure2012", scale: 4 },
  ...["Contrast", "Highlights", "Shadows", "Whites", "Blacks"].map((name) =>
    local(`local_${name}`, `Local${name}2012`),
  ),
  local("local_Texture", "LocalTexture"),
  local("local_Clarity", "LocalClarity2012"),
  ...["Dehaze", "Temperature", "Tint", "Saturation", "Sharpness"].map((name) => local(`local_${name}`, `Local${name}`)),
  local("local_LuminanceNoise", "LocalLuminanceNoise"),
  local("local_Moire", "LocalMoire"),
  local("local_Defringe", "LocalDefringe"),
  ...GRADE_WHEELS.flatMap((wheel) => [
    grade(`local_colorgrade${wheel}Hue`, `LocalColorGrade${wheel}Hue`, HUE),
    grade(`local_colorgrade${wheel}Sat`, `LocalColorGrade${wheel}Sat`, AMOUNT),
    grade(`local_colorgrade${wheel}Lum`, `LocalColorGrade${wheel}Lum`, SLIDER),
  ]),
  { ...grade("local_colorgradeBlending", "LocalColorGradeBlending", AMOUNT), neutral: 50 },
  grade("local_colorgradeBalance", "LocalColorGradeBalance", SLIDER),
  local("local_glow", "LocalGlow"),
];

export function localAdjustmentsSchema(): JSONObject {
  return {
    type: "object",
    properties: Object.fromEntries(
      LOCAL_KEYS.map((key) => [key.name, { type: "number", minimum: key.range[0], maximum: key.range[1] }]),
    ),
    additionalProperties: false,
    minProperties: 1,
  };
}

const POINT_CURVE_SHAPE = `start at input ${CURVE_LEVELS.minimum}, end at input ${CURVE_LEVELS.maximum} and have strictly increasing inputs`;

export function isPointCurve(points: unknown): boolean {
  if (
    !Array.isArray(points) ||
    points[0] !== CURVE_LEVELS.minimum ||
    points[points.length - 2] !== CURVE_LEVELS.maximum
  )
    return false;
  for (let index = 2; index < points.length; index += 2) {
    if ((points[index] as number) <= (points[index - 2] as number)) return false;
  }
  return true;
}

export const pointCurveRuleText = (subject: string) => `${subject} must ${POINT_CURVE_SHAPE}`;

export const pointCurveSchema = (subject: string): JSONObject => ({
  type: "array",
  items: { type: "integer", ...CURVE_LEVELS },
  minItems: POINT_CURVE_MIN_PAIRS * 2,
  maxItems: POINT_CURVE_MAX_PAIRS * 2,
  anyOf: Array.from({ length: POINT_CURVE_MAX_PAIRS - POINT_CURVE_MIN_PAIRS + 1 }, (_, index) => {
    const length = (POINT_CURVE_MIN_PAIRS + index) * 2;
    return { minItems: length, maxItems: length };
  }),
  description: `Flat input/output pairs for ${subject}, e.g. [0, 0, 64, 48, 192, 210, 255, 255]. Values are integers from ${CURVE_LEVELS.minimum} to ${CURVE_LEVELS.maximum} and the array holds ${POINT_CURVE_MIN_PAIRS} to ${POINT_CURVE_MAX_PAIRS} pairs, so its length is always even. The curve must ${POINT_CURVE_SHAPE}.`,
});

function described(schema: JSONObject, ...parts: (string | false | undefined)[]): JSONObject {
  const text = parts.filter(Boolean).join(". ");
  return text ? { ...schema, description: text } : schema;
}

function valueSchema(key: DevelopKey, writer?: string): JSONObject {
  switch (key.kind) {
    case "number":
      return described(
        key.range === "photo" ? { type: "number" } : { type: "number", minimum: key.range[0], maximum: key.range[1] },
        key.note,
      );
    case "enum":
      return described(
        { enum: [...key.values] },
        key.labels && key.values.map((value, i) => `${value} ${key.labels?.[i]}`).join(", "),
        key.note,
      );
    case "boolean":
      return described(
        { type: "boolean" },
        writer !== undefined && !mayWrite(writer, key) && `Written by ${key.writtenBy}, not here`,
      );
    case "text":
      return { type: "string" };
    case "curve":
      return pointCurveSchema("a Lightroom point curve");
  }
}

export function developSettingsSchema(keys = DEVELOP_KEYS, writer?: string): JSONObject {
  return {
    type: "object",
    properties: Object.fromEntries(keys.map((key) => [key.name, valueSchema(key, writer)])),
    additionalProperties: false,
    minProperties: 1,
  };
}

export interface Rounded {
  key: string;
  requested: number;
  written: number;
}

const PRECISION = new Map(
  DEVELOP_KEYS.flatMap((key) =>
    key.kind === "number" && key.precision !== undefined ? [[key.name, key.precision]] : [],
  ),
);

function atPrecision(value: number, precision: number): number {
  const decimals = Math.max(0, -Math.floor(Math.log10(precision)));
  return Number((Math.round(value / precision) * precision).toFixed(decimals));
}

export function roundToPrecision(settings: Record<string, unknown>): {
  settings: Record<string, unknown>;
  rounded: Rounded[];
} {
  const rounded: Rounded[] = [];
  const written = Object.fromEntries(
    Object.entries(settings).map(([key, value]) => {
      const precision = PRECISION.get(key);
      if (precision === undefined || typeof value !== "number") return [key, value];
      const kept = atPrecision(value, precision);
      if (kept !== value) rounded.push({ key, requested: value, written: kept });
      return [key, kept];
    }),
  );
  return { settings: written, rounded };
}

export interface OutOfRange {
  key: string;
  value: number;
  range: Bounds;
}

const RANGE = new Map(
  DEVELOP_KEYS.flatMap((key) => (key.kind === "number" && key.range !== "photo" ? [[key.name, key.range]] : [])),
);

export function rangeOf(name: string): Bounds {
  const range = RANGE.get(name);
  if (range === undefined) throw new Error(`${name} has no fixed range`);
  return range;
}

export function outOfRange(settings: Readonly<Record<string, unknown>>): OutOfRange[] {
  return Object.entries(settings).flatMap(([key, value]) => {
    const range = RANGE.get(key);
    return range && typeof value === "number" && (value < range[0] || value > range[1]) ? [{ key, value, range }] : [];
  });
}

export interface DevelopRule {
  text: string;
  onPhoto?: string;
  triggers: readonly string[];
  reads: readonly string[];
  holds: (values: Readonly<Record<string, unknown>>) => boolean;
}

const pair = (low: string, high: string, text: string, apart: (difference: number) => boolean): DevelopRule => ({
  text,
  triggers: [low, high],
  reads: [low, high],
  holds: (values) =>
    typeof values[low] !== "number" ||
    typeof values[high] !== "number" ||
    apart((values[high] as number) - (values[low] as number)),
});

const DEFRINGE_HUE_GAP = 10;

const GLOW_DIRECTION_STYLES = { motion: 3, streak: 4 } as const;

export const DEVELOP_RULES: readonly DevelopRule[] = [
  pair("CropLeft", "CropRight", "CropLeft must be less than CropRight", (difference) => difference > 0),
  pair("CropTop", "CropBottom", "CropTop must be less than CropBottom", (difference) => difference > 0),
  ...["Purple", "Green"].map((color) =>
    pair(
      `Defringe${color}HueLo`,
      `Defringe${color}HueHi`,
      `Defringe${color}HueHi must be at least ${DEFRINGE_HUE_GAP} above Defringe${color}HueLo (Lightroom resets the pair otherwise)`,
      (difference) => difference >= DEFRINGE_HUE_GAP,
    ),
  ),
  {
    text: "GlowStyle needs Glow above 0 (Lightroom resets the style otherwise)",
    triggers: ["GlowStyle"],
    reads: ["Glow"],
    holds: (values) => typeof values.Glow === "number" && values.Glow > 0,
  },
  {
    text: "GrayMixer keys need ConvertToGrayscale true (Lightroom keeps them only on a black and white photo)",
    onPhoto: "set_treatment black_and_white first",
    triggers: TREATMENT_KEYS.black_and_white,
    reads: ["ConvertToGrayscale"],
    holds: (values) => values.ConvertToGrayscale === true,
  },
  {
    text: `GlowDirection needs GlowStyle ${GLOW_DIRECTION_STYLES.motion} (motion) or ${GLOW_DIRECTION_STYLES.streak} (streak) (it renders nothing with the other styles)`,
    triggers: ["GlowDirection"],
    reads: ["GlowStyle"],
    holds: (values) => Object.values(GLOW_DIRECTION_STYLES).some((style) => values.GlowStyle === style),
  },
];

export function rulesTouchedBy(settings: Readonly<Record<string, unknown>>): DevelopRule[] {
  return DEVELOP_RULES.filter((rule) => rule.triggers.some((key) => key in settings));
}

export function rulesBrokenBy(
  settings: Readonly<Record<string, unknown>>,
  stored: Readonly<Record<string, unknown>> = {},
): DevelopRule[] {
  const values = { ...stored, ...settings };
  return rulesTouchedBy(settings).filter((rule) => !rule.holds(values));
}

export const ruleOnPhotoText = (rule: DevelopRule) => (rule.onPhoto ? `${rule.text}: ${rule.onPhoto}` : rule.text);

function mayWrite(tool: string, key: DevelopKey): boolean {
  return key.writtenBy === undefined || key.writtenBy === tool;
}

export function transfersStyle(key: DevelopKey): boolean {
  return !("photo" in key && key.photo) && mayWrite("match_photo_style", key);
}

const KEY_BY_NAME = new Map(DEVELOP_KEYS.map((key) => [key.name, key]));

export function keysRefusedFor(tool: string, names: Iterable<string>): DevelopKey[] {
  return [...names].flatMap((name) => {
    const key = KEY_BY_NAME.get(name);
    return key && !mayWrite(tool, key) ? [key] : [];
  });
}

export function keepsWrittenWith(settings: Readonly<Record<string, unknown>>): boolean {
  return Object.keys(settings).every((name) => {
    const label = KEY_BY_NAME.get(name)?.writtenWith;
    return !label || settings[label.key] === undefined || settings[label.key] === label.value;
  });
}

export function labelsKeepTheirValues(settings: Readonly<Record<string, unknown>>): boolean {
  return PRESET_KEYS.every(
    (key) => !key.writtenWith || settings[key.writtenWith.key] !== key.writtenWith.value || key.name in settings,
  );
}

function keyNamesBy(
  keys: readonly DevelopKey[],
  groupOf: (key: DevelopKey) => string | undefined,
): [string, string[]][] {
  const groups = new Map<string, string[]>();
  for (const key of keys) {
    const group = groupOf(key);
    if (group !== undefined) groups.set(group, [...(groups.get(group) ?? []), key.name]);
  }
  return [...groups];
}

const keyNamesByLabel = (keys: readonly DevelopKey[]) =>
  keyNamesBy(keys, (key) => key.writtenWith && `${key.writtenWith.key} "${key.writtenWith.value}"`);

export function writtenWithText(keys: readonly DevelopKey[]): string {
  return keyNamesByLabel(keys)
    .map(([label, names]) => `${new Intl.ListFormat("en-GB").format(names)} are written with ${label}`)
    .join("; ");
}

export function labelsNeedText(): string {
  return keyNamesByLabel(PRESET_KEYS)
    .map(([label, names]) => `${label} needs ${names.join(" and ")}`)
    .join("; ");
}

export function derivedKeysText(): string {
  return keyNamesBy(PRESET_KEYS, (key) => key.derives?.join(" and "))
    .map(([derived, names]) => `${derived} from ${names.join(", ")}`)
    .join("; ");
}

export function writtenElsewhereText(keys: readonly DevelopKey[]): string {
  return keys.map((key) => `${key.name} is written by ${key.writtenBy}`).join("; ");
}
