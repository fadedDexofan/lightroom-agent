# Tools: how they fit together

Each tool's description states its arguments, rules, outcomes and observations exactly: read it before a call you have not made in this session. This file adds only what spans tools, the choice between them and the recovery the descriptions leave out.

Before a Develop write, including a crop, a spot edit, a snapshot or a preset, read [develop.md](develop.md).

## Connection, toolsets and read-only mode

- On a connection or build error, read its text: it names the cause and the remedy. Pass the remedy to the person and do not retry in a loop. Lightroom loads a plug-in only when it starts, and only the server that owns the plug-in connection installs it. A different lightroom-agent build in another client is one cause of a loaded-build mismatch: use one build in every client. If the mismatch persists, ask the person to compare the path printed by `install-plugin` with the path enabled in Plug-in Manager.
- Toolsets: core is always on; `develop`, `masks` or `all` add the rest. They are fixed at server start, so a changed setting needs a restarted server and does not add tools to a running session.
- Read-only mode hides and refuses every write, including exports, the tools that write files (`export_photo_metadata`, `export_develop_preset`, `get_photo_preview_files`, `get_develop_settings_file`, `resolve_file_names`), `get_photo_detail`, `render_photo`, `get_subject_box` and `cancel_job`. You can still poll `get_job`. `show_module` and the slideshow tools stay available, since they change Lightroom's screen and selection, not the catalog. Reads that use Develop (`describe_develop_keys`, `get_lens_blur`, `list_spots`) can still switch the module, photo or selected mask briefly, then restore the view; they change no photo data of their own, though they commit a pending Develop edit first, as [most calls do](#outcomes-ordering-and-time).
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
- The bar's Cancel (×) stops the batch. The current photo or export group can still finish. Check each dispatched photo’s result and resend only `remaining` after the call ends. A held, refused or duplicate entry keeps its own class. For a background job use `cancel_job` and poll until finished. Keep the session that owns the bridge open until you have the result. Other clients can disconnect. Closing the sole stdio client shuts down the leader, which asks active jobs to stop. Work in flight may still land. Cancelling a foreground request from the client stops the batch the same way, but the client gets no reply and so no `remaining`, and work already started can still land. Before sending any photo again, make sure the cancelled batch has finished, then read what the tool changes:
  - A Develop read (`get_develop_settings`, `list_masks`) waits for the cancelled call only while that call still holds its Develop turn: until Lightroom finishes it, at most 60 s after its time budget, and not across a reconnect or a change of leader. After that, and always for `create_virtual_copies`, `export_photos` and `import_photos`, ask the photographer to confirm that Lightroom's activity bar is gone before reading.
  - Then read: for Develop and mask tools `get_develop_settings` or `list_masks`; for `create_develop_snapshot` `list_develop_snapshots` on each affected master; for `match_photo_style` also `list_develop_snapshots`, for its recovery snapshot; for `create_virtual_copies` the master's `get_photo_metadata` `virtual_copy.copy_photo_ids`, compared with the ids from before; for `export_photos` the destination folder; for `import_photos` the catalog, the `copy_to` files and the collection membership. An ambiguous read gives no basis for a retry.
  - While Lightroom computes AI masks it shows its bars as one summary item with no Cancel (Lightroom Classic 16.0, an adaptive preset), so a batch that computes AI masks is stopped only from the client, or runs to its end.
- A folder import lists remaining source files: retry one with `copy_to` set to its corresponding destination subfolder (a remaining `/in/day/a.raw` from importing `/in` into `/out` goes to `/out/day`), not the original root.
- Tools that open a photo in Develop normally restore the person's module, view source and selection. After an unconfirmed catalog removal, leave the selection alone and check the catalog first. Lightroom may still act on that selection. Every call but a ping, `get_job`, `cancel_job`, `get_photo_preview`, `get_photo_previews`, `get_photo_preview_files`, `get_photo_stats`, `find_duplicate_groups`, `assess_focus`, `get_mask_status`, `get_catalog_info` and `measure_image`, which never reaches Lightroom, first commits a slider change the person has pending in Develop, so do not run calls while the person is editing a photo.

## Read the state

- Check `get_photo_metadata` with `lens_profile: true` when corners look soft or vignetted.
- Keep values inside the live range `describe_develop_keys` reports for the photo; local slider ranges need a `mask_id`.
- `summarize_develop_settings` gives medians and ranges by camera and ISO for rated photos: read it to learn the person's habitual base before proposing values.

## Previews and detail crops

- For `get_photo_preview`, `get_photo_previews` and `get_photo_preview_files`, choose `size` of `cull` (864 px), `review` (1728 px) or 64–2000 px. A `region` crops a preview requested at up to 2000 px. Check its actual `width` and `height`. For a larger frame use `render_photo` up to 2048 px. For pixel detail use `get_photo_detail` with `max_edge` up to 2048 px.
- For more photos than you want in context, `get_photo_preview_files` writes thumbnails as files and `get_develop_settings_file` writes settings to one JSON file: open only the files you need.
- The photo open in Develop gets no preview. Use `render_photo` before and after editing. Without a temporary development it renders the saved settings. Check `route` and `left_on_photo`. With a final-quality negative in memory, `private` leaves the list empty. On a miss or error, `export` adds one Export history step and the exported mark. Heed the warning that Lightroom may fill in defaults shortly afterwards, including as-shot white balance.
- Compare one photo with `variants: [{"label":"saved"},{"label":"brighter","settings":{"Exposure2012":0.7}}]` (2–8 distinct labels), or give 1–20 photos one `develop`, for example `{"preset":{"preset_name":"Film"},"settings":{"Exposure2012":0.7}}`. Each render starts from saved settings. The profile and its treatment go on first, followed by the preset, explicit keys and Auto Tone. These leave the saved edit unchanged. Read rounding warnings before comparing small differences. Resolve an ambiguous `profile` by giving a selector such as `{"profile":"Camera Standard","group":"Camera Matching"}` or `{"uuid":"…"}` as its value. A temporary development that misses in memory, a preset with masks, AI settings or a profile, any profile (including B&W), `WhiteBalance` set to `As Shot` or `Auto` in `settings` and Auto Tone use [temporary copies](develop.md#temporary-copies). Do not mistake a saved render for a trial of a refused edit.
- For a first comparison, add `"sheet":true` to `render_photo`. The whole contact sheet fits the requested `size`. Match each number to `data.cells` by `index` (from 1), then check `photo_id`, `file_name`, any variant `label`, `route` and `left_on_photo`. A blank numbered cell means the render is missing. Check the outcome lists before judging that frame. Request separate renders for a closer look.
- One photo without variants returns its image directly. For separate images in a batch, match each `data.results` row to its image by `image_index` (from 1). Keep the returned images and resend only `remaining` photo inputs or variants identified by their labels. If one variant remains, remove its `label` and send all its other fields as `develop`. Omit `develop` for a label-only variant.
- `render_photo` waits for a Develop turn to read saved settings. Both the saved-settings export fallback and temporary copies need the export lock shared with `get_photo_detail`, `get_subject_box`, `export_photos` and `apply_guided_upright`. A call that reaches a held lock is refused. `get_subject_box` holds its Develop turn through export, so later Develop reads wait, including the crop read of `get_photo_detail`. Ask for all of a photo's detail regions in one `get_photo_detail` call. A lost or late reply can leave a temporary JPEG. Calling again will not remove it.
- A photo whose AI settings Lightroom reports as out of date is refused by `render_photo`, `get_photo_detail`, `get_subject_box`, `export_photos` and `apply_guided_upright`: run `update_ai_settings` on it, then call again.
- `assess_focus` order says which crops to look at first, never which frames to reject. Its `subject.box` locates a bird or face without a mask or export. Use the position for the matching `photo_id` in the saved composition. If it names `lightroom-agent install-focus`, ask before installing (bird models AGPL-3.0, YuNet MIT) or cull without it.
- `get_photo_stats` and `measure_image` measure preview renders and sRGB files: use them to flag frames, to check a change and to compare a photo with a reference, never to rank sharpness or prove raw clipping. When the cast's `a` and `b` read `null`, too few near-neutral pixels were found: skip the cast, do not read it as neutral.
- `find_duplicate_groups` measures previews too. Duplicate groups are not reject lists, and similarity says nothing about which frame is better.

## Exports

- Give `export_photos` a deliberate, new `destination` folder or a usable export preset (`list_export_presets`), then verify delivery against `files` independently of the folder listing. Check `warnings` or `error` for new folders. Name planning can leave an empty folder even when every photo is in `failed`, making the call `unknown`. With `overwrite`, check `failed` for each photo refused because its destination matches a catalog folder or timed out. Other photos may have exported. Offline catalog folders are checked by spelling only, so avoid links to them. Retry a folder-change refusal after checking the catalog and destination. Reconnect a missing original for full-resolution detail and original-file export. Both export routes of `render_photo` and Guided Upright confirmation warn when they use a Smart Preview.
- To keep earlier deliveries in the same folder, set `on_existing: "version"`. After resolving duplicate names within this call, the tool tries the unsuffixed name, then `-v2`, `-v3` and so on before the extension. If another file takes that path before Lightroom allocates a rendition, check the path in `failed`. With `"skip"`, an omitted photo appears in `skipped` only if the planned path holds a file. Both modes check the planned path even for a single photo and fail an omission at a free path. If Lightroom allocates a different versioned path, the tool refuses that attempt. If time runs short before dispatch, it can discard the plan and try a smaller group. Check `files` for the photo under a newly verified name. A path mismatch first seen after dispatch is `unknown`.
- Give `quality` only for JPEG. Leave it unset when the photographer wants a preset's quality or file-size limit: a given `quality` turns that limit off. Give it explicitly for an intended override, or for a JPEG export without such a preset. Check the written files against the effective format and colour space: without a preset or colour override, SDR JPEG defaults to sRGB and TIFF and PNG to 16-bit sRGB. Omit size and rendering settings for `original`.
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
