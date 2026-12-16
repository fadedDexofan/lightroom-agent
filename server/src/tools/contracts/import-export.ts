import { exportBackground } from "./jobs.js";
import { exportPhotos } from "../../export/export-photos.js";
import {
  EXPORT_FORMATS,
  EXPORT_JPEG_QUALITY_DEFAULT,
  HDR_OUTPUTS_TEXT,
  LEFT_BY_EXPORT_TEXT,
  SDR_JPEG_COLOR_SPACE,
  exportSettingsSchema,
} from "../../export/export-settings.js";
import { serverTool, type ToolContract } from "./contract.js";
import {
  anyGiven,
  MAX_BULK_PHOTO_IDS,
  photoIdArray,
  collectionNameSchema,
  OUTDATED_AI_SETTINGS_ON_ORIGINAL,
  ABSOLUTE_PATH_RULE,
} from "./shared.js";

const JPEG_QUALITY = { minimum: 0, maximum: 100 } as const;

export const METADATA_FILE_VERSION = 3;

export const IMPORT_EXPORT_TOOLS: readonly ToolContract[] = [
  {
    name: "import_photos",
    toolset: "core",
    title: "Import photos",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    duration: "long",
    run: { plugin: "catalog/HandlerImport.importPhotos" },
    description:
      "Import a photo or a folder recursively. A JPEG with a non-DNG raw file of exactly the same name (only the extension's case may differ) stays the raw's sidecar: folders leave it out and report skipped_sidecar_jpegs; importing that JPEG alone fails and names the raw. Other JPEGs import as their own photos. Files already in the catalog are left unchanged and listed in already_in_catalog. A file whose folder, or whose name within its folder, differs only in case from one in the catalog fails, because Lightroom matches both case-insensitively; on a case-insensitive volume such a name is the same file and is listed in already_in_catalog. Lightroom and Photos library packages are skipped. Returns imported and already_in_catalog, lists of {path, photo_id}; whenever data is present it holds both, either may be empty: path is source_path as given for a single file, and the file as found under it for a folder; photo_id is, as in every batch reply, the photo the input resolves to, here the catalog photo at that path (with copy_to, the copy; for a file with virtual copies, the master). Also returns added_to_collection, skipped_by_extension, skipped_sidecar_jpegs and skipped_package_files; a file that fails is failed {path, reason} when nothing was written for it (a busy catalog included) and unknown when something was, naming it (a copy or folder copy_to made, or the photo addPhoto may have added); a single-file source raises instead, with the same class; files not reached before the time budget are remaining; photos not added to the collection make the result partial. A failed file leaves the catalog and disk unchanged.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        source_path: {
          type: "string",
          description: `Absolute path of the photo or folder to import; ${ABSOLUTE_PATH_RULE}. Folder imports accept camera raw (CR3, RAF, ORF, RW2, NEF, ARW, DNG and other Camera Raw formats), JPEG, HEIC/HEIF, AVIF, JPEG XL, TIFF, PNG and PSD/PSB; other files are skipped by extension.`,
        },
        collection_name: {
          ...collectionNameSchema,
          description: `${collectionNameSchema.description} Imported and already cataloged photos are added to it; an unknown or smart collection fails before importing (optional).`,
        },
        copy_to: {
          type: "string",
          description: `Absolute path of a folder to copy files and sidecars into, keeping subfolders, and import the copies; ${ABSOLUTE_PATH_RULE} (optional)`,
        },
        separate_jpegs: {
          type: "boolean",
          description: "Also add a JPEG that would stay a raw file's sidecar as its own photo (default false)",
        },
      },
      required: ["source_path"],
    },
  },
  {
    name: "export_photos",
    toolset: "core",
    title: "Export photos",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    duration: "long",
    run: { server: serverTool(exportPhotos) },
    description: `Export photos, optionally with a saved export preset; format/quality/width/height override only those preset settings, and settings is layered last. Skips the preset's collision prompt and after-export action. In a call for several photos, when an earlier one has a photo's file name (letter case ignored), that photo's name gets _ and its copy name, or _ and its photo id if it has no copy name or that name is taken too; if the id name is also taken the photo fails unless on_existing is version. Names are kept apart only within one call: resending remaining or failed photos into the same folder can replace a file of the first call (overwrite) or leave a photo out (skip), so resend into a new folder. A multi-photo call and any call with skip or version read each file name from Lightroom before export and fail that photo if Lightroom gives no single path. Name planning can create a folder even if no photo exports. The reply names new export folders, including newly created parents, in warnings with data or in the error without data. A folder left behind with no data makes the call unknown. Unless skipped, a photo with a missing original fails before dispatch if the format is original or Lightroom reports no Smart Preview. Otherwise the export warns for each photo rendered from a Smart Preview (up to 2560 pixels on the long edge). While another export of this plug-in runs, including the temporary copy that render_photo, get_photo_detail or get_subject_box exports, the call is refused, not queued: failed with nothing exported; call again once it finishes. ${OUTDATED_AI_SETTINGS_ON_ORIGINAL} The check comes before on_existing skip, so it also fails a photo whose file already exists. Returns written files {photo_id, path}, skipped photo_ids (on_existing skip), destination and preset; a photo whose export failed before its session started is failed, and one whose result was lost after dispatch is unknown, naming the export and what it leaves on the photo (${LEFT_BY_EXPORT_TEXT}); both keep the files already written; photos not reached before the time budget are remaining. Argument refusals change nothing. A refused overwrite leaves that photo untouched and lets the others export. Without a preset, SDR JPEG defaults to ${SDR_JPEG_COLOR_SPACE} and TIFF and PNG to 16-bit sRGB. Only JPEG takes quality. PNG, TIFF and original have no quality setting. AVIF and JPEG XL quality settings are not established. Original copies the source file and refuses width, height and rendering settings (sharpening, colour space, bit depth and HDR options). To export SDR from an HDR preset, omit the preset or choose an SDR preset. Turning HDR off on an HDR preset is refused. HDR output (settings enableHDRDisplay true, or a preset's) writes ${HDR_OUTPUTS_TEXT}; nothing else: any other combination, HDR png, tiff or original, avif or jxl asked by format without HDR output, maximumCompatibility, export_bitDepth or export_colorSpace Rec2020_hdr in the settings argument without HDR output, unless the preset supplies the same value, fail with nothing written, naming the settings. These are judged on the settings after the preset, the arguments and settings are layered, before the folder is made; an unset colour space, bit depth or maximumCompatibility takes the first value listed, and the tool's sRGB default for JPEG does not apply. A saved AVIF or JPEG XL preset without HDR output exports as it stands. An HDR export first waits for the Develop calls before it to read each photo's HDREditMode once; a photo whose HDREditMode is not 1 (no HDR edit) is failed before its export starts, since Lightroom would write SDR content into the HDR file, and the others export; when none is HDR-edited nothing is written, not even the destination folder, and a destination error keeps those failures beside it. While another export runs, an HDR export is refused before its modes are read. A mode changed during the export is not checked again. Without HDR output the export waits for no Develop call.`,
    rules: [
      { text: "give destination or export_preset", holds: anyGiven("destination", "export_preset") },
      {
        text: "export_preset_folder needs export_preset",
        holds: (args) => args.export_preset_folder === undefined || args.export_preset !== undefined,
      },
    ],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        background: exportBackground,
        photo_ids: photoIdArray("Array of photo IDs or file paths to export"),
        destination: {
          type: "string",
          pattern: "^[^\\u0000-\\u001f]*[^\\s\\u0000-\\u001f][^\\u0000-\\u001f]*$",
          description: `Absolute path of the export folder, created if missing; ${ABSOLUTE_PATH_RULE}, no control characters. Optional if export_preset has a fixed destination`,
        },
        export_preset: {
          type: "string",
          minLength: 1,
          description: "Export preset title, file name, id or file path (list_export_presets)",
        },
        export_preset_folder: {
          type: "string",
          minLength: 1,
          description: "Folder of an ambiguous export_preset",
        },
        format: {
          type: "string",
          description: "Export format; avif and jxl only with HDR output",
          enum: EXPORT_FORMATS.map(({ name }) => name),
        },
        quality: {
          type: "number",
          description: `JPEG only, ${JPEG_QUALITY.minimum}-${JPEG_QUALITY.maximum}, default ${EXPORT_JPEG_QUALITY_DEFAULT}. Overrides a preset's quality and turns off its file size limit`,
          ...JPEG_QUALITY,
        },
        width: { type: "integer", minimum: 1, description: "Max width in pixels (optional, refused for original)" },
        height: { type: "integer", minimum: 1, description: "Max height in pixels (optional, refused for original)" },
        settings: {
          ...exportSettingsSchema(),
          description:
            "Export-dialog settings under the names export presets store (list_export_presets returns a preset's), layered over the preset or the tool's defaults",
        },
        on_existing: {
          type: "string",
          description:
            "Default rename lets Lightroom number files. overwrite fails each photo whose destination is a catalog folder, including through a symlink or firmlink, or cannot be checked in time. Offline catalog folders are compared by spelling. A new subfolder is allowed. Retry the export if a destination changes or a folder joins the catalog after the check. version tries the name assigned within this call, then -v2, -v3 and so on before the extension until a path is free. If a file takes that path before Lightroom allocates a rendition, version fails that photo with the path. skip lists an omitted photo in skipped only when a file exists at its planned path. In both modes an omission without a file fails and only allocated photos count as dispatched. If Lightroom allocates a different path under version, that attempt fails for the photo. If time runs short before dispatch, the tool can discard the plan, shorten the group and export the photo under a newly checked name. A path mismatch first seen after dispatch is unknown. Lightroom never prompts.",
          enum: ["rename", "overwrite", "skip", "version"],
        },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "list_export_presets",
    toolset: "core",
    title: "List export presets",
    annotations: { readOnlyHint: true, openWorldHint: false },
    run: { plugin: "export/HandlerExport.listExportPresets" },
    description:
      "List saved export presets (not Lightroom's built-ins) with folder, file, id, format, quality, size, file_naming and destination. Only usable: true (Hard Drive) presets work with export_photos; others give unusable_reason. For a usable preset, settings holds its values of the settings export_photos takes, and settings_left_out names, as {setting, reason}, each of those settings whose stored value export_photos would refuse. Its other stored settings are in neither. Except where export_photos overrides them, an export with the preset uses them and the left-out values.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        folder: {
          type: "string",
          pattern: "\\S",
          description: "Only this folder",
        },
      },
    },
  },
  {
    name: "export_photo_metadata",
    toolset: "core",
    title: "Export photo metadata",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    duration: "long",
    run: { plugin: "export/HandlerExport.exportPhotoMetadata" },
    description: `Export up to ${MAX_BULK_PHOTO_IDS} photos to disk JSON: a version ${METADATA_FILE_VERSION} file of version, count and photos, each entry the row get_photo_metadata returns without lens_profile; no develop settings. Omitted photo_ids uses selection, or filmstrip if none. Prefer over per-photo get_photo_metadata. Returns exported count and destination; unknown IDs are not_found.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Array of photo IDs or file paths (default: current selection)"),
        destination: {
          type: "string",
          pattern: "^[^\\u0000-\\u001f]*\\.[jJ][sS][oO][nN]$",
          description: `Absolute path of the .json file to write; ${ABSOLUTE_PATH_RULE}`,
        },
        overwrite: {
          type: "boolean",
          description: "Replace the file if it already exists (default false: fail instead)",
        },
      },
      required: ["destination"],
    },
  },
];
