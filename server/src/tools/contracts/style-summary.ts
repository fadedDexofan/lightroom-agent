import type { ToolContract } from "./contract.js";
import { PLUGIN_ENCODED_BYTES } from "./shared.js";

export const STYLE_SUMMARY_MIN_RATING = 4;

export const STYLE_SUMMARY_PHOTO_LIMIT = 200;

export const STYLE_SUMMARY_GROUP_BYTES = 5900;

const ISO_BAND_TOPS = [400, 1600, 6400];

export const STYLE_SUMMARY_ISO_BANDS = [
  ...ISO_BAND_TOPS.map((max, index) => ({ max, label: `${index ? ISO_BAND_TOPS[index - 1] + 1 : 1}-${max}` })),
  { label: `${ISO_BAND_TOPS[ISO_BAND_TOPS.length - 1] + 1}+` },
];

export const STYLE_SUMMARY_TOOLS: readonly ToolContract[] = [
  {
    name: "summarize_develop_settings",
    toolset: "develop",
    title: "Summarize develop settings",
    annotations: { readOnlyHint: true, openWorldHint: false },
    develop: "reads",
    run: { plugin: "develop/HandlerStyleSummary.summarize" },
    description: `Summarize numeric Develop settings by camera model and ISO (${STYLE_SUMMARY_ISO_BANDS.map(({ label }) => label).join(", ")}, unknown). Select rating >= min_rating (default ${STYLE_SUMMARY_MIN_RATING}; 0=all); exported_only requires raw isExported true. Reads at most max_photos settings (default/max ${STYLE_SUMMARY_PHOTO_LIMIT}); export filtering batches flags for all rating matches. Returns count and SDK-key median/min/max per group, scanned/matched/truncated. Excludes crop, perspective, Temperature/Tint, nonfinite/nonnumeric/all-zero settings. A warning per group names unavailable keys and counts their missing samples. Statistics use the available samples. Alphabetical keys fill each group up to ${STYLE_SUMMARY_GROUP_BYTES} ${PLUGIN_ENCODED_BYTES}; settings_omitted counts size exclusions. Read-only.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        min_rating: {
          type: "integer",
          minimum: 0,
          maximum: 5,
          default: STYLE_SUMMARY_MIN_RATING,
          description: "Minimum star rating, inclusive",
        },
        exported_only: {
          type: "boolean",
          default: false,
          description:
            "Require a photo Lightroom marks exported (raw isExported) as well as the minimum rating. The mark comes from an export of the photo itself, by export_photos or in Lightroom, and stays from earlier exports; render_photo, get_photo_detail, get_subject_box and apply_guided_upright never set it",
        },
        max_photos: {
          type: "integer",
          minimum: 1,
          maximum: STYLE_SUMMARY_PHOTO_LIMIT,
          default: STYLE_SUMMARY_PHOTO_LIMIT,
          description: "Maximum photos whose Develop settings are read",
        },
      },
    },
  },
];
