import type { JSONObject } from "@modelcontextprotocol/server";
import {
  isPointCurve,
  LOCAL_KEYS,
  localAdjustmentsSchema,
  pointCurveRuleText,
  pointCurveSchema,
} from "../../develop/develop-keys.js";
import {
  LANDSCAPE_MASK_CATEGORY_NAMES,
  MASK_CURVE_CHANNEL_NAMES,
  MASK_TYPE_NAMES,
  PEOPLE_MASK_PART_NAMES,
  POINT_COLOR,
  POINT_CURVE_MAX_PAIRS,
  STRAIGHT_CURVE,
  STORED_MASK_DECIMAL_PLACES,
  pointColorAddedDefaults,
} from "../lightroom-tables.js";
import type { ToolContract, ArgumentRule } from "./contract.js";
import {
  POINT_COLOR_SWATCH_FIELDS,
  POINT_COLOR_SOURCE_TEXT,
  pointColorEditProperties,
  pointColorEditRules,
  swatchRangesOrderedRule,
} from "./point-color.js";
import {
  anyGiven,
  atLeastOneOf,
  MAX_BULK_PHOTO_IDS,
  normalizedPoint,
  maskIdSchema,
  photoIdSchema,
  photoIdArray,
  singlePhotoIds,
  AI_MASK_COMPUTE_WAIT_SECONDS,
  AI_COMPUTE_CHANGED_MORE,
  POSITION_WRITE,
  SAVED_SETTINGS_DATA,
} from "./shared.js";

const exclusiveWithMaskId: ArgumentRule = {
  text: "adjustments cannot be used with mask_id",
  holds: (args) => args.mask_id === undefined || args.adjustments === undefined,
};

const nameOnlyForNewMask: ArgumentRule = {
  text: "name applies to a new mask; omit it when mask_id adds to an existing mask",
  holds: (args) => args.name === undefined || args.mask_id === undefined,
};

const MAX_MASK_DELETE_IDS = 100;

const STRAIGHT_CURVE_TEXT = `[${STRAIGHT_CURVE.join(",")}]`;

const MASK_FEATHER = { minimum: 0, maximum: 100 } as const;

const COLOR_RANGE_AMOUNT = { exclusiveMinimum: 0, maximum: 1 } as const;

const MAX_MASK_BATCH_PHOTO_IDS = 200;
const maskBatchPhotoIds = {
  ...photoIdArray("Photo IDs or file paths"),
  maxItems: MAX_MASK_BATCH_PHOTO_IDS,
};

const CREATE_MASK_TYPES = [...MASK_TYPE_NAMES, "people", "landscape"] as const;

const MASK_COMBINE_OPERATIONS = ["add", "subtract", "intersect"] as const;

const OPERATION_WITH_INVERSION_FLIPPED = { subtract: "intersect", intersect: "subtract" } as const;

const combiningNeedsMaskId: readonly ArgumentRule[] = Object.keys(OPERATION_WITH_INVERSION_FLIPPED).map((mode) => ({
  text: `mode "${mode}" needs mask_id: a new mask has nothing to combine with`,
  holds: (args) => args.mode !== mode || args.mask_id !== undefined,
}));

const inversionOnlyWithAdd = (field: string, inverted: unknown, plain: unknown): readonly ArgumentRule[] =>
  Object.entries(OPERATION_WITH_INVERSION_FLIPPED).map(([mode, equivalent]) => ({
    text: `${field} ${JSON.stringify(inverted)} with mode "${mode}" is Lightroom's ${equivalent}: give mode "${equivalent}" with ${field} ${JSON.stringify(plain)}`,
    holds: (args) => args.mode !== mode || args[field] !== inverted,
  }));

export const MASK_ARGUMENT_DEFAULTS = {
  mode: "add",
  radial: { rotation: 0, feather: 50, area: "inside" },
  brush: { radius: 0.14, flow: 1, density: 1, feather: 100, erase: false },
  range: { falloff: 0.1, amount: 0.5, invert: false },
} as const;

const DEFAULTS = MASK_ARGUMENT_DEFAULTS;

const BRUSH_FRACTION = { minimum: 0.01, maximum: 1 } as const;

const LOCAL_EXPOSURE_RANGE = LOCAL_KEYS.find(({ name }) => name === "local_Exposure")!.range;

export const MAX_DABS_PER_STROKE = 2000;
export const DAB_SPACING_IN_RADII = 0.5;
export const DAB_PATH = `dabs fill consecutive points at most ${DAB_SPACING_IN_RADII} of a radius apart, and a stroke that needs more than ${MAX_DABS_PER_STROKE.toLocaleString("en-US")} dabs is refused before anything is written (use a larger radius or a shorter path)`;

const combineModeSchema = (polarity: string) => ({
  type: "string",
  enum: [...MASK_COMBINE_OPERATIONS],
  description: `How the component combines with the mask, as Lightroom's Masks panel labels it (default ${DEFAULTS.mode}): subtract removes its area, intersect keeps only the overlap; both need mask_id. ${polarity} only with add: Lightroom stores it beside subtract as intersect and beside intersect as subtract`,
});

const gradientGeometryProperties = {
  start: normalizedPoint("Linear only: where the effect is full strength"),
  end: normalizedPoint("Linear only: where the effect has faded to nothing"),
  center: normalizedPoint("Radial only: center of the ellipse"),
  width: {
    type: "number",
    exclusiveMinimum: 0,
    maximum: 2,
    description: "Radial only: ellipse width as a fraction of the preview width (not pixels), measured before rotation",
  },
  height: {
    type: "number",
    exclusiveMinimum: 0,
    maximum: 2,
    description:
      "Radial only: ellipse height as a fraction of the preview height (not pixels), measured before rotation",
  },
  rotation: {
    type: "number",
    minimum: -360,
    maximum: 360,
    description: `Radial only: clockwise rotation in degrees around the center, in the photo's pixel space (default ${DEFAULTS.radial.rotation}). Lightroom keeps a turn past 45 degrees as the same ellipse with width and height swapped and the rotation turned back by 90 degrees, so results report that form`,
  },
  feather: {
    type: "number",
    ...MASK_FEATHER,
    description: `Radial only: edge softness, ${MASK_FEATHER.minimum} hard to ${MASK_FEATHER.maximum} soft (default ${DEFAULTS.radial.feather})`,
  },
  area: {
    type: "string",
    enum: ["inside", "outside"],
    description: `Radial only: apply the effect inside or outside the ellipse (default ${DEFAULTS.radial.area})`,
  },
} satisfies JSONObject;

const LINEAR_GRADIENT_FIELDS = ["start", "end"];

const RADIAL_GRADIENT_FIELDS = ["center", "width", "height", "rotation", "feather", "area"];

const gradientFieldsOfItsShape: ArgumentRule = {
  text: 'start and end apply only to shape "linear"; center, width, height, rotation, feather and area only to shape "radial"',
  holds: (args) => !anyGiven(...(args.shape === "linear" ? RADIAL_GRADIENT_FIELDS : LINEAR_GRADIENT_FIELDS))(args),
};

const linearNeedsEnds: ArgumentRule = {
  text: 'shape "linear" needs start and end',
  holds: (args) => args.shape !== "linear" || (args.start !== undefined && args.end !== undefined),
};

const radialNeedsEllipse: ArgumentRule = {
  text: 'shape "radial" needs center, width and height',
  holds: (args) =>
    args.shape !== "radial" || (args.center !== undefined && args.width !== undefined && args.height !== undefined),
};

const RANGE_TYPES = ["luminance", "color", "depth"];

const rangeValuesOfItsType: ArgumentRule = {
  text: "luminance, color and depth each apply only to the type of the same name",
  holds: (args) => !anyGiven(...RANGE_TYPES.filter((type) => type !== args.type))(args),
};

const bandNeedsItsValues: ArgumentRule = {
  text: 'type "luminance" needs luminance and type "depth" needs depth',
  holds: (args) => args.type === "color" || args[args.type as string] !== undefined,
};

const copyOnlyForColor: ArgumentRule = {
  text: 'copy_sample_from applies only to type "color"',
  holds: (args) => args.copy_sample_from === undefined || args.type === "color",
};

const oneColorSample: ArgumentRule = {
  text: 'for type "color" give exactly one of color.sample, color.sample_point or copy_sample_from',
  holds: (args) => {
    if (args.type !== "color") return true;
    const color = args.color as { sample?: unknown; sample_point?: unknown } | undefined;
    return (
      [color?.sample, color?.sample_point, args.copy_sample_from].filter((value) => value !== undefined).length === 1
    );
  },
};

const MIN_RANGE_BAND_WIDTH = 0.01;

const storedUnits = (value: number) => Math.round(value * 10 ** STORED_MASK_DECIMAL_PLACES);

const rangeBandWideEnough = (type: string): ArgumentRule => ({
  text: `${type}.max must be at least ${MIN_RANGE_BAND_WIDTH} above ${type}.min: Lightroom replaces a narrower band with its default`,
  holds: (args) => {
    const band = args.type === type ? (args[type] as { min: number; max: number } | undefined) : undefined;
    return !band || storedUnits(band.max) - storedUnits(band.min) >= storedUnits(MIN_RANGE_BAND_WIDTH);
  },
});

const depthNarrowerThanScene: ArgumentRule = {
  text: "depth min 0 with max 1 covers the whole scene, which Lightroom stores as its default depth range and the tool cannot tell from a photo without a depth map; narrow the range",
  holds: (args) => {
    const band = args.type === "depth" ? (args.depth as { min: number; max: number } | undefined) : undefined;
    return !band || !(band.min === 0 && band.max === 1);
  },
};

const brushStrokeProperties = {
  strokes: {
    type: "array",
    minItems: 1,
    maxItems: 50,
    description:
      "Strokes to paint, in order. Each stroke is a path of points; Lightroom fills dabs along the path. A stroke adds paint unless it sets erase, which removes the paint earlier strokes of the same brush left under it",
    items: {
      type: "object",
      additionalProperties: false,
      properties: {
        points: {
          type: "array",
          minItems: 1,
          maxItems: 1000,
          items: normalizedPoint("A point on the stroke path"),
          description: "Path of the stroke, at least one point; a single point is one dab",
        },
        radius: {
          type: "number",
          exclusiveMinimum: 0,
          maximum: 1,
          description: `Brush size as a fraction of the longer edge of the preview (default ${DEFAULTS.brush.radius}, Lightroom's default brush; 0.04 is clearly narrower). It is the radius of the brush at feather ${MASK_FEATHER.maximum}: a lower feather keeps the brush size and the tool stores the smaller radius Lightroom stores for it`,
        },
        feather: {
          type: "number",
          ...MASK_FEATHER,
          description: `Edge softness like Lightroom's Feather slider: ${MASK_FEATHER.minimum} is a hard edge, ${MASK_FEATHER.maximum} the soft brush (default ${DEFAULTS.brush.feather}). Intermediate values interpolate between brushes authored in Lightroom (accurate within a fraction of a percent)`,
        },
        density: {
          type: "number",
          ...BRUSH_FRACTION,
          description: `Density, ${BRUSH_FRACTION.minimum} to ${BRUSH_FRACTION.maximum} (default ${DEFAULTS.brush.density}): the most opacity the stroke can reach however often it is stamped`,
        },
        erase: {
          type: "boolean",
          description: `Erase instead of add (default ${DEFAULTS.brush.erase}): the stroke removes the paint that earlier strokes of the same brush left under it. It is stored as a stroke with density 0, so it cannot erase a different brush or mask, and a stroke over unpainted area changes nothing`,
        },
        flow: {
          type: "number",
          ...BRUSH_FRACTION,
          description: `Flow, ${BRUSH_FRACTION.minimum} to ${BRUSH_FRACTION.maximum} (default ${DEFAULTS.brush.flow}); each stroke can carry its own`,
        },
      },
      required: ["points"],
    },
  },
} satisfies JSONObject;

const eraseHasNoDensity: ArgumentRule = {
  text: "density does not apply to an erase stroke: erasing removes the paint it covers",
  holds: (args) =>
    !(args.strokes as { erase?: boolean; density?: number }[]).some(
      (stroke) => stroke.erase === true && stroke.density !== undefined,
    ),
};

const maskCurveProperties = Object.fromEntries(
  MASK_CURVE_CHANNEL_NAMES.map((channel) => [
    channel,
    pointCurveSchema(channel === "main" ? "the RGB (luminance) curve" : `the ${channel} channel curve`),
  ]),
);

const maskCurveRule: ArgumentRule = {
  text: pointCurveRuleText("each curve"),
  holds: (args) => Object.values((args.curves ?? {}) as Record<string, unknown>).every(isPointCurve),
};

export const MASK_TOOLS: readonly ToolContract[] = [
  {
    name: "list_masks",
    toolset: "masks",
    title: "List masks",
    annotations: { readOnlyHint: true, openWorldHint: false },
    develop: "reads",
    run: { plugin: "masks/HandlerMasks.listMasks" },
    description:
      "List a photo's masks from its saved settings, without opening Develop, newest first as Lightroom's Masks panel shows them: id/name/hidden and tools (the mask's components) with id/type/operation/inverted: operation is the panel's badge (add, subtract or intersect) and inverted its Invert check, which is on for every intersect. type is gradient, radialGradient, brush, rangeMask (subtype luminance, color or depth) or aiSelection (subtype subject, sky, background, people or landscape, as create_mask names them; people and landscape add part, the people part or landscape category). A component of an encoding this server does not know is listed with its stored kind as type and no subtype. Range tools include stored luminance/depth min/max/falloffs, or a color range's samples (x/y/l/a/b, one per sample Lightroom stored) and amount; use a sample's rankings with create_range_mask, one sample per range. If a stored range cannot be read, that tool has range null, lists range in unreadable and carries a warning in the reply. UI-created masks appear only after Lightroom saves them to the catalog. An empty list means the photo's saved settings hold no masks. Ids remain valid on that photo while masks stay unchanged.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "get_mask_status",
    toolset: "masks",
    title: "Get mask status",
    annotations: { readOnlyHint: true, openWorldHint: false },
    develop: "reads",
    run: { plugin: "masks/HandlerMasks.getMaskStatus" },
    description: `Check saved masks on up to ${MAX_MASK_BATCH_PHOTO_IDS} photos without committing pending edits, opening Develop or running AI. Returns results in input order, once per photo, with photo_id and masks (newest first, empty if none). Each mask has id and name when available, hidden and tools with id when available, type, subtype and part as in list_masks. Only Mask/Image tools have state. A nonzero ErrorReason means failed with error_reason even if a digest exists. Otherwise a nonempty mask digest means computed and its absence means pending. A failed component is still a successful read. Computed guarantees neither coverage nor freshness. Pending does not imply AI is running. A photo whose mask status alone exceeds ${SAVED_SETTINGS_DATA} is failed and the batch continues. Photos past the time or cumulative ${SAVED_SETTINGS_DATA} data limit are remaining.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: maskBatchPhotoIds,
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "get_mask_write_admission",
    toolset: "masks",
    title: "Get mask write admission",
    annotations: { readOnlyHint: true, openWorldHint: false },
    develop: "reads",
    run: { plugin: "masks/HandlerMaskAdmission.get" },
    description:
      "Whether guarded mask writes are admitted here: running Lightroom version/build, certified build/time/checks, throwaway-catalog flag, refusal reason. photo_ids (one photo) adds its process version, mask count and where the existing masks leave the tested format (reported only: a guarded write leaves those masks as Lightroom stored them), and spots: admitted and reason for create_spot circles, stroke_admitted and stroke_reason for Remove strokes, each based on certification for that photo's process version; file_format, as Lightroom reports it; for a DNG, dng_admission: whole_format (every DNG is served, whatever its kind); and operations { heal, remove, generative_remove }, each { eligible: true } or { eligible: false, reason }, the format check create_spot makes (generative_remove's sign-in, network and credits are not judged). No Develop.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
      },
    },
  },
  {
    name: "create_gradient_mask",
    toolset: "masks",
    preflight: "get_mask_write_admission",
    title: "Create gradient mask",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    develop: "settings",
    run: { plugin: "masks/HandlerGradientMasks.createGradientMask" },
    description: `Place a linear or radial gradient (needs mask-write admission; shared guarded-write and coordinate rules apply). ${POSITION_WRITE} Linear: full strength at start, fading to zero at end. Radial: center, width, height, clockwise rotation, feather ${MASK_FEATHER.minimum} hard to ${MASK_FEATHER.maximum} soft, area inside or outside. Omit mask_id for a new optionally named mask; supply it to add a component with mode add, subtract or intersect (default ${DEFAULTS.mode}). area outside is accepted only with add. New masks start neutral. Returns mask_id, tool_id for update_gradient_mask, shape, mode and the geometry read back.`,
    rules: [
      linearNeedsEnds,
      radialNeedsEllipse,
      gradientFieldsOfItsShape,
      exclusiveWithMaskId,
      ...combiningNeedsMaskId,
      ...inversionOnlyWithAdd("area", "outside", "inside"),
      nameOnlyForNewMask,
    ],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        adjustments: {
          ...localAdjustmentsSchema(),
          description:
            'Local sliders for the new mask by the set_mask_adjustments names (e.g., {"local_Exposure": 0.5}); not allowed with mask_id',
        },
        shape: { type: "string", enum: ["linear", "radial"], description: "Gradient type" },
        ...gradientGeometryProperties,
        mask_id: {
          type: "string",
          minLength: 1,
          description: "Add the gradient to this existing mask instead of creating a new one",
        },
        mode: combineModeSchema("area outside"),
        name: {
          type: "string",
          minLength: 1,
          description: "Name of a new mask; not allowed together with mask_id",
        },
      },
      required: ["photo_ids", "shape"],
    },
  },
  {
    name: "update_gradient_mask",
    toolset: "masks",
    preflight: "get_mask_write_admission",
    title: "Update gradient mask",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    develop: "settings",
    run: { plugin: "masks/HandlerGradientMasks.updateGradientMask" },
    description: `Reshape a gradient by tool_id from list_masks or create_gradient_mask (needs mask-write admission; shared guarded-write and coordinate rules apply). ${POSITION_WRITE} Supply only changed fields: start/end for linear, center/width/height/rotation/feather/area for radial; a field of the shape the stored tool does not have is refused before anything is written. area changes only an add gradient and is refused on a subtract or intersect one, whose stored inversion is its operation (area outside on subtract selects what intersect with area inside selects, and on intersect what subtract with area inside selects); update_gradient_mask keeps the component's operation. Preserves tool id, mask id, operation and adjustments. If the stored geometry cannot be read, nothing is written. The failed item keeps the ids, shape and mode, gives geometry as null and lists it in unreadable. A warning names the tool.`,
    rules: [atLeastOneOf(gradientGeometryProperties)],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        tool_id: { type: "string", minLength: 1, description: "Tool id of the gradient to change" },
        ...gradientGeometryProperties,
      },
      required: ["photo_ids", "tool_id"],
    },
  },
  {
    name: "create_brush_mask",
    toolset: "masks",
    preflight: "get_mask_write_admission",
    title: "Create brush mask",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    develop: "settings",
    run: { plugin: "masks/HandlerBrushMasks.createBrushMask" },
    description: `Paint strokes into a new optionally named brush mask, or supply mask_id to add a brush component (needs mask-write admission; shared guarded-write and coordinate rules apply). ${POSITION_WRITE} Each nonempty stroke has points; ${DAB_PATH}. radius defaults to ${DEFAULTS.brush.radius}; its soft edge fades near 60% (0.05 on a 1000 px photo gives about 60 px width). Lightroom's Size slider depends on Develop zoom; use radius. Per-stroke flow defaults to ${DEFAULTS.brush.flow} and density to ${DEFAULTS.brush.density}, feather to ${DEFAULTS.brush.feather}, erase to ${DEFAULTS.brush.erase}; erase removes only earlier paint of that brush. Empty strokes are rejected. New masks start neutral. Use add_brush_strokes for an existing brush. Read-back checks every dab position and flow. Returns mask_id, tool_id, strokes_added and stroke_count.`,
    rules: [eraseHasNoDensity, exclusiveWithMaskId, nameOnlyForNewMask],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        adjustments: {
          ...localAdjustmentsSchema(),
          description:
            'Local sliders for the new mask by the set_mask_adjustments names (e.g., {"local_Exposure": 0.5}); not allowed with mask_id',
        },
        ...brushStrokeProperties,
        mask_id: {
          type: "string",
          minLength: 1,
          description: "Add the brush to this existing mask instead of creating a new one",
        },
        name: {
          type: "string",
          minLength: 1,
          description: "Name of a new mask; not allowed together with mask_id",
        },
      },
      required: ["photo_ids", "strokes"],
    },
  },
  {
    name: "add_brush_strokes",
    toolset: "masks",
    preflight: "get_mask_write_admission",
    title: "Add brush strokes",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    develop: "settings",
    run: { plugin: "masks/HandlerBrushMasks.addBrushStrokes" },
    description: `Append strokes to a brush by tool_id from list_masks or create_brush_mask (needs mask-write admission; shared guarded-write and coordinate rules apply). ${POSITION_WRITE} Uses create_brush_mask stroke settings; ${DAB_PATH}. Existing strokes, ids and adjustments stay unchanged. Empty strokes are rejected. Append erase strokes to remove paint, or delete the brush with delete_masks tool_ids and repaint. Returns mask_id, tool_id, strokes_added and stroke_count.`,
    rules: [eraseHasNoDensity],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        tool_id: { type: "string", minLength: 1, description: "Tool id of the brush to add strokes to" },
        ...brushStrokeProperties,
      },
      required: ["photo_ids", "tool_id", "strokes"],
    },
  },
  {
    name: "create_range_mask",
    toolset: "masks",
    preflight: "get_mask_write_admission",
    title: "Create range mask",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    duration: "long",
    develop: "drives",
    run: { plugin: "masks/HandlerRangeMasks.createRangeMask" },
    description: `Create a luminance, color or depth range (needs mask-write admission; shared guarded-write and coordinate rules apply). Luminance selects min..max (0 black, 1 white), fading over falloff on each side, clipped at 0 and 1. Depth uses device depth (0 nearest, 1 farthest) and requires a depth photo such as an iPhone Portrait HEIC. Depth opens the photo in Develop for the write and read-back, then restores the view under the shared restoration rules. Falloff may be 0. Color takes exactly one sample. ${POSITION_WRITE} A second sample point is rejected because Lightroom crashes on it. Give color.sample_point {x, y} on the displayed preview for Lightroom to sample from its full-quality negative of the photo; when Lightroom holds none (the photo has not been open in Develop since Lightroom started), the tool opens the photo in Develop until the negative loads, then restores the view before the write. If sampling fails, no mask is written. While Develop shows the crop tool, depth and color.sample_point are refused, a sample point even when Lightroom already holds the negative; color.sample and copy_sample_from are not. Check the selection on a render. Reuse a list_masks sample as color.sample {x, y, l, a, b} only when both displayed pin coordinates are in 0..1. Selection uses Lightroom's photo-specific l, a, b values in 0..1, which cannot be derived from sRGB alone. Use copy_sample_from {mask_id, tool_id, optional source_photo_id} for a single-sample range even if a later crop has put its pin outside the frame. This keeps the values, displayed pin and amount unless color.amount overrides the amount, and returns copied_from. The same values can select different colors on different photos. color.amount is >${COLOR_RANGE_AMOUNT.exclusiveMinimum} to ${COLOR_RANGE_AMOUNT.maximum} (default ${DEFAULTS.range.amount}), narrow to broad. Omit mask_id for a new optionally named mask; supply it to add a component with mode add, subtract or intersect (default ${DEFAULTS.mode}). invert true selects outside the range and is accepted only with add; invert false goes with any mode. New masks start neutral. Returns mask_id, tool_id, type, mode, invert and the range read back in list_masks' form (a color range as color.samples, one entry); invert reads true only for an add component. A malformed numeric list on read-back counts as a mismatch and triggers restoration of the previous masks.`,
    rules: [
      bandNeedsItsValues,
      rangeValuesOfItsType,
      copyOnlyForColor,
      oneColorSample,
      rangeBandWideEnough("luminance"),
      rangeBandWideEnough("depth"),
      depthNarrowerThanScene,
      exclusiveWithMaskId,
      ...combiningNeedsMaskId,
      ...inversionOnlyWithAdd("invert", true, false),
      nameOnlyForNewMask,
    ],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        adjustments: {
          ...localAdjustmentsSchema(),
          description:
            'Local sliders for the new mask by the set_mask_adjustments names (e.g., {"local_Exposure": 0.5}); not allowed with mask_id',
        },
        type: { type: "string", enum: RANGE_TYPES, description: "Kind of range mask" },
        luminance: {
          type: "object",
          additionalProperties: false,
          properties: {
            min: { type: "number", minimum: 0, maximum: 1, description: "Darkest tone selected at full strength" },
            max: { type: "number", minimum: 0, maximum: 1, description: "Brightest tone selected at full strength" },
            falloff: {
              type: "number",
              minimum: 0,
              maximum: 1,
              description: `Width of the fade on each side of min and max (default ${DEFAULTS.range.falloff}); 0 gives hard edges`,
            },
          },
          required: ["min", "max"],
          description: "Luminance only: the tonal range to select",
        },
        depth: {
          type: "object",
          additionalProperties: false,
          properties: {
            min: {
              type: "number",
              minimum: 0,
              maximum: 1,
              description: "Nearest depth selected at full strength (0 is the nearest point of the scene)",
            },
            max: {
              type: "number",
              minimum: 0,
              maximum: 1,
              description: "Farthest depth selected at full strength (1 is the farthest point of the scene)",
            },
            falloff: {
              type: "number",
              minimum: 0,
              maximum: 1,
              description: `Width of the fade on each side of min and max (default ${DEFAULTS.range.falloff}); 0 gives hard edges`,
            },
          },
          required: ["min", "max"],
          description: "Depth only: the depth range to select",
        },
        color: {
          type: "object",
          additionalProperties: false,
          properties: {
            sample_point: normalizedPoint("Where Lightroom should sample the color on the displayed preview"),
            sample: {
              type: "object",
              additionalProperties: false,
              properties: {
                x: {
                  type: "number",
                  minimum: 0,
                  maximum: 1,
                  description: "Horizontal position of the sample, 0 = left edge",
                },
                y: {
                  type: "number",
                  minimum: 0,
                  maximum: 1,
                  description: "Vertical position of the sample, 0 = top edge",
                },
                l: {
                  type: "number",
                  minimum: 0,
                  maximum: 1,
                  description:
                    "Lightness rank among the photo's pixels, 0 darkest, 1 brightest (Lightroom's stored value, not sRGB)",
                },
                a: {
                  type: "number",
                  minimum: 0,
                  maximum: 1,
                  description:
                    "Green-to-red rank among the photo's pixels, 0 greenest, 1 reddest (Lightroom's stored value, not sRGB)",
                },
                b: {
                  type: "number",
                  minimum: 0,
                  maximum: 1,
                  description:
                    "Blue-to-yellow rank among the photo's pixels, 0 bluest, 1 yellowest (Lightroom's stored value, not sRGB)",
                },
              },
              required: ["x", "y", "l", "a", "b"],
              description: "The single sample point: its pin position and Lightroom's stored l, a and b for the color",
            },
            amount: {
              type: "number",
              ...COLOR_RANGE_AMOUNT,
              description: `How far from the sampled color still counts, small narrow to ${COLOR_RANGE_AMOUNT.maximum} broad (default ${DEFAULTS.range.amount})`,
            },
          },
          description:
            "Color only. Give sample_point or sample, or just override the source amount with copy_sample_from",
        },
        copy_sample_from: {
          type: "object",
          additionalProperties: false,
          properties: {
            mask_id: {
              type: "string",
              minLength: 1,
              description: "Mask id from list_masks that holds the color range to copy",
            },
            tool_id: { type: "string", minLength: 1, description: "Tool id of the color range inside that mask" },
            source_photo_id: photoIdSchema("Photo to copy from; defaults to the photo in photo_ids"),
          },
          required: ["mask_id", "tool_id"],
          description: "Color only. Copy the stored sample and pin from an existing single-sample color range",
        },
        invert: {
          type: "boolean",
          description: `Select everything outside the range (default ${DEFAULTS.range.invert})`,
        },
        mask_id: {
          type: "string",
          minLength: 1,
          description: "Add the range to this existing mask instead of creating a new one",
        },
        mode: combineModeSchema("invert true"),
        name: {
          type: "string",
          minLength: 1,
          description: "Name of a new mask; not allowed together with mask_id",
        },
      },
      required: ["photo_ids", "type"],
    },
  },
  {
    name: "delete_masks",
    toolset: "masks",
    title: "Delete masks",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    develop: "settings",
    run: { plugin: "masks/HandlerMaskDelete.deleteMasks" },
    description:
      "Delete mask_ids, tool_ids (a mask's top-level components) or all=true on one photo by removing them from the photo's saved settings, without opening Develop or selecting anything. Ids come from list_masks; unknown ids fail unchanged, and removing a mask's last component removes the mask. Every other mask, and every other field and component of a mask that loses a component, must read back exactly, or the photo is put back and the call fails; one history step. Returns deleted mask/tool ids and the remaining mask count. To delete tool-less masks over many photos use delete_empty_masks.",
    rules: [
      {
        text: "give exactly one of mask_ids, tool_ids or all",
        holds: (args) => ["mask_ids", "tool_ids", "all"].filter((key) => args[key] !== undefined).length === 1,
      },
    ],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        mask_ids: {
          type: "array",
          items: { type: "string", minLength: 1 },
          minItems: 1,
          maxItems: MAX_MASK_DELETE_IDS,
          description: "Mask ids from list_masks",
        },
        tool_ids: {
          type: "array",
          items: { type: "string", minLength: 1 },
          minItems: 1,
          maxItems: MAX_MASK_DELETE_IDS,
          description: "Component ids from list_masks",
        },
        all: {
          type: "boolean",
          enum: [true],
          description: "Delete every mask",
        },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "delete_empty_masks",
    toolset: "masks",
    title: "Delete empty masks",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    develop: "settings",
    run: { plugin: "masks/HandlerMaskDelete.deleteEmptyMasks" },
    description: `Delete masks that have no tools on up to ${MAX_BULK_PHOTO_IDS} photos, without opening Develop; module and selection stay. Masks with a component are kept whether adjusted or not (observed on 16.0); what else Lightroom counts as empty was not observed. Returns photos_checked and changed[{photo_id, masks_removed}]; unknown IDs are not_found.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Photo IDs or file paths"),
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "set_mask_adjustments",
    toolset: "masks",
    title: "Set mask adjustments",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    develop: "settings",
    run: { plugin: "masks/HandlerMaskAdjustments.setMaskAdjustments" },
    description:
      "Change any subset of local SDK sliders of a mask_id from list_masks in the photo's saved settings, without opening Develop or selecting the mask; others stay unchanged. Each slider's range is in the schema; describe_develop_keys with mask_id shows where Lightroom's live range differs. Bad mask or value fails before writing. Shared mask slider rules apply. Returns the stored values, changed (from/to) and unchanged.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        mask_id: maskIdSchema("Mask id from list_masks"),
        adjustments: {
          ...localAdjustmentsSchema(),
          description:
            'Local slider names and the numbers to set (e.g., {"local_Exposure": 0.5, "local_Shadows": -20})',
        },
      },
      required: ["photo_ids", "mask_id", "adjustments"],
    },
  },
  {
    name: "get_mask",
    toolset: "masks",
    title: "Get mask",
    annotations: { readOnlyHint: true, openWorldHint: false },
    develop: "reads",
    run: { plugin: "masks/HandlerMaskRead.getMask" },
    description: `Read local adjustments, tone curves and Point Color of a mask_id from list_masks in the photo's saved settings, without opening Develop or selecting the mask. kinds defaults to all; only requested kinds are returned. Returns adjustments (every local slider by its SDK name; a slider the mask does not store reads as its neutral value), curves (main/red/green/blue flat input/output arrays; an extended curve before a plain one, ${STRAIGHT_CURVE_TEXT} when the channel is not stored) and swatches (Lightroom order, indexed from 1, with the six decimals Lightroom stores). Stored curve points can be fractional. The unreadable list and a warning identify any curve channel or Point Color swatch that could not be read. For curves.<channel> the channel is null. For an unreadable swatch (swatches[n]) or malformed Point Color lists (swatches), the reply gives swatch_count instead of swatches. The count is null if the color list itself cannot be counted. Unknown ids fail without reading values.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        mask_id: maskIdSchema("Mask id from list_masks"),
        kinds: {
          type: "array",
          items: { type: "string", enum: ["adjustments", "curves", "point_colors"] },
          minItems: 1,
          maxItems: 3,
          uniqueItems: true,
          description: `Kinds to read; omitted reads all. Omitted kinds have no result fields. Point Color swatches report ${POINT_COLOR_SWATCH_FIELDS}; no swatches is an empty list.`,
        },
      },
      required: ["photo_ids", "mask_id"],
    },
  },
  {
    name: "invert_mask",
    toolset: "masks",
    preflight: "get_mask_write_admission",
    title: "Invert mask",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    develop: "settings",
    run: { plugin: "masks/HandlerMaskInvert.invertMask" },
    description:
      "Invert mask_id from list_masks as a whole: what it selected is deselected and the rest selected. Written by id in the photo's saved settings, without opening Develop or selecting the mask, as Lightroom's own Duplicate and Invert stores it: the first tool's Invert check flips, every later active tool swaps add and subtract (an intersect becomes an inverted add) and an inactive tool stays as it is. in_place rewrites the same mask and reads the whole mask list back exactly; on a mismatch the masks are put back and the call fails. copy keeps the source and appends one mask named \"<name> Inverted\" with new ids, the source's sliders, curves, Point Color and amount, and each AI tool's computed result as the source holds it, so nothing is recomputed; a source tool without a sync id gets one it shares with its copy, as Lightroom's duplicate shares it; the copy is read back, its tools' blend, strength, inversion, sync ids and AI results included, with the source exactly as written, and on a mismatch the masks are put back and the call fails; it needs mask-write admission (shared guarded-write rules apply). Only the shapes whose inversion Lightroom was seen to store are written: one gradient, radial gradient, brush, luminance or color range, Subject, Sky, Background, People part or Landscape category, or two of them where the second is an active add, subtract or intersect or an inactive add, each tool with or without its Invert check, so inverting in place twice gives the mask back; any other shape, an empty mask, a blend other than add or subtract and a depth range included, fails with the reason and nothing written. Returns mask_id (the copy's, with source_mask_id, for copy) and mask {id, name, tools with id, operation and inverted}. Unknown mask ids fail unchanged.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        mask_id: {
          type: "string",
          minLength: 1,
          description: "ID of the mask to invert, from list_masks",
        },
        mode: {
          type: "string",
          enum: ["in_place", "copy"],
          description: "in_place inverts the mask itself; copy keeps it and adds its inverted copy",
        },
      },
      required: ["photo_ids", "mask_id", "mode"],
    },
  },
  {
    name: "create_mask",
    toolset: "masks",
    preflight: "get_mask_write_admission",
    title: "Create mask",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    duration: "long",
    develop: "settings",
    run: { plugin: "masks/HandlerMaskCreate.createMask" },
    description: `Create a Subject, Sky or Background mask, or People parts/Landscape categories, by writing the new mask into the photo's saved settings and letting Lightroom compute it, without opening Develop (needs mask-write admission; shared guarded-write rules). Returns mask_id (People/Landscape: masks per part/category). Existing masks are not written. The call answers from the photo's AI state after one Update AI Settings: when Lightroom reports finding nothing (a Subject, Sky or Background with nothing to select, a missing person, part or region) it ends the new mask failed (ErrorReason), the new masks are removed and the call fails naming it, with no alert to dismiss; if anything on the photo is still computing ${AI_MASK_COMPUTE_WAIT_SECONDS} s after the compute, the call is unknown and writes nothing more; an existing AI mask whose result Lightroom's photo-wide recompute changed, or one already failed before the call, is named in a warning. ${AI_COMPUTE_CHANGED_MORE} A computed mask's digest does not prove it covers anything useful; compare previews. One history step for the new mask and one for the compute. An "AI process is running" alert can need OK. See type, parts, categories and adjustments for limits.`,
    rules: [
      { text: "parts requires type people", holds: (args) => args.parts === undefined || args.type === "people" },
      {
        text: "categories requires type landscape",
        holds: (args) => args.categories === undefined || args.type === "landscape",
      },
      { text: "type people requires parts", holds: (args) => args.type !== "people" || args.parts !== undefined },
      {
        text: "type landscape requires categories",
        holds: (args) => args.type !== "landscape" || args.categories !== undefined,
      },
      {
        text: "adjustments is not supported for people or landscape",
        holds: (args) => args.adjustments === undefined || (args.type !== "people" && args.type !== "landscape"),
      },
    ],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        type: {
          type: "string",
          enum: [...CREATE_MASK_TYPES],
          description: "Subject, Sky or Background; people requires parts and landscape requires categories.",
        },
        adjustments: {
          ...localAdjustmentsSchema(),
          description:
            "Subject/Sky/Background only, by the set_mask_adjustments names: written into the new mask, stored as Lightroom stores them (colour grade in whole numbers, other sliders to six decimals) and returned in adjustments; omitted sliders are neutral. People/Landscape reject this field; use set_mask_adjustments afterwards.",
        },
        parts: {
          type: "array",
          items: { type: "string", enum: [...PEOPLE_MASK_PART_NAMES] },
          minItems: 1,
          maxItems: PEOPLE_MASK_PART_NAMES.length,
          uniqueItems: true,
          description:
            "People only: each part becomes its own mask. No single-person option: Lightroom ignores written person ids and masks the first person. A missing person or part removes all new masks.",
        },
        categories: {
          type: "array",
          items: { type: "string", enum: [...LANDSCAPE_MASK_CATEGORY_NAMES] },
          minItems: 1,
          maxItems: LANDSCAPE_MASK_CATEGORY_NAMES.length,
          uniqueItems: true,
          description:
            "Landscape only: each category becomes its own mask, often in about 15 s. A missing region removes all new masks. Unknown/duplicate categories/parts fail before access.",
        },
      },
      required: ["photo_ids", "type"],
    },
  },
  {
    name: "create_mask_batch",
    toolset: "masks",
    preflight: "get_mask_write_admission",
    title: "Create mask batch",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    duration: "long",
    develop: "settings",
    run: { plugin: "masks/HandlerMaskBatch.createMaskBatch" },
    description: `Create the same Subject, Sky or Background mask with the same adjustments on up to ${MAX_MASK_BATCH_PHOTO_IDS} photos by writing it into each photo's saved settings and letting Lightroom compute it for that photo, without opening Develop (needs mask-write admission; shared guarded-write rules apply). Existing masks are not written; an existing AI mask whose result Lightroom's photo-wide recompute changed, or one already failed before the call, is named in a warning. Returns results with photo_id, mask_id, status created and, when adjustments were given, the values Lightroom stored (colour grade in whole numbers, other sliders to six decimals). A photo where Lightroom reports finding nothing (ErrorReason) is failed with its mask removed, and the batch goes on; a photo still computing ${AI_MASK_COMPUTE_WAIT_SECONDS} s after the compute is unknown, and nothing more is written to it. ${AI_COMPUTE_CHANGED_MORE} A computed mask's digest does not prove it covers anything useful; compare previews. Stops starting photos when one more would not fit its time budget; resend remaining. Rejected mask formats fail untouched. Exposure is ${LOCAL_EXPOSURE_RANGE[0]} to ${LOCAL_EXPOSURE_RANGE[1]}.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: maskBatchPhotoIds,
        type: {
          type: "string",
          enum: [...MASK_TYPE_NAMES],
          description: "What Lightroom should select on each photo: subject, sky or background",
        },
        adjustments: {
          ...localAdjustmentsSchema(),
          description:
            "Local sliders for each new mask by the set_mask_adjustments names. Omitted sliders start at their neutral value.",
        },
      },
      required: ["photo_ids", "type"],
    },
  },
  {
    name: "set_mask_curves",
    toolset: "masks",
    title: "Set mask curves",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    develop: "settings",
    run: { plugin: "masks/HandlerMaskCurves.setMaskCurves" },
    rules: [maskCurveRule],
    description: `Set local tone curves of a mask_id from list_masks in the photo's saved settings, without opening Develop or selecting the mask. curves takes any subset of main (RGB), red, green, blue as flat point arrays of at most ${POINT_CURVE_MAX_PAIRS} points; ${STRAIGHT_CURVE_TEXT} is straight and is stored as no curve. Other channels stay unchanged; a written channel replaces any extended (HDR) curve of that channel. Shared mask slider and curve rules apply. Returns the stored curves, changed channels (from/to) and unchanged. The previous points in from can be fractional. For each requested channel whose previous stored curve could not be read, from is null and a warning names the channel.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        mask_id: maskIdSchema("Mask id from list_masks"),
        curves: {
          type: "object",
          additionalProperties: false,
          minProperties: 1,
          properties: maskCurveProperties,
          description: 'Channel names and the point arrays to set (e.g., {"main": [0, 0, 128, 140, 255, 255]})',
        },
      },
      required: ["photo_ids", "mask_id", "curves"],
    },
  },
  {
    name: "edit_mask_point_colors",
    toolset: "masks",
    title: "Edit mask point colors",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    develop: "settings",
    run: { plugin: "masks/HandlerMaskPointColors.editMaskPointColors" },
    description: `Edit local Point Color swatches by mask_id from list_masks in the photo's saved settings, without opening Develop or selecting the mask; shared mask slider rules apply. Up to ${POINT_COLOR.max_swatches} swatches, indexed from 1 as in get_mask swatches. add needs swatch ${POINT_COLOR_SOURCE_TEXT} and appends a swatch; like Lightroom's own add it stores the source rounded to ${POINT_COLOR.write_places} decimals; the fields it omits take Lightroom's defaults (${pointColorAddedDefaults(STORED_MASK_DECIMAL_PLACES)}, Saturation and Luminance ranges centred on the rounded source as Lightroom's own add centres them); an add to a mask already holding ${POINT_COLOR.max_swatches} swatches, or of a source color the mask already holds (after that rounding), is refused. update needs index and changed swatch fields and writes them to that swatch; delete needs index and removes that swatch, the later ones moving up by one; clear removes every swatch, and a mask without swatches is left unchanged. Values are stored with six decimals. Optional shift/scale/range/Variance fields and limits are in the schema. Preserves mask sliders and other/global settings. Returns action, affected index (for add, the new swatch's), changed flag and resulting swatches. Malformed color or variance lists, including a variance list shorter than the color list, prevent every action. An unreadable individual swatch prevents add and update. Delete and clear remain available and return swatch_count with a warning if an unreadable swatch remains.`,
    rules: [...pointColorEditRules, swatchRangesOrderedRule("Lightroom drops every swatch of the mask otherwise")],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        mask_id: maskIdSchema("Mask id from list_masks"),
        ...pointColorEditProperties("the mask's"),
      },
      required: ["photo_ids", "mask_id", "action"],
    },
  },
  {
    name: "combine_mask",
    toolset: "masks",
    preflight: "get_mask_write_admission",
    title: "Combine mask",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    duration: "long",
    develop: "settings",
    run: { plugin: "masks/HandlerMaskCombine.combineMask" },
    description: `Add, subtract or intersect a Subject, Sky or Background component on mask_id from list_masks by appending it to the mask in the photo's saved settings, without opening Develop or selecting the mask (needs mask-write admission; shared guarded-write rules apply). Lightroom then computes it with one Update AI Settings; the call answers from the photo's AI state: the new component computed is done and returns its tool_id; when Lightroom reports finding nothing to combine it ends the component failed (ErrorReason), the mask is put back and the call fails; anything still computing ${AI_MASK_COMPUTE_WAIT_SECONDS} s later is unknown and nothing more is written. ${AI_COMPUTE_CHANGED_MORE} add widens, subtract removes, intersect keeps overlap; list_masks shows the component's operation, and an intersect component inverted true, as the panel does. A computed component's digest does not prove it covers anything useful; compare previews. Unknown mask ids fail unchanged. One history step for the component and one for the compute.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        mask_id: maskIdSchema("ID of the mask to combine into, from list_masks"),
        operation: {
          type: "string",
          enum: [...MASK_COMBINE_OPERATIONS],
          description: "add widens the mask, subtract removes the area from it, intersect keeps only the overlap",
        },
        type: {
          type: "string",
          enum: [...MASK_TYPE_NAMES],
          description: "What Lightroom should select for the component: subject, sky or background",
        },
      },
      required: ["photo_ids", "mask_id", "operation", "type"],
    },
  },
];
