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
  EXPORT_SETTINGS,
  HDR_OUTPUTS,
  HDR_OUTPUTS_TEXT,
} from "../export/export-settings.js";
import { MAX_IMAGE_BYTES } from "../export/preview-sizes.js";
import { DETAIL_RENDER_FOLDER } from "../tools/tool-result.js";
import { DETAIL_RENDER_STALE_MS } from "../tools/tool-durations.js";
import {
  DEFAULT_FILL_WARNING,
  EXPORT_PHOTO_RESERVE_SECONDS,
  INTERNAL_RENDITION_EDGE,
  RENDITION_JPEG_QUALITY,
} from "../export/photo-render.js";
import { HEARTBEAT_INTERVAL_SECONDS } from "./plugin-liveness.js";
import { DEFAULT_REQUEST_PORT, DEFAULT_RESPONSE_PORT } from "./ports.js";
import { BATCH_REPLY_RESERVE_MS, SAVED_SETTINGS_REPLY_RESERVE_MS } from "../tools/input-batch.js";
import { VERSION } from "../version.js";
import { DISPATCHED_ACTIONS } from "../tools/tool-contracts.js";
import { SETTINGS_BATCH_SECONDS } from "../tools/contracts/develop-settings.js";
import {
  AI_MASK_COMPUTE_WAIT_SECONDS,
  CATALOG_WRITE_WAIT_SECONDS,
  DEFAULT_PAGE_LIMIT,
  FRAME_CHANGED,
  MAX_BULK_PHOTO_IDS,
} from "../tools/contracts/shared.js";
import {
  AUTO_CHANGE_WAIT_SECONDS,
  ENHANCE_SETTLE_WAIT_SECONDS,
  RESET_LANDING_WAIT_SECONDS,
} from "../tools/contracts/develop-operations.js";
import {
  DISTRACTING_PEOPLE_SECONDS,
  GENERATIVE_REMOVE_SECONDS,
  REFLECTION_REMOVAL_WAIT_SECONDS,
} from "../tools/contracts/spots.js";
import { MASK_ARGUMENT_DEFAULTS } from "../tools/contracts/masks.js";
import { STYLE_SUMMARY_MIN_RATING, STYLE_SUMMARY_PHOTO_LIMIT } from "../tools/contracts/style-summary.js";
import { SLIDESHOW_MINIMUM_TEXT, SLIDESHOW_STOP_HOLD_SECONDS } from "../tools/contracts/views.js";
import {
  COLOR_LABELS,
  LANDSCAPE_MASK_CATEGORIES,
  MASK_CURVE_CHANNELS,
  MASK_TYPES,
  PEOPLE_MASK_PARTS,
  PHOTO_FLAGS,
  POINT_COLOR,
  PROCESS_VERSIONS,
  PROFILE_UNIT,
  STORED_MASK_DECIMAL_PLACES,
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
      ...(transfersStyle(key) ? { style: true } : {}),
      ...(key.kind === "number" && key.precision !== undefined ? { precision: key.precision } : {}),
      ...(key.kind === "curve" ? { extended: key.extended } : {}),
      ...(key.writtenWith ? { writtenWith: key.writtenWith } : {}),
      ...(key.derives ? { derives: [...key.derives] } : {}),
      ...(key.removes ? { removes: { value: key.removes.value, keys: [...key.removes.keys] } } : {}),
    })),
    TREATMENT_KEYS,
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
    PEOPLE_MASK_PARTS,
    LANDSCAPE_MASK_CATEGORIES,
    MASK_CURVE_CHANNELS,
    PHOTO_FLAGS,
    COLOR_LABELS,
    PROCESS_VERSIONS,
    POINT_COLOR,
    PROFILE_UNIT,
    PREVIEW_REPLY_RESERVE_SECONDS: BATCH_REPLY_RESERVE_MS / 1000,
    SAVED_SETTINGS_REPLY_RESERVE_SECONDS: SAVED_SETTINGS_REPLY_RESERVE_MS / 1000,
    DETAIL_RENDER_FOLDER,
    DETAIL_RENDER_STALE_MS,
    MAX_IMAGE_BYTES,
    DEFAULT_FILL_WARNING,
    EXPORT_PHOTO_RESERVE_SECONDS,
    RENDITION_JPEG_QUALITY,
    INTERNAL_RENDITION_EDGE,
    DEFAULT_PAGE_LIMIT,
    CATALOG_WRITE_WAIT_SECONDS,
    SETTINGS_BATCH_SECONDS,
    AI_MASK_COMPUTE_WAIT_SECONDS,
    AUTO_CHANGE_WAIT_SECONDS,
    RESET_LANDING_WAIT_SECONDS,
    ENHANCE_SETTLE_WAIT_SECONDS,
    DISTRACTING_PEOPLE_SECONDS,
    REFLECTION_REMOVAL_WAIT_SECONDS,
    GENERATIVE_REMOVE_SECONDS,
    SLIDESHOW_MINIMUM_TEXT,
    SLIDESHOW_STOP_HOLD_SECONDS,
    STORED_MASK_DECIMAL_PLACES,
    STYLE_SUMMARY_MIN_RATING,
    STYLE_SUMMARY_PHOTO_LIMIT,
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
