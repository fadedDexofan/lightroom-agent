# Tools: how they fit together

Each tool's description states its arguments, rules, outcomes and observations exactly: read it before a call you have not made in this session. This file adds only what spans tools, the choice between them and the recovery the descriptions leave out.

## Connection, toolsets and read-only mode

- On a connection or build error, read its text: it names the cause and the remedy. Pass the remedy to the person and do not retry in a loop. Lightroom loads a plug-in only when it starts, and only the server that owns the plug-in connection installs it. A different lightroom-agent build in another client is one cause of a loaded-build mismatch: use one build in every client. If the mismatch persists, ask the person to compare the path printed by `install-plugin` with the path enabled in Plug-in Manager.
- Toolsets: core is always on; `develop`, `masks` or `all` add the rest. They are fixed at server start, so a changed setting needs a restarted server and does not add tools to a running session.
- Read-only mode hides and refuses every write, including exports, the tools that write files (`export_photo_metadata`, `export_develop_preset`, `get_photo_preview_files`, `get_develop_settings_file`, `resolve_file_names`), `get_photo_detail`, `render_photo` and `get_subject_box`; `show_module` and the slideshow tools stay available, since they change Lightroom's screen and selection, not the catalog. Reads that use Develop (`describe_develop_keys`, `get_lens_blur`, `list_spots`) can still switch the module, photo or selected mask briefly, then restore the view; they change no photo data of their own, though they commit a pending Develop edit first, as [most calls do](#outcomes-ordering-and-time).
- `undo_last_step` undoes the last shared history step, which may be the person's or another plug-in's, and Lightroom can merge recent plug-in writes into one step. Use a snapshot to go back instead, or a recorded value where [the way-back rule](../../SKILL.md#ground-rules) allows it.

## Identify the catalog and the photos

- Photo ids belong to one catalog: after the person switches catalogs, call `get_catalog_info` again and resolve the ids anew.
- Prefer ids to paths: a path names the master, never a virtual copy, and a virtual copy keeps its master's filename. `get_photo_metadata` tells copies and stacks apart.
- To find the photos of a list of file names (from a client, a delivery folder or a shot list), call `resolve_file_names` once rather than `search_photos` per name, then read the file it names.
- To filter by format in `search_photos` or `create_smart_collection`, use `file_type` with Lightroom's format name, such as `HEIC`, `JPG` or `RAW`.
- `search_photos` does not see the hidden members of a collapsed stack: read a top's `member_photo_ids` to reach them.
- Follow pagination (`limit`, `offset`, `has_more`) until the set is complete.

## Outcomes, ordering and time

The outcome table is in [SKILL.md](../../SKILL.md#read-every-replys-outcome). In addition:

- `failed` covers every problem found before anything was written: a broken argument rule (each description lists its "Rules:"), an unknown id, a value out of range, a rule between develop keys. Fix the argument; nothing needs repair.
- A tool that wrote in Develop and then put things back (an inverted mask copy, a spot update, Denoise, Guided Upright) still answers `unknown`: read the photo before retrying.
- Develop calls, the tools that select photos and reads of a photo's develop settings, masks or snapshots wait for each other in arrival order across every client; catalog reads, other catalog writes, previews and exports do not. Send one call and wait for its reply.
- A cancelled or timed-out call starts nothing new, but a write already running can still land, and the call's own rollback may not run before its deadline (Guided Upright can leave its new guides stored). Follow the restore status the reply reports and read the affected state before retrying or reporting a rollback.
- Photo-list writers: `set_develop_settings_batch`, `reset_develop_adjustments`, `apply_denoise`, `set_process_version`, `apply_auto_adjustments`, `create_mask_batch`, `set_treatment`, `rotate_photos`, `create_virtual_copies`, `set_profile`, `create_develop_snapshot`, `update_ai_settings`, `apply_develop_preset`, `copy_develop_settings`, `match_photo_style`, `export_photos` and `import_photos`. Each stops starting photos before its time budget ends and lists the rest in `remaining`: resend exactly `remaining`, never the whole list. Each shows a progress bar in Lightroom's activity area (preset and copy only when applying, not on a dry run); reads show none.
- For `background: true` on MCP, `apply_auto_adjustments` and `apply_denoise` automatically continue with only the photos left when time ran out, each batch in a new Develop turn. `export_photos` runs once. Send its `remaining` to a new folder. The CLI cannot start jobs. Keep the leader running and poll `get_job` by `job_id` for the finished `result`. Progress counts attempts. The last 50 finished results stay available for 30 minutes. If you lose a job or its reply, check the photos or files before retrying.
- The bar's Cancel (×) stops the batch: the photo in flight starts no further write and is classed by what was written for it, and the rest are listed in `remaining`; an entry the tool held back, refused or found listed twice keeps its own class. For a background job use `cancel_job` and poll until finished. Keep the session that owns the bridge open until you have the result. Other clients can disconnect. Closing the sole stdio client shuts down the leader, which asks active jobs to stop. Work in flight may still land. Cancelling a foreground request from the client stops the batch the same way, but the client gets no reply and so no `remaining`, and work already started can still land. Before sending any photo again, make sure the cancelled batch has finished, then read what the tool changes:
  - A Develop read (`get_develop_settings`, `list_masks`) waits for the cancelled call only while that call still holds its Develop turn: until Lightroom finishes it, at most 60 s after its time budget, and not across a reconnect or a change of leader. After that, and always for `create_virtual_copies`, `export_photos` and `import_photos`, ask the photographer to confirm that Lightroom's activity bar is gone before reading.
  - Then read: for Develop and mask tools `get_develop_settings` or `list_masks`; for `create_develop_snapshot` `list_develop_snapshots` on each affected master; for `match_photo_style` also `list_develop_snapshots`, for its recovery snapshot; for `create_virtual_copies` the master's `get_photo_metadata` `virtual_copy.copy_photo_ids`, compared with the ids from before; for `export_photos` the destination folder; for `import_photos` the catalog, the `copy_to` files and the collection membership. An ambiguous read gives no basis for a retry.
  - While Lightroom computes AI masks it shows its bars as one summary item with no Cancel (Lightroom Classic 16.0, an adaptive preset), so a batch that computes AI masks is stopped only from the client, or runs to its end.
- A folder import lists remaining source files: retry one with `copy_to` set to its corresponding destination subfolder (a remaining `/in/day/a.raw` from importing `/in` into `/out` goes to `/out/day`), not the original root.
- Tools that open a photo in Develop restore the person's module, view source and selection afterwards. Every call but a ping, `get_job`, `cancel_job`, `get_photo_preview`, `get_photo_previews`, `get_photo_preview_files`, `get_photo_stats`, `find_duplicate_groups`, `assess_focus`, `get_mask_status`, `get_catalog_info` and `measure_image`, which never reaches Lightroom, first commits a slider change the person has pending in Develop, so do not run calls while the person is editing a photo.

## Read the state

- Check `get_photo_metadata` with `lens_profile: true` when corners look soft or vignetted.
- Keep values inside the live range `describe_develop_keys` reports for the photo; local slider ranges need a `mask_id`.
- `summarize_develop_settings` gives medians and ranges by camera and ISO for rated photos: read it to learn the person's habitual base before proposing values.

## Write develop settings

- `set_develop_settings` writes by the SDK names; never invent key names, since the schema lists every key it accepts. Never write the raw `Crop*` keys: use `set_crop`.
- Colour Grading's shadow and highlight hue and saturation, and Balance, are stored under the `SplitToning*` names (`SplitToningShadowHue`, `SplitToningHighlightSaturation`, `SplitToningBalance`); their luminance (`ColorGradeShadowLum`, `ColorGradeHighlightLum`), midtones, global and blending under `ColorGrade*`.
- For Lightroom's automatic white balance use `apply_auto_adjustments`, not a label written with `set_develop_settings`. Send `Temperature` and `Tint` only to RAWs. A refused white-balance write refuses the photo's other keys too. Resend those without the white-balance keys.
- For JPEG, TIFF, PNG and HEIC photos, send both slider positions together in `set_develop_settings` or its batch form. `IncrementalTemperature` runs from −150 (cooler) to +100 (warmer), `IncrementalTint` from −100 (greener) to +100 (more magenta). To move just one slider, read the other first and send its current value. The write sets `WhiteBalance` to `Custom` even at 0/0. If the photo stores `Temperature` or `Tint`, reset its white balance first and check that both absolute keys are gone before sending the increments. Check the cast on a fresh render.
- Keys that need their own tool: `ConvertToGrayscale` (`set_treatment`), Denoise (`apply_denoise`), Raw Details and Super Resolution (`enhance_photo`), Lens Blur (`set_lens_blur`), process version (`set_process_version`), crop (`set_crop`), Guided Upright (`apply_guided_upright`), global Point Color (`edit_point_colors`), the profile (`set_profile`).
- `edit_point_colors` moves one colour family across the whole frame; masks keep their own swatches (`edit_mask_point_colors`).

Groups observed on Lightroom Classic 16.0 and 16.0.1 (range, read-back and a render that changed as expected, on test images):

| Group | Keys |
| --- | --- |
| Chromatic aberration | `AutoLateralCA` 0/1 (Remove Chromatic Aberration) |
| Lens profile | `LensProfileEnable` 0/1; `LensProfileDistortionScale` and `LensProfileVignettingScale` 0..200 (100 is the profile's full correction): distortion changes the frame's geometry, vignetting only the corners' brightness. Without an enabled profile Lightroom resolves for the photo (`get_photo_metadata` `lens_profile` shows `enabled` with a `name` or `filename`) a scale is stored and renders nothing, and that photo's result carries a warning |
| Defringe | `DefringePurpleAmount`, `DefringeGreenAmount` 0..20; hue ranges `DefringePurpleHueLo/Hi`, `DefringeGreenHueLo/Hi`. Renders nothing on a black and white photo |
| Color Grading | as above; hues 0..360 (about 45 amber, 120 green, 220 blue, 300 magenta), saturations 0..100, luminances and balance −100..100, `ColorGradeBlending` 0..100 (default 50) |
| Black and white mix | `GrayMixerRed`, `GrayMixerOrange`, `GrayMixerYellow`, `GrayMixerGreen`, `GrayMixerAqua`, `GrayMixerBlue`, `GrayMixerPurple`, `GrayMixerMagenta` −100..100 |
| Upright and transform | `PerspectiveUpright` 0–4 ([modes](../genres/architecture-landscape.md#upright-and-projection)); `PerspectiveVertical`, `PerspectiveHorizontal`, `PerspectiveAspect`, `LensManualDistortionAmount` −100..100; `PerspectiveRotate` −10..10; `PerspectiveScale` 50..150; `PerspectiveX`, `PerspectiveY` (offset) −100..100 in steps of 0.1 |
| Lens vignetting | `VignetteAmount` −100..100; `VignetteMidpoint` 0..100 (default 50), which renders nothing while `VignetteAmount` is 0 |
| Calibration | `ShadowTint` (shadow tint, green to magenta), `RedHue`, `RedSaturation`, `GreenHue`, `GreenSaturation`, `BlueHue`, `BlueSaturation` −100..100; kept on rendered files too |
| Effects and curve | `PostCropVignetteHighlightContrast` 0..100, which renders nothing while `PostCropVignetteAmount` is 0 or `PostCropVignetteStyle` is 3 (Paint Overlay); `CurveRefineSaturation` 0..100 (default 100, the tone curve's saturation refinement) |
| Glow | `Glow`, `GlowRange`, `GlowSpread` 0..100, `GlowWarmth` −100..100, `GlowStyle` 0 diffusion, 1 bloom, 2 halation, 3 motion, 4 streak, `GlowDirection` −180..180 |
| Projection | `ReshapeAmount` 0..100 |

Not settable and not to be invented: legacy `ChromaticAberrationR/B` and `Defringe` (they read back and render nothing), the profile keys `CameraProfile` and `Look` (use `set_profile`), Upright mode 5 and the guide keys (use `apply_guided_upright`).

## Crop

To re-crop, read and keep `get_crop`. A tighter frame inside the current crop is one `set_crop` with `relative_to: "crop"`, placed on an ordinary preview. A frame that needs area outside the crop needs the whole photo first, because previews show only the current crop. Set `set_crop` with rectangle 0, 0, 1, 1 and angle 0 (a full rectangle at any other angle leaves the photo and is refused) and look at a fresh preview. Then write the new frame with `relative_to: "photo"` and the intended angle; the tool checks that it fits. That preview is unrotated, so place the new frame's centre and size on it and let the angle turn the frame around that centre. To undo, write the kept rectangle and angle back.

## Guided Upright

- Before `apply_guided_upright`, set `PerspectiveUpright` and `PerspectiveVertical` to 0, any other manual transform to neutral, `LensManualDistortionAmount` to 0 and, when the stored profile has distortion, `LensProfileEnable` or `LensProfileDistortionScale` to 0. Then read all 2 to 4 guides from one fresh preview, crop and straighten included.
- Afterwards read `reset` and `crop` in the reply, look at a fresh preview, then crop again: Lightroom sets the straighten angle and `PerspectiveVertical` back to 0. Do not draw `stored_guides` on a preview or send it back as guides.
- Do not open another photo or change the crop or orientation during the call. After `unknown`, read the photo before any retry.

## Rotate

`rotate_photos` turns again on every call: after `unknown`, look at a fresh render before resending, and read every position again from a fresh preview. Whether turning the top of a collapsed stack also turns its hidden photos is not known: compare those before and after.

## Spots

- `list_spots` gives each spot's `spot_id` and full Lightroom `params`. For a painted stroke, trace `points` in order on the current preview. Each `{x, y}` is a dab centre in fractions of width and height. Multiply `size` by the longer edge in pixels for the initial brush radius. If the frame cannot be read, the call warns and omits both fields.
- For a wire or fibre, use `create_spot` with `type: "remove"` and `stroke: {points, size}`. Trace the centreline on a fresh preview with at least two ordered `{x, y}` points. Use the same units as `list_spots`. Even a two-point path can exceed the limit of 2,000 sampled dabs. The plug-in refuses strokes over that limit without writing. Shorten the path or increase `size` if the wider brush will spare nearby detail. The visible strip measured about 0.66–0.80 of the brush diameter on two strokes. Check the render for remnants and nearby detail. For a circle give `position` and `size` instead. Heal and generative fill take circles only. A Heal or stroke cannot be added beside an automatic-source Heal or Clone.
- Check `get_mask_write_admission` before `create_spot` ([masks](masks.md#constructing-writes-need-admission)); after `unknown`, read `list_spots` before the next spot write. Use `generative: true` only where [the destination](../../SKILL.md#the-destination-decides-which-edits-are-allowed) allows generative edits; after an `unknown` conversion, render the photo as well, since the conversion may still land.
- While the photographer is cropping (Develop shows the crop tool), every call that would open a photo or the masking or Remove tool in Develop is refused with nothing written; only `rotate_photos` closes the crop tool itself. Ask the photographer to finish or cancel the crop, then call again.

## Distracting People

- `remove_distracting_people` fills the removed areas through Adobe's generative service: use it only where [the destination](../../SKILL.md#the-destination-decides-which-edits-are-allowed) allows generative edits. Render the photo before and after with `render_photo`; the removal should change only where Lightroom detected someone. Judge the fill at delivery size and at 1:1.
- After `unknown`, render the photo before calling again: the removal may still land.
- To take the removal back, call again with `undo: true`, not `undo_last_step`, which undoes whatever step is last.

## Reflection Removal

- `set_reflection_removal` computes the result with Lightroom's own model: use it only where [the destination](../../SKILL.md#the-destination-decides-which-edits-are-allowed) allows AI edits, render the photo before and after with `render_photo` and judge it at delivery size and at 1:1.
- After `unknown`, render the photo before calling again: the change may still land. When turning it on leaves no filter, ask the person to open Remove's Reflections panel in Lightroom, which offers to download the model.

## Black and white

- `set_treatment` swaps a RAW's profile with the treatment. On a RAW Lightroom also removes or restores Saturation and Vibrance, and Adobe Monochrome brings its own tone curve and a little Clarity (observed on Lightroom Classic 16.0): judge the converted base on a render. `set_profile` sets back only a profile `list_profiles` lists as settable for the photo, so convert a virtual copy rather than a master whose profile matters.
- `match_photo_style` fails a target whose treatment differs from the reference: convert it first.
- An amount needs a creative profile (Artistic, Modern, Vintage and the like): the Adobe Raw profiles have none.

## Snapshots, virtual copies, history

- Name a snapshot after the photo and the moment (filename plus "before grading") and check the name before applying or deleting it. Deleting a snapshot through a virtual copy deletes it for the master and every copy.
- After an `unknown` photo or a cancelled call, read `list_develop_snapshots` on each affected master before creating again: a snapshot leaves the develop settings and masks as they were, so `get_develop_settings` and `list_masks` cannot show whether it was made.
- Edit a virtual copy through its `copy_photo_id`. A new copy joins its master's stack, and `create_virtual_copies` occasionally fails inside Lightroom without creating anything (both observed on Lightroom Classic 16.0): read the master's `copy_photo_ids` before one retry.
- `match_photo_style` makes a recovery snapshot per target before writing; `apply_develop_snapshot` restores it.

## Presets, copying and automatic adjustments

- Run `copy_develop_settings` with `dry_run` first, and for a set always name the keys. A full copy replaces the targets' masks. Each profile or white-balance paste overwrites Lightroom's Develop clipboard: tell the person if they rely on it. Judge white balance moved between a RAW and a JPEG on a render, not by comparing numbers.
- `apply_develop_preset` and `copy_develop_settings` compute AI masks on each target ([masks](masks.md#ai-masks-judged-on-the-photo)).
- `match_photo_style` transfers the global look and leaves out what describes one photo; transfer a crop, white balance or masks by other means, one photo at a time. HDR editing stays per photo: `match_photo_style` never carries `HDREditMode`, `HDRMaxValue` or the SDR sliders, so turn HDR on per target with `set_develop_settings`.
- Saving, comparing and exporting presets: [looks](../workflow/looks.md#make-a-preset-from-a-tuned-look).
- `update_ai_settings` rolls nothing back: render the photo after it before going on.
- `apply_denoise` computes in the background: a done reply does not mean every preview has caught up.
- `enhance_photo`: Lightroom's panel can lag behind a photo switch, so render the photo before building on a done reply. Turning Super Resolution off turned Raw Details off too on the probed raw: read `after.modes.raw_details`.
- `set_process_version` can change the look and `reset_develop_adjustments` removes every edit, crop and masks included: both need the person's word. Read a reset photo before grading on top. The first reset after Lightroom starts can come back `unknown` with nothing changed, most often right after a read of that photo's settings.

## Previews and detail crops

- For more photos than you want in context, `get_photo_preview_files` writes thumbnails as files and `get_develop_settings_file` writes settings to one JSON file: open only the files you need.
- The photo open in Develop gets no preview. Ask the person to switch Lightroom to Library and preview again, or use `render_photo` before and after editing. Without a temporary development it renders the saved settings. Check `route` and `left_on_photo`. With a final-quality negative in memory, `private` leaves the list empty. On a miss or error, `export` adds one Export history step and the exported mark. Heed the warning that Lightroom may fill in defaults shortly afterwards, including as-shot white balance.
- Compare one photo with `variants: [{"label":"saved"},{"label":"brighter","settings":{"Exposure2012":0.7}}]` (2–8 distinct labels), or give 1–20 photos one `develop`, for example `{"preset":{"preset_name":"Film"},"settings":{"Exposure2012":0.7}}`. Each render starts from saved settings. The preset goes on first, then explicit keys. Neither changes the saved edit. Read rounding warnings before comparing small differences. Resolve an ambiguous `profile` by giving a selector such as `{"profile":"Camera Standard","group":"Camera Matching"}` or `{"uuid":"…"}` as its value. A temporary development that misses in memory, a preset with masks, AI settings or a Look, a profile and Auto Tone need the unavailable copy route. Do not mistake a saved render for a trial of a refused edit.
- In a batch, match each `data.results` row to its image by `image_index` (from 1). Keep the returned images and resend only `remaining` photo inputs or variants identified by their labels. If one variant remains, send its settings and preset as `develop` or omit `develop` for a label-only variant.
- `render_photo` waits for a Develop turn to read saved settings. Only its export fallback needs the export lock shared with `get_photo_detail`, `get_subject_box`, `export_photos` and `apply_guided_upright`. A call that reaches a held lock is refused. `get_subject_box` holds its Develop turn through export, so later Develop reads wait, including the crop read of `get_photo_detail`. Ask for all of a photo's detail regions in one `get_photo_detail` call.
- A photo whose AI settings Lightroom reports as out of date is refused by `render_photo`, `get_photo_detail`, `get_subject_box`, `export_photos` and `apply_guided_upright`: run `update_ai_settings` on it, then call again.
- `assess_focus` order says which crops to look at first, never which frames to reject. Its `subject.box` comes from bird detection and needs no mask or export. Use the position for the matching `photo_id` in the saved composition. When it fails naming `lightroom-agent install-focus`, ask the person whether to install the focus component (its models are AGPL-3.0), or cull without it.
- `get_photo_stats` and `measure_image` measure preview renders and sRGB files: use them to flag frames, to check a change and to compare a photo with a reference, never to rank sharpness or prove raw clipping. When the cast's `a` and `b` read `null`, too few near-neutral pixels were found: skip the cast, do not read it as neutral.
- `find_duplicate_groups` measures previews too. Duplicate groups are not reject lists, and similarity says nothing about which frame is better.

## Exports

- Give `export_photos` a deliberate, new `destination` folder or a usable export preset (`list_export_presets`), then inspect the files it lists in `files`, not the folder listing.
- To keep earlier deliveries in the same folder, set `on_existing: "version"`. After resolving duplicate names within this call, the tool tries the unsuffixed name, then `-v2`, `-v3` and so on before the extension. If another file takes that path before Lightroom allocates a rendition, check the path in `failed`. With `"skip"`, an omitted photo appears in `skipped` only if the planned path holds a file. Both modes check the planned path even for a single photo and fail an omission at a free path. If Lightroom allocates a different versioned path, the tool refuses that attempt. If time runs short before dispatch, it can discard the plan and try a smaller group. Check `files` for the photo under a newly verified name. A path mismatch first seen after dispatch is `unknown`.
- Leave `quality` unset when the photographer wants a preset's quality or file-size limit: a given `quality` turns that limit off. Give it explicitly for an intended override, or for a JPEG export without such a preset. Check the written files against the effective format and colour space: sRGB for a JPEG without HDR output, a preset or `export_colorSpace`.
- Resend an export's `remaining` or `failed` photos into a new folder: file names are kept apart only within one call, and a sequence-numbered naming template starts its numbering again.
- Virtual copies share their master's file name: to tell master and copy deliveries apart, name the files by the copy name (the `tokens` schema gives the syntax). A copy made without a name gets Lightroom's default name, not an empty one.
- HDR output: turn HDR editing on with `set_develop_settings` (`HDREditMode` 1) first, and leave colour space and bit depth unset for the observed defaults. Formats and destinations: [publishing](../workflow/publishing.md).
- Export in small batches, one call at a time; keep exports to what the task needs and say where they are. Never bulk-export a catalog to look at it.

## Annotations and metadata

- `set_ai_metadata` stores a private score and reason per photo in the catalog, invisible to IPTC, keywords and exports: the place for your reasons. Read `get_ai_metadata` before replacing earlier notes.
- `set_keywords` with a dedicated parent (such as `AI Keywords`) keeps a tagging batch removable with `remove_keyword_subtree`.

## Modules and slideshow

Lightroom reports no playing state: while a slideshow plays, call `stop_slideshow` before any other call. When it answers `restored` false with a warning naming a part it could not restore, call it again to retry. When the warning says no captured view is held (after a plug-in reload, say), tell the person the previous view cannot be restored by the tools.

## Tasks that stay in Lightroom's window

No tool in any toolset does these, because the plug-in has no route to them (Lightroom Classic 16.0.1); do not look for one:

- Photo Merge: a panorama, an HDR or an HDR panorama from several photos.
- Laying out and producing a print, a book, a slideshow export or a web gallery.
- Naming a face or confirming a suggested name.
- Dismissing a Lightroom dialog that is already open.
- The HDR display toggles: preview for SDR display and visualize HDR ranges.
- A Raw Details or Super Resolution result as a new DNG photo; Lightroom applies both to the original.

Ask the person before doing one. With their consent and a computer-use tool in your client, do it in Lightroom's window; otherwise tell them what to click, step by step. In the window:

- Check that Lightroom is the frontmost app before each click or keystroke, and never send keys without seeing where they go.
- Do not wait on a native dialog (a file chooser, a system prompt): hand it to the person.
- A button can write: answering AI Updates Recommended updates the photo. The [ground rules](../../SKILL.md#ground-rules) on the person's word apply to window steps as to tools.

Check the result with the tools, not with a screenshot: find a new photo (a merge, an enhanced DNG) in its folder with `get_folder_photos` and render it; read a changed photo with `get_develop_settings` or `get_photo_metadata` and look at a fresh render. Where no tool reads the result, tell the person it was not checked.
