import type { ToolContract, ArgumentRule } from "./contract.js";
import { normalizedPoint, singlePhotoIds, AI_MASK_COMPUTE_WAIT_SECONDS } from "./shared.js";

const healNeedsSource: ArgumentRule = {
  text: 'type "heal" needs source: Lightroom does not search for a source when a Heal is written',
  holds: (args) => args.type !== "heal" || args.source !== undefined,
};

const removeTakesNoSourceOrFeather: ArgumentRule = {
  text: 'type "remove" takes no source or feather: Lightroom computes the patch and stores no feather for a Remove',
  holds: (args) => args.type !== "remove" || (args.source === undefined && args.feather === undefined),
};

const onlyRemoveGenerates: ArgumentRule = {
  text: 'generative takes type "remove": Lightroom converts only a Remove spot to Generative Remove',
  holds: (args) => args.generative !== true || args.type === "remove",
};

export const GENERATIVE_REMOVE_SECONDS = 30;

export const DISTRACTING_PEOPLE_SECONDS = { detection: 30, steady: 3, removal: 30, undo: 10 } as const;

export const REFLECTION_REMOVAL_WAIT_SECONDS = 40;

const amountAndQualityNeedOn: ArgumentRule = {
  text: "amount and quality need on: true: turning Reflection Removal off takes neither",
  holds: (args) => args.on === true || (args.amount === undefined && args.quality === undefined),
};

export const SPOT_TOOLS: readonly ToolContract[] = [
  {
    name: "list_spots",
    toolset: "develop",
    title: "List spots",
    annotations: { readOnlyHint: true, openWorldHint: false },
    develop: "drives",
    run: { plugin: "spots/HandlerSpots.list" },
    description:
      "List the photo's Remove, Heal and other spots: count, 1-based index (the order create_spot's index refers to) and complete SDK params including nested fields. Indices shift after deletion. Preserves the active tool.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: { photo_ids: singlePhotoIds("One photo ID or file path") },
      required: ["photo_ids"],
    },
  },
  {
    name: "update_spot",
    toolset: "develop",
    title: "Update Remove spot opacity",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    develop: "drives",
    run: { plugin: "spots/HandlerSpots.update" },
    description:
      "Set one Heal spot params.Opacity (uppercase, 0..1) by 1-based list_spots index. Preserves other fields/spots; sends complete selected-spot table and reads back. If Lightroom raises on the write or does not show the Opacity, a rollback is attempted, which Lightroom can ignore. Once it has shown the Opacity, nothing is written back, and that Opacity, another spot or the spot count then changing is unknown. A photo switch seen by these reads starts no rollback. Every failure after a write is unknown, naming the spot writes. Returns index/changed/SDK params. Opens Remove if needed; restores previous tool and shared Develop state.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        index: { type: "integer", minimum: 1 },
        params: {
          type: "object",
          additionalProperties: false,
          properties: { Opacity: { type: "number", minimum: 0, maximum: 1 } },
          required: ["Opacity"],
        },
      },
      required: ["photo_ids", "index", "params"],
    },
  },
  {
    name: "delete_spot",
    toolset: "develop",
    title: "Delete Remove spot",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    develop: "drives",
    run: { plugin: "spots/HandlerSpots.delete" },
    description:
      "Delete Remove spot by 1-based list_spots index (confirm:true). Returns deleted_index, remaining count/spots; later indices shift. Invalid index fails unchanged. Opens Remove if needed; restores previous tool and shared Develop state.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        index: { type: "integer", minimum: 1 },
        confirm: { type: "boolean", const: true },
      },
      required: ["photo_ids", "index", "confirm"],
    },
  },
  {
    name: "create_spot",
    toolset: "develop",
    title: "Create Remove or Heal spot",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: true },
    develop: "drives",
    duration: "long",
    run: { plugin: "spots/HandlerSpots.create" },
    description: `Add one Remove or Heal spot, after the photo's existing spots, by writing it into the photo's saved settings, without opening Develop unless generative is asked (needs spot-write admission, which get_mask_write_admission reports; shared coordinate rules apply). Read position, source and size off a fresh preview: size is the spot's radius as a fraction of the preview's longer edge. A Heal copies from source, which it needs (Lightroom does not search for one when a Heal is written); feather 0..1 (default 0.2) and opacity 0..1 (default 1). A Remove takes no source or feather. Lightroom processes a Remove and gives it its patch in one Update AI Settings, which the call runs and waits for. A Heal is written by Lightroom's native settings write, which processes it at once in one history step. Neither renders or exports. A Heal runs Update AI Settings too when it leaves the photo's AI settings out of date, as beside an AI mask or Lens Blur. Keys outside the two spot keys that changed while the spot was processed or computed are named in a warning. Refused before anything is written: with too little time left; a photo whose AI settings are already out of date (run update_ai_settings first) or whose AI state Lightroom does not report; a Remove, generative or not, on anything but a camera raw or a DNG; a Heal on anything but a camera raw, a DNG or a JPEG (TIFF, PNG, PSD, HEIC and video were not tested); a photo that holds object-aware Remove areas (RemoveAreas), which this tool does not handle; a photo holding derived spot rows (RetouchInfo) without spots (RetouchAreas), since putting it back after a failure would make Lightroom rebuild spots; a Heal on a photo holding a Heal or Clone spot with an automatic source, named by index and MaskID (on Lightroom Classic 16.0.1 writing a Heal recomputed such a source; add a Remove, or the Heal with Lightroom's Remove tool); a crop or orientation change while the call waited for the catalog (read the position from a fresh preview). Every DNG is served for Heal, Remove and generative Remove: they were tried on a film scan and on a camera raw exported as DNG; other DNG kinds, merge DNGs among them, are untried. The call waits until Lightroom has processed the new spot, then requires every value it wrote, and the earlier spots unchanged, after the write and after the compute. Otherwise it puts the photo's spots back. On a photo that had none, both spot keys are emptied, and the call is failed only when both are gone again with its AI settings current and nothing else changed (masks included). On a photo that had spots, the earlier spots are written back and the call is unknown even when they read back exactly, naming their MaskIDs. A restore no read proves is unknown. After any unknown restore, read list_spots before writing to the photo. AI settings still out of date ${AI_MASK_COMPUTE_WAIT_SECONDS} s after the compute: unknown, and nothing more is written; write nothing to the photo until Lightroom has finished. A Heal that reads current while an AI mask is still computing waits up to ${AI_MASK_COMPUTE_WAIT_SECONDS} s for it before judging, and putting the spots back waits the same for any computing AI mask or an unreadable photo; still computing or unreadable then: unknown, the photo is left as it stands and nothing is written back. Any change to an earlier spot seen during the call makes the result unknown and is named by index with the keys that changed, even when a later read shows the spot as it was. A landed Heal whose AI state Lightroom cannot report stops the call at once: unknown, no compute, and the Heal stays in place. A Heal write that raises after Lightroom took it is unknown, naming the error, and nothing more is written. For a failed or unknown result, the reason says whether the photo was restored to no spots or the restore could not be confirmed. undo_last_step undoes Lightroom's last shared history step, which may be another write. A refused call creates no spot step to undo. generative: true converts the confirmed Remove to Generative Remove, after everything above has confirmed it: the call opens the photo in Develop with the Remove tool, finds the one index of Lightroom's spot list whose MaskID is the confirmed spot's, selects it, checks that the selected spot shows that MaskID and switches it to generative fill. Lightroom generates the fill with Adobe's generative service (Firefly), so it needs an Adobe sign-in, a network connection and generative credits; an alert or failure Lightroom shows for that service, such as an expired sign-in or no credits left, is not something the call can answer. Any stop before the switch is sent (no single index with that MaskID, another spot selected, Develop or Remove not opening, a Lightroom without the switch, too little time left for the wait below) leaves only the confirmed Remove: the call is done for it, with generative.converted false and the reason. Once the switch is sent, even when Lightroom raises on it, the saved settings decide and the switch is never sent again: the call is done when the saved spot with that MaskID reads fill_method "firefly" with a changed patch and the earlier spots unchanged within ${GENERATIVE_REMOVE_SECONDS} s; anything else is unknown, and the reason names the confirmed Remove's MaskID, says what the last saved read showed for it (its index and fill_method, or no spot with that MaskID) and that no restore was attempted. The time a call needs up front includes that wait. The call restores the module, view source, selection, the Develop tool it found and, when Remove was already open, its spot selection; Lightroom offers no call that clears a spot selection, so one that was empty, or one Lightroom does not take back, is named in a warning. Returns index (the new spot's list_spots index, after the earlier spots), type, position, size, opacity, feather and source read back in the preview frame, params (the entry as saved in the photo's settings, after the conversion when one was confirmed), ai_settings_updated and, with generative: true, generative ({ converted: true }, or { converted: false, reason }).`,
    rules: [healNeedsSource, removeTakesNoSourceOrFeather, onlyRemoveGenerates],
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        type: {
          type: "string",
          enum: ["remove", "heal"],
          description: "remove: Lightroom fills the spot from around it; heal: copies from source and blends",
        },
        position: normalizedPoint("Centre of the spot in the preview"),
        size: {
          type: "number",
          exclusiveMinimum: 0,
          maximum: 0.5,
          description: "Radius of the spot as a fraction of the preview's longer edge (not pixels)",
        },
        opacity: { type: "number", minimum: 0, maximum: 1, description: "Spot opacity (default 1)" },
        feather: {
          type: "number",
          minimum: 0,
          maximum: 1,
          description: "Heal only: edge softness, 0 hard to 1 soft (default 0.2)",
        },
        source: normalizedPoint("Heal only: centre of the area the Heal copies from, in the preview"),
        generative: {
          type: "boolean",
          description:
            "Remove only: convert the confirmed Remove to Generative Remove, which uses Adobe's generative service (default false)",
        },
      },
      required: ["photo_ids", "type", "position", "size"],
    },
  },
  {
    name: "remove_distracting_people",
    toolset: "develop",
    title: "Remove distracting people",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: true },
    develop: "drives",
    duration: "long",
    run: { plugin: "spots/HandlerRemovePanel.removeDistractingPeople" },
    description: `Remove the people Lightroom's Distracting People detection finds in one photo, through Develop's Remove panel: the call opens the photo in Develop, opens Remove's Distracting People panel and asks Lightroom to detect, then applies the removal once Lightroom's detection count is above 0 and has held for ${DISTRACTING_PEOPLE_SECONDS.steady} s. Lightroom generates the fill with Adobe's generative service (Firefly), so it needs an Adobe sign-in and a network connection; an alert or failure Lightroom shows for that service is not something the call can answer. The removal changes pixels: check the photo with render_photo. Returns photo_id, detections (the count Lightroom detected, not a verified number of people) and people_filter "applied" once both the saved settings and Develop show the people filter. Lightroom gives no signal that it found nobody: a count still 0 after ${DISTRACTING_PEOPLE_SECONDS.detection} s, or one that has not held by then, is unknown with nothing written. Once the removal is sent, anything but the people filter shown within ${DISTRACTING_PEOPLE_SECONDS.removal} s is unknown, naming what was read. Lightroom records the removal as the history step Remove Distracting People. Refused before anything is sent: a photo that already holds a people filter (undo it first), also when the filter appears while Lightroom detects, as when an earlier call that answered unknown lands late; a photo Lightroom does not open Remove for; a Lightroom without the Remove panel's functions; a call cancelled before the removal or undo is sent, and one whose time left no longer covers the wait for the filter after it and restoring the view, checked while detecting and again just before sending. undo: true removes the photo's people filter instead and returns people_filter "removed" once both show it gone; a photo without one is failed with nothing sent, and a filter still shown ${DISTRACTING_PEOPLE_SECONDS.undo} s after the undo was sent is unknown. The call restores the module, view source, selection and the Develop tool it found.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        undo: { type: "boolean", description: "Remove the photo's people filter instead (default false)" },
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "set_reflection_removal",
    toolset: "develop",
    title: "Set Reflection Removal",
    annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    develop: "drives",
    duration: "long",
    run: { plugin: "spots/HandlerRemovePanel.setReflectionRemoval" },
    description: `Turn Lightroom's Reflection Removal on or off for one photo, or change its amount or quality, through Develop's Remove panel: the call opens the photo in Develop and Remove's Reflection Removal panel. on: true turns it on with the amount and quality asked, or changes them on a photo where it is on; an omitted amount or quality keeps what the panel shows. Lightroom removes the reflections in the background (turning on took about 18 s and a quality change about 6 s on one photo) and changes pixels: check the photo with render_photo. Before deciding, the call waits until the panel settles on the photo: unchanged for 4 s, its checkbox agreeing with the saved settings' reflection filter. A request the settled panel and the saved settings already show is done with nothing sent. Each change is sent alone: the last is confirmed once the panel shows the whole request (on, with the amount and quality asked or kept) and the saved settings hold the reflection filter with that amount, or no longer hold it for off; an amount change sent before a quality change, once the panel shows it on with that amount and the saved filter holds it. The panel shows a new amount about a second before Lightroom saves it, so the panel alone confirms no amount. A change not confirmed within ${REFLECTION_REMOVAL_WAIT_SECONDS} s is unknown, naming what was read, and nothing more is sent: it may still land, so check the photo before calling again. When turning on leaves no filter, Lightroom may lack its Reflection Removal model, which Remove's panel offers to download. Refused before the first change, so failed with nothing sent: a photo the settled panel does not enable or support; a panel that does not settle, as while an earlier change is still landing; a photo Lightroom does not open Remove for; a Lightroom without the panel's functions; a call cancelled, or whose time left no longer covers the wait for the panel or for the change, and restoring the view. The same cancel or shortage after an amount change and before the quality change is unknown, naming the amount change already sent. Returns photo_id, and before and after: on, amount and quality as the panel reads them. The call restores the module, view source, selection and the Develop tool it found.`,
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: singlePhotoIds("One photo ID or file path"),
        on: { type: "boolean", description: "true: Reflection Removal on; false: off" },
        amount: {
          type: "integer",
          minimum: -100,
          maximum: 100,
          description: "Removal amount, -100 to 100 (on only; default: what the panel shows)",
        },
        quality: {
          type: "string",
          enum: ["preview", "standard", "best"],
          description: "Removal quality (on only; default: what the panel shows)",
        },
      },
      required: ["photo_ids", "on"],
    },
    rules: [amountAndQualityNeedOn],
  },
];
