import { COLOR_LABEL_NAMES, PHOTO_FLAG_NAMES, STAR_RATING } from "../lightroom-tables.js";
import type { ToolContract } from "./contract.js";
import { aiReasonProperty } from "./metadata.js";
import { anyGiven, stringArray, photoIdArray, pagingProperties } from "./shared.js";

const MAX_REMOVE_PHOTO_IDS = 100;

const MAX_KEYWORDS = 1000;

const keywordReference = {
  type: "string",
  pattern: "\\S",
  description: "Keyword from list_keywords: a unique plain name or a 'Parent|Child' path",
};

const synonymList = (description: string) => ({
  type: "array",
  items: { type: "string", pattern: "\\S" },
  minItems: 1,
  description,
});

export const ORGANIZATION_TOOLS: readonly ToolContract[] = [
  {
    name: "set_keywords",
    toolset: "core",
    title: "Set keywords",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    run: { plugin: "catalog/HandlerOrganization.setKeywords" },
    rules: [{ text: "give add_keywords or remove_keywords", holds: anyGiven("add_keywords", "remove_keywords") }],
    description:
      "Add/remove keyword names or parent-first '|' paths from list_keywords, ignoring case. Missing names create top-level keywords; paths create missing levels unless create_missing=false. Returns updated (photos written); unknown IDs are not_found; a call matching no photo creates no keyword.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        add_keywords: stringArray("Keywords to add: plain names or 'Parent|Child' hierarchy paths", MAX_KEYWORDS),
        remove_keywords: stringArray(
          "Keywords to remove: a plain name removes every keyword with that name, a 'Parent|Child' path removes only that one",
          MAX_KEYWORDS,
        ),
        create_missing: {
          type: "boolean",
          description:
            "Default true. When false, nothing is created: every keyword to add must already exist, a plain name must match exactly one keyword anywhere in the hierarchy, and the call fails without changing anything if any keyword is unknown or ambiguous.",
        },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "remove_keyword_subtree",
    toolset: "core",
    title: "Remove keyword subtree",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    run: { plugin: "catalog/HandlerOrganization.removeKeywordSubtree" },
    rules: [
      {
        text: "give photo_ids or catalog_wide true, not both",
        holds: (args) => (args.catalog_wide === true) !== (args.photo_ids !== undefined),
      },
    ],
    description:
      "Detach a parent keyword and every descendant from photo_ids, or all tagged photos with catalog_wide=true. Matches paths ignoring case; unknown parent fails unchanged. Preserves unrelated and same-named keywords elsewhere. Keyword nodes stay in the catalog and list_keywords. Use a dedicated parent such as 'AI Keywords' with set_keywords to undo a tagging batch. Returns updated (photos changed) and removed (keyword assignments removed); unknown IDs are not_found.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        parent: {
          type: "string",
          pattern: "\\S",
          description: "Parent-first keyword path, for example 'AI Keywords' or 'Tags|AI Keywords'",
        },
        photo_ids: photoIdArray("Photos to detach the subtree from; omit when catalog_wide is true"),
        catalog_wide: {
          type: "boolean",
          description: "Explicitly detach the subtree from every photo in the catalog; cannot accompany photo_ids",
        },
      },
      required: ["parent"],
    },
  },
  {
    name: "list_keywords",
    toolset: "core",
    title: "List keywords",
    annotations: { readOnlyHint: true, openWorldHint: false },
    run: { plugin: "catalog/HandlerKeywords.listKeywords" },
    description:
      "List paginated parent-first keyword paths ('Places|Europe|Paris'), synonyms and include_on_export (paginated). Pass paths to set_keywords; narrow large trees with parent/query or request paths_only.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        parent: {
          type: "string",
          pattern: "\\S",
          description: "Only list keywords below this keyword path (optional)",
        },
        query: {
          type: "string",
          pattern: "\\S",
          description: "Only list keywords whose name or a synonym contains this text, ignoring case (optional)",
        },
        paths_only: {
          type: "boolean",
          description: "Return each keyword as just its path string instead of an object (default false)",
        },
        ...pagingProperties("keywords"),
      },
    },
  },
  {
    name: "rename_keyword",
    toolset: "core",
    title: "Rename keyword",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    run: { plugin: "catalog/HandlerKeywords.renameKeyword" },
    description:
      "Rename in place; tagged photos update, parent/children/synonyms stay. Case-insensitive sibling conflicts fail; case-only renames work. Returns old_path, new_path and photo_count.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        keyword: keywordReference,
        new_name: {
          type: "string",
          pattern: "^[^|]*[^|\\s][^|]*$",
          description: "New name for that keyword (a single name, not a path: no '|')",
        },
      },
      required: ["keyword", "new_name"],
    },
  },
  {
    name: "set_keyword_synonyms",
    toolset: "core",
    title: "Set keyword synonyms",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    run: { plugin: "catalog/HandlerKeywords.setKeywordSynonyms" },
    rules: [{ text: "give add or remove", holds: anyGiven("add", "remove") }],
    description:
      "Add and remove one keyword's synonyms, matched ignoring case; name, parent, children and photos stay. Entries are trimmed; an add it already has or repeats, or a remove it lacks, is skipped and named in a warning; a synonym in both lists fails unchanged. Returns path and synonyms as read back.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        keyword: keywordReference,
        add: synonymList("Synonyms to add"),
        remove: synonymList("Synonyms to remove"),
      },
      required: ["keyword"],
    },
  },
  {
    name: "undo_last_step",
    toolset: "core",
    title: "Undo last step",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    develop: "settings",
    run: { plugin: "catalog/HandlerUndo.undoLastStep" },
    description:
      "Undo one shared Lightroom history step (confirm:true), including a user/other plug-in action after your edit. Ownership is unknown: call only if undoing the current last step is acceptable. Lightroom can merge recent plug-in writes, even across photos, into one step. Returns undone, can_undo and message.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        confirm: {
          type: "boolean",
          const: true,
          description: "Accept undoing the latest step in Lightroom's shared history",
        },
      },
      required: ["confirm"],
    },
  },
  {
    name: "set_rating_and_flag",
    toolset: "core",
    alwaysLoad: true,
    title: "Set rating and flag",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    run: { plugin: "catalog/HandlerOrganization.setRatingAndFlag" },
    description:
      "Set rating, flag, or both in one write, with an optional reason stored in the same write as set_ai_metadata stores it (private plug-in metadata; get_ai_metadata reads it; an empty string clears it; omitted, it stays). Returns updated (photos written); unknown IDs are not_found; get_photo_metadata and photo rows report rating (0 = unrated) and flag in the same values.",
    rules: [{ text: "give rating or flag", holds: anyGiven("rating", "flag") }],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        rating: {
          type: "integer",
          description: `Star rating (${STAR_RATING.minimum}-${STAR_RATING.maximum}); supply rating, flag, or both`,
          ...STAR_RATING,
        },
        flag: {
          type: "string",
          enum: [...PHOTO_FLAG_NAMES],
          description: "pick, reject, or none (unflagged)",
        },
        reason: {
          ...aiReasonProperty,
          description: "Why, stored as set_ai_metadata's reason on every listed photo",
        },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "set_color_label",
    toolset: "core",
    title: "Set color label",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    run: { plugin: "catalog/HandlerOrganization.setColorLabel" },
    description:
      "Set color_label, or none to clear it; get_photo_metadata and photo rows report color_label under the same name and values, so a value read writes back as is; an unlabelled photo reads none. Returns updated (photos written); unknown IDs are not_found.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        color_label: {
          type: "string",
          enum: [...COLOR_LABEL_NAMES],
          description: "Color name, or none to clear the label",
        },
      },
      required: ["photo_ids", "color_label"],
    },
  },
  {
    name: "remove_photos_from_catalog",
    toolset: "core",
    title: "Remove photos from catalog",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    duration: "long",
    develop: "drives",
    run: { plugin: "catalog/HandlerRemoveFromCatalog.removePhotos" },
    description: `Remove up to ${MAX_REMOVE_PHOTO_IDS} IDs/paths from catalog, losing catalog edits/metadata; files remain on disk (confirm:true). Include every virtual copy with its master; a photo in a collapsed stack is refused until the stack is expanded in Lightroom; a path shared with copies is refused; use numeric IDs. Deduplicates; returns removed; unknown IDs are not_found. Opens Library grid on the photos' folders (else All Photographs), then restores the module, sources and surviving selection. Library stays in grid view. If removal is unconfirmed, the view stays on the removal selection because Lightroom may still act on it. Check the catalog before changing the selection or taking another action. An unknown result names any missing master, sibling copy or previously selected photo outside the removal.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: {
          ...photoIdArray("Photo IDs or file paths to remove from the catalog"),
          maxItems: MAX_REMOVE_PHOTO_IDS,
        },
        confirm: {
          type: "boolean",
          enum: [true],
          description: "Explicit consent to lose these photos' catalog edits and metadata",
        },
      },
      required: ["photo_ids", "confirm"],
    },
  },
];
