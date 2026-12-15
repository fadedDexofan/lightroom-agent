import { developBackground } from "./jobs.js";
import { listProfiles, setProfile } from "../../profiles/profile-tools.js";
import { serverTool, type ToolContract } from "./contract.js";
import {
  photoIdArray,
  singlePhotoIds,
  CATALOG_WRITE_WAIT_SECONDS,
  AI_MASK_COMPUTE_WAIT_SECONDS,
  FILLED_IN_WHITE_BALANCE,
  WRITE_SETTLE_SECONDS,
} from "./shared.js";

const MAX_DENOISE_PHOTO_IDS = 100;

const MAX_VIRTUAL_COPY_PHOTO_IDS = 25;

const MAX_AUTO_PHOTO_IDS = 100;

const MAX_RESET_PHOTO_IDS = 100;

const PROFILE_AMOUNT = { minimum: 0, maximum: 200 } as const;

export const AUTO_CHANGE_WAIT_SECONDS = 8;

export const RESET_LANDING_WAIT_SECONDS = 4;

export const ENHANCE_SETTLE_WAIT_SECONDS = 40;

export const PANEL_STEADY_SECONDS = 4;

export const CROP_CLOSE_SECONDS = { landing: 4, steady: 1, limit: 7 } as const;

export const profileNameSchema = {
  type: "string",
  pattern: "\\S",
  description: "Name of a profile list_profiles lists for the photos",
};

const profileSelectorProperties = {
  profile: profileNameSchema,
  group: { type: "string", pattern: "\\S", description: "The profile's group, when two groups use its name" },
  uuid: { type: "string", pattern: "\\S", description: "uuid of a Look profile list_profiles lists" },
};

export const profileSelectorSchema = {
  type: "object",
  additionalProperties: false,
  properties: profileSelectorProperties,
  oneOf: [{ required: ["profile"] }, { required: ["uuid"] }],
  dependencies: { group: ["profile"] },
};

export const DEVELOP_OPERATION_TOOLS: readonly ToolContract[] = [
  {
    name: "create_virtual_copies",
    toolset: "develop",
    title: "Create virtual copies",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    duration: "long",
    develop: "drives",
    run: { plugin: "catalog/HandlerVirtualCopies.create" },
    description: `Create one virtual copy per distinct photo (max ${MAX_VIRTUAL_COPY_PHOTO_IDS}), named copy_name if given. Creating a copy can leave a collapsed stack expanded. The warning names the source photo. Returns copies (photo_id/master_photo_id/copy_photo_id); copies made before a failure stay in data. A photo whose new copy has another master, or whose copy cannot be read back, is unknown, and its reason names every copy Lightroom created for it. Edit via copy_photo_id; repeats add more. Stops starting photos when one more would not fit its time budget; resend remaining.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: { ...photoIdArray("Photo IDs or file paths"), maxItems: MAX_VIRTUAL_COPY_PHOTO_IDS },
        copy_name: { type: "string", pattern: "\\S", description: "Name for each new virtual copy" },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "list_profiles",
    toolset: "develop",
    title: "List profiles",
    annotations: { readOnlyHint: true, openWorldHint: false },
    run: { server: serverTool(listProfiles) },
    description:
      "List the profiles one photo can take, read from Lightroom Classic's bundled profiles and the user's Camera Raw Settings and CameraProfiles folders, grouped, each with name, uuid (Looks only), treatment (color or black_and_white), settable and why_not when refused. Listed: the Look profiles whose camera restriction, if any, names the photo's camera and that take the photo's input (a raw takes Looks made for raw input, a JPEG or TIFF those made for rendered input), and, for a raw, the camera profiles (DCP) made for its camera. The camera is the model, prefixed by the make's first word unless it starts with it (SONY ILCE-7M3, Canon EOS R7), and is returned as camera; a camera name in Lightroom's files matches it, the bare model or the full make with the model, with case, spaces and underscores ignored (PENTAX K-3 Mark III, Nikon Z 6 2 and OM Digital Solutions OM-1 match the models Pentax K-3 Mark III, Z 6_2 and OM-1); every other character counts, so P45 and P45+ are two cameras; a warning says when no camera-specific profile matched a raw, which can mean a model name the rule does not match. Groups: a profile's own group (Artistic, B&W, Modern, Vintage, Adaptive and the like), except Lightroom's generic one: camera-restricted Looks and camera profiles are under Camera Matching, the Adobe Standard camera profile under Legacy, other Looks under Adobe Raw; this grouping is inferred, not yet compared with the Profile Browser. On a raw photo, set_profile can set colour and black and white profiles, including Adobe Monochrome, B&W 01 and Camera Monochrome. A Look needs its base camera profile installed for this camera or, if it names no base, the photo must be on Adobe Standard. A Look declares black and white through ConvertToGrayscale. A camera profile counts as black and white when its name holds Monochrome, Monochrom, Monotone, BW or B&W as a word, in any case, or, for Lightroom's own camera profiles, names a filter. set_profile refuses Adaptive profiles (they need per-photo AI data), every profile on a rendered photo or a DNG (whether a DNG holds raw data is not established, so a DNG lists only the Looks made for both raw and rendered input), a Look whose file lacks its table or holds data set_profile does not build, a profile that shares its name and group with another listed one unless a uuid only it has selects it, colour profiles on a black and white raw and every profile on a photo with an Adaptive profile. Favourites, hidden groups and the Profile Browser's order are not reported; groups and names are sorted. Fails, sending nothing to Lightroom, when Lightroom Classic's folder is missing.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: { photo_ids: singlePhotoIds("One photo ID or file path") },
      required: ["photo_ids"],
    },
  },
  {
    name: "set_profile",
    toolset: "develop",
    title: "Set profile",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    duration: "long",
    run: { server: serverTool(setProfile) },
    description: `Set raw photos' profile, or the amount of the profile each has, photo by photo. A warning names unrelated settings that become unavailable during the write. profile names a profile list_profiles lists for the photos, with group when two groups use the name; uuid names a Look profile. The server reads the profile from its file; inside the write gate, on the settings read there and before writing anything, the plug-in refuses a photo when no profile of that name fits it (a camera profile for another camera, a Look made for another camera or input), when more than one fits, and when list_profiles would list it as not settable, with that reason. One write per photo makes one history step. A Look writes its base CameraProfile if specified and the whole Look with its tables. A camera profile writes CameraProfile and removes the photo's Look. A black and white profile also sets ConvertToGrayscale true in that write, and Lightroom removes Vibrance, Saturation and the HSL keys: the result lists those the photo held in removed, also named in a warning. To return to colour, use set_treatment color before choosing a colour profile. Adaptive profiles require per-photo AI data and cannot be set or replaced. amount (${PROFILE_AMOUNT.minimum}-${PROFILE_AMOUNT.maximum}, 100 = as the profile was made) rewrites the photo's profile Look with that amount; refused when the photo has no active profile Look (a stub, or one without its id, name, parameters or a non-negative amount), when its profile has no amount (the Adobe Raw profiles) and on an Adaptive profile. About ${WRITE_SETTLE_SECONDS} s after its write each photo is read back: for a profile, CameraProfile as written (as before for a Look without a base camera profile), no missing camera profile, the Look's name and id (no Look after a camera profile), the requested treatment and every setting outside the profile unchanged, except that on conversion to black and white, Saturation, Vibrance and the HSL sliders can disappear and GrayMixer sliders can appear; for an amount, everything but the profile's amount unchanged; Lightroom's writer stamp Version is not compared, nor is ${FILLED_IN_WHITE_BALANCE}. Any other difference makes that photo unknown and names it; a refused photo is failed; each photo has its own outcome. Fails, writing nothing, when no installed profile has that name or uuid, or Lightroom Classic's folder is missing. Returns results, one per photo set: photo_id, profile, treatment (black_and_white or color) and amount (none for a camera profile). A photo listed twice, also by id and path, is set once. Stops starting photos when one more would not fit its time budget; resend remaining.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: { ...photoIdArray("Photo IDs or file paths"), maxItems: 100 },
        ...profileSelectorProperties,
        amount: {
          type: "integer",
          ...PROFILE_AMOUNT,
          description: "Amount of each photo's profile, 100 = as made",
        },
      },
      required: ["photo_ids"],
    },
    rules: [
      {
        text: "give one of profile, uuid and amount",
        holds: (args) => [args.profile, args.uuid, args.amount].filter((value) => value !== undefined).length === 1,
      },
      {
        text: "give group only with profile",
        holds: (args) => args.group === undefined || args.profile !== undefined,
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
      "Switch photos to black_and_white or color through Lightroom's own conversion: on a raw it also swaps the profile (Adobe Color and Adobe Monochrome) and removes or restores the HSL keys. Lightroom's command acts on the selection, so the tool selects each photo alone while it runs and restores the selection afterwards; a dispatch Lightroom dropped (it can refuse one while Library is starting) is sent once more, and a photo still unchanged after that is unknown. Returns per photo convert_to_grayscale as read back, profile {before, after} and removed: the keys the photo held and Lightroom removed with the switch (Vibrance, Saturation and the HSL keys on a switch to black_and_white, the GrayMixer keys on a switch to color), also named in a warning; compare the two profiles, since the conversion can change the profile: set_profile sets back a profile list_profiles lists as settable. GrayMixer* keys act only on a black and white photo. Stops starting photos when one more would not fit its time budget; resend remaining.",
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
    closesCropTool: true,
    run: { plugin: "develop/HandlerRotate.rotate" },
    description: `Turn photos 90° left (counter-clockwise) or right (clockwise) with Lightroom's own rotate command. When Develop's crop tool is open as the call starts, on whichever photo, and the time left covers it, the tool closes it once, which may save a pending crop on that photo, then watches the saved crop for ${CROP_CLOSE_SECONDS.landing + CROP_CLOSE_SECONDS.steady} to ${CROP_CLOSE_SECONDS.limit} s from Lightroom's confirmation of the close. A reply with data carries crop_tool_closed [{photo_id, crop_changed}]: false when the crop stayed as it was, true when the close saved a changed crop (a warning gives the crop before and after), null when the close was not confirmed, the crop could not be read or it had not settled within ${CROP_CLOSE_SECONDS.limit} s (a warning: read its crop before relying on it). The tool is left open, with a warning naming each crop the commit of pending edits may have saved, when the active photo or tool changed while it was being closed, the call was cancelled or too little time was left. A crop that may have been saved counts as written: when every photo fails, the call is unknown naming it, and failed with a warning naming the close only when the crop read back unchanged. Whether closing commits a person's unfinished drag is not established. Each photo that would start is failed with nothing written when the crop tool opens again while it is being selected, or when Lightroom does not report which Develop tool is open. The tool selects each photo alone while it turns, sends the command once and reads the orientation for several seconds; it restores the module, view source and selection afterwards. A photo whose read is not the expected orientation, an unchanged one included, is unknown, naming the command; nothing more is sent for it and the next photo starts. It may still have turned or turn later: look at a fresh render before retrying, because a second call turns it again. Returns per photo orientation {before, after}, Lightroom's codes (AB is the photo as stored). A photo listed twice, also by id and path, is turned once. Observed on Lightroom Classic 16.0.1 (macOS): turning a virtual copy left its master as it was, and turning a master left its copies. One left turn each: on a raw virtual copy with a crop, a straighten angle and a linear mask, the stored crop keys and the values the mask had stayed the same, and get_crop showed the rectangle turned with the photo at the same angle (five mask fields appeared; whether the turn added them is unknown); on a PNG virtual copy in Guided Upright, the guides and every other setting but the orientation stayed the same (how straight the turned render is was not measured). Not checked: other masks, spots, Lens Blur, a profile's lens correction, videos, photos whose file is missing, modules other than Library and Develop, and whether turning the top of a collapsed stack also turns its hidden photos. Positions read off an earlier preview no longer fit: read them from a fresh one. Stops starting photos when one more would not fit its time budget; resend remaining.`,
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
      "Save each photo's current develop settings as a named snapshot, photo by photo, each with its own outcome. A name the photo already has is refused for that photo unless replace is true. Snapshots are stored per master, so a virtual copy and its master share them: the second and later photos of one master in a call are failed, naming the first. Returns results, one per photo: photo_id and snapshot {id, name}. A photo listed twice, also by id and path, gets one snapshot. Stops starting photos when one more would not fit its time budget; resend remaining.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: { ...photoIdArray("Photo IDs or file paths"), maxItems: 100 },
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
      "Apply a listed snapshot to the named photo only. Opens the photo in Develop and compares its saved settings before the command and two seconds afterwards. If no change is visible, a warning says the photo already matched the snapshot or Lightroom did not apply it. Lightroom lists no snapshot settings to compare against. Check the photo before relying on the restore. Shared Develop restoration rules apply.",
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
    description: `Apply Auto Tone, Auto White Balance or both to up to ${MAX_AUTO_PHOTO_IDS} photos. Set tone or white_balance true (omitted=false). Opens each in Develop and waits for settled settings; shared restoration rules apply. Before each Auto command the tool waits up to ${AUTO_CHANGE_WAIT_SECONDS} s for its sliders to become available. If any stay unavailable, that photo is failed before the first command or unknown if Auto Tone already ran. Auto Tone runs first when requested. If no tone change settles in time, the tool reports that photo as unknown and skips Auto White Balance. When the tool reaches the white_balance step, it runs Auto White Balance even if the saved settings already show Auto with AutoWhiteVersion. These markers can appear without any change to the sliders. Returns results per photo with status applied and each requested field (tone or white_balance) set to applied once the changed slider values hold for a second. White balance checks both absolute and incremental sliders. Lightroom gives no completion signal for Auto. If no slider change is seen within ${AUTO_CHANGE_WAIT_SECONDS} s, the photo is unknown. Its values may already equal the Auto result or the write may still land. Read its settings before writing to it. Stops starting photos when one more would not fit its time budget; resend remaining.`,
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
        background: developBackground,
        photo_ids: { ...photoIdArray("Photo IDs or file paths"), maxItems: MAX_AUTO_PHOTO_IDS },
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
    description: `Run Lightroom's Update AI Settings on each photo, one photo at a time, without opening Develop or selecting anything: export_photos, render_photo, get_photo_detail, get_subject_box and apply_guided_upright refuse a photo whose AI settings Lightroom reports as out of date until this is done. A photo Lightroom reports as current, with no AI mask still computing, gets no update and is returned with updated false. Any other photo is updated, then read until Lightroom reports it current with no AI mask still computing, for up to ${AI_MASK_COMPUTE_WAIT_SECONDS} s: it is returned with updated true, and a warning names every develop setting that differs from the read before the update, the AI masks (MaskGroupBasedCorrections) included, apart from ${FILLED_IN_WHITE_BALANCE}. The update covers the whole photo: it recomputes its AI masks and can refresh Lens Blur depth, Enhance filters, Remove areas or an adaptive profile, and nothing is rolled back. A photo still out of date or computing when the wait ends is unknown and nothing more is written to it: do not write to it until Lightroom has finished computing, since a write while Lightroom computes can freeze it. When Lightroom cannot be asked whether a photo is current, or answers neither true nor false, that photo is failed with the cause before its update and unknown with the cause after it. A photo starts only while the time budget covers its catalog wait (up to ${CATALOG_WRITE_WAIT_SECONDS} s), the compute wait and the reply; photos not started get no update and are remaining: resend exactly those. Returns results [{photo_id, updated}]; unknown IDs are not_found.`,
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
    description: `Reset all Develop edits, including crop/masks, on up to ${MAX_RESET_PHOTO_IDS} photos (confirm:true); recover through Lightroom History. Opens each in Develop; shared restoration rules apply. Returns results per photo, status reset, only when a read of the saved settings ${RESET_LANDING_WAIT_SECONDS} s after the reset (none sooner: a read while Lightroom applies a reset can void it) shows at least one of the photo's edits changed: a develop slider, the crop, Upright, the camera profile or Look, or fewer masks, spots or Enhance filters. A value becoming available or unavailable does not count as a change. Otherwise the photo is unknown: it may have had nothing to reset, since an unedited photo reads the same before and after, or Lightroom may not have reset it; read it before retrying or writing to it. A photo that stopped being the active one in Develop before the reset is failed and nothing is reset. Stops starting photos when one more would not fit its time budget; resend remaining.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: { ...photoIdArray("Photo IDs or file paths"), maxItems: MAX_RESET_PHOTO_IDS },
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
    description: `Enable/change AI Denoise through Develop, not a develop key. Activates each photo; shared restoration rules apply. Activity Center computes in background. Same amount leaves the photo unchanged; other settings stay. Max ${MAX_DENOISE_PHOTO_IDS} photos; stops starting photos when one more would not fit its time budget; resend remaining. Returns results per photo, status applied, amount_changed with previous_amount, or unchanged. A change Lightroom shows but does not save in time makes the photo unknown, naming the amount writes, even when the amount is set back and the panel shows it: read its Denoise state before retrying.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        background: developBackground,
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
    description: `Turn Lightroom's Raw Details or Super Resolution on or off for one photo through Develop's Enhance panel; Lightroom changes the original in place (no new DNG or catalog photo). Opens the photo in Develop; shared restoration rules apply. Raw Details needs a Bayer or X-Trans raw; Super Resolution also takes eligible JPEGs, doubles the developed size (the file stays as it is) and excludes Denoise; on a raw it turns Raw Details on with it. A mode the panel does not enable for the photo is failed with nothing sent, naming Lightroom's own reason; so is a photo whose panel does not settle, and a photo that is no longer selected alone; and a call cancelled, or whose time left no longer covers the wait below and restoring the view, before setEnhance is sent. Only turning a mode off on a photo with no saved Enhance filter is done with nothing sent; every other request is sent, even one the panel already shows. Lightroom computes in the background with no completion signal, so the tool waits up to ${ENHANCE_SETTLE_WAIT_SECONDS} s until the panel shows the mode as asked and the saved Enhance filter is present exactly while any Enhance mode is on, and, for Super Resolution turned on, the cropped dimensions have doubled, or halved for it turned off. The panel does not name its photo and can lag behind a photo switch, so done can rarely come before Lightroom has changed the photo. Not settled in time is unknown and nothing more is sent: it may still finish, so check the photo before calling again. Returns photo_id, mode, on, and before and after: modes (raw_details, super_resolution, denoise as the panel reads them) and cropped_dimensions (width and height in whole pixels). Check the pixels with render_photo.`,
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
