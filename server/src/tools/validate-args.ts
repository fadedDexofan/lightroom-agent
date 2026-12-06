import { Ajv, type ErrorObject, type ValidateFunction } from "ajv";
import { DEVELOP_KEYS } from "../develop/develop-keys.js";
import { PROFILE_UNIT } from "./lightroom-tables.js";
import { TOOL_CONTRACTS } from "./tool-contracts.js";
import type { ToolArgs, ToolContract } from "./contracts/contract.js";
import { PHOTO_ID_PATTERN } from "./contracts/shared.js";

const ajv = new Ajv({ strict: false, allErrors: true, verbose: true });

export interface CheckedContract {
  contract: ToolContract;
  validate: ValidateFunction;
}

export const CHECKED_CONTRACTS: ReadonlyMap<string, CheckedContract> = new Map(
  TOOL_CONTRACTS.map((contract) => [contract.name, { contract, validate: ajv.compile(contract.inputSchema) }]),
);

const RENAMED: Readonly<Record<string, readonly string[]>> = {
  photo_id: ["photo_ids"],
  target_ids: ["photo_ids"],
  source_id: ["source_photo_id", "reference_photo_id"],
  reference_id: ["reference_photo_id", "source_photo_id"],
  "copy_sample_from.photo_id": ["source_photo_id"],
  "photos.photo_ids": ["photo_id"],
};

const BATCH_MASK_TYPES = (
  TOOL_CONTRACTS.find((contract) => contract.name === "create_mask_batch")?.inputSchema.properties as
    | { type?: { enum?: unknown[] } }
    | undefined
)?.type?.enum;

const PLURAL_SIBLING: Readonly<Record<string, { name: string; takes: (args: ToolArgs) => boolean }>> = {
  get_photo_preview: { name: "get_photo_previews", takes: () => true },
  set_develop_settings: { name: "set_develop_settings_batch", takes: () => true },
  create_mask: { name: "create_mask_batch", takes: (args) => BATCH_MASK_TYPES?.includes(args.type) === true },
};

const PROFILE_KEYS = new Set(["CameraProfile", "CameraProfileDigest", "Look", "ProfileAmount"]);

const SHOWN_REPEATED_PATHS = 3;

type ShowPath = (segments: readonly string[]) => string;

const isIndex = (segment: string) => /^\d+$/.test(segment);

const dotted: ShowPath = (segments) => segments.join(".");

const indexesHidden: ShowPath = (segments) =>
  segments.map((segment, at) => (isIndex(segment) ? "[*]" : at === 0 ? segment : `.${segment}`)).join("");

function renameHint(field: string, property: string, offered: Record<string, unknown>): string {
  if (PROFILE_KEYS.has(property) && DEVELOP_KEYS.some((key) => key.name in offered)) return ": use set_profile";
  const parents = field.split(".").filter((part) => part !== "" && !isIndex(part));
  const renamed = RENAMED[[...parents, property].join(".")]?.find((name) => name in offered);
  return renamed ? `: use ${renamed}` : "";
}

function alternative(schema: unknown): string {
  const {
    type,
    enum: values,
    minimum,
    maximum,
  } = (schema ?? {}) as {
    type?: string;
    enum?: unknown[];
    minimum?: number;
    maximum?: number;
  };
  if (values) return values.map((value) => JSON.stringify(value)).join(", ");
  if (type === "number" && minimum !== undefined && maximum !== undefined) {
    return `a number between ${minimum} and ${maximum}`;
  }
  return type ? `a ${type}` : "a valid value";
}

function describe(tool: string, args: ToolArgs, error: ErrorObject, show: ShowPath): { path: string; text: string } {
  const segments = error.instancePath.split("/").slice(1);
  const field = dotted(segments);
  const shown = show(segments);
  const params = error.params as { additionalProperty?: string; type?: string[]; allowedValues?: unknown[] };
  const property = params.additionalProperty;
  if (property !== undefined) {
    const offered = (error.parentSchema as { properties?: Record<string, unknown> } | undefined)?.properties ?? {};
    const path = shown ? `${shown}.${property}` : property;
    const empty = property === "" ? " (an empty name)" : "";
    return { path, text: `unknown property "${path}"${empty}${renameHint(field, property, offered)}` };
  }
  let what: string;
  if ((error.parentSchema as { pattern?: string } | undefined)?.pattern === PHOTO_ID_PATTERN) {
    what = "must be a photo ID (an integer from 1 without a leading zero) or an absolute file path";
  } else if (error.keyword === "oneOf" || error.keyword === "anyOf") {
    const options = [...(error.schema as { enum?: unknown[] }[])]
      .sort((left, right) => Number(Boolean(right.enum)) - Number(Boolean(left.enum)))
      .map(alternative);
    what = `must be ${options.join(", or ")}`;
  } else if (error.keyword === "enum" && params.allowedValues) {
    what = `must be one of ${params.allowedValues.map((value) => JSON.stringify(value)).join(", ")}`;
    if (params.allowedValues.includes(PROFILE_UNIT) && PROFILE_KEYS.has(String(error.data))) {
      what += `; use "${PROFILE_UNIT}" to copy the profile`;
    }
  } else if (Array.isArray(params.type)) {
    what = `must be ${params.type.join(" or ")}`;
  } else if (error.keyword === "maxItems" && field === "photo_ids" && PLURAL_SIBLING[tool]?.takes(args)) {
    what = `${error.message}; use ${PLURAL_SIBLING[tool].name} for several photos`;
  } else {
    what = error.message ?? "is invalid";
  }
  return { path: shown, text: shown ? `${shown} ${what}` : what };
}

function problems(tool: string, args: ToolArgs, errors: ErrorObject[]): string[] {
  const combined = new Set(
    errors.filter((error) => error.keyword === "oneOf" || error.keyword === "anyOf").map((error) => error.instancePath),
  );
  const repeated = new Map<string, Map<string, string>>();
  for (const error of errors) {
    if (error.keyword !== "oneOf" && error.keyword !== "anyOf" && combined.has(error.instancePath)) continue;
    const { text: pattern } = describe(tool, args, error, indexesHidden);
    const { path, text } = describe(tool, args, error, dotted);
    repeated.set(pattern, (repeated.get(pattern) ?? new Map()).set(path, text));
  }
  return [...repeated].map(([pattern, texts]) => {
    if (texts.size === 1) return [...texts.values()][0];
    const first = [...texts.keys()].slice(0, SHOWN_REPEATED_PATHS).join(", ");
    return `${pattern} (${texts.size} paths, first: ${first})`;
  });
}

export function validateToolArgs({ contract, validate }: CheckedContract, args: ToolArgs): string | null {
  if (!validate(args)) {
    return `Invalid arguments for ${contract.name}: ${problems(contract.name, args, validate.errors ?? []).join("; ")}`;
  }
  const broken = (contract.rules ?? []).find((rule) => !rule.holds(args));
  if (!broken) return null;
  const where = broken.where?.(args);
  return `Invalid arguments for ${contract.name}: ${broken.text}${where ? ` (${where})` : ""}`;
}
