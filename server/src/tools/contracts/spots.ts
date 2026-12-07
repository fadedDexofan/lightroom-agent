import { INTERNAL_RENDITION_EDGE } from "../../export/photo-render.js";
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

export const DISTRACTING_PEOPLE_SECONDS = { detection: 30, steady: 3, removal: 30, undo: 10 } as const;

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
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    develop: "settings",
    duration: "long",
    run: { plugin: "spots/HandlerSpots.create" },
    description: `Add one Remove spot, or one Heal spot to a photo that holds no spots, by writing it into the photo's saved settings, without opening Develop (needs spot-write admission, which get_mask_write_admission reports; shared coordinate rules apply). Read position, source and size off a fresh preview: size is the spot's radius as a fraction of the preview's longer edge. A Heal copies from source, which it needs (Lightroom does not search for one when a Heal is written); feather 0..1 (default 0.2) and opacity 0..1 (default 1). A Remove takes no source or feather. A Remove goes after the photo's existing spots; Lightroom processes it and gives it its patch in one Update AI Settings, which the call runs and waits for, with no render. Lightroom processes a written Heal only when the photo is rendered or opened in Develop, so the call renders it once at ${INTERNAL_RENDITION_EDGE} px by a temporary export that it deletes unread; a finished render leaves one Export history step and the exported mark on the photo (left_on_photo). A Heal runs Update AI Settings too when it leaves the photo's AI settings out of date, as beside an AI mask or Lens Blur. Keys outside the two spot keys that changed while the spot was processed or computed are named in a warning. Refused before anything is written: while another of this plug-in's exports runs (export_photos, render_photo, get_photo_detail, apply_guided_upright); with too little time left; a photo whose AI settings are already out of date (run update_ai_settings first) or whose AI state Lightroom does not report; a Remove on anything but a camera raw; a Heal on anything but a camera raw or a JPEG (DNG, TIFF, PNG, PSD, HEIC and video were not tested); a photo that holds object-aware Remove areas (RemoveAreas), which this tool does not handle; a photo holding derived spot rows (RetouchInfo) without spots (RetouchAreas), since putting it back after a failure would make Lightroom rebuild spots; a Heal on a photo that already holds any spot (on Lightroom Classic 16.0.1 a Heal written beside existing spots was not processed, so calling again does not help; add a Remove, or the Heal with Lightroom's Remove tool); a crop or orientation change while the call waited for the catalog (read the position from a fresh preview). The call waits until Lightroom has processed the new spot, then requires every value it wrote, and the earlier spots unchanged, after the write and after the compute. Otherwise it puts the photo's spots back. On a photo that had none, both spot keys are emptied, and the call is failed only when both are gone again with its AI settings current, nothing else changed (masks included) and no export ran; when an export ran it is unknown, saying the photo was restored to no spots and what the export left. On a photo that had spots, the earlier spots are written back and the call is unknown even when they read back exactly, naming their MaskIDs. A restore no read proves is unknown. After any unknown restore, read list_spots before writing to the photo. AI settings still out of date ${AI_MASK_COMPUTE_WAIT_SECONDS} s after the compute: unknown, and nothing more is written; write nothing to the photo until Lightroom has finished. A landed Heal whose AI state Lightroom cannot report stops the call at once: unknown, no compute, and the Heal stays in place. A done result whose render did not finish (refused, failed or never started) carries a warning that the spot is in place. For a failed or unknown result, the reason says whether the photo was restored to no spots or the restore could not be confirmed. undo_last_step undoes Lightroom's last shared history step, which may be another write: once, right after a successful Heal on a photo without spots (Lightroom Classic 16.0.1), it removed the spot write and left the render's Export step and exported mark. A refused call creates no spot step to undo. Returns index (the new spot's list_spots index, after the earlier spots), type, position, size, opacity, feather and source read back in the preview frame, params (the entry as saved in the photo's settings), ai_settings_updated and left_on_photo.`,
    rules: [healNeedsSource, removeTakesNoSourceOrFeather],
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
];
