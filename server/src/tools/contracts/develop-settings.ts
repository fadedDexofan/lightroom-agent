import type { JSONObject } from "@modelcontextprotocol/server";
import {
  DEVELOP_KEYS,
  DEVELOP_RULES,
  developSettingsSchema,
  keysRefusedFor,
  rangeOf,
  ruleOnPhotoText,
} from "../../develop/develop-keys.js";
import { CROP_ARGUMENT_DEFAULTS, setCrop } from "../../develop/crop.js";
import { describeDevelopKeys } from "../../develop/describe-develop-keys.js";
import { setDevelopSettings, setDevelopSettingsBatch } from "../../develop/develop-write.js";
import { getDevelopSettingsFile } from "../../develop/develop-settings-file.js";
import {
  POINT_COLOR,
  POINT_CURVE_MAX_PAIRS,
  PROCESS_VERSIONS,
  UPRIGHT_MODES,
  WARP_NEUTRALS,
  pointColorAddedDefaults,
} from "../lightroom-tables.js";
import { EXPORT_LOCK_STALE_SECONDS } from "../../export/export-settings.js";
import { WRITTEN_BEFORE_STOP } from "../tool-result.js";
import { POINT_COLOR_SOURCE_TEXT, pointColorEditProperties, pointColorEditRules } from "./point-color.js";
import { type ToolContract, type ToolArgs, type ArgumentRule, serverTool } from "./contract.js";
import {
  WRITTEN_ELSEWHERE,
  settingsOf,
  developValueRules,
  MAX_BULK_PHOTO_IDS,
  MAX_METADATA_PHOTO_IDS,
  normalizedPoint,
  maskIdSchema,
  photoIdSchema,
  photoIdArray,
  singlePhotoIds,
  WHITE_BALANCE_MODE,
  WHITE_BALANCE_LIMITS,
  DEVELOP_READ_BACK,
  BATCH_LATE_FAILURE,
  BATCH_START_LIMIT,
  CATALOG_WRITE_WAIT_SECONDS,
  LENS_PROFILE_RESOLVE_SECONDS,
  BULK_FOLDER_PROPERTIES,
  bulkFolderIsAbsolute,
  BULK_PHOTOS_ONCE,
  BULK_FILES,
  FRAME_CHANGED,
  POSITION_WRITE,
  SAVED_SETTINGS_DATA,
} from "./shared.js";

const batchReserve = (gates: number) => 10 + gates * CATALOG_WRITE_WAIT_SECONDS;

export const POINT_COLORS_SETTLE_SECONDS = 2.5;

export const GUIDED_UPRIGHT_EXPORTS = 2;

const MAX_SETTINGS_BATCH_PHOTOS = 50;

const LENS_BLUR_SCALE = { minimum: 0, maximum: 100 } as const;

const GUIDE_LINES = { min: 2, max: 4 } as const;

const MAX_PROCESS_VERSION_PHOTO_IDS = 100;

const CROP_ANGLE = rangeOf("CropAngle");

const GUIDED_UPRIGHT_REFUSED_WARPS = WARP_NEUTRALS.filter((warp) => warp.guidedUpright === "refused")
  .map((warp) => `${warp.key} other than ${warp.neutral}`)
  .join(", ");

const GUIDED_UPRIGHT_ADMITTED_WARPS = WARP_NEUTRALS.filter((warp) => warp.guidedUpright === "admitted");

export const SETTINGS_BATCH_SECONDS = {
  oneGate: batchReserve(1),
  twoGates: batchReserve(2),
  threeGates: batchReserve(3),
  lensProfile: 2 * LENS_PROFILE_RESOLVE_SECONDS + CATALOG_WRITE_WAIT_SECONDS,
};

const WHITE_BALANCE_WRITE = `Set WhiteBalance to "As Shot" or "Auto" without slider values to let Lightroom derive them. ${WHITE_BALANCE_MODE} As Shot on rendered photos and incremental DNGs requires both increments at zero and no absolute values. On photos that use the absolute pair, switching to As Shot from another label requires a change in Temperature or Tint. If the values already matched the camera, check them before retrying. Auto requires AutoWhiteVersion and a complete pair, even if the values stay the same. Give IncrementalTemperature and IncrementalTint together as slider positions on JPEG, TIFF, PNG and HEIC photos or a DNG that stores this pair alone. Do not mix them with Temperature or Tint. If a JPEG, TIFF, PNG or HEIC already stores Temperature or Tint, reset its white balance first and check that both absolute keys are gone. Giving white balance values sets WhiteBalance to "Custom" in the same write, even for increments 0/0. The tool adds the label if omitted and reads it back like a key you named.`;

const HDR_EDITING =
  "HDR editing is per photo: HDREditMode 1 turns it on, and HDRMaxValue and the SDR sliders (SDRBrightness, SDRContrast, SDRClarity, SDRHighlights, SDRShadows, SDRWhites, SDRBlend) act only on an HDR-edited photo, the SDR sliders on its SDR rendition. These nine keys are sent as given, without rounding, because their storage increments are not established: a value Lightroom stores differently comes back in adjusted. Turning HDR editing off can remove the extended tone curves: a write of HDREditMode 0 also reads them back and lists those Lightroom removed in removed ({photo_id, keys}) with a warning, without changing the outcome. A point curve written to a photo that is HDR-edited after the write (HDREditMode 1 written, or already stored) is written to its extended field too, because Lightroom adds a straight extended curve to such a photo up to a minute after HDR editing turns on, and it would win over the plain one.";

export const developSettingsRules: readonly ArgumentRule[] = [
  {
    text: `settings must leave out the keys another tool writes: ${WRITTEN_ELSEWHERE}`,
    holds: (args) => keysRefusedFor("set_develop_settings", Object.keys(settingsOf(args))).length === 0,
  },
  ...developValueRules(DEVELOP_KEYS),
];

const eachPhotoRule = (rule: ArgumentRule): ArgumentRule => ({
  text: `in each photo, ${rule.text}`,
  holds: (args) => (args.photos as { settings: unknown }[]).every((photo) => rule.holds(photo as ToolArgs)),
  where: (args) => {
    const index = (args.photos as { settings: unknown }[]).findIndex((photo) => !rule.holds(photo as ToolArgs));
    return index < 0 ? undefined : `photo ${index + 1} (photos[${index}])`;
  },
});

const photosOnceRule: ArgumentRule = {
  text: "each photo_id appears once",
  holds: (args) => {
    const ids = (args.photos as { photo_id: unknown }[]).map((photo) => String(photo.photo_id));
    return new Set(ids).size === ids.length;
  },
};

type Rectangle = { left: number; top: number; right: number; bottom: number };

const rectangleOf = (args: ToolArgs) => args.rectangle as Rectangle | undefined;

const cropRules: readonly ArgumentRule[] = [
  {
    text: "give either rectangle or aspect",
    holds: (args) => (args.rectangle === undefined) !== (args.aspect === undefined),
  },
  {
    text: "center and scale apply to aspect, not to rectangle",
    holds: (args) => args.rectangle === undefined || (args.center === undefined && args.scale === undefined),
  },
  {
    text: "rectangle left must be less than right",
    holds: (args) => {
      const r = rectangleOf(args);
      return !r || r.left < r.right;
    },
  },
  {
    text: "rectangle top must be less than bottom",
    holds: (args) => {
      const r = rectangleOf(args);
      return !r || r.top < r.bottom;
    },
  },
];

export const developSettingsProperty = developSettingsSchema(DEVELOP_KEYS, "set_develop_settings");

const DEVELOP_SETTING_NAMES = {
  type: "array",
  description:
    'Exact top-level setting names. Values JSON cannot hold come as {"$lua": type, value}: non-finite numbers, functions, userdata; tables with gaps or mixed keys as {"$lua": "table", entries: [[key, value], ...]}. An empty table is [].',
  items: { type: "string", minLength: 1 },
  minItems: 1,
  maxItems: 200,
  uniqueItems: true,
} satisfies JSONObject;

export const DEVELOP_SETTINGS_TOOLS: readonly ToolContract[] = [
  {
    name: "set_develop_settings",
    toolset: "develop",
    title: "Set develop settings",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    develop: "settings",
    run: { server: serverTool(setDevelopSettings) },
    description: `Set Develop settings directly on a photo by Lightroom SDK name; each key's kind and range are in the settings schema. The Crop* keys are in the frame Lightroom stores, not as the photo is displayed: read the frame with get_crop and set it with set_crop. A value outside its range in the settings schema is refused before anything is written (Lightroom would otherwise clamp it or reset the setting to its default). Temperature and Tint have no fixed range there: read the photo's live range with describe_develop_keys and keep the value inside it. A number finer than Lightroom keeps is rounded to that precision before the write and a warning names it. Returns photo_id and the stored settings. ${DEVELOP_READ_BACK} ${HDR_EDITING} ${WHITE_BALANCE_WRITE} White balance has these limits: ${WHITE_BALANCE_LIMITS}. The write gate checks explicit values against the file kind and saved settings before writing anything. Check a DNG on a render. Point curves via ToneCurvePV2012, ToneCurvePV2012Red, ToneCurvePV2012Green and ToneCurvePV2012Blue, at most ${POINT_CURVE_MAX_PAIRS} points; a written curve replaces any extended (HDR) curve of that channel, and the read-back compares the curve Lightroom renders, its extended one first. Color Grading: the shadow and highlight wheels' hue and saturation are stored under the SplitToning names, balance as SplitToningBalance. Checked against the values being written and those already stored, refused before writing: ${DEVELOP_RULES.map(ruleOnPhotoText).join("; ")}.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        settings: {
          ...developSettingsProperty,
          description: 'SDK setting key/value pairs (e.g., {"Exposure2012": 0.5, "SaturationAdjustmentOrange": -10})',
        },
      },
      required: ["photo_ids", "settings"],
    },
    rules: developSettingsRules,
  },
  {
    name: "set_develop_settings_batch",
    toolset: "develop",
    title: "Set develop settings on many photos",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    develop: "settings",
    duration: "long",
    run: { server: serverTool(setDevelopSettingsBatch) },
    description: `Set each of 1-${MAX_SETTINGS_BATCH_PHOTOS} photos its own Develop settings in one call, by the keys, ranges, rounding and rules of set_develop_settings, which apply to each photo against its own file kind and stored values. ${WHITE_BALANCE_WRITE} White balance has these limits: ${WHITE_BALANCE_LIMITS}. Each entry gets its own outcome: one whose settings break a rule against its photo's kind or stored values is failed with the reason, a photo listed twice (also by id and by path) is failed for both entries, and nothing is written to either; an entry whose stored settings could not be read is failed, one not in the catalog is not_found, and one whose stored settings were not read within the time budget is remaining; the others are written. Returns results [{photo_id, settings as stored}] in request order. ${DEVELOP_READ_BACK} ${HDR_EDITING} One final read-back wait serves the whole batch; a written photo the read-back could not reach within the time budget is unknown. Allow about ${SETTINGS_BATCH_SECONDS.oneGate} s to start a photo with ordinary keys, ${SETTINGS_BATCH_SECONDS.twoGates} s for As Shot or Auto alone, or ${SETTINGS_BATCH_SECONDS.threeGates} s for either mode with other keys, ${SETTINGS_BATCH_SECONDS.lensProfile} s more when the photo's settings turn a lens profile on or set a lens profile scale, plus time to read back the photos started so far. If no photo can start in the time left after waiting for other Develop calls, the batch writes nothing and lists every photo in remaining. Photos not started before the time budget ends are remaining; resend exactly those.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photos: {
          type: "array",
          minItems: 1,
          maxItems: MAX_SETTINGS_BATCH_PHOTOS,
          description: "Photos and their own settings, in result order",
          items: {
            type: "object",
            additionalProperties: false,
            properties: {
              photo_id: photoIdSchema("Photo ID or file path"),
              settings: { ...developSettingsProperty, description: "SDK setting key/value pairs for this photo" },
            },
            required: ["photo_id", "settings"],
          },
        },
      },
      required: ["photos"],
    },
    rules: [photosOnceRule, ...developSettingsRules.map(eachPhotoRule)],
  },
  {
    name: "edit_point_colors",
    toolset: "develop",
    title: "Edit point colors",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    develop: "settings",
    run: { plugin: "develop/HandlerPointColors.editPointColors" },
    description: `Edit the photo's global Point Color swatches (PointColors in get_develop_settings) in its saved settings, without opening Develop. Up to ${POINT_COLOR.max_swatches} swatches, indexed from 1 in stored order. add needs swatch ${POINT_COLOR_SOURCE_TEXT} and appends a swatch; like Lightroom's own add it rounds the source to ${POINT_COLOR.write_places} decimals; the fields it omits take Lightroom's defaults (${pointColorAddedDefaults(POINT_COLOR.write_places)}, Saturation and Luminance ranges centred on the rounded source as Lightroom's own add centres them); an add to a photo already holding ${POINT_COLOR.max_swatches} swatches (the tool's current limit; Lightroom's global maximum is not measured), or of a source color it already holds, is refused. update needs index and changed swatch fields and writes them to that swatch; delete needs index and removes that swatch, the later ones moving up by one; clear removes every swatch, and a photo without swatches is left unchanged. Every value written is rounded to hundredths, as Lightroom stores them, except a field an update supplies at its stored value (sources compared at six decimals, the rest at hundredths), which is kept as stored like the other swatches and the fields the update leaves out; an update that changes nothing writes nothing. Lightroom silently drops a swatch it finds invalid, so an added or updated swatch is refused before the write unless, after rounding, each range orders its edges (LowerNone <= LowerFull <= UpperFull <= UpperNone), has a full-strength band (LowerFull to UpperFull) at least ${POINT_COLOR.full_band_width} wide, SrcSat lies in the saturation range's band and the sRGB-encoded SrcLum in the luminance range's band. The stored list is read back ${POINT_COLORS_SETTLE_SECONDS} s after the write and compared with the written one, sources at six decimals and the rest at hundredths; a difference is unknown, naming the swatches. Masks' Point Color (edit_mask_point_colors) is unchanged. Returns action, affected index (for add, the new swatch's), changed flag and resulting swatches.`,
    rules: pointColorEditRules,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        ...pointColorEditProperties("the photo's global"),
      },
      required: ["photo_ids", "action"],
    },
  },
  {
    name: "describe_develop_keys",
    toolset: "develop",
    title: "Describe develop keys",
    annotations: { readOnlyHint: true, openWorldHint: false },
    develop: "drives",
    run: { server: serverTool(describeDevelopKeys) },
    description:
      "Describe every develop key the tools know for one photo on the running Lightroom: its kind and enum values, the range set_develop_settings and the mask tools enforce (\"photo\" for Temperature and Tint, which have no fixed range to enforce), and for number keys the range Lightroom reports for this photo (live, null when it reports none), marked differs where the two disagree. Local sliders get their live range only with mask_id, a mask on the photo, because Lightroom reports them only for a selected mask. Also returns Lightroom's version and build and the photo's process version.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        mask_id: maskIdSchema("Mask id from list_masks, to read the live ranges of the local sliders"),
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "set_crop",
    toolset: "develop",
    title: "Set crop",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    develop: "settings",
    run: { server: serverTool(setCrop) },
    rules: cropRules,
    description: `Crop one photo to a frame: either a rectangle, or an aspect ratio with the largest frame that fits around a centre (optionally scaled down), each with an optional straighten angle. The frame is stated in the photo as displayed before any crop, or with relative_to "crop" inside the current crop as a preview shows it (its angle then adds to the current one). If the orientation or pixel dimensions change before the write, or if the current crop changes with relative_to "crop", the tool refuses the write with “${FRAME_CHANGED}”. The tool converts the frame to Lightroom's crop keys for every orientation, refuses a frame whose corners would leave the photo after the angle (naming the largest frame that fits), a tall or wide frame at a large angle whose turned corners would cross in Lightroom's crop keys, and a total angle outside ${CROP_ANGLE[0]} to ${CROP_ANGLE[1]}, all before writing; then it writes and reads the keys back. A done reply returns the stored keys and the frame as get_crop reads it (rectangle in the photo as displayed before any crop, total angle, size in pixels). Any other reply has no frame, and any data holds only what the read-back found: read the frame with get_crop. Upright, Transform and manual distortion are not undone: with one active the frame can sit up to about 0.05 of the photo away near the edges and a warning says so.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        rectangle: {
          type: "object",
          additionalProperties: false,
          properties: {
            left: { type: "number", minimum: 0, maximum: 1 },
            top: { type: "number", minimum: 0, maximum: 1 },
            right: { type: "number", minimum: 0, maximum: 1 },
            bottom: { type: "number", minimum: 0, maximum: 1 },
          },
          required: ["left", "top", "right", "bottom"],
          description:
            "The frame, normalized 0 to 1 in the reference frame relative_to selects (origin top-left, y down); with an angle it is the frame before turning, around its centre. Checked only against the photo's edges, so with relative_to crop and an angle it may reach past the current crop. Not with aspect",
        },
        aspect: {
          type: "object",
          additionalProperties: false,
          properties: {
            width: { type: "number", exclusiveMinimum: 0 },
            height: { type: "number", exclusiveMinimum: 0 },
          },
          required: ["width", "height"],
          description:
            "Pixel aspect ratio of the result, e.g. {width: 4, height: 5} for 4:5 or {width: 1.91, height: 1}. Not with rectangle",
        },
        center: {
          type: "object",
          additionalProperties: false,
          properties: {
            x: { type: "number", exclusiveMinimum: 0, exclusiveMaximum: 1 },
            y: { type: "number", exclusiveMinimum: 0, exclusiveMaximum: 1 },
          },
          required: ["x", "y"],
          description:
            "With aspect: centre of the frame, normalized in the reference frame relative_to selects (default its centre)",
        },
        scale: {
          type: "number",
          exclusiveMinimum: 0,
          maximum: 1,
          description: `With aspect: fraction of the largest frame that fits around the centre inside the reference frame relative_to selects (default ${CROP_ARGUMENT_DEFAULTS.scale}); with relative_to crop the frame always stays inside the current crop`,
        },
        angle: {
          type: "number",
          minimum: CROP_ANGLE[0],
          maximum: CROP_ANGLE[1],
          description: `Straighten angle in degrees, default ${CROP_ARGUMENT_DEFAULTS.angle}: positive turns the frame clockwise over the photo, so the picture turns counter-clockwise in the result`,
        },
        relative_to: {
          type: "string",
          enum: ["photo", "crop"],
          description:
            "Frame the rectangle, centre and largest fit refer to: photo (default) is the photo as displayed before any crop; crop is the current crop as a preview shows it",
        },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "get_crop",
    toolset: "develop",
    title: "Get crop",
    annotations: { readOnlyHint: true, openWorldHint: false },
    develop: "reads",
    run: { plugin: "develop/HandlerCrop.read" },
    description:
      "Read one photo's current crop as set_crop states it: the rectangle in the photo as displayed before any crop, the straighten angle and the cropped frame's width and height in pixels, for every orientation. An uncropped photo reads as the whole frame. Reads the catalog without opening Develop.",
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
    name: "apply_guided_upright",
    toolset: "develop",
    title: "Apply Guided Upright",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    duration: "long",
    develop: "drives",
    run: { plugin: "develop/HandlerGuidedUpright.apply" },
    description: `Straighten one photo with Lightroom's Guided Upright from ${GUIDE_LINES.min} to ${GUIDE_LINES.max} guide lines, each drawn along an edge that should be vertical or horizontal. Read every guide from one fresh preview: all map through the crop, straighten and orientation it shows (shared coordinate rules apply). A preview also shows an active ${GUIDED_UPRIGHT_ADMITTED_WARPS.map((warp) => warp.key).join(" or ")}, which cannot be undone for a position (the call goes on with a warning): set ${GUIDED_UPRIGHT_ADMITTED_WARPS.map((warp) => `${warp.key} to ${warp.neutral}`).join(" and ")} first, then read the guides from a new preview. Refused, naming the setting: ${GUIDED_UPRIGHT_REFUSED_WARPS}, an enabled lens profile whose stored LensProfileDistortionScale is not 0 or is missing (set LensProfileEnable to 0), and CropConstrainToWarp. When the tool finds one before the first export, the call is failed with nothing written. When only the check in the guides' write gate finds it, the call is unknown: that export stays on the photo and no guides were written. Lens corrections Lightroom applies without storing a profile are not seen. Guided replaces the current Upright mode and guides; on a straightened crop Lightroom sets the angle back to 0 and keeps the rectangle before turning, and it sets PerspectiveVertical to 0. Opens the photo in Develop; shared Develop restoration rules apply. Returns stored_guides (as stored, x1,y1,x2,y2 in the frame Lightroom stores), upright_transform (the computed matrix), crop (the stored crop keys read back), reset ({key, was, now} for CropAngle and PerspectiveVertical when they changed), exports (${GUIDED_UPRIGHT_EXPORTS}) and left_on_photo, which lists what each of those exports leaves on the photo. The exports are small renditions, one before and one after; each file is deleted once read, and a warning then names a folder that could not be removed. When an export fails there is no such warning: a folder that could not be removed is named in "${WRITTEN_BEFORE_STOP}". The result is confirmed only when Lightroom stores mode ${UPRIGHT_MODES.guided} and the guides as written, and its matrix is present and not the identity. The rendered image must also change (the JPEGs are compared without the APPn and comment segments before the first scan; a missing start or end marker, or segments that cannot be followed to the first scan, fails the check; the image is not decoded, so a damaged header or scan can still count as a changed image), except when the photo already stored mode ${UPRIGHT_MODES.guided}, these guides and a matrix that is not the identity, and the matrix reads the same afterwards: an unchanged image is then expected, and the call is done with a warning that the photo already held these guides. Any other unchanged image, such as lines that were already straight, is a failed check. After a failed check the tool tries to write the previous Upright mode, transform, crop and guides back and to read them back. No restore starts when too little time is left or after a switch to another photo, and one that has started can stop partway. The call is unknown either way, since the exports stay on the photo; the error says whether the restore was confirmed and, if not, which of its writes were made. Before each export, a photo whose AI settings Lightroom reports as out of date is refused: before the first, the call is failed with nothing written (run update_ai_settings on it, then call again); before the second, it counts as a failed check. Every stop after the first export starts is unknown and names what was written. The tool checks that the photo is still active in Develop before each write and in each read that confirms one. When a check finds another photo active, nothing more is written: no restore starts, and one already running stops. A switch while a settings write waits for the catalog is found only after that write, which still goes to this photo: the guides then stay stored with the Upright mode unchanged, or the restore is not confirmed. The error says what was written. ${POSITION_WRITE} Too little time left to write, check and restore or a cancellation stops the call before the guides are written; once they are written, a deadline reached before the mode write leaves the new guides stored and the mode unchanged; a cancellation restores the previous geometry only while the restore reserve remains, otherwise the guides stay; once the mode write landed, Guided may remain active. A call already cancelled, or with too little time left to write, check and restore, before the first export is failed with nothing written. If an export inside this call never returns, other exports can start ${EXPORT_LOCK_STALE_SECONDS} s after it started, but every tool that needs a Develop session stays refused; waiting does not help: restart Lightroom. When unknown, read the photo before retrying.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        guides: {
          type: "array",
          minItems: GUIDE_LINES.min,
          maxItems: GUIDE_LINES.max,
          items: {
            type: "object",
            additionalProperties: false,
            properties: {
              start: normalizedPoint("One end of the guide"),
              end: normalizedPoint("The other end of the guide"),
            },
            required: ["start", "end"],
          },
          description: `${GUIDE_LINES.min} to ${GUIDE_LINES.max} guide lines along edges that should be vertical or horizontal, all read from one preview`,
        },
      },
      required: ["photo_ids", "guides"],
    },
  },
  {
    name: "get_lens_blur",
    toolset: "develop",
    title: "Get Lens Blur",
    annotations: { readOnlyHint: true, openWorldHint: false },
    develop: "drives",
    run: { plugin: "develop/HandlerLensBlur.get" },
    description:
      "Read Lens Blur active/amount/cat_eye/highlights_boost/focal_range near/far/focal_range_raw (four SDK values)/bokeh (Process Version 3+). No computed blur returns active:false and unavailable controls.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: { photo_ids: singlePhotoIds("One photo ID or file path") },
      required: ["photo_ids"],
    },
  },
  {
    name: "get_develop_settings",
    toolset: "develop",
    title: "Get develop settings",
    annotations: { readOnlyHint: true, openWorldHint: false },
    develop: "reads",
    run: { plugin: "develop/HandlerRawDevelopSettings.get" },
    description: `Read develop settings as stored, from the catalog (no Develop or selection change), by the same SDK names set_develop_settings writes. One photo without keys: its top-level names, types and table sizes. With keys: photos[{photo_id, settings by name, absent: names the photo does not carry}] (MaskGroupBasedCorrections whole). If Lightroom has yet to fill in a value, unavailable lists its key on that photo and a warning suggests opening the photo in Develop and reading again. A names-only read still lists the keys and succeeds. A request for an unavailable value is partial and omits that key from both settings and absent. A ToneCurvePV2012 channel answers the curve Lightroom renders: its extended (HDR) curve when the photo has one; name ExtendedToneCurvePV2012 and its channel keys to read that field as stored. The only develop read. Photos past the time limit or ${SAVED_SETTINGS_DATA} of settings data are remaining; a photo whose own settings data exceeds ${SAVED_SETTINGS_DATA} is failed.`,
    rules: [
      {
        text: "keys is required when photo_ids names more than one photo",
        holds: (args) => (args.photo_ids as unknown[]).length === 1 || args.keys !== undefined,
      },
    ],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: {
          ...photoIdArray("Photo IDs or file paths (a path names the master)"),
          maxItems: MAX_METADATA_PHOTO_IDS,
        },
        keys: DEVELOP_SETTING_NAMES,
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "get_develop_settings_file",
    toolset: "develop",
    title: "Get develop settings file",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    develop: "reads",
    run: { server: serverTool(getDevelopSettingsFile) },
    description: `Write the develop settings of up to ${MAX_BULK_PHOTO_IDS} photos, read as get_develop_settings reads them, to one JSON file instead of the reply: {"photos": [{photo_id, settings by name, absent, unavailable?}]} in input order. Requested values that are unavailable make the file read partial. Open the affected photos in Develop and read again to let Lightroom fill them in. With keys, those settings; without, every setting each photo carries, which costs a second read per photo (its names, then their values). The file has no size limit; a photo whose own settings data exceeds ${SAVED_SETTINGS_DATA} is failed. Photos not started within ${BATCH_START_LIMIT} are remaining. ${BATCH_LATE_FAILURE} The file holds only the photos read, none when the batch stopped after its first read was sent but before a photo was read, and is always complete JSON; when the batch stopped before any read was sent (its time ran out or no read could be sent), or every photo is failed or not found, there is no file and the call fails. Returns folder, file {path, bytes} and photo_count. The whole call holds one Develop turn, so no Develop call lands between a photo's two reads. If the file cannot be written there is no file, and the photos read are remaining with the unread ones, with the cause in the error. ${BULK_PHOTOS_ONCE} Without keys, such a path's names read resolves it, so its values are not read again. ${BULK_FILES} Catalog unchanged.`,
    rules: [bulkFolderIsAbsolute],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Photo IDs or file paths (a path names the master)"),
        keys: DEVELOP_SETTING_NAMES,
        ...BULK_FOLDER_PROPERTIES,
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "set_lens_blur",
    toolset: "develop",
    title: "Set Lens Blur",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    duration: "long",
    develop: "drives",
    run: { plugin: "develop/HandlerLensBlur.set" },
    rules: [
      {
        text: "focal_range needs near <= far",
        holds: (args) => {
          const focal = args.focal_range as { near: number; far: number } | undefined;
          return !focal || focal.near <= focal.far;
        },
      },
    ],
    description: `Set any subset of Lens Blur active/amount/cat_eye/highlights_boost/focal_range/bokeh (Process Version 3+). Enables first to compute depth; active:false disables after adjustments. Values outside the schema ranges fail before writing. focal_range near/far: ${LENS_BLUR_SCALE.minimum}..${LENS_BLUR_SCALE.maximum}; Lightroom supplies outer falloff. Returns readback; unsaved values stop with earlier changes retained. Shared Develop restoration rules apply.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      minProperties: 2,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        active: { type: "boolean" },
        amount: { type: "number", ...LENS_BLUR_SCALE },
        cat_eye: { type: "number", ...LENS_BLUR_SCALE },
        highlights_boost: { type: "number", ...LENS_BLUR_SCALE },
        focal_range: {
          type: "object",
          additionalProperties: false,
          properties: {
            near: { type: "number", ...LENS_BLUR_SCALE },
            far: { type: "number", ...LENS_BLUR_SCALE },
          },
          required: ["near", "far"],
        },
        bokeh: { type: "string", enum: ["Circle", "SoapBubble", "Blade", "Ring", "Anamorphic"] },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "set_process_version",
    toolset: "develop",
    title: "Set process version",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    duration: "long",
    develop: "drives",
    run: { plugin: "develop/HandlerDevelop.setProcessVersion" },
    description: `Set the process version (confirm:true; appearance can change). Downgrades of photos with masks fail to preserve guarded editing. Opens each in Develop; restore_selection defaults true. Returns results per photo, status changed or unchanged with previous_version and new_version. Max ${MAX_PROCESS_VERSION_PHOTO_IDS}; stops starting photos when one more would not fit its time budget; resend remaining.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: { ...photoIdArray("Photo IDs or file paths"), maxItems: MAX_PROCESS_VERSION_PHOTO_IDS },
        version: {
          type: "string",
          enum: [...PROCESS_VERSIONS],
        },
        confirm: { type: "boolean", const: true },
        restore_selection: { type: "boolean", description: "Restore module, view source and selection (default true)" },
      },
      required: ["photo_ids", "version", "confirm"],
    },
  },
];
