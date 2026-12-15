import { isReadOnlyContract, type DevelopUse, type PluginAction, type ToolContract } from "./contracts/contract.js";
import type { Toolset } from "./toolsets.js";
import { SEARCH_TOOLS } from "./contracts/search.js";
import { STYLE_SUMMARY_TOOLS } from "./contracts/style-summary.js";
import { PHOTO_INSPECTION_TOOLS } from "./contracts/photo-inspection.js";
import { METADATA_TOOLS } from "./contracts/metadata.js";
import { FOLDER_AND_COLLECTION_TOOLS } from "./contracts/folders-and-collections.js";
import { ORGANIZATION_TOOLS } from "./contracts/organization.js";
import { JOB_TOOLS } from "./contracts/jobs.js";
import { IMPORT_EXPORT_TOOLS } from "./contracts/import-export.js";
import { DEVELOP_PRESET_TOOLS } from "./contracts/develop-presets.js";
import { DEVELOP_SETTINGS_TOOLS } from "./contracts/develop-settings.js";
import { DEVELOP_OPERATION_TOOLS } from "./contracts/develop-operations.js";
import { SPOT_TOOLS } from "./contracts/spots.js";
import { MASK_TOOLS } from "./contracts/masks.js";
import { VIEW_TOOLS } from "./contracts/views.js";

export const PLUGIN_ACTIONS: readonly PluginAction[] = [
  { name: "read_photo_metadata", plugin: "catalog/HandlerMetadata.getPhotoMetadata" },
  { name: "read_photos_by_file_name", plugin: "catalog/HandlerSearch.photosByFileName" },
  { name: "read_focus_sources", plugin: "catalog/HandlerMetadata.getFocusSources" },
  { name: "project_focus_subjects", plugin: "catalog/HandlerMetadata.projectFocusSubjects", develop: "reads" },
  { name: "read_lens_profiles", plugin: "develop/HandlerLensProfile.read", develop: "reads" },
  { name: "render_preview", plugin: "export/HandlerPreview.renderPreview" },
  { name: "render_duplicate_preview", plugin: "export/HandlerPreview.renderDuplicatePreview" },
  { name: "prepare_renders", plugin: "export/HandlerPreview.prepareRenders", develop: "reads" },
  { name: "render_saved", plugin: "export/HandlerExport.renderSaved", develop: "reads" },
  { name: "render_copy", plugin: "export/HandlerExport.renderCopy", develop: "drives" },
  { name: "render_source", plugin: "export/HandlerExport.renderSource" },
  { name: "read_export_folders", plugin: "export/HandlerExport.readExportFolders" },
  { name: "write_exports", plugin: "export/HandlerExport.exportPhotos" },
  { name: "read_settings_by_input", plugin: "develop/HandlerRawDevelopSettings.byInput", develop: "reads" },
  { name: "write_develop_preset", plugin: "develop/HandlerDevelop.createDevelopPreset", develop: "reads" },
  { name: "write_develop_settings", plugin: "develop/HandlerDevelop.setDevelopSettings", develop: "settings" },
  {
    name: "write_develop_settings_batch",
    plugin: "develop/HandlerDevelop.setDevelopSettingsBatch",
    develop: "settings",
  },
  { name: "plan_crop", plugin: "develop/HandlerCrop.plan", develop: "reads" },
  { name: "read_profile_choices", plugin: "develop/HandlerDevelop.profileChoices", develop: "reads" },
  { name: "write_profile", plugin: "develop/HandlerDevelop.setProfile", develop: "settings" },
  { name: "read_develop_ranges", plugin: "develop/HandlerDevelopKeys.ranges", develop: "drives" },
];

export const TOOL_CONTRACTS: ToolContract[] = [
  ...SEARCH_TOOLS,
  ...STYLE_SUMMARY_TOOLS,
  ...PHOTO_INSPECTION_TOOLS,
  ...METADATA_TOOLS,
  ...FOLDER_AND_COLLECTION_TOOLS,
  ...ORGANIZATION_TOOLS,
  ...IMPORT_EXPORT_TOOLS,
  ...JOB_TOOLS,
  ...VIEW_TOOLS,
  ...DEVELOP_PRESET_TOOLS,
  ...DEVELOP_SETTINGS_TOOLS,
  ...DEVELOP_OPERATION_TOOLS,
  ...SPOT_TOOLS,
  ...MASK_TOOLS,
];

export function toolsetsOf({ name, toolset }: Pick<ToolContract, "name" | "toolset">): readonly Toolset[] {
  const guarding = TOOL_CONTRACTS.filter((contract) => contract.preflight === name).map((contract) => contract.toolset);
  return [...new Set([toolset, ...guarding])];
}

export const DISPATCHED_ACTIONS: readonly PluginAction[] = [
  ...TOOL_CONTRACTS.flatMap(({ name, run, develop, closesCropTool }) =>
    "plugin" in run ? [{ name, plugin: run.plugin, develop, closesCropTool }] : [],
  ),
  ...PLUGIN_ACTIONS,
];

const DEVELOP_USE = new Map(
  DISPATCHED_ACTIONS.flatMap(({ name, develop }) => (develop ? [[name, develop] as const] : [])),
);

export function developUseOf(action: string): DevelopUse | undefined {
  return DEVELOP_USE.get(action);
}

const READ_ONLY_TOOLS = new Set(TOOL_CONTRACTS.filter(isReadOnlyContract).map((tool) => tool.name));

export function isReadOnlyTool(name: string): boolean {
  return READ_ONLY_TOOLS.has(name);
}
