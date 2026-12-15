import {
  PRESET_KEYS,
  DEVELOP_RULES,
  WHITE_BALANCE_KEYS,
  derivedKeysText,
  developSettingsSchema,
  keysRefusedFor,
  labelsKeepTheirValues,
  labelsNeedText,
  writtenWithText,
  roundToPrecision,
  rulesBrokenBy,
  type DevelopRule,
} from "../../develop/develop-keys.js";
import { createDevelopPreset, roundingNote } from "../../develop/develop-write.js";
import { AUTOMATIC_UPRIGHT_MODES_TEXT, PROFILE_UNIT, UPRIGHT_MODES } from "../lightroom-tables.js";
import { type InputSchema, type ToolContract, type ToolArgs, type ArgumentRule, serverTool } from "./contract.js";
import {
  anyGiven,
  WRITTEN_ELSEWHERE,
  developValueRules,
  photoIdSchema,
  photoIdArray,
  singlePhotoIds,
  AI_MASK_COMPUTE_WAIT_SECONDS,
  WHITE_BALANCE_MODE,
  WHITE_BALANCE_LIMITS,
  DEVELOP_READ_BACK,
  AI_COMPUTE_CHANGED_MORE,
  FILLED_IN_WHITE_BALANCE,
  ABSOLUTE_PATH_RULE,
  pagingProperties,
  PLUGIN_ENCODED_BYTES,
} from "./shared.js";

export const DRY_RUN_LIMITS = {
  detail_targets: 5,
  detail_bytes: 12_000,
  missing_bytes: 4_000,
  listed_bytes: 6_000,
  data_bytes: 20_000,
  string_characters: 128,
} as const;

const count = (value: number) => value.toLocaleString("en-US");

const DRY_RUN_PREVIEW = `Preview without writes or AI recomputation. Budgets count ${PLUGIN_ENCODED_BYTES}; the detail and missing budgets sum their entries, without the list's brackets and commas. Returns setting_totals across the counted targets and details for at most ${DRY_RUN_LIMITS.detail_targets} targets within a ${count(DRY_RUN_LIMITS.detail_bytes)}-byte detail budget; detail_truncated marks omitted detail. Missing path detail has a ${count(DRY_RUN_LIMITS.missing_bytes)}-byte budget and is trimmed further to keep data within ${count(DRY_RUN_LIMITS.data_bytes)} bytes: each photo counts once, however many inputs name it, and missing_count and one-based missing_indices identify all missing inputs, and missing_truncated flags an incomplete missing list. unavailable [{photo_id, keys}] names each target's values that cannot be compared; its rows take a ${count(DRY_RUN_LIMITS.listed_bytes)}-byte listing budget, brackets included. A target whose listing rows do not fit is counted nowhere (not in targets, changed_targets or setting_totals) and listed in remaining, which is outside data and not limited, and makes the dry run partial; resend exactly those. Tables are summarized by entry count, and a string over ${DRY_RUN_LIMITS.string_characters} characters by its length in characters and its first ${DRY_RUN_LIMITS.string_characters} characters. A mask's reference point (CorrectionReferenceX and CorrectionReferenceY), which Lightroom sets for each photo, is not compared.`;

const valuesOf = (args: ToolArgs) => (args.values ?? {}) as Record<string, unknown>;

const WRITTEN_WITH = writtenWithText(PRESET_KEYS);
const WHITE_BALANCE_PAIR = PRESET_KEYS.filter((key) => key.writtenWith !== undefined).map((key) => key.name);

function roundedReadsOf(args: ToolArgs, rule: DevelopRule): ReturnType<typeof roundToPrecision> {
  const values = valuesOf(args);
  return roundToPrecision(
    Object.fromEntries(rule.reads.filter((key) => key in values).map((key) => [key, values[key]])),
  );
}

const valueDevelopRules: readonly ArgumentRule[] = DEVELOP_RULES.map((rule) => {
  const companions = rule.reads.filter((key) => !rule.triggers.includes(key));
  const given = companions.length
    ? `: a preset has no photo, so give ${companions.join(" and ")} in the same values`
    : "";
  return {
    text: `in values, ${rule.text}${given}`,
    holds: (args) => !rulesBrokenBy({ ...valuesOf(args), ...roundedReadsOf(args, rule).settings }).includes(rule),
    where: (args) => roundingNote(roundedReadsOf(args, rule).rounded)[0],
  };
});

const presetRules: readonly ArgumentRule[] = [
  {
    text: "give photo_ids with settings, masks: true or both to capture from a photo, or values, not both",
    holds: (args) =>
      args.values === undefined
        ? args.photo_ids !== undefined && (args.settings !== undefined || args.masks === true)
        : args.photo_ids === undefined && args.settings === undefined && args.masks === undefined,
  },
  ...developValueRules(PRESET_KEYS).map((rule) => ({
    text: `in values, ${rule.text}`,
    holds: (args: ToolArgs) => rule.holds({ settings: args.values }),
  })),
  {
    text: `in values, ${WHITE_BALANCE_PAIR.join(" and ")} go together: give both or neither`,
    holds: (args) =>
      [0, WHITE_BALANCE_PAIR.length].includes(WHITE_BALANCE_PAIR.filter((key) => key in valuesOf(args)).length),
  },
  {
    text: `in values, ${labelsNeedText()}: without them it holds no white balance to apply`,
    holds: (args) => labelsKeepTheirValues(valuesOf(args)),
  },
  ...valueDevelopRules,
];

const copyListRule: ArgumentRule = {
  text: `refused in a named settings list: ${WRITTEN_ELSEWHERE}`,
  holds: (args) =>
    !Array.isArray(args.settings) || keysRefusedFor("copy_develop_settings", args.settings as string[]).length === 0,
};

const presetSelectorRule: ArgumentRule = {
  text: "give preset_uuid or preset_name",
  holds: anyGiven("preset_uuid", "preset_name"),
};

const presetKeyNames = PRESET_KEYS.map((key) => key.name);

const presetSelectorProperties = {
  preset_name: { type: "string", minLength: 1, description: "Develop preset name" },
  preset_uuid: {
    type: "string",
    minLength: 1,
    description:
      "The uuid list_develop_presets returns, Lightroom's own id for the preset (not the UUID written in its .xmp file); preferred over preset_name",
  },
  preset_folder: { type: "string", minLength: 1, description: "Preset folder for disambiguation" },
  preset_scope: {
    type: "string",
    enum: ["lightroom", "plugin"],
    description: "Lightroom-visible preset or plugin-managed checkpoint",
  },
};

const presetSelectorSchema: InputSchema = {
  type: "object",
  additionalProperties: false,
  properties: presetSelectorProperties,
};

export const nestedPresetSelectorSchema = {
  ...presetSelectorSchema,
  anyOf: [{ required: ["preset_uuid"] }, { required: ["preset_name"] }],
};

export const DEVELOP_PRESET_TOOLS: readonly ToolContract[] = [
  {
    name: "list_develop_presets",
    toolset: "develop",
    title: "List develop presets",
    annotations: { readOnlyHint: true, openWorldHint: false },
    run: { plugin: "develop/HandlerDevelop.listDevelopPresets" },
    description:
      "List Lightroom-visible Develop presets and plugin-managed checkpoints (paginated). Filter by name or folder before paging. Returns name, folder, scope and uuid (Lightroom's own id for the preset, which preset_uuid takes; not the UUID written in its .xmp file); use get_develop_preset for backing-file metadata. count is the total matches; has_more indicates another page.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        ...pagingProperties("presets"),
        query: {
          type: "string",
          minLength: 1,
          description:
            "Keep presets whose folder or name contains every word of this text, ignoring case (a built-in preset's group is its folder); words made only of ASCII punctuation are ignored, and a query with no other word is refused",
        },
        folder: {
          type: "string",
          minLength: 1,
          description: "Exact, case-sensitive folder name, including Plugin Develop Presets for checkpoints",
        },
      },
    },
  },
  {
    name: "get_develop_preset",
    toolset: "develop",
    title: "Get develop preset",
    annotations: { readOnlyHint: true, openWorldHint: false },
    run: { plugin: "develop/HandlerDevelop.getDevelopPreset" },
    description:
      "Read the settings and backing-file metadata for one exact Develop preset. Use preset_uuid or provide folder/scope when names are duplicated.",
    rules: [presetSelectorRule],
    inputSchema: presetSelectorSchema,
  },
  {
    name: "compare_develop_presets",
    toolset: "develop",
    title: "Compare develop presets",
    annotations: { readOnlyHint: true, openWorldHint: false },
    run: { plugin: "develop/HandlerDevelop.compareDevelopPresets" },
    description:
      "Compare two Develop presets and return a deterministic per-setting diff for iterative style matching. The ids Lightroom mints on each read (CorrectionID, MaskID) and a mask's reference point (CorrectionReferenceX and CorrectionReferenceY), which Lightroom sets for each photo, are not compared.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        base: { ...nestedPresetSelectorSchema, description: "Approved historical/base preset" },
        candidate: { ...nestedPresetSelectorSchema, description: "Candidate preset checkpoint" },
      },
      required: ["base", "candidate"],
    },
  },
  {
    name: "create_develop_preset",
    toolset: "develop",
    title: "Create develop preset",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    develop: "reads",
    run: { server: serverTool(createDevelopPreset) },
    description: `Save Develop settings as a versioned plugin Develop checkpoint, hidden from Develop; export for handoff. Give either photo_ids with settings, to capture those keys from a source photo, or values, develop keys with the values to save, which needs no photo. When the source uses As Shot or Auto and settings includes WhiteBalance, the preset stores the mode without the source slider values, even when the list names them too. A settings list with PerspectiveUpright is refused for a source in Guided Upright, because a preset cannot hold its guides: leave that key out. Values are checked before anything is written: each key's kind and range in the settings schema, and a number finer than Lightroom keeps is rounded to that precision with a warning naming it. A preset has no photo, so the develop rules below are judged on the rounded values alone, and a refusal names each value of the broken rule that rounding changed. ${WHITE_BALANCE_PAIR.join(" and ")} go together (${WRITTEN_WITH}, which the preset stores with them); their range is not checked, because it depends on the photo the preset is applied to. With masks: true the source photo's masks are saved too, as seeds that apply_develop_preset computes again on each photo: every mask keeps its adjustments, tools, how they combine, inversion, AI selector, sync ids (CorrectionSyncID, MaskSyncID) and reference point (CorrectionReferenceX and CorrectionReferenceY); what Lightroom computed for the source (digests, model version, frame size, origin, the tool's ReferencePoint, image area, failure) and the source's mask and tool ids are left out. The AI selections carried are Subject, Sky, Background, People parts and Landscape categories; any other (an object or a single person, for example) is refused, naming its MaskSubType and MaskSubCategoryID. The masks are first checked, with their ids, against the format the guarded mask writes were tested with (a colour range with more than one sample is refused, for example, and so is a mask Lightroom has not named yet: call again once it has); such a refusal, a source without masks and settings nested deeper than a preset can be read back write no preset. A point curve is stored with its extended (HDR) companion holding the same points, because the photos the preset will be applied to are not known and a plain curve loses to an extended one on any photo that holds it. The tool reads the new preset and checks the requested develop values and the presence of other requested keys. If it cannot confirm them, the outcome is unknown. Inspect the preset before retrying. Returns preset identity/file, visible_in_develop:false and a checkpoint note.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("The source photo: one ID or file path; give it with settings"),
        preset_name: {
          type: "string",
          minLength: 1,
          description: "Unique versioned checkpoint name; existing plugin names are refused",
        },
        settings: {
          type: "array",
          items: { type: "string", enum: presetKeyNames },
          minItems: 1,
          maxItems: PRESET_KEYS.length,
          uniqueItems: true,
          description: "Explicit SDK setting keys from set_develop_settings to capture from the source photo",
        },
        masks: {
          type: "boolean",
          description: "Also save the source photo's masks, AI masks included, without what Lightroom computed for it",
        },
        values: {
          ...developSettingsSchema(PRESET_KEYS),
          description:
            'SDK setting key/value pairs to save without a source photo (e.g., {"Exposure2012": 0.5, "ConvertToGrayscale": true, "GrayMixerBlue": -30})',
        },
      },
      required: ["preset_name"],
    },
    rules: presetRules,
  },
  {
    name: "export_develop_preset",
    toolset: "develop",
    title: "Export develop preset",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    run: { plugin: "develop/HandlerDevelop.exportDevelopPreset" },
    description:
      "Copy one exact custom or plugin-managed Develop preset backing file to a destination directory. Provide preset_uuid or preset_name. Existing files are never overwritten; built-in presets without backing files cannot be exported. A preset saved with masks holds them as saved, without what Lightroom computed for the source photo; importing that file into Lightroom's Presets panel and applying it there has not been verified, so do not expect it to behave like Lightroom's Adaptive presets.",
    rules: [presetSelectorRule],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        ...presetSelectorProperties,
        destination_dir: {
          type: "string",
          minLength: 1,
          description: `Absolute path of the destination folder, created when missing; ${ABSOLUTE_PATH_RULE}`,
        },
        filename: {
          type: "string",
          minLength: 1,
          description: "Optional leaf filename. Extension must match the Lightroom backing file.",
        },
      },
      required: ["destination_dir"],
    },
  },
  {
    name: "apply_develop_preset",
    toolset: "develop",
    preflight: "get_mask_write_admission",
    title: "Apply develop preset",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    duration: "long",
    develop: "settings",
    run: { plugin: "develop/HandlerDevelop.applyDevelopPreset" },
    description: `Apply an exact Develop preset; provide preset_uuid or preset_name. Returns applied (the photos the read-back confirmed), resolved preset identity and ai_updated (the confirmed photos whose preset AI masks Lightroom finished updating, including those where it found nothing for some), and no data when the read-back confirmed no photo; unknown photos are not_found. With AI masks, each photo's AI masks are computed right after the preset is applied to it, and a photo starts only while the time budget still covers its apply, an AI compute wait of up to ${AI_MASK_COMPUTE_WAIT_SECONDS} s and the read-back; the preset's own masks are the entries that were not on the photo before the apply (a reapplied preset replaces its mask with a new one, so it is judged too): a photo where anything is still computing ${AI_MASK_COMPUTE_WAIT_SECONDS} s after the compute, or whose preset AI masks Lightroom could not compute, keeps the preset, has nothing rolled back and is unknown with the reason: check its masks in Develop before writing to it. When every failed preset AI tool is one Lightroom found nothing for, the photo is done and everything stays as Lightroom left it: a warning names each mask with no other tool by mask id (delete_masks mask_ids removes it) and, in a mask that also holds a working tool, each failed tool by tool id (delete_masks tool_ids removes only that tool); a mask or tool without an id is named by its name, or a mask by its list_masks position, in a warning of its own that offers no delete_masks, and while the photo holds one, the delete_masks advice for the others applies once Lightroom has given every mask and tool an id. An existing AI mask whose result Lightroom's photo-wide recompute changed, or one already failed before the preset, is named in a warning and does not decide. Earlier versions refuse an AI preset before writing; non-AI presets apply normally. Inside each photo's write gate, just before applying, the preset is read again, and a preset that changed since the call read it, or cannot be read, fails that photo with nothing written. A plugin preset that carries masks (create_develop_preset with masks) replaces every mask on the photo, as Lightroom applies a plugin preset: in that gate it also reads the photo's masks and the mask-write admission for the running Lightroom build and the photo's process version, and fails the photo with nothing written when the preset's masks are outside the format the guarded mask writes were tested with, when that build is not certified for writing masks (get_mask_write_admission) or when the photo holds masks and replace_masks is not true; replaced_masks lists, for each confirmed photo that held masks, the masks read in that gate ({photo_id, masks: [{mask_id, name}]}). After the apply the photo's masks are read back, polled for a few seconds, and compared with the preset's both ways, ids, what Lightroom computes or derives (each mask's reference point CorrectionReferenceX and CorrectionReferenceY included, which Lightroom sets for the photo), and local adjustments at their neutral value aside: any other difference, an extra non-neutral adjustment included, makes the photo unknown, naming it, and nothing is restored or computed. Then one Update AI Settings runs on the photo, its AI masks judged as above. ${AI_COMPUTE_CHANGED_MORE} It compares with a read taken after the apply, so the preset's own settings are not named. A photo that ends unknown after the apply names the masks the preset replaced, or may have replaced when its masks were not confirmed. A photo whose apply stopped is failed when nothing was written to it (a busy catalog) and unknown otherwise, naming what was written; the photos after it are still applied. Photos not reached within the time budget are listed in remaining; resend exactly those. ${DEVELOP_READ_BACK}`,
    rules: [presetSelectorRule],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        dry_run: {
          type: "boolean",
          default: false,
          description: `${DRY_RUN_PREVIEW} Preset previews compare only declared settings whose current values the SDK exposes. preview_scope is readable_declared_preset_settings; unknown_current_totals counts unreadable values per key, which are excluded from changes and setting_totals. unknown_effects explicitly excludes SDK-generated values including GrainSeed and preset bookkeeping. These effects are not predicted.`,
        },
        photo_ids: photoIdArray("Array of photo IDs or file paths"),
        replace_masks: {
          type: "boolean",
          default: false,
          description:
            "Let a plugin preset that carries masks replace the masks a photo holds; without it such a photo is failed with nothing written",
        },
        ...presetSelectorProperties,
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "copy_develop_settings",
    toolset: "develop",
    preflight: "get_mask_write_admission",
    title: "Copy develop settings",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    duration: "long",
    develop: "settings",
    run: { plugin: "develop/HandlerDevelop.copyDevelopSettings" },
    rules: [copyListRule],
    description: `Copy Develop settings; omitted settings includes the masks and the profile, which replace each target's masks through the guarded mask write (admission, the format check of the masks it writes, read-back, rollback). A source without masks removes the target's masks, and masks_removed lists {photo_id, count}; when neither has masks the masks are left alone. Between two raw or two non-raw photos (DNG counts as raw), a full copy or a list naming WhiteBalance copies As Shot or Auto as a mode without source values, even if named. The mode follows any profile paste and mask writes. ${WHITE_BALANCE_MODE} The final read checks the white balance against the values derived for that target. Other white balance settings (${WHITE_BALANCE_KEYS.join(", ")}) are copied as stored. In such a copy by name, ${WRITTEN_WITH} when the list leaves the label out and the source stores the value: the label is written with it and read back, and a dry run shows it where it would change; a list that names the label copies the source's, and a full copy adds none. For explicit values and Custom, a copy by name and a full copy involving a DNG check the target against these limits: ${WHITE_BALANCE_LIMITS}. Before any write, an incompatible white balance fails a named target with nothing written. A full copy involving a DNG leaves that white balance in place, omits the source's AutoWhiteVersion along with the values, lists the target in white_balance_left and copies the rest. The tool checks again in the write gate. A refusal there stops the target, which is unknown if a paste or mask write has already landed. Between a raw and a non-raw photo it moves as a whole, only between camera raw and JPEG, through Lightroom's own Copy Settings and Paste Settings of white balance alone, which overwrites Lightroom's Develop clipboard (a warning says so). Lightroom maps the values: a JPEG stores WhiteBalance Custom with IncrementalTemperature and IncrementalTint, a raw stores Custom with Temperature and Tint. Copying an As Shot source onto a JPEG with Custom, or a JPEG with Auto onto a raw, ends unknown although the target then held what Lightroom's own paste stores (As Shot with increments 0/0 on the JPEG, from a raw source; Auto without Temperature or Tint on the raw; one pair each, Lightroom Classic 16.0.1): read the target before writing to it. Where that paste does not apply (a DNG against a non-raw photo, TIFF, PNG, HEIC or another rendered file against a raw one, or an unknown file kind), or Lightroom refuses it with nothing changed, a named copy fails the target with nothing written; a full copy leaves the target's white balance, with a warning and the reason in white_balance_left ({photo_id, reason}), and copies the rest. A named copy between raw and non-raw that names only some of the three keys fails that target with nothing written. The paste comes before anything else written to the target; when the read after it shows a setting outside the white balance changed, or a white balance stored in another form, the target is unknown and nothing more is written to it. Either paste counts as refused or as changing nothing only when every setting except Version can be compared and none differs; an absent key and an empty table count as equal, filled-in Temperature and Tint as differences. When the white-balance paste changed nothing, the copy goes on and a warning names the photos, because either their white balance already matched or Lightroom did not apply the paste; with nothing else to copy, they are listed in unchanged. A named copy refuses an unavailable source key. Naming any white balance key requires the whole source white balance to be available. A full copy skips unavailable keys with a warning and leaves the whole white balance in white_balance_left if any of its keys are unavailable. A full copy includes the lens profile name, filename and digest only when both photos report the same lens. It always leaves out UprightTransform_* matrices and warns about omitted lens and matrix keys. Lens profile setup, enable and scales still travel. A copy that turns a target's lens profile on, or writes a lens profile scale onto a target whose enabled profile is unresolved (no name or filename), has Lightroom render the target and waits for its profile, writing scales given with the turn-on after it; a target whose profile stays unresolved gets a warning, unless the copy writes LensProfileEnable 0. A full copy from a Guided source leaves out PerspectiveUpright and the guides and warns to run apply_guided_upright on each named target. Modes ${AUTOMATIC_UPRIGHT_MODES_TEXT} travel without matrices. Lightroom can take about two seconds to compute them on the target. Check the correction on a render of the target. A full copy leaves out FilterList, Lightroom's per-image Enhance results (Denoise, Raw Details, Super Resolution and any other filter it stores there), so each target keeps its own; when the source has filters a warning names them. In a full copy that copies or removes masks, a target on another process version first gets the source's in a history step of its own, "Set Process Version N" (a dry run lists ProcessVersion for it), and its masks are admitted under that version; when neither has masks, the process version is part of the copy's step. Admission under that version, a target mask Lightroom has not named yet and the format of the copied masks are decided before the process version is written: a refusal decided before writing leaves the target unchanged; an unknown item names what was written: read the target. A target whose guarded mask write refuses keeps its previous masks and gets none of the other settings: it is failed when nothing was written to it; when its process version was written first, that write stays after the masks are restored, so it is unknown and names it: read it before retrying. They travel without what Lightroom computed for the source photo (digests, model version, frame size, origin, reference point, image area, sync id, failure); Lightroom computes them in place for each target's own frame before its other settings are written, and a target whose copied AI mask Lightroom could not compute (it reports an ErrorReason, finding nothing included) gets none of the other settings and its previous masks back: it is failed when nothing else was written to it, otherwise unknown naming what was; when that restore cannot be confirmed it is unknown and asks for its masks to be checked in Develop; a target still computing ${AI_MASK_COMPUTE_WAIT_SECONDS} s after the compute is unknown, and nothing more is written to it. ${AI_COMPUTE_CHANGED_MORE} The settings the copy writes are not named. data holds what happened and is present only when a copy was confirmed by its read-back or a target was unchanged (with neither, adjusted values are named in the error): copied counts the confirmed copies, masks_removed lists theirs, and, when AI masks were copied, computed lists the confirmed targets whose AI masks Lightroom computed. A computed mask's digest does not prove it covers anything useful, so verify one by setting an adjustment on it and comparing previews. Unknown targets are not_found. A target whose copy stopped is failed when nothing was written to it; otherwise it is unknown, naming what was written, and a read-back that shows a named key changed makes it unknown. Photos not reached within the time budget are listed in remaining; resend exactly those. The profile ("${PROFILE_UNIT}" in settings, and part of a full copy) moves through Lightroom's own Copy Settings and Paste Settings of the profile alone, which overwrites Lightroom's Develop clipboard (a warning says so when it ran); Lightroom resolves it for the target, so the copied keys never include CameraProfile, its digest, Look or the treatment. It is left, with the reason in profiles_left ({photo_id, reason}), between a raw and a non-raw photo, between raw photos of different camera models, when a file kind or raw camera model is unknown, from or onto an Adaptive profile, across treatments (colour and black and white: convert first with set_treatment), and when the profile is made for another camera model; a DNG's profile is left too. A copy of the profile alone fails a target it leaves; when other settings are written too, the target is copied and listed in profiles_left, and the call is partial when "${PROFILE_UNIT}" was named, done with a warning for a full copy; profiles_left, white_balance_left and their texts name only targets the final read-back confirmed. No target gets both the profile and the white-balance paste. A target already on the source's profile is not pasted; in a copy of the profile alone it is listed in unchanged and not counted in copied. The refusals of a target's masks are decided before either paste, and a Copy Settings of the profile Lightroom refuses fails the target with nothing written. The profile is pasted before anything else is written to a target, and the target is read back: a setting outside the profile that changed (${FILLED_IN_WHITE_BALANCE} is no change here, nor in the final read-back unless a white-balance paste that changed nothing was the only write), or a profile other than the source's, makes it unknown and nothing more is written to it; a paste Lightroom refuses, with the target read back unchanged, leaves the profile. The final read-back requires the treatment unchanged, the source's profile on a target it was pasted onto and the target's own on any other, a pasted white balance as the read after the paste showed it, and every setting the copy did not write unchanged, apart from Lightroom's writer stamp Version and the companion keys Lightroom derives from a written key (${derivedKeysText()}), LensProfileName, LensProfileFilename and LensProfileDigest when the copy writes LensProfileEnable or LensProfileSetup or renders a target whose enabled lens profile was unresolved, LensProfileSetup when the copy writes LensProfileEnable or a lens profile scale, and UprightTransform_* and UprightPreview when the target's resulting PerspectiveUpright is ${AUTOMATIC_UPRIGHT_MODES_TEXT}, whether the copy wrote it or the target already held it. The read-back does not require them. A process-version change can make Lightroom adjust settings only the target carries, which then make it unknown and are named; settings Update AI Settings refreshed while computing copied AI masks are named in the Update AI Settings warning and leave the target copied while they keep the values read right after the compute; a later change to one makes the target unknown and is named. A list that names PerspectiveUpright is refused when the source is in Guided Upright (its saved PerspectiveUpright is ${UPRIGHT_MODES.guided}), in a dry run too: the whole call is failed with nothing written, because the mode without its guides computes nothing; use apply_guided_upright on each photo. A named setting the source does not have is not copied: named alone it refuses the call when a target is found; beside others the call is partial and names it. A white balance moved by the paste does not need its keys on the source: when only some targets copy it as stored settings, a white-balance key the source lacks is named with those photos. Dry runs report the same omissions. Target values that cannot be compared appear in unavailable [{photo_id, keys}] even beyond the detail limit. Resend targets in remaining. A dry run counts the profile change in changed_targets and details, and lists profiles_left and white_balance. ${DEVELOP_READ_BACK}`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        dry_run: {
          type: "boolean",
          default: false,
          description: `${DRY_RUN_PREVIEW} In a full copy a target whose masks the write replaces or removes shows a MaskGroupBasedCorrections change with the entry counts before and after. For a native As Shot or Auto write, details show any label change and name Temperature and Tint in derived_on_write without predicting their values. Each such target counts in changed_targets even when the label matches. white_balance groups, as {disposition, reason, photo_ids}, the targets whose white balance is pasted by Lightroom, refused (the copy would write nothing to them, also when their masks would be refused before the paste, or when a copy by name between photos of one kind would refuse the white balance, which the copy checks again when it writes) or left; it predicts no values, and a pasted target counts in changed_targets. profiles_left and white_balance take the same listing budget as unavailable.`,
        },
        source_photo_id: photoIdSchema("Source photo ID or file path"),
        photo_ids: photoIdArray("Target photo IDs or file paths"),
        settings: {
          type: "array",
          items: { type: "string", enum: [...presetKeyNames, PROFILE_UNIT] },
          minItems: 1,
          maxItems: PRESET_KEYS.length + 1,
          description: `Optional SDK setting keys to copy, from set_develop_settings, and "${PROFILE_UNIT}" for the profile unit. Omit to copy all.`,
        },
      },
      required: ["source_photo_id", "photo_ids"],
    },
  },
  {
    name: "match_photo_style",
    toolset: "develop",
    title: "Match reference photo style",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    duration: "long",
    develop: "settings",
    run: { plugin: "develop/HandlerDevelop.matchPhotoStyle" },
    description: `Apply the reference photo's global look after confirming a Develop snapshot per target: tone apart from exposure (contrast, highlights, shadows, whites, blacks, parametric and point curves), presence (texture, clarity, dehaze, vibrance, saturation), color (HSL, black and white mix, color grading, calibration), grain, post-crop vignette and glow. Each target keeps its own exposure (Exposure2012), sharpening (Sharpness and the Sharpen keys) and noise reduction (LuminanceSmoothing and the LuminanceNoiseReduction and ColorNoiseReduction keys), which follow its own light and ISO: set those per photo with set_develop_settings_batch. A target whose treatment (color or black and white) differs from the reference is failed and left unchanged: convert it with set_treatment first. Also leaves out keys that describe the photo rather than a look (crop, perspective and Upright, white balance, lens corrections, and HDR editing: HDREditMode, HDRMaxValue and the SDR sliders), keys another tool writes (ConvertToGrayscale) and local adjustments/AI masks. The point curves carry their extended companions: the reference's curve, from its extended field when it has one, replaces the plain field on each target and the extended field where the reference or the target holds one or the target is HDR-edited. An unavailable style key on the reference stops the call before any snapshot. Unavailable target values are excluded from settings_changed and named in a warning. Reference cannot be a target, including path aliases. No pixel adaptation. Returns matched and results (photo_id, snapshot id/name, settings_changed) for the targets the read-back confirmed, and no data when the read-back confirmed no target; a target whose step stopped is failed when nothing was written for it (the snapshot refused, rolled back or the catalog busy) and unknown otherwise, naming what was written and any recovery snapshot it kept; unknown IDs are not_found. Restore with apply_develop_snapshot. Photos not reached within the time budget are listed in remaining; resend exactly those. ${DEVELOP_READ_BACK}`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        reference_photo_id: photoIdSchema("Reference photo ID or file path"),
        photo_ids: photoIdArray("Target photo IDs or file paths"),
      },
      required: ["reference_photo_id", "photo_ids"],
    },
  },
];
