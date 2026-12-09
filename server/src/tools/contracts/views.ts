import type { ToolContract } from "./contract.js";
import { photoIdArray } from "./shared.js";

const MODULES = ["library", "develop", "map", "book", "slideshow", "print", "web"] as const;

export const SLIDESHOW_MINIMUM_TEXT =
  "start_slideshow takes at least two different photos: with one photo selected, Lightroom plays the whole filmstrip";

export const SLIDESHOW_STOP_HOLD_SECONDS = 3;

export const VIEW_TOOLS: readonly ToolContract[] = [
  {
    name: "show_module",
    toolset: "core",
    title: "Show module",
    annotations: { readOnlyHint: true, openWorldHint: false },
    develop: "drives",
    run: { plugin: "views/HandlerModules.showModule" },
    rules: [
      {
        text: "give exactly one of module or view",
        holds: (args) => ["module", "view"].filter((key) => args[key] !== undefined).length === 1,
      },
    ],
    description:
      "Show a Lightroom module, or Library's People view, on the user's screen. The module is confirmed by reading back the module Lightroom shows; asking for the module already showing switches nothing (switched false). view people opens Library's People view: Lightroom offers no read of the view, so the reply confirms the library module and reports view_confirmed false; the People view can clear the selection, which is not restored, and a warning says so. Returns module, switched, and view and view_confirmed for the People view. Catalog unchanged.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        module: { type: "string", enum: [...MODULES], description: "The module to show" },
        view: { type: "string", enum: ["people"], description: "people: Library's People view" },
      },
    },
  },
  {
    name: "start_slideshow",
    toolset: "core",
    title: "Start slideshow",
    annotations: { readOnlyHint: true, openWorldHint: false },
    develop: "drives",
    run: { plugin: "views/HandlerModules.startSlideshow" },
    rules: [
      {
        text: SLIDESHOW_MINIMUM_TEXT,
        holds: (args) => new Set((args.photo_ids as unknown[] | undefined)?.map(String)).size >= 2,
      },
    ],
    description:
      "Play Lightroom's impromptu slideshow of chosen photos on the user's screen. The photos must be visible in the active source or share one folder on disk, which is then shown; otherwise the call is refused, and a failure after the view changed puts the view back; when that rollback fails too, stop_slideshow can finish it. Captures the current module, source and selection, selects the photos alone, the first one given active, and starts Lightroom's slideshow of the selection, which plays in the order and with the playback settings Lightroom has, not the order given. Lightroom reports no playing state, so nothing refuses another call while the slideshow plays: call stop_slideshow before any other call. A photo not in the catalog starts nothing and is listed not_found. A second start before stop_slideshow is refused. Returns photo_ids, source_changed and next_call. Catalog unchanged.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      properties: {
        photo_ids: photoIdArray(
          "The photos to show, by photo ID or file path; the first one given becomes the active photo",
        ),
      },
      required: ["photo_ids"],
    },
  },
  {
    name: "stop_slideshow",
    toolset: "core",
    title: "Stop slideshow",
    annotations: { readOnlyHint: true, openWorldHint: false },
    develop: "drives",
    run: { plugin: "views/HandlerModules.stopSlideshow" },
    description: `Stop Lightroom's slideshow and bring back the module, source and selection start_slideshow captured, since Lightroom restores none of them itself; the module, source and selection are read back once everything is restored and watched for ${SLIDESHOW_STOP_HOLD_SECONDS} s (a chosen window, not a measured bound), because after a stop Lightroom was seen to select a slideshow photo by itself after the restore; a view Lightroom changes in that time is restored once more and watched again, and restored is true only while all three still show as captured at the end, an empty captured selection as empty. The stop is sent, not confirmed: Lightroom reports no playing state; stop_sent is false when Lightroom raised on it, named in a warning, and the view is restored all the same. Returns stop_sent and restored; a part that could not be restored is named in a warning, and the capture is kept, so calling stop_slideshow again tries the restore again, while start_slideshow may already start a new slideshow. With no capture held (no start_slideshow since the plug-in started, or already restored), the view is left as it is, restored is false and a warning says so. Catalog unchanged.`,
    inputSchema: { type: "object", additionalProperties: false, properties: {} },
  },
];
