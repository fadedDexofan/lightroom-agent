import path from "node:path";
import { LATE_REPLY_GRACE_MS } from "../../bridge/dispatcher.js";
import { profileNameSchema, profileSelectorSchema } from "./develop-operations.js";
import { nestedPresetSelectorSchema } from "./develop-presets.js";
import { developSettingsProperty, developSettingsRules } from "./develop-settings.js";
import {
  DUPLICATE_DEFAULTS,
  DUPLICATE_PREVIEW_EDGE,
  HASH_BITS,
  MAX_DUPLICATE_PHOTO_IDS,
  findDuplicateGroups,
} from "../../catalog/duplicate-groups.js";
import {
  BINS,
  HIGHLIGHT_LUMA,
  SHADOW_LUMA,
  CAST_CHROMA_BOUND,
  CAST_LIGHTNESS,
  CAST_MIN_FRACTION,
  CRUSHED_LEVEL,
  GAMUT_CHROMA,
  LIGHTNESS_PERCENTILE_STEPS,
  LOG_AVERAGE_OFFSET,
  MAX_REGIONS,
  MEASURE_EDGE,
  NEAR_CLIP_LEVEL,
} from "../../catalog/image-measures.js";
import { MAX_FILE_MIB, MAX_MEGAPIXELS, measureImage } from "../../catalog/measure-image.js";
import { getPhotoStats } from "../../catalog/photo-stats.js";
import {
  DEFAULT_DETAIL_EDGE,
  DETAIL_RENDER,
  getPhotoDetail,
  MAX_DETAIL_EDGE,
  MAX_DETAIL_REGIONS,
} from "../../export/photo-detail.js";
import { JPEG_QUALITY } from "../../catalog/image-codec.js";
import { rangeOf } from "../../develop/develop-keys.js";
import {
  BATCH_BUDGET_BYTES,
  DEFAULT_BATCH_SIZE,
  getPhotoPreviewFiles,
  getPhotoPreviews,
  renderPreview,
} from "../../export/photo-preview.js";
import { EXPORT_PHOTO_RESERVE_SECONDS, RENDITION_JPEG_QUALITY, renderPhoto } from "../../export/photo-render.js";
import { EXPORT_LOCK_STALE_SECONDS, RENDER_COLOR_SPACE } from "../../export/export-settings.js";
import { batchStartLimitMs } from "../input-batch.js";
import { IMAGE_LIMIT, MAX_SERVER_EDGE, PREVIEW_SIZES, previewSizeSchema } from "../../export/preview-sizes.js";
import { TIMEOUT_MS_BY_DURATION } from "../tool-durations.js";
import { getPhotoMetadata } from "../../catalog/photo-metadata.js";
import {
  assessFocus,
  BURST_GAP_SECONDS,
  FOCUS_PHOTO_SECONDS,
  focusInferenceLimitMs,
  MAX_FOCUS_PHOTOS,
  type AssessFocusArgs,
} from "../../focus/assess-focus.js";
import { installedFocusWorker } from "../../focus/focus-component.js";
import { INSTALL_FOCUS_COMMAND } from "../../focus/focus-worker.js";
import { type ArgumentRule, localTool, type ToolArgs, type ToolContract, serverTool } from "./contract.js";
import {
  DISPLAYED_BOX_DECIMAL_PLACES,
  MAX_BULK_PHOTO_IDS,
  MAX_METADATA_PHOTO_IDS,
  photoIdSchema,
  photoIdArray,
  singlePhotoIds,
  OUTDATED_AI_SETTINGS,
  BATCH_LATE_FAILURE,
  BATCH_START_LIMIT,
  BULK_FOLDER_PROPERTIES,
  bulkFolderIsAbsolute,
  BULK_PHOTOS_ONCE,
  BULK_FILES,
} from "./shared.js";

const LENS_PROFILE_SCALE_RANGE = rangeOf("LensProfileDistortionScale");

const development = {
  profile: { anyOf: [profileNameSchema, profileSelectorSchema] },
  preset: nestedPresetSelectorSchema,
  settings: developSettingsProperty,
  auto_tone: { type: "boolean", enum: [true] },
};

const renderRules: readonly ArgumentRule[] = [
  {
    text: "give variants for exactly one photo",
    holds: ({ photo_ids, variants }) => !variants || (photo_ids as unknown[]).length === 1,
  },
  {
    text: "give either develop or variants",
    holds: ({ develop, variants }) => !develop || !variants,
  },
  {
    text: "give each variant a distinct label",
    holds: ({ variants }) => {
      const labels = (variants as { label: string }[] | undefined)?.map(({ label }) => label);
      return !labels || new Set(labels).size === labels.length;
    },
  },
  ...developSettingsRules.map((rule) => ({
    text: `in develop and each variant, ${rule.text}`,
    holds: ({ develop, variants }: ToolArgs) =>
      (!develop || rule.holds(develop as ToolArgs)) && (!variants || (variants as ToolArgs[]).every(rule.holds)),
  })),
];

const NORMALIZED_REGION_PROPERTIES = {
  x: { type: "number", minimum: 0, exclusiveMaximum: 1 },
  y: { type: "number", minimum: 0, exclusiveMaximum: 1 },
  width: { type: "number", exclusiveMinimum: 0, maximum: 1 },
  height: { type: "number", exclusiveMinimum: 0, maximum: 1 },
};

const fitsFrame = (region: { x: number; y: number; width: number; height: number }) =>
  region.x + region.width <= 1 && region.y + region.height <= 1;

const NAMED_REGION = {
  type: "object",
  additionalProperties: false,
  properties: { name: { type: "string", minLength: 1, maxLength: 64 }, ...NORMALIZED_REGION_PROPERTIES },
  required: ["name", "x", "y", "width", "height"],
};

const REGIONS_FIT_FRAME: ArgumentRule = {
  text: "every region must fit within the frame (x + width and y + height at most 1)",
  holds: (args) => ((args.regions ?? []) as { x: number; y: number; width: number; height: number }[]).every(fitsFrame),
};

const REGION_NAMES_UNIQUE: ArgumentRule = {
  text: "region names must be unique",
  holds: (args) => {
    const names = ((args.regions ?? []) as { name: string }[]).map((region) => region.name);
    return new Set(names).size === names.length;
  },
};

const MEASURES_TEXT = `histogram: ${BINS} normalized Rec.709 luma bins (0-255, ${256 / BINS} levels/bin); mean_luminance same scale; shadow_fraction luma <=${SHADOW_LUMA}, highlight_fraction >=${HIGHLIGHT_LUMA}. channels: red, green and blue, each a ${BINS}-bin histogram and fraction_at_0/fraction_at_255, the share of pixels at that level, so a channel clipping on a saturated subject shows while luma looks fine. cast: {a, b, pixels}, the mean CIELAB a*/b* (D65; a<0 green, a>0 magenta, b<0 blue, b>0 yellow) over near-neutral pixels (L* ${CAST_LIGHTNESS.min}-${CAST_LIGHTNESS.max}, chroma below ${CAST_CHROMA_BOUND}), pixels their share; below ${CAST_MIN_FRACTION * 100}% of pixels (an all-black or all-white frame, a clipped rectangle, a cast so strong only its fringe qualifies) a and b are null: too few near-neutral pixels to judge, not neutral. colourfulness measures colour strength and variation in 8-bit sRGB (Hasler–Süsstrunk). log_average_lightness is the CIELAB L* (0–100) of the geometric mean of linear luminance Y (0–1) with ${LOG_AVERAGE_OFFSET} added before averaging and subtracted afterwards.`;

const SHARPNESS_TEXT =
  "sharpness: four-neighbor Laplacian variance of the whole frame's resampled luma; higher=sharper.";

const MAX_RENDER_PHOTOS = 20;

const RENDER_VARIANTS = { min: 2, max: 8 } as const;

const MAX_BATCH_PREVIEW_PHOTOS = 20;

const MAX_PHOTO_STATS_PHOTOS = 20;

const LEFTOVER_RENDERS =
  "A temporary render folder that a lost or late reply leaves behind is removed by the plug-in when its server next starts, once the folder is older than the longest call plus the late-reply grace.";

const BATCH_PREVIEW_SIZE = previewSizeSchema(
  MAX_SERVER_EDGE,
  (range) =>
    `Preview long edge in pixels. Choose cull (${PREVIEW_SIZES.cull}), review (${PREVIEW_SIZES.review}) or a number in ${range}. Default ${DEFAULT_BATCH_SIZE}. The server rounds down to whole pixels and scales only larger images to that edge.`,
);

const NO_THUMBNAIL_IN_DEVELOP =
  "The photo open in Develop gets no thumbnail, since Lightroom's thumbnail there can be stale or an enlarged low-resolution copy: it fails at once, naming render_photo; for that photo take one look before editing and one after, not one per step.";

const PREVIEW_CACHE_ENLARGES =
  "Lightroom's preview cache can answer with an enlargement of a smaller cached preview, most often on a cropped photo, without saying so; judge fine sharpness with get_photo_detail.";

export const SUBJECT_BOX_SIDECAR_WAIT_SECONDS = 2;

export const PHOTO_INSPECTION_TOOLS: readonly ToolContract[] = [
  {
    name: "get_photo_metadata",
    toolset: "core",
    title: "Get photo metadata",
    annotations: { readOnlyHint: true, openWorldHint: false },
    run: { server: serverTool(getPhotoMetadata) },
    description: `Read 1-${MAX_METADATA_PHOTO_IDS} photos, field names in snake_case: uuid, path, filename, file_format, file_size, rating (0 = unrated), flag and color_label in the set_rating_and_flag/set_color_label values, keywords/nested keyword_paths, EXIF, capture_time (ISO 8601 as the file gives it) beside Lightroom's formatted date_time_original/date_time_digitized, dimensions and cropped_dimensions as width/height numbers, title/caption/headline, GPS latitude/longitude/altitude, IPTC sublocation/city/state_province/country/iso_country_code, copyright and accessibility alt_text/extended_description (omitted when empty); export_photo_metadata writes the same row. Develop settings are read with get_develop_settings. photo_id and related ids are catalog-local strings. is_virtual_copy marks copies; optional virtual_copy holds master_photo_id and copy_name, or a master's copy_photo_ids. Optional folder stack holds position (top=1), is_collapsed, top_photo_id and ordered member_photo_ids.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: {
          ...photoIdArray(
            `1 to ${MAX_METADATA_PHOTO_IDS} photo IDs or file paths; returns photos in request order; unknown identifiers are not_found. Repeated identifiers produce repeated entries.`,
          ),
          maxItems: MAX_METADATA_PHOTO_IDS,
        },
        lens_profile: {
          type: "boolean",
          description: `Add lens_profile to each found photo: the lens profile in its saved develop settings, as Lightroom stores it: enabled (a boolean here; get_develop_settings returns the stored LensProfileEnable 0/1), setup (LensDefaults, Auto or Custom), name, filename, embedded, distortion_scale and vignetting_scale (${LENS_PROFILE_SCALE_RANGE[0]}-${LENS_PROFILE_SCALE_RANGE[1]}, 100 is the profile's own amount); a key the photo does not carry is left out; a photo with none of them gets {}. A photo whose group could not be read (the read failed, the photo left the catalog meanwhile, or the call got no Develop turn) keeps its metadata and is listed in failed, so the outcome is partial. Reading develop settings waits for the Develop calls before it, as every read of a photo's develop state does; without lens_profile this tool does not wait.`,
        },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "get_photo_preview",
    toolset: "core",
    alwaysLoad: true,
    title: "Get photo preview",
    annotations: { readOnlyHint: true, openWorldHint: false },
    run: { server: serverTool(renderPreview) },
    description: `Lightroom-rendered JPEG with Develop edits (raw supported). region crops the rendered frame after develop crop/rotation: normalized x/y/width/height, origin top-left, x right, y down. width/height/bytes are actual; requested_size is the edge asked of Lightroom; scaled_by_server is true when the server scaled Lightroom's larger image down. Lightroom sometimes answers that it has no preview pixels for a photo, typically right after a change; the call asks again for about ${batchStartLimitMs(TIMEOUT_MS_BY_DURATION.quick) / 1000} s and, if it still has none, fails with that reason: ask again later. ${NO_THUMBNAIL_IN_DEVELOP} ${PREVIEW_CACHE_ENLARGES} See size for cost/edge rules.`,
    rules: [
      {
        text: "region must fit within the rendered frame (x + width and y + height at most 1)",
        holds: (args) => {
          const region = args.region as { x: number; y: number; width: number; height: number } | undefined;
          return !region || fitsFrame(region);
        },
      },
    ],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        size: previewSizeSchema(
          MAX_SERVER_EDGE,
          (range) =>
            `For a whole preview, cull is ${PREVIEW_SIZES.cull} px and review ${PREVIEW_SIZES.review} px (default cull). A numeric size in ${range} rounds down to whole pixels. Lightroom 16.0 usually renders cull and review directly for 3:2 raws. The server scales larger images down to the requested edge and passes through complete JPEGs that fit both the edge and ${IMAGE_LIMIT}. cull is for choosing among frames, review for a whole-frame look at rendering, tone and mask edges. Image tokens grow with pixel area (Claude: about width x height / 750) and repeat each turn in history.`,
        ),
        region: {
          type: "object",
          additionalProperties: false,
          description: `Rectangle within the rendered preview, including its develop crop and displayed orientation. The server divides the whole-pixel edge by the longest normalized side and rounds up, requesting at most ${MAX_SERVER_EDGE}px from Lightroom. requested_size reports that request. The crop rounds outward to whole pixels on the returned image, which can be larger than requested, and keeps Lightroom's pixels; only a crop longer than the whole-pixel edge is scaled, once, to that edge (scaled_by_server).`,
          properties: NORMALIZED_REGION_PROPERTIES,
          required: ["x", "y", "width", "height"],
        },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "get_photo_detail",
    toolset: "core",
    title: "Get photo detail",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    duration: "long",
    develop: "drives",
    run: { server: serverTool(getPhotoDetail) },
    description: `Cut 1-${MAX_DETAIL_REGIONS} regions from a full-resolution render of a photo with its current Develop settings, one rendered pixel per returned pixel, to judge sharpness of a detail such as the nearest eye. Requires the original file: a Smart Preview cannot supply full resolution, so such a photo is failed with nothing rendered. The render (JPEG quality ${DETAIL_RENDER.jpeg_quality}, ${DETAIL_RENDER.color_space}, output sharpening ${DETAIL_RENDER.output_sharpening}) never adds an Export history step or the exported mark to the photo. It renders the whole cropped frame from the final-quality negative Lightroom holds for the photo (route "private"); when Lightroom holds none, it opens the photo in Develop, which takes a few seconds and restores the view after, and tries once more. A photo still missed, unavailable saved settings and a file the server rejects (a JPEG that does not match the size Lightroom reported) render on a temporary copy instead (route "temporary_copy"), which Lightroom Agent exports at full size and removes, as render_photo does: it needs the export lock and is refused while another plug-in export holds it, warns when making the copy expands a collapsed stack, and names copy_photo_id when removal is refused or unconfirmed; cancelling it is failed if removal is confirmed and no other writes remain. A private miss and a rejected file warn that Lightroom may fill in default settings shortly after the call. The server removes the JPEG and its own temporary folder when Lightroom replies, including after cancellation. After a timeout it can still clean up if the matching reply arrives within ${LATE_REPLY_GRACE_MS / 1000} s. ${LEFTOVER_RENDERS} A private render takes about a second or two; a temporary copy takes several seconds. It waits for one Develop turn, as every read of a photo's develop state does, and holds it from reading the frame's size through the render: Develop calls sent before it finish first, and later ones wait until it ends. Returns photo_id, per region its pixel box in the render, its jpeg_quality and the image (full-chroma 4:4:4 JPEG), plus render {width, height, jpeg_quality, color_space, output_sharpening, source, left_on_photo}: source is the route, "private" or "temporary_copy"; left_on_photo is empty. Each region image starts at JPEG quality ${JPEG_QUALITY} and is lowered step by step only as far as that image needs to fit ${IMAGE_LIMIT}, so a small region keeps ${JPEG_QUALITY} beside a large one that is lowered; a region that does not fit at the lowest quality fails the call, naming the region and that quality. A region larger than max_edge, measured against the cropped frame at the size the render will have (larger than get_crop's size on a Super Resolution photo), is refused before the render with the largest normalized size this photo allows; with fit clamp it is instead shrunk to that size around its own centre, and its entry carries clamped_region, the normalized rectangle cut. Nothing is scaled. ${OUTDATED_AI_SETTINGS} A call refused before the render (such as an unknown photo, the frame's size not read or a region over max_edge) is failed with nothing rendered.`,
    rules: [
      {
        text: "every region must fit within the rendered frame (x + width and y + height at most 1)",
        holds: (args) => (args.regions as { x: number; y: number; width: number; height: number }[]).every(fitsFrame),
      },
    ],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        regions: {
          type: "array",
          minItems: 1,
          maxItems: MAX_DETAIL_REGIONS,
          description:
            "Rectangles in the displayed frame after develop crop and rotation, normalized like get_photo_preview's region; pixel bounds round outward",
          items: {
            type: "object",
            additionalProperties: false,
            properties: NORMALIZED_REGION_PROPERTIES,
            required: ["x", "y", "width", "height"],
          },
        },
        max_edge: {
          type: "integer",
          minimum: 64,
          maximum: MAX_DETAIL_EDGE,
          description: `Largest region edge in pixels (default ${DEFAULT_DETAIL_EDGE}). Keep it within what your model receives without downscaling; the server cannot know that limit.`,
        },
        fit: {
          type: "string",
          enum: ["clamp"],
          description:
            "clamp: shrink a region larger than max_edge to the largest allowed size around its centre instead of refusing the call",
        },
      },
      required: ["photo_ids", "regions"],
    },
  },
  {
    name: "render_photo",
    toolset: "core",
    title: "Render photo",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    duration: "long",
    run: { server: serverTool(renderPhoto) },
    rules: renderRules,
    description: `Render whole frames after crop and rotation, including the photo open in Develop. Give 1-${MAX_RENDER_PHOTOS} photo_ids with saved settings or one temporary develop for all, or give one photo and ${RENDER_VARIANTS.min}-${RENDER_VARIANTS.max} variants instead of develop. A variant with only a label renders saved settings. Each render waits for its Develop turn and commits a pending slider change. Temporary changes start from saved settings, then apply the profile (including its treatment), the preset (apply_develop_preset selector, e.g. {preset_name: "Film"}) then settings (set_develop_settings keys) and finally Auto Tone. Give a profile name or a set_profile selector such as {profile: "Camera Standard", group: "Camera Matching"} or {uuid: "…"}. The same profile restrictions apply. Profiles including black and white, auto_tone true, WhiteBalance "As Shot" or "Auto" in settings, presets with masks, AI settings or profiles, and renders the private route misses use route "temporary_copy". Lightroom Agent develops and exports one named virtual copy, attempts removal even on cancellation or failure and restores the view after confirmed removal. left_on_photo is empty for the original. The tool warns if creating the copy expands a collapsed stack, which can remain expanded. A plug-in preset carrying masks needs mask-write admission before any profile write and again at preset application. A preset's AI masks are computed on the temporary copy with one Update AI Settings, and a warning names the settings outside the preset that compute changed on the copy. It cannot replace inherited masks. If removal was refused, partial names the copy left in the catalog in failed[].copy_photo_id. An unknown row names copy_photo_id and says whether the copy was removed but the survivor check failed or removal itself was unconfirmed. If removal is unconfirmed, Lightroom may still remove the selected photo, so the view stays on the removal selection. Check the catalog before changing the selection or taking another action. Selectors and rounded setting combinations are checked before any render. A slider still moving or an AI update still pending may be missing. When eligible, renders in memory from a final-quality negative Lightroom holds. The server decodes the JPEG and checks its size. On success route is "private" and left_on_photo is empty. Lightroom was seen to hold such a negative for the photo Develop opened most recently and to lose it for photos opened a few photos earlier, so on a miss with saved settings the tool opens the photo in Develop, which takes a few seconds and restores the view after, and tries once more, provided the time left also covers a temporary copy. A photo still missed, a JPEG the server rejects and a missed temporary development render on a temporary copy, so render_photo adds no Export history step or exported mark to the requested photo; a photo Lightroom never rendered can still get default settings filled in, as the warning says. While Develop shows the crop tool, a saved-settings render that would have to open a photo is refused; one that renders privately, as the photo open in Develop usually does, still renders. ${LEFTOVER_RENDERS} Unavailable settings prevent a private render. A warning names the keys. A photo or variant fails alone, and the others still render, when its saved settings cannot be read, when a companion value needed to validate a setting is unavailable or breaks that setting's rule (GlowStyle needs Glow above 0, GrayMixer keys need a black and white photo, which a black and white profile or a preset whose Look converts to black and white supplies), or when the profile does not fit it. Any other private miss, including a JPEG the server rejects, warns that Lightroom may fill in default settings shortly after the call. For the photo open in Develop, take one look before editing and one after. With sheet true, the server fits all renders into one numbered JPEG up to ${IMAGE_LIMIT} and returns cells in input order. By default one photo without variants returns a single render. Separate images in a batch appear in results in input order with image_index (from 1) and, for variants, label. Check remaining for unstarted photo inputs or variant labels when time or reply space runs low. Seven maximum-size images fit. Each separate render returns photo_id, route, left_on_photo, width, height, bytes, jpeg_quality and Lightroom's unchanged ${RENDER_COLOR_SPACE} JPEG (quality ${RENDITION_JPEG_QUALITY}) at the requested long edge, never enlarged. An export over ${IMAGE_LIMIT} is not re-encoded. Ask for a smaller size. The temporary copy's export warns when the original is missing and Lightroom renders from a Smart Preview. It needs the export lock and is refused while another plug-in export holds the lock, which lapses ${EXPORT_LOCK_STALE_SECONDS} s after the running export last started a photo or a group, plus ${EXPORT_PHOTO_RESERVE_SECONDS} s for each further photo in that group. An export from Lightroom's own menu takes no lock. ${OUTDATED_AI_SETTINGS} Cancelling the export of a temporary copy is failed if removal is confirmed and no other writes remain.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: { ...photoIdArray("Photo IDs or file paths in render order"), maxItems: MAX_RENDER_PHOTOS },
        sheet: {
          type: "boolean",
          description:
            "Return one numbered JPEG grid within the requested size; each render is reduced to fit its square cell, never enlarged, and centred in it. Match each number to data.cells by index (from 1). Each rendered cell names the photo_id, file_name, route, left_on_photo and any variant label. A failed cell stays blank with its number. Separate images by default.",
        },
        develop: { type: "object", additionalProperties: false, minProperties: 1, properties: development },
        variants: {
          type: "array",
          minItems: RENDER_VARIANTS.min,
          maxItems: RENDER_VARIANTS.max,
          items: {
            type: "object",
            additionalProperties: false,
            required: ["label"],
            properties: { label: { type: "string", pattern: "\\S" }, ...development },
          },
        },
        size: previewSizeSchema(
          2048,
          (range) =>
            `Long edge of the rendition: cull is ${PREVIEW_SIZES.cull}, review ${PREVIEW_SIZES.review}, the default; numeric ${range} means that edge. A photo whose cropped frame is smaller is rendered at its own size. Image tokens grow with pixel area (Claude: about width x height / 750) and repeat each turn in history.`,
        ),
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "get_subject_box",
    toolset: "core",
    title: "Get subject box",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    duration: "long",
    develop: "drives",
    run: { plugin: "masks/HandlerSubjectBox.read" },
    description: `Locate the subject Lightroom's Subject mask found on one photo, as box {x, y, width, height}: normalized in the displayed frame after develop crop and rotation, origin top-left, rounded outward to ${10 ** -DISPLAYED_BOX_DECIMAL_PLACES}. Pass it with a name added as a get_photo_stats region, or as a measure_image region of an export of the photo made after the same Develop state; for get_photo_detail pass only its x, y, width and height as a region, which must fit that tool's max_edge (or ask for fit clamp). The box is the rectangle of Lightroom's soft mask backing, not the subject's outline: most of it can be background (on one bird about two thirds), so a bright sky behind a small subject lands inside it. With a crop angle it is the axis-aligned box around the turned rectangle and holds background at its corners. The box comes from the computed Subject components, in any mask, whatever their operation, inversion or the mask's other components; computed ones with the same rectangle give one box. A pending or failed Subject beside a computed one is left out, and a reply with a box names each one in a warning. It reads the saved settings, then exports a temporary virtual copy of the photo in its Original format to read the size Lightroom writes into the export's .acr sidecar, and deletes the files and removes the copy before the call returns, so the photo gets no Export history step or exported mark; the copy takes a few seconds. The whole call holds one turn of the Develop queue: it waits for the Develop calls before it, and Develop calls after it, a second get_subject_box included, wait until its copy, export, the wait of up to ${SUBJECT_BOX_SIDECAR_WAIT_SECONDS} s for the sidecar and the cleanup have finished. The copy's export needs the export lock: a call that reaches it while another plug-in export holds it is refused, not queued. The tool warns when making the copy expands a collapsed stack, and names copy_photo_id when removal is refused or unconfirmed. The saved-settings read of render_photo, get_photo_detail and apply_guided_upright wait for their Develop turn behind this call. ${OUTDATED_AI_SETTINGS} Without a box the reply has absent and detail instead: no_subject (no Subject component: create_mask subject), not_computed (no Subject component is computed: each is named, a pending one as not computed yet and a failed one with Lightroom's ErrorReason; "ErrorReason 1, no result" means Lightroom found no subject), both decided before any export; subjects_disagree (computed Subjects cover different rectangles, each named by tool id: delete the stale one), no_sidecar (the export wrote no .acr), digest_not_in_sidecar (the sidecar lacks the mask's block, for example after a recompute: call again), undecodable (the stored numbers or the sidecar fail a check, which detail names) and outside_frame (the subject lies outside the crop). An active Upright, Transform or manual distortion adds a warning: the box can be off by about 0.05 of the frame near the edges, and an export applies the same correction. An unknown photo or a running export is failed with nothing left; once the copy exists, an error is failed when its removal is confirmed and otherwise names the copy.`,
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
    name: "get_photo_previews",
    toolset: "core",
    title: "Get batch photo previews",
    annotations: { readOnlyHint: true, openWorldHint: false },
    run: { server: serverTool(getPhotoPreviews) },
    description: `Get JPEG thumbnails for 1–${MAX_BATCH_PREVIEW_PHOTOS} photos in input order for culling. Each preview names its photo_id and 1-based image_index, with width, height, bytes and scaled_by_server as in get_photo_preview; a photo that cannot be rendered is failed, the others still arrive; a photo Lightroom answers it has no preview pixels for is asked again within the time, which can leave the photos after it remaining. Total budget ${BATCH_BUDGET_BYTES / 1024 / 1024} MiB. Photos not reached by ${BATCH_START_LIMIT} or beyond the budget are remaining; resend them. ${BATCH_LATE_FAILURE} ${NO_THUMBNAIL_IN_DEVELOP} ${PREVIEW_CACHE_ENLARGES} Catalog unchanged.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: {
          type: "array",
          items: photoIdSchema("Photo ID or file path"),
          minItems: 1,
          maxItems: MAX_BATCH_PREVIEW_PHOTOS,
          description: `Between 1 and ${MAX_BATCH_PREVIEW_PHOTOS} IDs or paths, in image order`,
        },
        size: BATCH_PREVIEW_SIZE,
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "get_photo_preview_files",
    toolset: "core",
    title: "Get photo preview files",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    run: { server: serverTool(getPhotoPreviewFiles) },
    description: `Write JPEG thumbnails of up to ${MAX_BULK_PHOTO_IDS} photos to files instead of the reply, one <photo_id>.jpg per photo, to keep a large selection out of context. files lists photo_id, path, bytes, width, height, requested_size and scaled_by_server in input order; sizes and scaling as in get_photo_previews, with no total byte budget. A photo that cannot be rendered is failed, the others still get files. Photos not started within ${BATCH_START_LIMIT} are remaining; resend exactly those. ${BATCH_LATE_FAILURE} A file that cannot be written stops the call, leaving that photo and the rest remaining, with the cause in the error. ${BULK_PHOTOS_ONCE} ${BULK_FILES} ${NO_THUMBNAIL_IN_DEVELOP} ${PREVIEW_CACHE_ENLARGES} Catalog unchanged.`,
    rules: [bulkFolderIsAbsolute],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Photo IDs or file paths, in file order"),
        size: BATCH_PREVIEW_SIZE,
        ...BULK_FOLDER_PROPERTIES,
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "find_duplicate_groups",
    toolset: "core",
    title: "Find duplicate groups",
    annotations: { readOnlyHint: true, openWorldHint: false },
    run: { server: serverTool(findDuplicateGroups) },
    description: `Group near-duplicates/bursts from up to ${MAX_DUPLICATE_PHOTO_IDS} IDs/paths using ${HASH_BITS}-bit dHash of current JPEG previews (minimum edge ${DUPLICATE_PREVIEW_EDGE}) and raw capture time. Every pair must meet inclusive time_window_seconds (default ${DUPLICATE_DEFAULTS.time_window_seconds}) and max_hamming_distance (default ${DUPLICATE_DEFAULTS.max_hamming_distance}). Input-order groups omit singletons and repeated photos. Similarity does not rank frames. photos gives each photo's capture_time as get_photo_metadata does (ISO 8601 as the file gives it). No hash cache or catalog changes. At ${BATCH_START_LIMIT} returns the groups so far and the unreached inputs as remaining; preview and missing-time failures are failed with reasons. ${BATCH_LATE_FAILURE} ${NO_THUMBNAIL_IN_DEVELOP} Resend remaining together with the originals to grow groups.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: {
          type: "array",
          items: photoIdSchema("Photo ID or file path"),
          minItems: 1,
          maxItems: MAX_DUPLICATE_PHOTO_IDS,
          description: `Between 1 and ${MAX_DUPLICATE_PHOTO_IDS} IDs or paths`,
        },
        time_window_seconds: {
          type: "number",
          minimum: 0,
          maximum: 86400,
          description: `Maximum capture gap in seconds (default ${DUPLICATE_DEFAULTS.time_window_seconds})`,
        },
        max_hamming_distance: {
          type: "integer",
          minimum: 0,
          maximum: HASH_BITS,
          description: `Maximum differing dHash bits (default ${DUPLICATE_DEFAULTS.max_hamming_distance})`,
        },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "assess_focus",
    toolset: "core",
    title: "Assess focus",
    annotations: { readOnlyHint: true, openWorldHint: false },
    duration: "long",
    run: {
      server: serverTool<AssessFocusArgs>((args, dispatcher, budgetMs, options) =>
        assessFocus(args, dispatcher, budgetMs, options, installedFocusWorker()),
      ),
    },
    description: `Rank raw photos of birds and people by blur, to choose which frames of a burst to inspect at 1:1 first. Takes up to ${MAX_FOCUS_PHOTOS} IDs/paths and reads each original file once in the focus worker, an optional component: without it, or with a worker of another version than this server, the call is failed and names the command that installs it (\`${INSTALL_FOCUS_COMMAND}\`). The worker decodes the raw itself, so develop settings do not change the score. It looks for a bird first, then a face if no bird was detected. blur_on_edges (0 sharp, 1 blurred) measures the eye window (reading eye, the sharper usable eye for people) or, without a usable eye, the whole bird or face box (reading subject, a weaker signal). The score is the higher blur ratio among axes with measurable edges. Eye windows with no edges are skipped. If the fallback box also has no edges, the photo is failed as unmeasurable and gets no rank. Photos are grouped into bursts by capture time, as the validation grouped them: sorted by it, a new burst starts where two neighbours' capture times, cut to whole seconds, are more than ${BURST_GAP_SECONDS} s apart (so 0.0 and 3.4 s are one burst, 0.6 and 4.0 s two). data.bursts lists them in capture order, each with ranked (eye rows then subject rows, ranked separately within each reading: rank 1 has the highest blur_on_edges, size counts originals with that reading, ties keep capture order) and not_assessed (outside the ranking, reason no_subject when neither detector found a subject, or undecodable with the decoder’s detail). A virtual copy shares its master's original, so copies are reported with the master's result, assessed in the master's orientation: the requested photos of one original are assessed once and take one place, under the master when it was requested, otherwise under the first requested copy, and same_original lists the others as objects with photo_id. Each requested photo with a detection has its own subject (kind bird or person). For any camera, the plug-in returns stored_size [width,height] in pixels only when the path is unchanged and both dimensions of the developed frame match Lightroom’s stored dimensions before orientation. A changed path gives absent="source_changed". A size mismatch on the same path gives absent="unregistered_crop". The box (x,y,width,height) and measured eye (x,y) are fractions from the top left of that photo’s displayed frame after its saved orientation, crop and straighten. No mask or export is needed. Check warning for ignored lens distortion. An absent box (absent) or cropped-out eye (eye_absent) has a reason. The score and rank stay. Only the projection waits for a Develop turn. When the assessment fails or is not started, each photo of that original is failed or remaining. Bird eye validation with a fixed 14-bit white point only: pooled AUC 0.80 for missed focus and motion against sharp frames over 181 labelled frames from five shoots, the shoot it was tuned on included; weaker at dusk, on smooth plumage, in splash and against the light. The order is a reading order, never a verdict: it rejects, rates and flags nothing, and the catalog is unchanged. A photo the worker cannot read, or one without a capture time, is failed with the reason. When the worker crashes, takes more than ${FOCUS_PHOTO_SECONDS} s on a photo or is still on one when ${focusInferenceLimitMs(TIMEOUT_MS_BY_DURATION.long) / 1000} s have passed, that photo is failed with the cause, the worker is stopped and the photos not started are remaining: resend them. If worker startup or the Lightroom source read times out, the call fails with the wait time and every input remaining.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: {
          ...photoIdArray(`Between 1 and ${MAX_FOCUS_PHOTOS} IDs or paths`),
          maxItems: MAX_FOCUS_PHOTOS,
        },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "get_photo_stats",
    toolset: "core",
    title: "Get photo statistics",
    annotations: { readOnlyHint: true, openWorldHint: false },
    run: { server: serverTool(getPhotoStats) },
    description: `Measure current rendered JPEG previews for up to ${MAX_PHOTO_STATS_PHOTOS} photos; results by photo_id, failures as failed, photos not started within ${BATCH_START_LIMIT} as remaining. ${BATCH_LATE_FAILURE} Lightroom's preview is sRGB; width/height are its size as returned, and every measure is of its 8-bit sRGB pixels after area resampling to at most ${MEASURE_EDGE} px on the long edge, never enlarged, not of raw data or full resolution. ${MEASURES_TEXT} regions (one photo only): up to ${MAX_REGIONS} named rectangles, each answered by name with the same measures. ${SHARPNESS_TEXT} These measure JPEG previews, not raw clipping/full-resolution focus. ${NO_THUMBNAIL_IN_DEVELOP} Catalog unchanged.`,
    rules: [
      {
        text: "regions name places in one picture, so they need a single photo in photo_ids",
        holds: (args) => args.regions === undefined || (args.photo_ids as unknown[]).length === 1,
      },
      REGIONS_FIT_FRAME,
      REGION_NAMES_UNIQUE,
    ],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: {
          type: "array",
          items: photoIdSchema("Photo ID or file path"),
          minItems: 1,
          maxItems: MAX_PHOTO_STATS_PHOTOS,
          description: `Between 1 and ${MAX_PHOTO_STATS_PHOTOS} photo IDs or file paths, in result order`,
        },
        regions: {
          type: "array",
          minItems: 1,
          maxItems: MAX_REGIONS,
          description: `Rectangles to measure, with a single photo only: normalized like get_photo_preview's region in the displayed frame after develop crop and rotation, pixel bounds round outward on the measured image (at most ${MEASURE_EDGE} px on the long edge, never enlarged); each named, such as subject or background, and answered by that name in input order`,
          items: NAMED_REGION,
        },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "measure_image",
    toolset: "core",
    title: "Measure an image file",
    annotations: { readOnlyHint: true, openWorldHint: false },
    run: { local: localTool(measureImage) },
    description: `Measure a JPEG or PNG outside the catalog, such as a reference picture to match or a file export_photos wrote, with the measures get_photo_stats takes of a photo, so the two compare: Lightroom and the catalog are not touched, so it works while Lightroom is closed. The image is turned upright by its EXIF orientation and converted to sRGB; width/height are its upright size. profile: {name, space, assumed, conversion}. An embedded sRGB profile (JPEG ICC_PROFILE, PNG iCCP or sRGB chunk) is measured as is; Display P3 and Adobe RGB (1998), recognised by their primaries and curves, are converted to sRGB, out-of-gamut values clipped, and conversion names it; a camera JPEG without a profile whose EXIF says Adobe RGB (ColorSpace uncalibrated, InteropIndex R03) is converted as Adobe RGB; otherwise, without a profile, the image is measured as sRGB and assumed is true. Any other profile (ProPhoto, a printer or camera profile) fails the call, naming it: export the reference as sRGB. PNG: 8- and 16-bit grey, grey with alpha, RGB, RGBA and 8-bit palette, alpha ignored; an interlaced or damaged PNG fails. A CMYK JPEG fails: export the reference as an sRGB JPEG or PNG. TIFF and other formats fail: export a JPEG or PNG. A path that is not a regular file, a file over ${MAX_FILE_MIB} MiB and an image over ${MAX_MEGAPIXELS} megapixels fail: export it smaller. These measures are taken after area resampling to at most ${MEASURE_EDGE} px on the long edge, never enlarged, as get_photo_stats measures Lightroom's preview, so the two compare: ${MEASURES_TEXT} ${SHARPNESS_TEXT} bands: top_third and bottom_third carry luma, channels and cast. full_resolution is measured on every pixel at the file's own size, where clipping too narrow to survive the ${MEASURE_EDGE}px average (specular highlights, blown feather edges) still counts: near_clip_any_channel, the share of pixels with any channel >=${NEAR_CLIP_LEVEL}; full_clip_all_channels, all three at 255; crushed, all three <=${CRUSHED_LEVEL}; gamut_clip, CIELAB chroma above ${GAMUT_CHROMA} with a channel at 0 or 255; lightness_percentiles {p1, p50, p99}, CIELAB L* to ${1 / LIGHTNESS_PERCENTILE_STEPS}; colourfulness and log_average_lightness. regions: up to ${MAX_REGIONS} named rectangles of the upright frame, each answered by name with the same measures and its own full_resolution; the bands carry none. Compare them with get_photo_stats, then edit the photo and measure again.`,
    rules: [
      { text: "path must be an absolute path", holds: (args) => path.isAbsolute(args.path as string) },
      REGIONS_FIT_FRAME,
      REGION_NAMES_UNIQUE,
    ],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        path: { type: "string", minLength: 1, description: "Absolute path of the JPEG or PNG file" },
        regions: {
          type: "array",
          minItems: 1,
          maxItems: MAX_REGIONS,
          description: `Rectangles to measure, normalized 0..1 in the upright frame; pixel bounds round outward on the measured image (at most ${MEASURE_EDGE} px on the long edge, never enlarged) and, for full_resolution, on the file's own pixels; each named, such as subject or background, and answered by that name in input order`,
          items: NAMED_REGION,
        },
      },
      required: ["path"],
    },
  },
];
