import { resolveFileNames } from "../../catalog/file-names.js";
import { type ToolContract, serverTool } from "./contract.js";
import {
  searchDateRules,
  PHOTO_ROW_FIELDS,
  searchFilterProperties,
  pagingProperties,
  BATCH_START_LIMIT,
  BULK_FOLDER_PROPERTIES,
  bulkFolderIsAbsolute,
  BULK_FILES,
} from "./shared.js";

const MAX_FILE_NAMES = 1000;

export const SEARCH_TOOLS: readonly ToolContract[] = [
  {
    name: "search_photos",
    toolset: "core",
    alwaysLoad: true,
    title: "Search photos",
    annotations: { readOnlyHint: true, openWorldHint: false },
    run: { plugin: "catalog/HandlerSearch.searchPhotos" },
    rules: searchDateRules,
    description:
      "Search photos using intersecting Library filters (paginated): filename, keywords, rating, capture date, camera, lens, ISO, focal length, flag, color label, edited status, file type and folder. Provide at least one filter to improve performance on large catalogs. The hidden photos of a collapsed stack are not searched; a warning names the stack tops on the page.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        include_path: { type: "boolean", description: PHOTO_ROW_FIELDS },
        ...searchFilterProperties,
        ...pagingProperties("photos"),
      },
    },
  },
  {
    name: "resolve_file_names",
    toolset: "core",
    title: "Resolve file names",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    run: { server: serverTool(resolveFileNames) },
    rules: [bulkFolderIsAbsolute],
    description: `Find the photo ids of a list of file names in one call and write them to a JSON file, keeping the answer out of the reply. Each name is compared whole, extension included, with every catalog photo's file name, ignoring letter case and the composed or decomposed form of accented letters; a part of a name never matches, unlike search_photos' filename filter. The file, photo-ids.json in folder, holds resolved (each name that exactly one photo has, mapped to its photo_id), missing (the names no photo has) and ambiguous (each name several photos have, mapped to its candidates, search_photos rows with path); a master and its virtual copies share a file name, so they are ambiguous. Returns folder and file {path, bytes}. Names not examined within ${BATCH_START_LIMIT} are remaining, as given: resend exactly those; the error names what stopped the call. A call cancelled before the file write starts writes no file and leaves every name remaining. If the file cannot be written there is no file, and every name is remaining with the cause in the error. ${BULK_FILES} Catalog unchanged.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        file_names: {
          type: "array",
          items: { type: "string", minLength: 1 },
          minItems: 1,
          maxItems: MAX_FILE_NAMES,
          description: "File names with their extension, such as DSC_0412.ARW, in any letter case",
        },
        ...BULK_FOLDER_PROPERTIES,
      },
      required: ["file_names"],
    },
  },
  {
    name: "get_selected_photos",
    toolset: "core",
    title: "Get selected photos",
    annotations: { readOnlyHint: true, openWorldHint: false },
    run: { plugin: "catalog/HandlerSelection.getSelectedPhotos" },
    description: "Get currently selected photos in Lightroom (or filmstrip if no selection). Paginated.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        include_path: { type: "boolean", description: PHOTO_ROW_FIELDS },
        ...pagingProperties("photos"),
      },
    },
  },
];
