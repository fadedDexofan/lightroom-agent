import type { ToolContract } from "./contract.js";
import {
  DEFAULT_PAGE_LIMIT,
  anyGiven,
  searchDateRules,
  photoIdArray,
  collectionNameSchema,
  PHOTO_ROW_FIELDS,
  searchFilterProperties,
  pagingProperties,
} from "./shared.js";

export const FOLDER_AND_COLLECTION_TOOLS: readonly ToolContract[] = [
  {
    name: "list_folders",
    toolset: "core",
    title: "List folders",
    annotations: { readOnlyHint: true, openWorldHint: false },
    run: { plugin: "catalog/HandlerFolders.listFolders" },
    description: `List catalog folders in tree order as a paginated flat list of full paths, names and photo_count (direct photos only, excluding subfolders). Default limit ${DEFAULT_PAGE_LIMIT}.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        ...pagingProperties("folders"),
      },
    },
  },
  {
    name: "get_folder_photos",
    toolset: "core",
    title: "Get folder photos",
    annotations: { readOnlyHint: true, openWorldHint: false },
    run: { plugin: "catalog/HandlerFolders.getFolderPhotos" },
    description:
      "List photos in a catalog folder by its full path from list_folders (paginated). Subfolders are excluded by default.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        folder_path: { type: "string", minLength: 1, description: "Full folder path from list_folders" },
        include_subfolders: { type: "boolean", description: "Include photos in subfolders (default false)" },
        ...pagingProperties("photos"),
      },
      required: ["folder_path"],
    },
  },
  {
    name: "list_collections",
    toolset: "core",
    title: "List collections",
    annotations: { readOnlyHint: true, openWorldHint: false },
    run: { plugin: "catalog/HandlerCollections.listCollections" },
    description:
      "List all collections in the catalog (paginated): name (the path through collection sets that the collection tools take), is_smart and photo_count.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        ...pagingProperties("collections"),
      },
    },
  },
  {
    name: "create_collection",
    toolset: "core",
    title: "Create collection",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    run: { plugin: "catalog/HandlerCollections.createCollection" },
    description: "Create a collection; returns its path.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        name: { type: "string", pattern: "\\S", description: "Collection name" },
        parent: {
          type: "string",
          description:
            "Parent collection set path (optional), levels separated by ' / ' as in list_collections (e.g. 'Trips / 2026'). Missing sets are created; existing ones are reused, matching names ignoring case as Lightroom does. Omit it for a top-level collection; an empty level or a level with leading or trailing spaces or slashes is rejected.",
        },
      },
      required: ["name"],
    },
  },
  {
    name: "create_smart_collection",
    toolset: "core",
    title: "Create smart collection",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    run: { plugin: "catalog/HandlerCollections.createSmartCollection" },
    description:
      "Save intersecting search_photos filters as an auto-updating smart collection; at least one filter. Creates missing parent sets; rejects existing sibling names. Returns its path.",
    rules: [
      { text: "give at least one search filter", holds: anyGiven(...Object.keys(searchFilterProperties)) },
      ...searchDateRules,
    ],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        name: { type: "string", pattern: "\\S", description: "Smart collection name" },
        parent: {
          type: "string",
          description: "Parent collection set path, with levels separated by ' / ' (e.g. 'Trips / 2026')",
        },
        ...searchFilterProperties,
      },
      required: ["name"],
    },
  },
  {
    name: "add_to_collection",
    toolset: "core",
    title: "Add to collection",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    run: { plugin: "catalog/HandlerCollections.addToCollection" },
    description:
      "Add photos to a regular collection; a smart collection is refused. Returns added (the photos that were not members and are now) and already_in_collection (ids of photos that were members already, left as they were); unknown IDs are not_found.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        collection_name: collectionNameSchema,
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
      },
      required: ["collection_name", "photo_ids"],
    },
  },
  {
    name: "get_collection_photos",
    toolset: "core",
    title: "Get collection photos",
    annotations: { readOnlyHint: true, openWorldHint: false },
    run: { plugin: "catalog/HandlerCollections.getCollectionPhotos" },
    description:
      "List the photos in a collection, regular or smart (paginated). Use a path from list_collections when names repeat; an ambiguous bare name is rejected.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        include_path: { type: "boolean", description: PHOTO_ROW_FIELDS },
        collection_name: collectionNameSchema,
        ...pagingProperties("photos"),
      },
      required: ["collection_name"],
    },
  },
  {
    name: "remove_from_collection",
    toolset: "core",
    title: "Remove from collection",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    run: { plugin: "catalog/HandlerCollections.removeFromCollection" },
    description:
      "Remove photos from a regular collection; catalog and other memberships stay. Returns removed (unique members) and not_in_collection (photo_ids that were not members); unknown IDs are not_found.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        collection_name: collectionNameSchema,
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
      },
      required: ["collection_name", "photo_ids"],
    },
  },
  {
    name: "delete_collection",
    toolset: "core",
    title: "Delete collection",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    run: { plugin: "catalog/HandlerCollections.deleteCollection" },
    description: "Delete a collection; photos stay in the catalog. Returns photo_count, the photos it held.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        collection_name: collectionNameSchema,
      },
      required: ["collection_name"],
    },
  },
  {
    name: "delete_collection_set",
    toolset: "core",
    title: "Delete collection set",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    run: { plugin: "catalog/HandlerCollections.deleteCollectionSet" },
    description:
      "Delete a collection set by its path; photos stay in the catalog. A set holding collections or sets is refused, deleting nothing, unless with_contents is true, which deletes everything inside it. If the set or any set or collection inside it is added, removed, replaced or renamed between listing and deleting, nothing is deleted and the call is refused. Returns deleted_sets (paths, the set first) and deleted_collections (name, is_smart, and photo_count, read before the delete, as list_collections lists them).",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        path: {
          type: "string",
          pattern: "\\S",
          description:
            "Collection set path, levels separated by ' / ' as in list_collections names (e.g. 'Trips / 2026'), matching names ignoring case as Lightroom does. An empty set holds no collection, so list_collections does not show it.",
        },
        with_contents: {
          type: "boolean",
          description: "Default false. When true, the collections and sets inside the set are deleted with it.",
        },
      },
      required: ["path"],
    },
  },
];
