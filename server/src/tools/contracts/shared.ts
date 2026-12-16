import type { JSONObject } from "@modelcontextprotocol/server";
import path from "node:path";
import {
  DEVELOP_KEYS,
  type DevelopKey,
  isPointCurve,
  keepsWrittenWith,
  pointCurveRuleText,
  writtenElsewhereText,
  writtenWithText,
} from "../../develop/develop-keys.js";
import { batchStartLimitMs, SAVED_SETTINGS_DATA_BYTES } from "../input-batch.js";
import { TIMEOUT_MS_BY_DURATION } from "../tool-durations.js";
import { COLOR_LABEL_NAMES, PHOTO_FLAG_NAMES, STAR_RATING } from "../lightroom-tables.js";
import { LEFT_BY_EXPORT_TEXT } from "../../export/export-settings.js";
import { WRITTEN_BEFORE_STOP } from "../tool-result.js";
import type { ToolArgs, ArgumentRule } from "./contract.js";

export const anyGiven =
  (...keys: string[]) =>
  (args: ToolArgs) =>
    keys.some((key) => args[key] !== undefined);

const CURVE_KEYS = DEVELOP_KEYS.filter((key) => key.kind === "curve").map((key) => key.name);

export const WRITTEN_ELSEWHERE = writtenElsewhereText(DEVELOP_KEYS.filter((key) => key.writtenBy !== undefined));

export const settingsOf = (args: ToolArgs) => (args.settings ?? {}) as Record<string, unknown>;

export const developValueRules = (keys: readonly DevelopKey[]): readonly ArgumentRule[] => [
  {
    text: `${writtenWithText(keys)}: leave the label out or give that one`,
    holds: (args) => keepsWrittenWith(settingsOf(args)),
  },
  {
    text: pointCurveRuleText("a ToneCurvePV2012 curve"),
    holds: (args) =>
      CURVE_KEYS.every((key) => settingsOf(args)[key] === undefined || isPointCurve(settingsOf(args)[key])),
  },
];

const isCalendarDate = (value: unknown) => {
  if (typeof value !== "string") return true;
  const [year, month, day] = value.split("-").map(Number);
  const date = new Date(Date.UTC(year, month - 1, day));
  return date.getUTCFullYear() === year && date.getUTCMonth() === month - 1 && date.getUTCDate() === day;
};

export const searchDateRules: readonly ArgumentRule[] = [
  {
    text: "start_date and end_date must be real calendar dates",
    holds: (args) => isCalendarDate(args.start_date) && isCalendarDate(args.end_date),
  },
  {
    text: "start_date must be on or before end_date",
    holds: (args) =>
      typeof args.start_date !== "string" || typeof args.end_date !== "string" || args.start_date <= args.end_date,
  },
];

export const atLeastOneOf = (properties: Readonly<Record<string, unknown>>): ArgumentRule => {
  const names = Object.keys(properties);
  return { text: `give at least one of ${names.join(", ")}`, holds: anyGiven(...names) };
};

export const FRAME_CHANGED =
  "the photo's crop or orientation changed while the call waited for the catalog; read the position from a fresh preview";

export const POSITION_WRITE = `If a crop or orientation change alters the stored geometry, the tool refuses the write with “${FRAME_CHANGED}”.`;

export const MAX_BULK_PHOTO_IDS = 1000;

export const MAX_METADATA_PHOTO_IDS = 100;

export const normalizedPoint = (description: string) => ({
  type: "object",
  additionalProperties: false,
  properties: {
    x: { type: "number", minimum: 0, maximum: 1, description: "Horizontal position, 0 = left edge, 1 = right edge" },
    y: { type: "number", minimum: 0, maximum: 1, description: "Vertical position, 0 = top edge, 1 = bottom edge" },
  },
  required: ["x", "y"],
  description,
});

export const maskIdSchema = (description: string) => ({
  type: "string",
  minLength: 1,
  description,
});

export const stringArray = (description: string, maxItems?: number) => ({
  type: "array",
  items: { type: "string" },
  minItems: 1,
  ...(maxItems ? { maxItems } : {}),
  description,
});

export const PHOTO_ID_PATTERN = "^(?:[1-9][0-9]*$|/|[A-Za-z]:[\\\\/]|\\\\\\\\)";

const PHOTO_ID = { type: ["integer", "string"], minimum: 1, pattern: PHOTO_ID_PATTERN };

export const photoIdSchema = (description: string): JSONObject => ({ ...PHOTO_ID, description });

export const photoIdArray = (description: string): JSONObject => ({
  type: "array",
  items: PHOTO_ID,
  minItems: 1,
  maxItems: MAX_BULK_PHOTO_IDS,
  description,
});

export const singlePhotoIds = (description: string): JSONObject => ({ ...photoIdArray(description), maxItems: 1 });

const dateStringSchema = (description: string) => ({
  type: "string",
  pattern: "^\\d{4}-\\d{2}-\\d{2}$",
  description,
});

export const collectionNameSchema = {
  type: "string",
  minLength: 1,
  description:
    "Collection path from list_collections, or a bare name. A listed path always picks that collection; a bare name of a nested collection must be unique.",
};

export const PHOTO_ROW_FIELDS =
  "Include each photo file path (default false). Rows always include photo_id, filename, rating (0 = unrated), flag, color_label and date_time_original, and stack (position, is_collapsed, top_photo_id) for a stacked photo.";

export const searchFilterProperties = {
  filename: { type: "string", description: "Search by filename (partial match)" },
  keywords: stringArray("Search by keywords"),
  rating: {
    type: "integer",
    description: `Filter by star rating (${STAR_RATING.minimum}-${STAR_RATING.maximum})`,
    ...STAR_RATING,
  },
  start_date: dateStringSchema("Start date (YYYY-MM-DD)"),
  end_date: dateStringSchema("End date (YYYY-MM-DD)"),
  camera: { type: "string", pattern: "\\S", description: "Exact camera name indexed by Lightroom" },
  lens: { type: "string", pattern: "\\S", description: "Exact lens name indexed by Lightroom" },
  iso: { type: "number", exclusiveMinimum: 0, maximum: Number.MAX_VALUE, description: "Exact ISO speed rating" },
  focal_length: {
    type: "number",
    exclusiveMinimum: 0,
    maximum: Number.MAX_VALUE,
    description: "Exact focal length in millimeters (not the 35mm equivalent)",
  },
  flag: { type: "string", enum: [...PHOTO_FLAG_NAMES], description: "Filter by pick flag" },
  color_label: { type: "string", enum: [...COLOR_LABEL_NAMES], description: "Filter by Library color label" },
  edited: { type: "boolean", description: "Whether the photo has develop adjustments" },
  file_type: {
    type: "string",
    enum: ["DNG", "RAW", "JPG", "TIFF", "PNG", "PSD", "VIDEO", "PSB", "AVIF", "JXL", "HEIC"],
    description: "Lightroom file format; camera raw formats use RAW",
  },
  folder: {
    type: "string",
    pattern: "\\S",
    description: "Folder text, including parent folders shown in Lightroom's Folders panel (contains all words)",
  },
};

export const OUTDATED_AI_SETTINGS = `A photo whose AI settings Lightroom reports as out of date is failed with nothing exported: run update_ai_settings on it, then call again. If that check raises an error, the call continues with a warning. Lightroom's AI Updates Recommended dialog can still appear, for example when the settings go out of date after the check, and blocks the call until it is answered; it offers to update the photos ("Updating may visibly change the photos.") or to export with the existing settings. A timeout while the dialog is open is unknown.`;

export const OUTDATED_AI_SETTINGS_ON_ORIGINAL = `${OUTDATED_AI_SETTINGS} When exporting the requested photo itself, Cancel is unknown and names ${LEFT_BY_EXPORT_TEXT}, though neither was added in the two cases seen (Lightroom Classic 16.0.1 on macOS).`;

export const PLUGIN_ENCODED_BYTES =
  "bytes of UTF-8 JSON as the plug-in encodes it, which writes some small numbers shorter than the reply does (1e-05 for 0.00001)";

export const DEFAULT_PAGE_LIMIT = 100;

export const DEFAULT_PAGE_OFFSET = 0;

export const DISPLAYED_BOX_DECIMAL_PLACES = 4;

export const CATALOG_WRITE_WAIT_SECONDS = 10;

export const WRITE_SETTLE_SECONDS = 2;

export const LENS_PROFILE_RESOLVE_SECONDS = 5;

export const SAVED_SETTINGS_DATA = `${SAVED_SETTINGS_DATA_BYTES / 1_000_000} MB`;

export const AI_MASK_COMPUTE_WAIT_SECONDS = 30;

export const WHITE_BALANCE_MODE =
  "Lightroom derives the values in a separate history step before the ordinary keys. If the label already matches, the tool writes Custom and then the mode in two history steps to refresh the values. An unconfirmed mode or pair stops the write and makes the photo unknown. Read the photo before retrying.";

export const WHITE_BALANCE_LIMITS =
  'on a raw photo, Temperature, Tint or WhiteBalance "Custom" needs both values in the write or both already stored. On a DNG the saved pair decides the rule. A DNG storing only Temperature and Tint follows the raw rules. A DNG storing only IncrementalTemperature and IncrementalTint follows the rendered rules. If the DNG pair is missing, incomplete or mixed, the tool refuses white balance values and the Custom label. Temperature and Tint are refused on rendered photos and unknown file kinds';

export const DEVELOP_READ_BACK =
  "After about a second the tool reads the written settings back. It compares values for keys in the develop settings schema and checks only presence for other keys. A different value appears in adjusted ({photo_id, key, requested, stored}) and makes the outcome partial. A point curve written with its Extended companion is checked once, using the Extended value when present. Losing a key the photo held before makes it unknown, and the reply names that loss alongside other comparison problems. A key absent both before and after appears in not_stored ({photo_id, keys}) with a warning and leaves the outcome unchanged. A switch the photo reads before and after the write is not a loss, whether the call wrote it or a preset's Look, a profile or a copied HDREditMode brought it: on a switch to black and white Lightroom removes Vibrance, Saturation and the HSL keys, on a switch to color the GrayMixer keys, and when HDREditMode turns 0 it can remove the extended tone curves; those the photo held appear in removed ({photo_id, keys}) with a warning, and the outcome is unchanged. A written or derived key that is unavailable at read-back leaves the photo unknown. A warning names other keys that became unavailable.";

export const AI_COMPUTE_CHANGED_MORE =
  "Update AI Settings covers the whole photo and can also refresh stale Lens Blur depth, Enhance filters, Remove areas or an adaptive profile, which are not rolled back: when the computed masks stay, a warning names the other settings it changed; when the new masks are removed again, such changes make the photo unknown and are named.";

export const FILLED_IN_WHITE_BALANCE =
  'the Temperature and Tint Lightroom fills in where the photo had none (WhiteBalance "As Shot" or absent before and after)';

export const ABSOLUTE_PATH_RULE =
  "~/ is expanded; only the platform's separator between names (/ on macOS, \\ on Windows); no ., .. or empty names";

export const pagingProperties = (items: string) => ({
  limit: { type: "integer", minimum: 0, description: `Max ${items} to return (default ${DEFAULT_PAGE_LIMIT})` },
  offset: { type: "integer", minimum: 0, description: `Number of ${items} to skip (default ${DEFAULT_PAGE_OFFSET})` },
});

export const BATCH_START_LIMIT = `${batchStartLimitMs(TIMEOUT_MS_BY_DURATION.quick) / 1000} s`;

export const BATCH_LATE_FAILURE =
  "A photo whose failure arrives at or after that limit is failed when it is the call's first and remaining otherwise.";

export const BULK_FOLDER_PROPERTIES = {
  folder: {
    type: "string",
    minLength: 1,
    description:
      "Absolute path of the folder to write into, created if missing (default: a new folder for this call under the system temporary directory)",
  },
} satisfies JSONObject;

export const bulkFolderIsAbsolute: ArgumentRule = {
  text: "folder must be an absolute path",
  holds: (args) => args.folder === undefined || path.isAbsolute(args.folder as string),
};

export const BULK_PHOTOS_ONCE =
  "A photo is written once: a repeated input, or a photo id after a path that resolved to it, is not read again; a path after its photo's id is read once more, because only that read resolves it.";

export const BULK_FILES = `A folder path that names a file fails the call before anything is read. A missing folder you named is created at the first file write and can stay, empty, if that write fails; the per-call temporary folder is created at the first file write and removed if it ends without a file. No folder is created before the first file write. The call only creates files: a name already taken gets -2, -3 and so on, so no file is overwritten. A file a write error cut short is removed; when its removal cannot be confirmed, the call is unknown and its error names the file after "${WRITTEN_BEFORE_STOP}:". When you are done, delete the whole folder only when it is the per-call temporary one; in a folder you named, delete only the files the reply lists.`;
