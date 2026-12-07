import { ADOBE_RAW_PROFILE_NAMES, PROFILE_PRESET_GROUP } from "../lightroom-tables.js";
import type { ToolContract } from "./contract.js";
import {
  photoIdArray,
  singlePhotoIds,
  CATALOG_WRITE_WAIT_SECONDS,
  AI_MASK_COMPUTE_WAIT_SECONDS,
  FILLED_IN_WHITE_BALANCE,
} from "./shared.js";

const MAX_DENOISE_PHOTO_IDS = 100;

export const AUTO_CHANGE_WAIT_SECONDS = 8;

export const RESET_LANDING_WAIT_SECONDS = 4;

export const ENHANCE_SETTLE_WAIT_SECONDS = 40;

export const DEVELOP_OPERATION_TOOLS: readonly ToolContract[] = [
  {
    name: "create_virtual_copies",
    toolset: "develop",
    title: "Create virtual copies",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    duration: "long",
    develop: "drives",
    run: { plugin: "catalog/HandlerVirtualCopies.create" },
    description:
      "Create one virtual copy per distinct photo (max 25), named copy_name if given. Returns copies (photo_id/master_photo_id/copy_photo_id); copies made before a failure stay in data. A photo whose new copy has another master, or whose copy cannot be read back, is unknown, and its reason names every copy Lightroom created for it. Edit via copy_photo_id; repeats add more. Stops starting photos when one more would not fit its time budget; resend remaining.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: { ...photoIdArray("Photo IDs or file paths"), maxItems: 25 },
        copy_name: { type: "string", pattern: "\\S", description: "Name for each new virtual copy" },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "set_profile",
    toolset: "develop",
    title: "Set profile",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    duration: "long",
    develop: "settings",
    run: { plugin: "develop/HandlerDevelop.setProfile" },
    description: `Set a colour raw photo's profile by name, or the amount of the profile it has. profile (${ADOBE_RAW_PROFILE_NAMES.join(", ")}) applies the matching preset that installing the plug-in places in Lightroom's "${PROFILE_PRESET_GROUP}" group, so Lightroom resolves the profile for the photo's camera itself; one history step. Refused before writing, decided inside the write, on the settings the preset is applied over: a photo that is not raw, a black and white raw (convert it with set_treatment first) and a photo on an Adaptive profile; refused before that: a missing preset (reinstall the plug-in, then restart Lightroom), two presets of that name, and one that is not the plug-in's. amount (0-200, 100 = as the profile was made) rewrites the photo's profile Look with that amount; refused when the photo has no active profile Look (a stub, or one without its id, name, parameters or a non-negative amount), when its profile has no amount (the Adobe Raw profiles) and on an Adaptive profile. About 2 s after the write the photo is read back: by name, CameraProfile Adobe Standard, no missing camera profile, the profile's name and id, the treatment unchanged and every setting outside the profile unchanged; for an amount, everything but the profile's amount unchanged; Lightroom's writer stamp Version is not compared, nor is ${FILLED_IN_WHITE_BALANCE}. Any other difference is unknown and names it. Returns photo_id, profile and amount.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        profile: { type: "string", enum: ADOBE_RAW_PROFILE_NAMES, description: "Adobe Raw profile to set" },
        amount: {
          type: "integer",
          minimum: 0,
          maximum: 200,
          description: "Amount of the photo's profile, 100 = as made",
        },
      },
      required: ["photo_ids"],
    },
    rules: [
      {
        text: "give profile or amount, not both",
        holds: (args) => (args.profile === undefined) !== (args.amount === undefined),
      },
    ],
  },
  {
    name: "set_treatment",
    toolset: "develop",
    title: "Set treatment",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    duration: "long",
    develop: "drives",
    run: { plugin: "develop/HandlerTreatment.set" },
    description:
      "Switch photos to black_and_white or color through Lightroom's own conversion: on a raw it also swaps the profile (Adobe Color and Adobe Monochrome) and removes or restores the HSL keys. Lightroom's command acts on the selection, so the tool selects each photo alone while it runs and restores the selection afterwards; a dispatch Lightroom dropped (it can refuse one while Library is starting) is sent once more, and a photo still unchanged after that is unknown. Returns per photo convert_to_grayscale as read back and profile {before, after}; compare the two, since the conversion can change the profile: set_profile sets Adobe Color or Adobe Landscape back, and no tool sets any other profile back. GrayMixer* keys act only on a black and white photo. Stops starting photos when one more would not fit its time budget; resend remaining.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: { ...photoIdArray("Photo IDs or file paths"), maxItems: 100 },
        treatment: { type: "string", enum: ["color", "black_and_white"] },
      },
      required: ["photo_ids", "treatment"],
    },
  },
  {
    name: "rotate_photos",
    toolset: "develop",
    title: "Rotate photos",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    duration: "long",
    develop: "drives",
    run: { plugin: "develop/HandlerRotate.rotate" },
    description:
      "Turn photos 90° left (counter-clockwise) or right (clockwise) with Lightroom's own rotate command. While Develop's crop tool is open, whichever photo it is open on, each photo that would start is failed with nothing written: close the tool first; the same when Lightroom does not report which Develop tool is open. The tool selects each photo alone while it turns, sends the command once and reads the orientation for several seconds; it restores the module, view source and selection afterwards. A photo whose read is not the expected orientation, an unchanged one included, is unknown, naming the command; nothing more is sent for it and the next photo starts. It may still have turned or turn later: look at a fresh render before retrying, because a second call turns it again. Returns per photo orientation {before, after}, Lightroom's codes (AB is the photo as stored). A photo listed twice, also by id and path, is turned once. Observed on Lightroom Classic 16.0.1 (macOS): turning a virtual copy left its master as it was, and turning a master left its copies. One left turn each: on a raw virtual copy with a crop, a straighten angle and a linear mask, the stored crop keys and the values the mask had stayed the same, and get_crop showed the rectangle turned with the photo at the same angle (five mask fields appeared; whether the turn added them is unknown); on a PNG virtual copy in Guided Upright, the guides and every other setting but the orientation stayed the same (how straight the turned render is was not measured). Not checked: other masks, spots, Lens Blur, a profile's lens correction, videos, photos whose file is missing, modules other than Library and Develop, and whether turning the top of a collapsed stack also turns its hidden photos. Positions read off an earlier preview no longer fit: read them from a fresh one. Stops starting photos when one more would not fit its time budget; resend remaining.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: { ...photoIdArray("Photo IDs or file paths"), maxItems: 100 },
        direction: { type: "string", enum: ["left", "right"] },
      },
      required: ["photo_ids", "direction"],
    },
  },
  {
    name: "list_develop_snapshots",
    toolset: "develop",
    title: "List develop snapshots",
    annotations: { readOnlyHint: true, openWorldHint: false },
    develop: "reads",
    run: { plugin: "develop/HandlerSnapshots.list" },
    description:
      "List a photo's develop snapshots with their ids and names. A virtual copy's snapshots are listed on its master and on every copy of it.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "create_develop_snapshot",
    toolset: "develop",
    title: "Create develop snapshot",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    develop: "settings",
    run: { plugin: "develop/HandlerSnapshots.create" },
    description:
      "Save the current develop settings as a named snapshot. Duplicate names are rejected unless replace is true.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        name: { type: "string", pattern: "\\S", description: "Snapshot name" },
        replace: { type: "boolean", description: "Replace the existing snapshot with this name (default false)" },
      },
      required: ["photo_ids", "name"],
    },
  },
  {
    name: "apply_develop_snapshot",
    toolset: "develop",
    title: "Apply develop snapshot",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    develop: "drives",
    run: { plugin: "develop/HandlerSnapshots.apply" },
    description:
      "Restore a photo's develop settings from one of the snapshots listed for it; only the photo named changes, not its master or other copies. Opens the photo in Develop; shared Develop restoration rules apply.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        snapshot_id: { type: "string", minLength: 1, description: "Snapshot id returned for this photo" },
      },
      required: ["photo_ids", "snapshot_id"],
    },
  },
  {
    name: "delete_develop_snapshot",
    toolset: "develop",
    title: "Delete develop snapshot",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    develop: "drives",
    run: { plugin: "develop/HandlerSnapshots.delete" },
    description:
      "Delete one snapshot listed for the photo. Snapshots are stored per master, so deleting one through a virtual copy deletes it for the master and every copy. Opens the photo in Develop; shared Develop restoration rules apply.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        snapshot_id: { type: "string", minLength: 1, description: "Snapshot id returned for this photo" },
      },
      required: ["photo_ids", "snapshot_id"],
    },
  },
  {
    name: "apply_auto_adjustments",
    toolset: "develop",
    title: "Apply auto adjustments",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    duration: "long",
    develop: "drives",
    run: { plugin: "develop/HandlerDevelop.applyAutoAdjustments" },
    description: `Apply Auto Tone, Auto White Balance or both to up to 100 photos. Set tone or white_balance true (omitted=false). Opens each in Develop and waits for settled settings; shared restoration rules apply. Returns results per photo, status applied once the changed values hold for a second. Lightroom gives no completion signal for Auto, so a photo where no change is seen within ${AUTO_CHANGE_WAIT_SECONDS} s is unknown: Auto may still land (or had nothing to change), so read its settings before writing to it. Stops starting photos when one more would not fit its time budget; resend remaining.`,
    rules: [
      {
        text: "tone or white_balance must be true",
        holds: (args) => args.tone === true || args.white_balance === true,
      },
    ],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: { ...photoIdArray("Photo IDs or file paths"), maxItems: 100 },
        tone: { type: "boolean", description: "Apply Lightroom Auto Tone (default false)" },
        white_balance: { type: "boolean", description: "Apply Lightroom Auto White Balance (default false)" },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "update_ai_settings",
    toolset: "develop",
    title: "Update AI settings",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    duration: "long",
    develop: "settings",
    run: { plugin: "masks/HandlerAiSettings.updateAISettings" },
    description: `Run Lightroom's Update AI Settings on each photo, one photo at a time, without opening Develop or selecting anything: export_photos, render_photo, get_photo_detail and apply_guided_upright refuse a photo whose AI settings Lightroom reports as out of date until this is done. A photo Lightroom reports as current, with no AI mask still computing, gets no update and is returned with updated false. Any other photo is updated, then read until Lightroom reports it current with no AI mask still computing, for up to ${AI_MASK_COMPUTE_WAIT_SECONDS} s: it is returned with updated true, and a warning names every develop setting that differs from the read before the update, the AI masks (MaskGroupBasedCorrections) included, apart from ${FILLED_IN_WHITE_BALANCE}. The update covers the whole photo: it recomputes its AI masks and can refresh Lens Blur depth, Enhance filters, Remove areas or an adaptive profile, and nothing is rolled back. A photo still out of date or computing when the wait ends is unknown and nothing more is written to it: do not write to it until Lightroom has finished computing, since a write while Lightroom computes can freeze it. When Lightroom cannot be asked whether a photo is current, or answers neither true nor false, that photo is failed with the cause before its update and unknown with the cause after it. A photo starts only while the time budget covers its catalog wait (up to ${CATALOG_WRITE_WAIT_SECONDS} s), the compute wait and the reply; photos not started get no update and are remaining: resend exactly those. Returns results [{photo_id, updated}]; unknown IDs are not_found.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray("Photo IDs or file paths"),
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "reset_develop_adjustments",
    toolset: "develop",
    title: "Reset develop adjustments",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    duration: "long",
    develop: "drives",
    run: { plugin: "develop/HandlerDevelop.resetDevelopAdjustments" },
    description: `Reset all Develop edits, including crop/masks, on up to 100 photos (confirm:true); recover through Lightroom History. Opens each in Develop; shared restoration rules apply. Returns results per photo, status reset, only when a read of the saved settings ${RESET_LANDING_WAIT_SECONDS} s after the reset (none sooner: a read while Lightroom applies a reset can void it) shows at least one of the photo's edits changed: a develop slider, the crop, Upright, the camera profile or Look, or fewer masks, spots or Enhance filters. Otherwise the photo is unknown: it may have had nothing to reset, since an unedited photo reads the same before and after, or Lightroom may not have reset it; read it before retrying or writing to it. A photo that stopped being the active one in Develop before the reset is failed and nothing is reset. Stops starting photos when one more would not fit its time budget; resend remaining.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: { ...photoIdArray("Photo IDs or file paths"), maxItems: 100 },
        confirm: { type: "boolean", enum: [true], description: "Confirm discarding all develop adjustments" },
      },
      required: ["photo_ids", "confirm"],
    },
  },
  {
    name: "apply_denoise",
    toolset: "develop",
    title: "Apply denoise",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    duration: "long",
    develop: "drives",
    run: { plugin: "develop/HandlerDevelop.applyDenoise" },
    description:
      "Enable/change AI Denoise through Develop, not a develop key. Activates each photo; shared restoration rules apply. Activity Center computes in background. Same amount leaves the photo unchanged; other settings stay. Max 100 photos; stops starting photos when one more would not fit its time budget; resend remaining. Returns results per photo, status applied, amount_changed with previous_amount, or unchanged. A change Lightroom shows but does not save in time makes the photo unknown, naming the amount writes, even when the amount is set back and the panel shows it: read its Denoise state before retrying.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: {
          ...photoIdArray("Photo IDs or file paths"),
          maxItems: MAX_DENOISE_PHOTO_IDS,
        },
        amount: {
          type: "integer",
          minimum: 1,
          maximum: 100,
          description: "Denoise amount, as on the Develop panel slider (Lightroom's default is 50)",
        },
        restore_selection: {
          type: "boolean",
          description:
            "Put the user's module, view source and selection back afterwards (default true). Pass false when calling in back-to-back batches: restoring loads one more photo per call.",
        },
      },
      required: ["photo_ids", "amount"],
    },
  },
  {
    name: "enhance_photo",
    toolset: "develop",
    title: "Enhance photo",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    duration: "long",
    develop: "drives",
    run: { plugin: "develop/HandlerEnhance.set" },
    description: `Turn Lightroom's Raw Details or Super Resolution on or off for one photo through Develop's Enhance panel; Lightroom changes the original in place (no new DNG or catalog photo). Opens the photo in Develop; shared restoration rules apply. Raw Details needs a Bayer or X-Trans raw; Super Resolution also takes eligible JPEGs, doubles the developed size (the file stays as it is) and excludes Denoise; on a raw it turns Raw Details on with it. A mode the panel does not enable for the photo is failed with nothing sent, naming Lightroom's own reason; so is a photo whose panel does not settle, and a photo that is no longer selected alone. Only turning a mode off on a photo with no saved Enhance filter is done with nothing sent; every other request is sent, even one the panel already shows. Lightroom computes in the background with no completion signal, so the tool waits up to ${ENHANCE_SETTLE_WAIT_SECONDS} s until the panel shows the mode as asked and the saved Enhance filter is present exactly while any Enhance mode is on, and, for Super Resolution turned on, the cropped dimensions have doubled. The panel does not name its photo and can lag behind a photo switch, so done can rarely come before Lightroom has changed the photo. Not settled in time is unknown and nothing more is sent: it may still finish, so check the photo before calling again. Returns photo_id, mode, on, and before and after: modes (raw_details, super_resolution, denoise as the panel reads them) and cropped_dimensions (width and height in whole pixels). Check the pixels with render_photo.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        mode: {
          type: "string",
          enum: ["raw_details", "super_resolution"],
          description: "Enhance mode to turn on or off",
        },
        on: { type: "boolean", description: "true turns the mode on, false off" },
      },
      required: ["photo_ids", "mode", "on"],
    },
  },
];
