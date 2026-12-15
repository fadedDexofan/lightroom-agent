import type { ToolContract } from "./contract.js";
import { anyGiven, atLeastOneOf, MAX_BULK_PHOTO_IDS, photoIdArray } from "./shared.js";

const AI_REASON_MAX_LENGTH = 1024;

const AI_SCORE = { minimum: 0, maximum: 100 } as const;

export const aiReasonProperty = { type: "string", maxLength: AI_REASON_MAX_LENGTH };

const locationProperties = {
  sublocation: {
    type: "string",
    description: "Sublocation: a venue, landmark or neighbourhood (e.g. 'Sydney Opera House')",
  },
  city: { type: "string", description: "City" },
  state_province: { type: "string", description: "State or province" },
  country: { type: "string", description: "Country name" },
  iso_country_code: {
    type: "string",
    description: "ISO 3166 country code (e.g. 'US', 'AU')",
  },
};

const metadataProperties = {
  title: { type: "string", description: "Title" },
  caption: { type: "string", description: "Caption (IPTC description)" },
  headline: { type: "string", description: "Headline" },
  creator: { type: "string", description: "Creator (photographer)" },
  copyright: { type: "string", description: "Copyright notice, e.g. '© 2026 Jane Doe'" },
  rights_usage_terms: { type: "string", description: "Rights usage terms" },
  copyright_info_url: { type: "string", description: "Copyright info URL, e.g. a licensing page" },
  creator_url: { type: "string", description: "Creator's website (IPTC creator contact info)" },
  alt_text: { type: "string", description: "Short accessibility description" },
  extended_description: { type: "string", description: "Extended accessibility description" },
};

export const METADATA_TOOLS: readonly ToolContract[] = [
  {
    name: "set_gps",
    toolset: "core",
    title: "Set GPS",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    run: { plugin: "catalog/HandlerMetadata.setGps" },
    rules: [
      {
        text: "altitude cannot be combined with clear_altitude",
        holds: (args) => args.altitude === undefined || args.clear_altitude !== true,
      },
    ],
    description:
      "Replace GPS coordinates in decimal degrees. Altitude stays unless altitude or clear_altitude is given. Returns updated (photos written); unknown IDs are not_found.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        latitude: {
          type: "number",
          minimum: -90,
          maximum: 90,
          description: "Latitude in decimal degrees (north positive)",
        },
        longitude: {
          type: "number",
          minimum: -180,
          maximum: 180,
          description: "Longitude in decimal degrees (east positive)",
        },
        altitude: {
          type: "number",
          minimum: -20000,
          maximum: 100000,
          description: "Altitude in metres (optional)",
        },
        clear_altitude: {
          type: "boolean",
          description: "Remove the photos' altitude (default false). Cannot be combined with altitude.",
        },
      },
      required: ["photo_ids", "latitude", "longitude"],
    },
  },
  {
    name: "set_location",
    toolset: "core",
    title: "Set location",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    run: { plugin: "catalog/HandlerMetadata.setLocation" },
    rules: [atLeastOneOf(locationProperties)],
    description:
      "Set IPTC location fields from get_photo_metadata. Omitted fields stay, empty strings clear. GPS stays (use set_gps). Returns updated (photos written) and fields; unknown IDs are not_found.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        ...locationProperties,
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "set_metadata",
    toolset: "core",
    title: "Set metadata",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    run: { plugin: "catalog/HandlerMetadata.setMetadata" },
    rules: [atLeastOneOf(metadataProperties)],
    description:
      "Set IPTC text from get_photo_metadata. Omitted fields stay, empty strings clear. Copyright status is unwritable. Returns updated (photos written) and fields; unknown IDs are not_found.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        ...metadataProperties,
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "set_ai_metadata",
    toolset: "core",
    title: "Set AI metadata",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    run: { plugin: "catalog/HandlerAiMetadata.setAiMetadata" },
    description: `Store an AI score and reason in private per-photo plug-in metadata in this catalog. Provide score, reason or both. Score is an integer from ${AI_SCORE.minimum} to ${AI_SCORE.maximum}; reason is at most ${AI_REASON_MAX_LENGTH} characters. Omitted fields stay unchanged; an empty string clears a field. Does not change IPTC, XMP, keywords, or export metadata. Returns updated (photos written); unknown IDs are not_found.`,
    rules: [{ text: "give score or reason", holds: anyGiven("score", "reason") }],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        score: { oneOf: [{ type: "integer", ...AI_SCORE }, { const: "" }] },
        reason: aiReasonProperty,
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "get_ai_metadata",
    toolset: "core",
    title: "Get AI metadata",
    annotations: { readOnlyHint: true, openWorldHint: false },
    run: { plugin: "catalog/HandlerAiMetadata.getAiMetadata" },
    description: `Read private per-photo AI scores and reasons in one batch (up to ${MAX_BULK_PHOTO_IDS} IDs or paths). Returns photos with photo_id, numeric score and reason, one per distinct photo; unset fields are omitted. Unknown IDs are not_found.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: { photo_ids: photoIdArray("Array of photo IDs or file paths") },
      required: ["photo_ids"],
    },
  },
  {
    name: "get_catalog_info",
    toolset: "core",
    title: "Get catalog info",
    annotations: { readOnlyHint: true, openWorldHint: false },
    run: { plugin: "catalog/HandlerCatalogInfo.get" },
    description:
      "Which catalog Lightroom has open, and which Lightroom runs it: the catalog's absolute path, its name (the file name without its extension), and lightroom, the version with the build when Lightroom reports one. Check it before writing. Commits no slider change pending in Develop.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {},
    },
  },
];
