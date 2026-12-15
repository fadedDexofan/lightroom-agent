import { treeDigest } from "./build-identity.js";
import {
  DEVELOP_KEYS,
  LOCAL_KEYS,
  TREATMENT_KEYS,
  WHITE_BALANCE_KEYS,
  transfersStyle,
} from "../develop/develop-keys.js";
import {
  CATALOG_OVERWRITE_REFUSAL,
  EXPORT_FORMATS,
  EXPORT_JPEG_QUALITY_DEFAULT,
  EXPORT_LOCK_STALE_SECONDS,
  EXPORT_SETTINGS,
  HDR_OUTPUTS,
  HDR_OUTPUTS_TEXT,
  LEFT_BY_EXPORT,
  RENDER_COLOR_SPACE,
  SDR_JPEG_COLOR_SPACE,
} from "../export/export-settings.js";
import { DETAIL_RENDER } from "../export/photo-detail.js";
import { DUPLICATE_PREVIEW_EDGE } from "../catalog/duplicate-groups.js";
import { MAX_IMAGE_BYTES } from "../export/preview-sizes.js";
import { DETAIL_RENDER_FOLDER, WRITTEN_BEFORE_STOP } from "../tools/tool-result.js";
import { DETAIL_RENDER_STALE_MS } from "../tools/tool-durations.js";
import {
  DEFAULT_FILL_WARNING,
  EXPORT_PHOTO_RESERVE_SECONDS,
  INTERNAL_RENDITION_EDGE,
  RENDITION_JPEG_QUALITY,
} from "../export/photo-render.js";
import { HEARTBEAT_INTERVAL_SECONDS } from "./plugin-liveness.js";
import { DEFAULT_REQUEST_PORT, DEFAULT_RESPONSE_PORT } from "./ports.js";
import {
  BATCH_REPLY_RESERVE_MS,
  SAVED_SETTINGS_DATA_BYTES,
  SAVED_SETTINGS_REPLY_RESERVE_MS,
} from "../tools/input-batch.js";
import { VERSION } from "../version.js";
import { DISPATCHED_ACTIONS } from "../tools/tool-contracts.js";
import {
  GUIDED_UPRIGHT_EXPORTS,
  POINT_COLORS_SETTLE_SECONDS,
  SETTINGS_BATCH_SECONDS,
} from "../tools/contracts/develop-settings.js";
import { SUBJECT_BOX_SIDECAR_WAIT_SECONDS } from "../tools/contracts/photo-inspection.js";
import { METADATA_FILE_VERSION } from "../tools/contracts/import-export.js";
import { CROP_ARGUMENT_DEFAULTS } from "../develop/crop.js";
import { DRY_RUN_LIMITS } from "../tools/contracts/develop-presets.js";
import {
  AI_MASK_COMPUTE_WAIT_SECONDS,
  CATALOG_WRITE_WAIT_SECONDS,
  DEFAULT_PAGE_LIMIT,
  DEFAULT_PAGE_OFFSET,
  DISPLAYED_BOX_DECIMAL_PLACES,
  FRAME_CHANGED,
  MAX_BULK_PHOTO_IDS,
  WRITE_SETTLE_SECONDS,
} from "../tools/contracts/shared.js";
import {
  AUTO_CHANGE_WAIT_SECONDS,
  CROP_CLOSE_SECONDS,
  ENHANCE_SETTLE_WAIT_SECONDS,
  PANEL_STEADY_SECONDS,
  RESET_LANDING_WAIT_SECONDS,
} from "../tools/contracts/develop-operations.js";
import {
  DISTRACTING_PEOPLE_SECONDS,
  GENERATIVE_REMOVE_SECONDS,
  REFLECTION_REMOVAL_WAIT_SECONDS,
  SPOT_ARGUMENT_DEFAULTS,
} from "../tools/contracts/spots.js";
import { DAB_SPACING_IN_RADII, MASK_ARGUMENT_DEFAULTS, MAX_DABS_PER_STROKE } from "../tools/contracts/masks.js";
import {
  STYLE_SUMMARY_GROUP_BYTES,
  STYLE_SUMMARY_ISO_BANDS,
  STYLE_SUMMARY_MIN_RATING,
  STYLE_SUMMARY_PHOTO_LIMIT,
} from "../tools/contracts/style-summary.js";
import { SLIDESHOW_MINIMUM_TEXT, SLIDESHOW_STOP_HOLD_SECONDS } from "../tools/contracts/views.js";
import {
  COLOR_LABELS,
  LANDSCAPE_MASK_CATEGORIES,
  MASK_CURVE_CHANNELS,
  MASK_TYPES,
  PEOPLE_MASK_PARTS,
  PHOTO_FLAGS,
  POINT_COLOR,
  POINT_CURVE_MIN_PAIRS,
  PROCESS_VERSIONS,
  STRAIGHT_CURVE,
  PROFILE_UNIT,
  STORED_MASK_DECIMAL_PLACES,
  UPRIGHT_MODES,
  WARP_NEUTRALS,
} from "../tools/lightroom-tables.js";

type LuaValue = string | number | boolean | readonly LuaValue[] | { readonly [key: string]: LuaValue };

const IDENTIFIER = /^[A-Za-z_][A-Za-z0-9_]*$/;
const CONTRACT_FILE = "Contract.lua";

function render(value: LuaValue, indent: string): string {
  if (typeof value === "string") return JSON.stringify(value);
  if (typeof value === "number" || typeof value === "boolean") return String(value);
  const inner = `${indent}    `;
  if (Array.isArray(value)) {
    const items = value as readonly LuaValue[];
    if (items.every((item) => typeof item !== "object")) {
      return `{ ${items.map((item) => render(item, inner)).join(", ")} }`;
    }
    return `{\n${items.map((item) => `${inner}${render(item, inner)},\n`).join("")}${indent}}`;
  }
  const entries = Object.entries(value as { readonly [key: string]: LuaValue });
  const field = ([key, item]: [string, LuaValue]) =>
    `${IDENTIFIER.test(key) ? key : `[${JSON.stringify(key)}]`} = ${render(item, inner)}`;
  if (entries.every(([, item]) => typeof item !== "object")) {
    return `{ ${entries.map(field).join(", ")} }`;
  }
  return `{\n${entries.map((entry) => `${inner}${field(entry)},\n`).join("")}${indent}}`;
}

function dispatchMap(): Record<string, readonly [string, string]> {
  const actions = [...DISPATCHED_ACTIONS].sort((a, b) => a.name.localeCompare(b.name));
  return Object.fromEntries(
    actions.map(({ name, plugin }) => {
      const [module, fn] = plugin.split(".");
      return [name, [module, fn] as const];
    }),
  );
}

function contractTable(): { readonly [key: string]: LuaValue } {
  return {
    DISPATCH: dispatchMap(),
    FRAME_CHANGED,
    REFUSED_WHILE_CROPPING: DISPATCHED_ACTIONS.filter(
      ({ develop, closesCropTool }) => develop === "drives" && !closesCropTool,
    )
      .map(({ name }) => name)
      .sort(),
    DEVELOP_KEYS: DEVELOP_KEYS.map((key): LuaValue => ({
      name: key.name,
      kind: key.kind,
      ...(transfersStyle(key) ? { style: true } : {}),
      ...(key.kind === "number" && key.precision !== undefined ? { precision: key.precision } : {}),
      ...(key.kind === "curve" ? { extended: key.extended } : {}),
      ...(key.writtenWith ? { writtenWith: key.writtenWith } : {}),
      ...(key.derives ? { derives: [...key.derives] } : {}),
      ...(key.removes
        ? { removes: key.removes.map(({ value, keys, on }): LuaValue => ({ value, keys: [...keys], on })) }
        : {}),
    })),
    GRAY_MIXER_KEYS: TREATMENT_KEYS.black_and_white,
    WHITE_BALANCE_KEYS,
    LOCAL_KEYS: LOCAL_KEYS.map(({ range: _range, ...key }): LuaValue => key),
    EXPORT_SETTINGS: EXPORT_SETTINGS.map(({ name, type, values, rendering }): LuaValue => ({
      name,
      type,
      ...(values ? { values } : {}),
      ...(rendering ? { rendering } : {}),
    })),
    CATALOG_OVERWRITE_REFUSAL,
    EXPORT_FORMATS: EXPORT_FORMATS.map((format): LuaValue => ({ ...format })),
    HDR_OUTPUTS: HDR_OUTPUTS.map((output): LuaValue => ({ ...output })),
    HDR_OUTPUTS_TEXT,
    MASK_TYPES,
    MASK_ARGUMENT_DEFAULTS,
    MAX_DABS_PER_STROKE,
    DAB_SPACING_IN_RADII,
    SPOT_ARGUMENT_DEFAULTS,
    PEOPLE_MASK_PARTS,
    LANDSCAPE_MASK_CATEGORIES,
    MASK_CURVE_CHANNELS,
    STRAIGHT_CURVE,
    POINT_CURVE_MIN_PAIRS,
    PHOTO_FLAGS,
    COLOR_LABELS,
    PROCESS_VERSIONS,
    POINT_COLOR,
    POINT_COLORS_SETTLE_SECONDS,
    PROFILE_UNIT,
    UPRIGHT_MODES,
    WARP_NEUTRALS: WARP_NEUTRALS.map((warp): LuaValue => ({ ...warp })),
    GUIDED_UPRIGHT_EXPORTS,
    CROP_ARGUMENT_DEFAULTS,
    SUBJECT_BOX_SIDECAR_WAIT_SECONDS,
    DRY_RUN_LIMITS,
    DISPLAYED_BOX_DECIMAL_PLACES,
    PREVIEW_REPLY_RESERVE_SECONDS: BATCH_REPLY_RESERVE_MS / 1000,
    SAVED_SETTINGS_REPLY_RESERVE_SECONDS: SAVED_SETTINGS_REPLY_RESERVE_MS / 1000,
    SAVED_SETTINGS_DATA_BYTES,
    DETAIL_RENDER_FOLDER,
    DETAIL_RENDER_STALE_MS,
    DETAIL_RENDER,
    METADATA_FILE_VERSION,
    RENDER_COLOR_SPACE,
    EXPORT_JPEG_QUALITY_DEFAULT,
    SDR_JPEG_COLOR_SPACE,
    EXPORT_LOCK_STALE_SECONDS,
    LEFT_BY_EXPORT,
    DUPLICATE_PREVIEW_EDGE,
    WRITTEN_BEFORE_STOP,
    MAX_IMAGE_BYTES,
    DEFAULT_FILL_WARNING,
    EXPORT_PHOTO_RESERVE_SECONDS,
    RENDITION_JPEG_QUALITY,
    INTERNAL_RENDITION_EDGE,
    DEFAULT_PAGE_LIMIT,
    DEFAULT_PAGE_OFFSET,
    CATALOG_WRITE_WAIT_SECONDS,
    WRITE_SETTLE_SECONDS,
    SETTINGS_BATCH_SECONDS,
    AI_MASK_COMPUTE_WAIT_SECONDS,
    AUTO_CHANGE_WAIT_SECONDS,
    RESET_LANDING_WAIT_SECONDS,
    ENHANCE_SETTLE_WAIT_SECONDS,
    PANEL_STEADY_SECONDS,
    CROP_CLOSE_SECONDS,
    DISTRACTING_PEOPLE_SECONDS,
    REFLECTION_REMOVAL_WAIT_SECONDS,
    GENERATIVE_REMOVE_SECONDS,
    SLIDESHOW_MINIMUM_TEXT,
    SLIDESHOW_STOP_HOLD_SECONDS,
    STORED_MASK_DECIMAL_PLACES,
    STYLE_SUMMARY_MIN_RATING,
    STYLE_SUMMARY_PHOTO_LIMIT,
    STYLE_SUMMARY_ISO_BANDS,
    STYLE_SUMMARY_GROUP_BYTES,
    HEARTBEAT_INTERVAL_SECONDS,
    DEFAULT_REQUEST_PORT,
    DEFAULT_RESPONSE_PORT,
    MAX_BULK_PHOTO_IDS,
    VERSION,
  };
}

export type PluginIdentity = { readonly version: string; readonly build: string };

export function expectedIdentity(pluginDir: string): PluginIdentity {
  return { version: VERSION, build: pluginBuild(pluginDir, `return ${render(contractTable(), "")}\n`) };
}

export function renderContractLua(identity: PluginIdentity): string {
  return `return ${render({ ...contractTable(), BUILD: identity.build }, "")}\n`;
}

export function pluginBuild(pluginDir: string, contractBody: string): string {
  return treeDigest(pluginDir, (file) => file.endsWith(".lua") && file !== CONTRACT_FILE, contractBody);
}
