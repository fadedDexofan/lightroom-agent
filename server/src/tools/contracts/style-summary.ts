import type { ToolContract } from "./contract.js";

export const STYLE_SUMMARY_MIN_RATING = 4;

export const STYLE_SUMMARY_PHOTO_LIMIT = 200;

export const STYLE_SUMMARY_TOOLS: readonly ToolContract[] = [
  {
    name: "summarize_develop_settings",
    toolset: "develop",
    title: "Summarize develop settings",
    annotations: { readOnlyHint: true, openWorldHint: false },
    develop: "reads",
    run: { plugin: "develop/HandlerStyleSummary.summarize" },
    description: `Summarize numeric Develop settings by camera model and ISO (1-400, 401-1600, 1601-6400, 6401+, unknown). Select rating >= min_rating (default ${STYLE_SUMMARY_MIN_RATING}; 0=all); exported_only requires raw isExported true. Reads at most max_photos settings (default/max ${STYLE_SUMMARY_PHOTO_LIMIT}); export filtering batches flags for all rating matches. Returns count and SDK-key median/min/max per group, scanned/matched/truncated. Excludes crop, perspective, Temperature/Tint, nonfinite/nonnumeric/all-zero settings. A warning per group names unavailable keys and counts their missing samples. Statistics use the available samples. Alphabetical keys fill 6000 characters/group; settings_omitted counts size exclusions. Read-only.`,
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
            "Require an exported photo as well as the minimum rating; get_photo_detail, get_subject_box, apply_guided_upright and the export route of render_photo mark their photos exported too",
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
