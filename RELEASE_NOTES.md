# lightroom-agent 0.9.2

`get_photo_detail`, `get_subject_box` and `apply_guided_upright` no longer export the original to check it, so they leave it no Export history step and no exported mark (#194).

## Install

- For Claude Code, run `claude plugin marketplace update lightroom-agent`, then `claude plugin update lightroom-agent@lightroom-agent`.
- For Codex CLI, run `codex plugin marketplace upgrade lightroom-agent` and start a new session.
- For Claude Desktop, open the `.mcpb` attached to this release.
- For any MCP client, run `npx -y lightroom-agent@0.9.2` over stdio.
- If you use `assess_focus`, run `npx -y lightroom-agent@0.9.2 install-focus`: the worker must match the server version.

After updating, restart every client, then restart Lightroom Classic. Run the mask certification again (`docs/reference.md`).

## Changed contracts

- **`get_photo_detail`** renders the photo's cropped frame at full size from the negative Lightroom holds in memory, opening a cold photo in Develop for a moment, and otherwise renders a temporary virtual copy. `render.source` is `private` or `temporary_copy` and `left_on_photo` is empty. The call now holds one turn in the Develop queue from reading the frame through the render, and a photo that needs the Develop open is refused while the crop tool is open (#194). A region over `max_edge` is measured against the frame the render will have, so on a Super Resolution photo it is refused before the render, not after it.
- **`get_subject_box`** reads the mask size from an export of a temporary virtual copy, about 4.5 s longer, and its reply has no `left_on_photo`. It now has the long time budget. A missing original or outdated AI settings refuse the call instead of failing the photo (#194).
- **`apply_guided_upright`** confirms the result with renders taken in its own Develop session: no export, no export lock and no `left_on_photo`. A photo whose saved settings cannot be read fails before the guides are written (#194).
- **`summarize_develop_settings`**: `exported_only` counts photos marked by an export of the photo itself; none of these tools sets the mark.

# lightroom-agent 0.9.1

Two fixes for `render_photo`. A render of saved settings no longer exports the original, so it leaves no Export history step and no exported mark (#192). A render with a temporary development no longer fails on a virtual copy Lightroom is still setting up (#191).

## Install

- For Claude Code, run `claude plugin marketplace update lightroom-agent`, then `claude plugin update lightroom-agent@lightroom-agent`.
- For Codex CLI, run `codex plugin marketplace upgrade lightroom-agent` and start a new session.
- For Claude Desktop, open the `.mcpb` attached to this release.
- For any MCP client, run `npx -y lightroom-agent@0.9.1` over stdio.
- If you use `assess_focus`, run `npx -y lightroom-agent@0.9.1 install-focus`: the worker must match the server version.

After updating, restart every client, then restart Lightroom Classic and bring its window to the front once. The plug-in has a new file, and Reload Plug-in misses files added since Lightroom started. Run the mask certification again (`docs/reference.md`).

## Changed contracts

- **`render_photo` without a development** renders from the negative Lightroom holds in memory. When there is none, it opens the photo in Develop for a moment, restores the view and tries again; if that also misses, it renders a temporary virtual copy. `route` is `private` or `temporary_copy` and `left_on_photo` is empty: the original gets no Export history step and no exported mark. A photo that needs that Develop open is refused while Develop shows the crop tool; a photo already in memory still renders (#192).

## Fixes

- `render_photo` with a temporary development waits until its new virtual copy is at least a second old and reads the same twice before writing to it. Writes made sooner could fail ("Lightroom did not confirm Auto white balance") or be replaced by the source's values, such as its crop. Cancelling the call during that wait removes the copy at once (#191).

## Changes

- Dependencies: the MCP TypeScript SDK 2.5.0, oxfmt 0.82.0 and newer CI actions.

# lightroom-agent 0.9.0

This release fixes defects found in an audit of 0.8.1 and changes several contracts. `export_photos` with `on_existing: "overwrite"` no longer reaches a catalog folder through a link or another spelling of its path; in 0.8.1 that deleted a cataloged original (#167). White balance modes copied between photos are applied, not only labelled (#161). Develop writes read back every key they wrote (#162). `match_photo_style` carries only the look (#177). Previews are served at one edge and measures at the image's own size (#165, #166). `assess_focus` develops 12-bit and 16-bit raws correctly (#173). `show_module`, `start_slideshow` and `stop_slideshow` are removed, so this release has 104 tools (#182).

## Install

- For Claude Code, run `claude plugin marketplace update lightroom-agent`, then `claude plugin update lightroom-agent@lightroom-agent`.
- For Codex CLI, run `codex plugin marketplace upgrade lightroom-agent` and start a new session.
- For Claude Desktop, open the `.mcpb` attached to this release.
- For any MCP client, run `npx -y lightroom-agent@0.9.0` over stdio.
- If you use `assess_focus`, run `npx -y lightroom-agent@0.9.0 install-focus`: the worker must match the server version.

After updating, restart every client, then restart Lightroom Classic and bring its window to the front once. The plug-in has new files, and Reload Plug-in misses files added since Lightroom started. Run the mask certification again (`docs/reference.md`): its depth step now runs without a helper (#160).

## Changed contracts

- **`show_module`, `start_slideshow` and `stop_slideshow`** are removed. They showed photos on the screen and served no editing step. The `core` toolset no longer lists them (#182).
- **`match_photo_style`** carries only the look. Exposure, sharpening (`Sharpness`, `SharpenRadius`, `SharpenDetail`, `SharpenEdgeMasking`) and luminance and colour noise reduction stay each target's own. The description lists what is carried and what is left (#177).
- **`get_photo_preview`, `get_photo_previews` and `get_photo_preview_files`** take a numeric `size` of at most 2000 in place of 2048. A region is cut from Lightroom's pixels and resampled once, to the requested edge, only when the cut is longer. When the photo is active in Develop, the refusal names `render_photo` instead of advising a switch to Library. `render_photo` keeps 64–2048 and `get_photo_detail` keeps `max_edge` 2048 (#165).
- **Previews of a photo a tool opened in Develop.** Lightroom can hand back the copy it kept from Develop as the Library thumbnail. The preview tools and `find_duplicate_groups` now ask Lightroom to refresh such a thumbnail before serving it. If no fresh one arrives before the call's deadline, that photo fails with a reason that names `render_photo` (#184).
- **Batch tools** (`get_photo_previews`, `get_photo_preview_files`, `get_photo_stats`, `find_duplicate_groups`, `get_develop_settings_file`): a photo whose failure arrives at or after the start limit is failed when it is the call's first input and remaining otherwise. Before, the first photo was returned as remaining, so a resend repeated it (#185).
- **`get_photo_stats` and `measure_image`** measure an image smaller than 512 px on the long edge at its own size instead of enlarging it, so every measure of such an image changes. For example, a 400×300 one-pixel checker read `fraction_at_255` 0.03125 and now reads 0.5. CIELAB uses the exact sRGB matrix and D65 white: a neutral white reads a\* = b\* = 0, where b\* read −0.010, and cast, `log_average_lightness` and L\* percentiles shift by at most 0.007. A colour near chroma 50 can change its `gamut_clip`. `measure_image` decodes the file once and also reports `sharpness` (#166).
- **`render_photo`** fails only the photo whose stored companion is unavailable, whose profile does not fit or whose stored companions break a develop rule; the other photos render. The in-memory route builds its settings by the same rules as the copy route. On a sheet, a render smaller than its cell is centred at its own size instead of enlarged (#164, #166).
- **`export_photos` with `on_existing: "overwrite"`** compares destination and catalog folders by file identity. A symbolic link, a case variant or the `/System/Volumes/Data` spelling of a catalog folder is refused like the folder itself, through the destination argument, a preset's folder or a background export. A folder that does not exist yet passes. Each photo is written only to the folder that was checked for it (#167).
- **`export_photos`** refuses an SDR request over a preset saved with HDR output, whatever keys the request sets: export without the preset or with HDR. `quality` is refused for every format but JPEG, and `width`, `height` and rendering settings are refused with format `original`, each naming the argument and the format. TIFF and PNG without a preset export as sRGB at 16 bit, as the description now states (#167).
- **A photo whose original is missing and whose Smart Preview exists**: `export_photos`, `render_photo` and `apply_guided_upright` render it and warn that the result comes from the Smart Preview, which Lightroom limits to 2560 px. `get_photo_detail` refuses it, since its reply claims full resolution. `get_subject_box` refuses it as before (#167).
- **`copy_develop_settings`** carries a white balance mode (`As Shot` or `Auto`) through Lightroom's native write, without the source's slider values, in a named copy, a full copy and a dry run. The refusals for an Auto label on a raw and for As Shot on a DNG without a clear pair are gone. A named copy of `Temperature` or `Tint` without `WhiteBalance` still writes Custom with the source's values (#161).
- **`set_develop_settings` and `set_develop_settings_batch`** with `WhiteBalance: "As Shot"` or `"Auto"` on a photo whose label already reads that mode write Custom and then the mode, so Lightroom derives the values again. This repairs a photo left with a mode label over another photo's values, and adds two history steps. The warning that the label already matched is gone. If the call stops between the two writes, it is `unknown` and says whether to request the mode again or to read the photo first. When a first mode change leaves the values as they were, the refusal says the photo may already be at that mode and asks for a read before a retry (#161).
- **`create_develop_preset`** from a photo stores a white balance mode without slider values (#161). A preset stores the Extended curve beside every curve, since it is applied to photos it cannot know (#180).
- **Develop writes** read back every key they wrote. A key outside the develop key set that the photo held before and lacks after is `absent` and makes the photo `unknown`; one it never held is listed in `not_stored` with a warning. Values of these keys are not compared, because Lightroom normalises them. This covers `copy_develop_settings`, `apply_develop_preset` and `render_photo`'s temporary preset (#162).
- **Treatment switches.** When a write turns a photo black and white, Lightroom removes `Vibrance`, `Saturation` and the 24 HSL keys; a switch to colour removes the Gray Mixer keys, and `HDREditMode` 0 removes the four Extended curves. Writes that cause such a switch, including a preset whose Look converts, list those keys in `removed` with a warning and answer done. `set_treatment` and `set_profile` return `removed` per photo. A temporary render names them in a warning (#178).
- **Lens profile scales.** A write that turns a lens profile on over a photo whose profile Lightroom has not resolved has Lightroom render the photo and waits for the profile. A scale other than 100 sent with it is written again in a second history step, followed by one more render. Lightroom resolves a profile only when it renders the photo, and it stored 100 for a scale written before that. `apply_develop_preset` and `render_photo`'s temporary preset do the same for every preset that turns the profile on, because applying such a preset clears a resolved profile. A scale on a photo whose profile stays unresolved carries a warning; a write that sets `LensProfileEnable` 0 warns about none of its scales. A lens Lightroom has no profile for answers `partial` with the scale it stored (#186).
- **`copy_develop_settings` full copy** carries `LensProfileName`, `LensProfileFilename` and `LensProfileDigest` only between photos of the same known lens, and otherwise skips them with a warning. It never carries `UprightTransform_*`: the target computes its own for an automatic Upright mode. From a Guided source it leaves out `PerspectiveUpright` and the guides and warns to run `apply_guided_upright` on the target (#162).
- **`copy_develop_settings`** answers a target whose AI mask compute also changed other settings as copied with a warning naming them, in place of `unknown`. A refreshed key that changes again before the final read makes the target `unknown` (#170).
- **`copy_develop_settings`, `match_photo_style` and the setters** write a curve's Extended companion only where it must win: the target holds that Extended field, the value comes from an Extended field, or the photo is HDR-edited after the write. A target without them no longer gets an identity Extended curve that overrides later plain curve writes (#180).
- **`create_mask`, `create_mask_batch`, `combine_mask`, `apply_develop_preset` and `render_photo`'s temporary preset** warn about every setting outside the masks that Update AI Settings also changed. A preset's own changes are not counted (#170).
- **`apply_develop_snapshot`** reads the photo before and after the apply and warns when nothing changed: the photo either already matched the snapshot or Lightroom did not apply it (#162).
- **`create_range_mask` with `type: "depth"`** opens the photo in Develop as the active photo, writes and confirms the range there, and restores the module, source and selection. The refusal for a photo without a depth map no longer advises opening Develop. Other range types still write without Develop (#160).
- **`create_range_mask` with `color.sample_point`** opens the photo in Develop when Lightroom holds no full-quality negative for it, waits up to 10 s for it to load, and restores the view. If none loads, the refusal says so and suggests `color.sample` or `copy_sample_from`. A depth range or a sample point is refused while Develop shows the crop tool (#160, #183).
- **Writes that map a displayed position** (`create_brush_mask`, `add_brush_strokes`, `create_gradient_mask`, `update_gradient_mask`, `create_range_mask` with a sample point, `create_spot`, `apply_guided_upright` and `set_crop` in both modes) map it again with the frame read inside the write gate, and refuse with "the photo's crop or orientation changed while the call waited for the catalog; read the position from a fresh preview" when it changed (#169).
- **`get_mask`** reports a stored value it cannot read for that field only: `curves.<channel>` is `null`, and an unreadable swatch or Point Color list gives `swatch_count` in place of `swatches`, with a warning, while the other kinds still read. Curve points with decimals are read. **`set_mask_curves`** writes over an unreadable curve instead of answering unchanged (#171).
- **Guarded mask writes** that Lightroom rejects fail with its reason and leave no "Restore masks" history step (#172). A mask's reference point (`CorrectionReferenceX` and `Y`) is Lightroom's own: writes, presets, copies and previews no longer compare it, so a preset with a Subject mask in `render_photo` or `apply_develop_preset` no longer fails when Lightroom resets it (#179).
- **`apply_guided_upright`** with the guides the photo already holds answers done with a warning that the rendered image is unchanged, instead of `unknown` with a restore (#181).
- **`set_keywords`** removes a keyword given by bare name ignoring case, as it adds names and removes paths (#168).
- **`assess_focus`** scores an axis only where it has edges. An eye window with no edges is skipped, and when the subject box has none either the photo fails as `unmeasurable` with the reason after "unmeasurable: ". A worker that does not start in time fails the call with the elapsed time and leaves every input remaining, without advice to reinstall (#173).
- **Lightroom connection refusals** name the real cause. A token mismatch gives the plug-in's token message instead of "Lightroom has loaded a different plug-in build". A missing or empty token file gives its path and the advice to Start Server, and the server reads it again on the next call. An unresponsive plug-in is named as such instead of "the connection this call arrived on was lost or replaced" (#174).

## Fixes

- `assess_focus` develops a raw at its own white level: a DNG at its `WhiteLevel`, any other integer raw at the smallest all-ones range at or above the file's white. 12-bit raws were about four times too dark and 16-bit raws clipped; 14-bit raws keep their scores (#173).
- `assess_focus` scores a frame-filling window in about 2 s; it took about 15 s, the per-photo limit (#173).
- A cancel or timeout while the plug-in rewrote its token file no longer stops the server (#174).
- `list_profiles`, `set_profile` and `copy_develop_settings` judge a profile's camera by one rule. Camera Matching profiles are now listed for Pentax, Olympus, OM System and Nikon models Lightroom formats with `_2`, and a Look restricted to "Sony ILCE-7M3" is pasted onto that camera. A model and its "+" version stay different cameras (#163).
- `import_photos` compares a file with an existing one of the same size block by block, instead of reading both whole (#168).
- `get_photo_detail` and `render_photo` remove every folder they created, also when one file could not be confirmed. When its server starts, the plug-in removes its own leftover render folders older than the longest call budget plus the late-reply grace (#175).
- A radial gradient on a photo turned a quarter with a square crop resizes the axis the call named, not the other one (#169).

## Changes

- `create_brush_mask` and `add_brush_strokes` state their 2,000-dab limit. Every number a description states comes from the constant the code applies; `summarize_develop_settings` stated 6000 characters while the plug-in cut at 5900 (#176).
- `get_subject_box` states its rule: the box comes from the computed Subjects, a pending or failed Subject beside them is named in a warning, and `not_computed` means none is computed. The skill's pre-export clipping check says that `get_photo_stats` averages away clipping a few pixels wide (#177).
- The live kit (`tests/e2e/live`) has scripts for the release rows of these changes.

## Known limits

- `render_photo`'s in-memory route with a preset holding `WhiteBalance` "As Shot" or "Auto", an unresolved lens profile or automatic Upright has not been compared with the same preset applied to a copy.
- The plug-in's start-up removal of render folders has not been run on Windows.
- Camera names for makes whose model differs from Adobe's by a hyphen or a period, such as Phase One, have not been read.
- The format Lightroom uses for a mask curve edited in its own panel has not been read; a form the plug-in cannot parse is reported unreadable.

# lightroom-agent 0.8.1

A fix for photos whose develop settings Lightroom has not finished filling in. After a plug-in preset with masks on a JPEG at As Shot, Lightroom keeps both white-balance increments at −999999 until the photo is opened in Develop; 0.8.0 failed `apply_develop_preset` and `get_develop_settings` on such a photo, and the mask certification failed (#158).

## Install

- For Claude Code, run `claude plugin marketplace update lightroom-agent`, then `claude plugin update lightroom-agent@lightroom-agent`.
- For Codex CLI, run `codex plugin marketplace upgrade lightroom-agent` and start a new session.
- For Claude Desktop, open the `.mcpb` attached to this release.
- For any MCP client, run `npx -y lightroom-agent@0.8.1` over stdio.
- If you use `assess_focus`, run `npx -y lightroom-agent@0.8.1 install-focus`: the worker must match the server version.

After updating, restart every client, then restart Lightroom Classic and bring its window to the front once. Run the mask certification again (`docs/reference.md`): 0.8.0 could not write a record.

## Changed contracts

- **`get_develop_settings` and `get_develop_settings_file`** return every value Lightroom has filled in and list the others in `unavailable`, with a warning to open the photo in Develop and read again. A request for an unavailable value is partial and leaves that key out of both `settings` and `absent` (#158).
- **Writes** confirm only what they wrote. A value that becomes available or unavailable does not count as a change, and a warning names unrelated values that become unavailable during the write. A write whose own value cannot be read back is `unknown` (#158).
- **`apply_auto_adjustments`** waits for the values it reads after opening the photo in Develop. If they stay unavailable, the photo fails before the first command, or is `unknown` if Auto Tone already ran (#158).
- **`copy_develop_settings`** refuses a named source value that is unavailable. A full copy skips unavailable values with a warning and leaves white balance alone if any of its values are unavailable. The dry run lists unavailable target values in `unavailable`, beyond the detail limit too (#158).
- **`match_photo_style`** stops before any snapshot when a style value on the reference is unavailable. **`summarize_develop_settings`** leaves unavailable values out of its statistics and names them in a warning (#158).
- **`render_photo`** renders a photo with unavailable values through the export route, or a development through a temporary copy, instead of rendering in memory without them, and names them in a warning (#158).

## Changes

- The mask certification counts a depth photo Lightroom has not loaded as not exercised, keeps the copies and preset of a failed step, and stops if a removal is unconfirmed (#158).

## Known issues fixed in 0.9.0

This release has no defects of its own fixed in 0.9.0. The defects it carries from earlier releases are listed under the release that introduced them, and the 0.9.0 notes list every fix.

# lightroom-agent 0.8.0

Use `render_photo` to try one edit on up to 20 photos or compare up to eight versions of one photo on a numbered contact sheet (#142). Auto, Denoise and export can run in the background while you work (#143). `assess_focus` ranks portraits as well as birds (#137). This release has 107 tools.

## Install

- For Claude Code, run `/plugin marketplace add fadedDexofan/lightroom-agent`, then `/plugin install lightroom-agent@lightroom-agent`. To update, run `claude plugin marketplace update lightroom-agent`, then `claude plugin update lightroom-agent@lightroom-agent`.
- For Codex CLI, run `codex plugin marketplace add fadedDexofan/lightroom-agent`, then `codex plugin add lightroom-agent@lightroom-agent`. To update, run `codex plugin marketplace upgrade lightroom-agent` and start a new session.
- For Claude Desktop, open the `.mcpb` attached to this release to install or update.
- For any MCP client, run `npx -y lightroom-agent@0.8.0` over stdio. The default toolset is `core`. Set `LIGHTROOM_AGENT_TOOLSETS=all` to include Develop and mask tools.
- From a checkout, run `npm --prefix server run build` with the Rust toolchain in `measure-image/rust-toolchain.toml` and its `wasm32-wasip1` target. Quit every client, run `node server/dist/index.js install-plugin`, restart Lightroom, then start the clients.
- If you use `assess_focus`, run `npx -y lightroom-agent@0.8.0 install-focus` even if you installed an earlier version. The 0.8.0 focus component adds the YuNet face detector and requires a worker that matches the server version (#137).

After updating, restart every client, then restart Lightroom Classic and bring its window to the front once. Reload Plug-in misses files added since Lightroom started. Rerun [mask certification](docs/reference.md#mask-construction-and-certification) to check the new plug-in and certify painted Remove strokes (#140).

## Changed contracts

- **`render_photo`** reports `route` and `left_on_photo` for each render. With saved settings it first tries to render in memory from a final-quality negative. A `private` render leaves `left_on_photo` empty. The `export` fallback adds one Export history step and marks the photo exported. A private miss can also cause Lightroom to fill in default settings later. The `temporary_copy` route exports only a virtual copy and reports an empty list for the original. All routes still count as writes in read-only mode (#142).
- **`assess_focus`** lists objects with `photo_id` in `same_original` instead of bare IDs. Read `reading` before comparing ranks. A detected bird or face without a usable eye gets a `subject` reading in place of `no_confident_eye`. When neither detector finds a subject, `not_assessed` gives `no_subject` in place of `no_bird` (#137, #146).
- **Focus results** include `size`, the number of originals ranked for that reading in the burst. Only a registered frame has `subject.stored_size` in pixels. A changed file path gives `absent: "source_changed"`. A size mismatch on the same path gives `absent: "unregistered_crop"`. In both cases `assess_focus` omits the position and keeps the score and rank (#146).
- **`set_develop_settings` and `set_develop_settings_batch`** use Lightroom's native write for `WhiteBalance: "Auto"` or `"As Shot"` without sliders. A label-only Auto request is valid. Lightroom derives the values in a separate history step before the other keys. An already matching label skips that step with a warning, even if the values are stale. An unconfirmed result stops the write with `unknown`. With slider values, omit the label or use `"Custom"` (#152).
- **DNG white balance** follows the complete slider pair in the saved settings. A missing, mixed or incomplete pair rules out explicit values and `"Custom"` (#152).
- **`copy_develop_settings`** refuses to copy the Auto label alone as a stored setting to a raw photo. Use `set_develop_settings` to let Lightroom derive the values. A named copy fails before writing incompatible white balance. A full copy involving a DNG leaves incompatible white balance alone and lists the target in `white_balance_left` (#152).
- **`apply_auto_adjustments`** drops `already_at_auto`. It runs Auto White Balance even when the saved label says Auto. If the sliders stay unchanged, the photo is `unknown`. When both adjustments are requested, Auto Tone runs first and an unconfirmed tone change stops the photo before white balance (#152).
- **`export_photos`** names new folders, including parents created during name planning, in `warnings` with data or in `error` without data. A folder left behind without data makes the call `unknown`, even if every photo failed. Check the destination before retrying (#153).
- **`export_photos` with `on_existing: "skip"`** lists an omitted photo in `skipped` only if a file exists at its planned path. An omission at a free path fails. Even a single photo needs a definite path with `"skip"` or `"version"` (#145).
- **`remove_photos_from_catalog` and temporary copy cleanup** leave the removal selection in place when Lightroom has yet to confirm removal. Lightroom may still act on that selection. Check the catalog before changing it. For a temporary copy, check `failed` and `unknown` for `copy_photo_id` and the reason (#142).

## New tools and capabilities

- **Temporary developments** start from saved settings. Give `render_photo` one `develop` for 1–20 photos or 2–8 labelled `variants` for one photo. A label alone shows the saved frame. The tool applies the profile, preset, explicit settings and Auto Tone in that order. Profiles, Auto Tone, As Shot or Auto white balance, presets with masks, AI settings or profiles, and edits that fail to render privately use a temporary virtual copy. The tool attempts to remove it even on cancellation (#142).
- **Contact sheets** combine renders in one JPEG with `sheet: true`. Match each number to `data.cells` by `index`. A blank cell marks a missing render. For separate images in a batch, use `data.results[].image_index`. Check `remaining` for unstarted photos or variant labels (#142).
- **`get_job` and `cancel_job`** track or request a stop for `apply_auto_adjustments`, `apply_denoise` or `export_photos` started with `background: true` on a long-lived MCP server. Poll `get_job` with `data.job_id` until `data.state` is `finished`, then check `data.result.outcome`. Auto and Denoise continue with unstarted photos when time runs out. Export runs once. Resend its `remaining` into a new folder. Cancellation can leave work in flight (#143).
- **Versioned exports** keep earlier files. With `on_existing: "version"`, `export_photos` tries the planned name, then adds `-v2`, `-v3` and so on before the extension until it finds a free path. The default stays `"rename"` (#145).
- **Focus on people** uses YuNet when the worker finds no bird in the raw. It measures the sharper usable eye of a face or, without a usable eye, the whole detection. Compare scores only within a burst and one reading. Rank 1 has the most blur (#137).
- **Focus positions** work for any camera whose developed frame matches Lightroom's stored width and height before orientation. `assess_focus` maps the bird or face box and any measured eye to the displayed frame without a mask or export. Lightroom can apply built-in lens correction automatically on Micro Four Thirds cameras and some compacts. This can shift positions without a warning, so check them on a render (#146).
- **Painted Remove strokes** take `stroke: {points, size}` in `create_spot` with `type: "remove"`. Give at least two points in preview coordinates. `list_spots` returns the sampled points and initial brush radius. Strokes have their own certification step. Generative Remove still requires a circle (#140).
- **`get_mask_status`** reads saved masks on up to 200 photos without committing pending edits or running AI. Each AI component reports `computed`, `pending` or `failed`. Check coverage on a render (#147).
- **Colour ranges** take `color.sample_point` in `create_range_mask`. Give a point on the displayed preview and Lightroom samples the photo. The tool checks the sampled position before writing a version 4 colour range (#148).
- **White balance on JPEG, TIFF, PNG and HEIC** takes `IncrementalTemperature` and `IncrementalTint` together. Give both slider positions, including the unchanged one. The write sets `WhiteBalance` to `"Custom"` even at 0/0 (#149).
- **Black and white profiles** such as Adobe Monochrome, B&W 01 and Camera Monochrome work on supported raw photos in `set_profile` and `render_photo`. Check `treatment` and `settable` in `list_profiles`. Applying a black and white profile also switches the treatment (#151).
- **`get_photo_stats` and `measure_image`** report `colourfulness` and `log_average_lightness` for the frame and each named region. `measure_image` also reports both at full resolution (#155).

## Changes

- `export_photos` sends up to ten compatible photos through one Lightroom session, including photos with sequence numbers in their file names. Cancellation stops the next group. Check each dispatched photo's result before retrying (#144).
- `search_photos` and `create_smart_collection` accept `HEIC` as a file type (#149).
- `create_virtual_copies` and `render_photo` warn when a copy expands a collapsed stack. The warning identifies the source photo (#142).
- Brush mask writes check the brush settings at each dab when reading the stroke back (#140).
- `export_photos` fails a missing source before dispatch unless the photo is skipped or Lightroom can use a Smart Preview. Exporting the original requires the file (#153).
- `render_photo` refuses a missing original without a Smart Preview before making a temporary copy (#153).
- `get_photo_detail` and `render_photo` try to remove their temporary files and folders after cancellation. Cleanup can still run if the reply arrives within 60 seconds of a timeout. A lost reply can leave files behind (#153).
- Develop reads report an unsettled key instead of returning Lightroom's temporary `-999999` value (#154).
- `edit_point_colors` rounds halfway values away from zero (#154).
- If Lightroom cannot read a depth map, `create_range_mask` suggests opening the depth photo in Develop before retrying (#156).
- `list_spots` and `update_spot` check that the requested photo is still active when reading spots in Develop (#156).
- A busy Develop session names the running tool and suggests checking for a dialog or pending task before restarting Lightroom (#156).
- When both `Modules` and `Plugins` hold a plug-in copy, the installer identifies its target and the other path (#156).
- The server retries temporary errors while taking over the Lightroom connection and reports the last error. A confirmed plug-in mismatch stops retries and wakes waiting calls (#156).

## Known issues fixed in 0.9.0

Present through 0.8.1. Defects from earlier releases are listed under the release that introduced them.

- A photo whose original was missing exported from its Smart Preview at up to 2560 px without a warning, and `get_photo_detail` claimed full resolution for it (#167).
- One photo whose companion value was unavailable failed every render of a `render_photo` call (#164).
- `render_photo` with a preset holding a Subject mask could fail when Lightroom reset the mask's reference point on the temporary copy (#179).
- `create_range_mask` with `color.sample_point` refused a photo not opened in Develop since Lightroom started (#183).
- `get_photo_detail` and `render_photo` left every render folder of a call when one file could not be confirmed (#175).
- `assess_focus` lost a measurable eye when the other eye's scoring failed (#173).
- CIELAB measures used a rounded sRGB matrix and white, so a neutral white read b\* −0.010 (#166).

# lightroom-agent 0.7.0

This release adds `get_subject_box`, which reads the box around the subject Lightroom's Subject mask found on a photo, in the displayed frame, so the region measures of `get_photo_stats` and `measure_image` can be taken on the subject. `measure_image` adds `full_resolution`, which counts clipping, crushed shadows, gamut clipping and L\* percentiles on every pixel of the file, and §5 of the bundled skill's publishing reference uses both to check an exported file for clipping inside the subject. The server serves the bundled skill to clients that load skills from MCP servers. While Lightroom has loaded another plug-in build, each refused call names the one action that fixes it. The plug-in log and the server's stderr give each phase of a call in milliseconds. The release has 104 tools.

## Install

- Claude Code: `/plugin marketplace add fadedDexofan/lightroom-agent`, then `/plugin install lightroom-agent@lightroom-agent`; to update, `claude plugin marketplace update lightroom-agent`, then `claude plugin update lightroom-agent@lightroom-agent`.
- Codex CLI: `codex plugin marketplace add fadedDexofan/lightroom-agent`, then `codex plugin add lightroom-agent@lightroom-agent`; to update, `codex plugin marketplace upgrade lightroom-agent`, then start a new session.
- Claude Desktop: open the `.mcpb` attached to this release; to update, open a newer release's `.mcpb`.
- Any MCP client: `npx -y lightroom-agent@0.7.0` over stdio. The default toolset, `core`, leaves out the develop and mask tools; set `LIGHTROOM_AGENT_TOOLSETS=all` to load every tool.
- From a checkout: run `npm --prefix server run build`, quit every client, run `node server/dist/index.js install-plugin`, restart Lightroom, then start the clients. The build needs the Rust toolchain `measure-image/rust-toolchain.toml` names, with its `wasm32-wasip1` target.
- The focus component for `assess_focus`: run `npx -y lightroom-agent@0.7.0 install-focus`, which downloads it from this release.

After updating, restart every client, then restart Lightroom Classic and bring its window to the front once. The plug-in has new files, and Reload Plug-in does not load files added after Lightroom started. Run the mask certification again (`docs/reference.md`), as after every update. Run `install-focus` again: the focus worker must be the server's version.

## Changed contracts

- `import_photos` returns the photo it added for each file: `imported` and `already_in_catalog` are lists of `{path, photo_id}` in place of counts. Whenever the reply has data, it holds both lists, either of which may be empty. `path` is `source_path` as given for a single file and the file as found under it for a folder; `photo_id` is the catalog photo at that path: with `copy_to` the copy, and for a file with virtual copies the master. `failed`, `unknown` and `remaining` are unchanged.
- While Lightroom has loaded a plug-in build other than the server's, each refused call names the loaded build, the server's build and one action chosen by the plug-in installed on disk: restart Lightroom when it is the server's build, update the client when it is newer, otherwise run the server's `install-plugin`. The admission refusal for another installed build of the same version uses the same action (#126).
- The MCP prompt that carries the bundled skill, and the Claude Desktop bundle's prompt, is named `guide` (#61).
- Under MCP 2026-07-28 (Claude Code, Claude Desktop) the server starts its Lightroom connection, and the plug-in install that comes with it, on the client's first request other than `server/discover`; under the earlier protocol it starts on `initialize` (#61).
- `measure_image` refuses an image over 110 megapixels, or one that needs more memory than its decoder may use, with "export the reference smaller", without the 512 px reason (#125).
- `stop_slideshow`, and every call that puts the module, source and selection back after working in Develop, name a selection it could not restore by what it asked for and what the last read showed, or by the error Lightroom raised; a view that changed during the watch is named "after the view changed following the restore" (#133).
- A call to a tool outside the loaded toolsets names every toolset that holds the tool, such as `"develop" or "masks"` for `get_mask_write_admission` (#131).

## New tools and capabilities

- **`get_subject_box`** (core) reads the box around the subject Lightroom's Subject mask found on one photo, as `{x, y, width, height}` normalized in the displayed frame after crop and rotation, origin top-left. It goes unchanged into a `get_photo_stats` or `measure_image` region, and its `x`, `y`, `width` and `height` into a `get_photo_detail` region. The box is the rectangle of Lightroom's soft mask, not the subject's outline: on one bird about two thirds of it was background, and with a crop angle it is the axis-aligned box around the turned rectangle. The call reads the saved settings and a temporary Original export's sidecar, which it deletes, so it leaves one Export history step and the exported mark on the photo, listed in `left_on_photo`, and counts as a write in read-only mode. Without a box it answers `absent` with the reason and its remedy: `no_subject`, `not_computed`, `subjects_disagree`, `no_sidecar`, `digest_not_in_sidecar`, `undecodable` or `outside_frame`. An active Upright, Transform or manual distortion adds a warning that the box can be off by about 0.05 of the frame near the edges. On two bird photos in Lightroom, one straightened by 4°, each box contained the Subject overlay Lightroom shows (#124).
- **The tone check on an exported file** (#125). `measure_image` answers `full_resolution` for the whole file and for each region, counted on every pixel at the file's own size, where clipping too narrow to survive the 512 px average still counts: `near_clip_any_channel` (any channel at 250 or above), `full_clip_all_channels` (all three at 255), `crushed` (all three at 3 or below), `gamut_clip` (CIELAB chroma above 50 with a channel at 0 or 255) and `lightness_percentiles` (L\* p1, p50 and p99). The codec copies the decoded rows for this, at most 8 bytes a pixel beyond the decode, so images up to 110 megapixels still measure. The bundled skill's publishing reference (§5) reads the box with `get_subject_box` before the export, measures the exported sRGB JPEG or PNG inside it and in four strips around it, flags the subject only when a reading exceeds its threshold, says whether the flag is the subject's or ambiguous by the strips, and confirms each flag by looking at the file at 100 %. On two exports its readings matched the prototype it was calibrated on within 0.00046.
- **The bundled skill over MCP** (#61). The server serves `skills/lightroom-agent` through the MCP skills extension, `SKILL.md` and every reference, to clients that load skills from MCP servers: interactive Claude Code sessions with MCP skills enabled. `LIGHTROOM_AGENT_SERVE_SKILL=false` stops it; the Claude Code and Codex plugins set it, since they load the skill themselves, so a plugin session lists the skill once. The build fails when a skill file passes 100,000 bytes or the skill 400,000, Claude Code's limits for a served skill.
- **Timing of each call's phases** (#136). The plug-in log stamps each line to the millisecond and writes one `Phase` line per step of a call, finished or failed, with the call's request id and its duration: `task_wait`, `commit`, `gate_wait`, `photo_open`, `thumbnail`, `thumbnail_retry_wait`, `render`, `settle`, `ai_compute`, `view_restore`, `handler` and `reply`. The MCP server's `[timing]` lines on stderr number each tool call (`call=`) and give its whole time, its wait for the Develop queue, each plug-in request it sent, under the request id the plug-in logs, and each run of the image codec. Heartbeats are not logged.

## Changes

- **`apply_auto_adjustments` ends its settle once the changed values hold for 1 s**, within the 8 s deadline; in Lightroom it took 1.5 and 1.8 s in place of about 2 s. A settings write waits a fixed 1 s for Lightroom's normalisation, and a reset 4 s (#136).
- **`stop_slideshow` restores a single photo selected in Develop** (#133). Its watch starts with the first read after the restore, so a slideshow photo Lightroom selects right after the restore is put back once more. In Lightroom a single Develop selection, unstacked and at the top of an expanded stack, came back with `restored` true, and the stop took about 5 s.
- **The image codec keeps one home per rule** (#127). The loader alone reports a decode that runs out of memory, one JPEG marker walk feeds the metadata and the strip splitter, and a metadata offset that overflows is refused instead of wrapping. Every codec reply on the test fixtures is byte for byte 0.6.0's. Image orientation geometry is one MIT crate, `image-orientation`, shared by the codec and the focus worker.
- **`set_keywords` with `create_missing` false** finds all its names in one walk of the keyword tree per catalog write gate, keeping only their matches, and `rename_keyword` and `set_keyword_synonyms` keep only the names they were given, without indexing the whole tree (#134).
- **The `develop` toolset lists `get_mask_write_admission`**, `create_spot`'s preflight, so every guarded tool's preflight is available in each toolset that holds the tool (#131).
- **Docs agree with the tools** (#129). The server instructions count `apply_develop_preset` with a plug-in preset that carries masks among the guarded mask writes; `docs/reference.md` says an empty Sky or Subject mask is removed only when Lightroom reports it empty; the README lists every call that leaves a pending Develop edit uncommitted; the translations describe the codec as the English does and carry its licence line.
- **The skill's tools reference** (`references/tools/tools.md`) keeps only guidance that spans tools, choices between them and failure handling the tool descriptions lack, and points to the descriptions for the rest: 24 KB in place of 63 KB (#128).
- **CodeQL** analyses GitHub Actions, Rust and Python beside TypeScript, and its open alerts are fixed: `measure_image` checks the reference file on its open handle only, and the profiles test compares the edited file without a separate stat. The live kit's `setup-catalog --adopt-open-catalog` checks the open catalog again after readiness, after the adoption search and before each import (#132).
- **For contributors** (#130). The repository `CLAUDE.md` keeps the working rules, commands and layout, and each subsystem's mechanics are in a `CLAUDE.md` beside its code, with an `AGENTS.md` link, which loads when work touches that folder. `install-plugin`, the packages and the live kit's candidate install leave these files out of the plug-in bundle, and the release check refuses a package that holds one.

## Known limits

The known limits of 0.6.0 still apply, except the one on `stop_slideshow` and an expanded stack. New in this release:

- `get_subject_box` has not been run in Lightroom on an inactive Subject mask or on a photo whose original is offline with only a Smart Preview; its `digest_not_in_sidecar` answer and its distortion warning have not been seen in Lightroom, and the exported mark it leaves has not been read back.
- The box covers every pixel Lightroom's Subject mask holds: in one run the mask took a starling with the whole bare branch it sat on, and the box covered three quarters of the frame.
- The tone check's thresholds are provisional: they come from a prototype calibrated on 2560 px sRGB JPEG exports at quality 95, and were compared with it on two exports. A 16-bit PNG is measured after rounding to 8 bits, so its full-clip and crushed readings are not attributed.
- `apply_auto_adjustments` takes values that hold for 1 s as Auto's result, so an interim state Lightroom held for 1 s would be reported as final; none was seen.
- Only interactive Claude Code loads the skill the server serves; other clients get it through their plugin, the MCP prompt `guide` or a hand install.

# lightroom-agent 0.6.0

This release measures each colour channel, the colour cast and named rectangles in `get_photo_stats`, and a new tool, `measure_image`, takes the same measures of a JPEG or PNG reference outside the catalog. Spots are addressed by `spot_id` and edited in the photo's saved settings, `invert_mask` writes the complement of the whole mask in the saved settings, and `create_spot` serves DNG photos, film scans included. `show_module`, `start_slideshow` and `stop_slideshow` show a Lightroom module or a slideshow of chosen photos on the person's screen. Every JPEG the server decodes or encodes now goes through one codec that matches libjpeg-turbo. The release has 103 tools.

## Install

- Claude Code: `/plugin marketplace add fadedDexofan/lightroom-agent`, then `/plugin install lightroom-agent@lightroom-agent`; to update, `claude plugin marketplace update lightroom-agent`, then `claude plugin update lightroom-agent@lightroom-agent`.
- Codex CLI: `codex plugin marketplace add fadedDexofan/lightroom-agent`, then `codex plugin add lightroom-agent@lightroom-agent`; to update, `codex plugin marketplace upgrade lightroom-agent`, then start a new session.
- Claude Desktop: open the `.mcpb` attached to this release; to update, open a newer release's `.mcpb`.
- Any MCP client: `npx -y lightroom-agent@0.6.0` over stdio. The default toolset, `core`, leaves out the develop and mask tools; set `LIGHTROOM_AGENT_TOOLSETS=all` to load every tool.
- From a checkout: run `npm --prefix server run build`, quit every client, run `node server/dist/index.js install-plugin`, restart Lightroom, then start the clients. The build now also needs the Rust toolchain `measure-image/rust-toolchain.toml` names, with its `wasm32-wasip1` target.
- The focus component for `assess_focus`: run `npx -y lightroom-agent@0.6.0 install-focus`, which downloads it from this release.

After updating, restart every client, then restart Lightroom Classic and bring its window to the front once. The plug-in has new files, and Reload Plug-in does not load files added after Lightroom started. Run the mask certification again (`docs/reference.md`): it has new `invert_mask` steps, which `invert_mask` with `mode: "copy"` now needs, and its record does not name the plug-in revision it was made with. Run `install-focus` again: the focus worker must be the server's version.

## Changed contracts

- `set_color_label` takes `color_label`, the name `get_photo_metadata` reports; `label` is gone (#104).
- `list_spots` returns `spot_id` per spot and no index. `create_spot` returns `spot_id` in place of `index`, and its refusals name spots by `spot_id` (#12).
- `update_spot` and `delete_spot` take `spot_id` in place of `index`. `update_spot` returns `spot_id`; `delete_spot` returns `deleted_spot_id` and the remaining spots with their `spot_id`. A null `spot_id` is refused (#12).
- `invert_mask` `in_place` inverts the whole mask, no longer one component of a multi-component mask. `copy` is a mask construction and needs the mask certification. Only the shapes listed under New tools and capabilities are served (#11).
- `get_photo_stats` takes its luma histogram, `mean_luminance`, `shadow_fraction` and `highlight_fraction` after area resampling of the preview to a 512 px long edge, and decodes the preview with the new codec, so the values differ from 0.5.0's on the same preview. `width` and `height` stay the preview's own size (#99).
- `get_photo_detail` reports each region's JPEG quality as `jpeg_quality` on that region; the reply's single `crop_jpeg_quality` is gone (#109).
- `get_photo_preview` cuts a `region` from Lightroom's preview first and then scales it when the source is over 2000 px, so its size can differ from 0.5.0's by a pixel (#109).
- `set_profile` and `create_develop_snapshot` return `results`, one entry per photo, with `failed`, `not_found` and `remaining` as the other batch tools return them (#111).
- `apply_auto_adjustments` returns `tone` and `white_balance` per photo beside `status`, which is `already_at_auto` when that was all the photo needed (#113).
- `find_duplicate_groups` lists `remaining` as the inputs were given, repeats included (#119).
- `LIGHTROOM_AGENT_ALLOWED_CATALOGS` is gone: writes act on whichever catalog Lightroom has open. The operational commands name on stderr at start any `LIGHTROOM_AGENT_` variable they do not read (#116).
- macOS and Windows are the supported platforms: the focus component has no Linux worker, so `install-focus` and `assess_focus` refuse a Linux host as they refuse any other platform without a worker (#116).

## New tools and capabilities

- **Channel, cast and region measures** (#99). `get_photo_stats` adds `channels`: for red, green and blue, a 64-bin histogram and the fractions of pixels at 0 and at 255, so a channel clipping on plumage or a sunset shows while luma looks fine. `cast` is `{a, b, pixels}`: the mean CIELAB a\* and b\* (D65) over near-neutral pixels (L\* 20 to 90, chroma below 10) and their share of the frame; below 1 % of pixels, `a` and `b` are null, meaning too few near-neutral pixels to judge, not neutral. `regions` takes up to 8 named rectangles of one photo and answers each by name with the same luma, channel and cast measures. Lightroom's JPEG preview is sRGB, and every measure is of its 8-bit sRGB pixels at a 512 px long edge: a render's measures, not raw data.
- **`measure_image`** (core) measures a JPEG or PNG outside the catalog, such as a reference picture to match, with the measures of `get_photo_stats`, plus `bands`, the top and bottom thirds, which stand for sky and ground. It does not reach Lightroom, so it works while Lightroom is closed. The image is turned upright by its EXIF orientation, converted to sRGB and resampled to a 512 px long edge, as `get_photo_stats` resamples a preview, so the two compare. An embedded sRGB profile is measured as is; Display P3 and Adobe RGB (1998) are converted to sRGB, with out-of-gamut values clipped, and `profile.conversion` names the conversion; a camera JPEG without a profile whose EXIF says Adobe RGB is converted as Adobe RGB; any other file without a profile is measured as sRGB with `profile.assumed` true. Any other profile, such as ProPhoto, fails the call, naming it. PNG is read in 8 and 16 bits, grey, grey with alpha, RGB, RGBA and palette, with alpha ignored. Every JPEG is decoded at full size; on a 48-megapixel phone JPEG the call took about 0.35 s with a peak memory of about 214 MB (one measurement on one Mac). Its measures match those of libjpeg-turbo's decode of the same file: luma histograms within an L1 distance of 0.04, each channel's within 0.06, clipping fractions within 0.001 (0.003 on blown saturated edges of 4:2:0 JPEGs, where chroma upsamplers differ) and the cast within 0.1. The bundled skill describes the loop: measure the reference and the photo, write with the setters, measure again (#100, #101).
- **Spots by `spot_id`** (#12). `list_spots` gives each spot its `spot_id`, the `MaskID` Lightroom gave it, or null for a spot Lightroom has not processed yet; opening the photo in Develop processes it. `update_spot` changes a Heal's opacity and `delete_spot` deletes a spot by `spot_id`. On a photo without object-aware Remove areas (`RemoveAreas`), both write the photo's saved spots without opening Develop: the target changes or goes with its derived row (`RetouchInfo`), every other spot and row is written back as read, and all of them must read back so, or the call is `unknown` with nothing written back. Deleting the last spot empties both lists. A click in Lightroom during the call cannot redirect these writes.
- **`invert_mask` in the saved settings** (#11). Both modes write the complement of the whole mask by mask id, without opening Develop or selecting the mask, as Lightroom's own Duplicate and Invert stores it: the first tool's inversion flips, every later active tool swaps add and subtract, and an inactive tool stays. `in_place` rewrites the mask and reads the mask list back; inverting in place twice gives the mask back. `copy` appends one mask named "<name> Inverted" with new ids, the source's sliders, curves, Point Color and amount, and each AI tool's computed result as the source holds it, so nothing is recomputed. Served are one gradient, radial gradient, brush, luminance or colour range, Subject, Sky, Background, People part or Landscape category, or two of them where the second is an active add, subtract or intersect or an inactive add; any other shape, a depth range or an empty mask fails with the reason and nothing written. On a mismatch the masks are put back and the call fails.
- **DNG in `create_spot`** (#97). Heal, Remove and Generative Remove are served on every DNG. All three were tried on a Nikon LS-5000 colour film scan and on a Canon EOS R7 raw Lightroom exported as DNG (Lightroom Classic 16.0.1); on Plustek SilverFast black and white scans, a Nikon D80 mosaic DNG, a lossy Adobe DNG Converter file and a DNG Lightroom exported from a JPEG only the metadata was read, and they are served untried. `get_mask_write_admission` with a photo reports under `spots` the photo's `file_format`, for a DNG `dng_admission` `"whole_format"`, and for each of `heal`, `remove` and `generative_remove` whether `create_spot` serves that format, with the reason when it does not.
- **`show_module`** (core) shows a Lightroom module, confirmed by reading it back, or Library's People view, which is only requested (`view_confirmed` false) and can clear the selection. **`start_slideshow`** (core) plays Lightroom's impromptu slideshow of two or more chosen photos visible in the active source or sharing one folder, after capturing the module, source and selection; one photo is refused, because with one photo selected Lightroom plays the whole filmstrip. **`stop_slideshow`** (core) stops it and restores the captured module, source and selection, which Lightroom does not restore itself, then watches all three for 3 s and restores them once more if Lightroom changes them: in one run Lightroom selected a slideshow photo itself after the stop (#84).
- **Photo lists for `set_profile` and `create_develop_snapshot`** (#111). Each takes up to 100 photos, with a progress bar and an outcome per photo. Snapshots are stored per master, so the second and later photos of one master in a `create_develop_snapshot` call are failed, naming the first.
- **A reason with a flag or rating** (#110). `set_rating_and_flag` takes an optional `reason`, stored in the same write as `set_ai_metadata` stores it and read by `get_ai_metadata`.
- **`get_photo_detail` with `fit: "clamp"`** shrinks a region larger than `max_edge` to the largest size the photo allows, around the region's centre, and reports the rectangle cut as `clamped_region`. Without it, such a region is refused as before (#112).
- **Auto White Balance already applied** (#113). `apply_auto_adjustments` sends nothing for a raw photo (a DNG counts as raw) whose saved white balance is Auto with Lightroom's `AutoWhiteVersion`, and reports `white_balance` `already_at_auto`. Auto Tone leaves no mark in the saved settings, so tone is always sent; when Lightroom makes no change within 8 s, the `unknown` answer says the tone may already equal its Auto result.

## Changes

- **A cancelled or timed-out request starts no handler and no further write** (#105). Each request carries the time its server timer expires, and the plug-in stops the call at that time or at the end of its own budget, whichever comes first. It checks before the call starts, again just before the commit of a pending Develop edit and just before the handler, and at every write it makes, again once a catalog write gate is granted after a wait. A write already running completes, and the rollback of the call's own write still runs. A stopped call is `failed` when nothing was written yet and `unknown`, naming what was, otherwise. When the server's timer has already fired, the client holds `failed` for a read and `unknown` for a sent write, and no write starts after that time.
- **Develop calls are refused while Develop shows the crop tool** (#106). The crop tool is open while the person is cropping, so every call that would open a photo or the masking or Remove tool in Develop, the screen tools included, is refused, `failed` with nothing written, before any commit, write or photo switch: "finish or cancel the crop in Lightroom, then call again". A Develop tool Lightroom does not report is refused with its own reason, since the crop tool may be open. A stopped call answers as stopped, not with the crop refusal. `update_spot` and `delete_spot` are refused on both routes. `rotate_photos` still closes the crop tool itself, as in 0.5.0.
- **The screen tools are read tools** (#84). `show_module`, `start_slideshow` and `stop_slideshow` change Lightroom's module, source and selection, not the catalog, so they stay available in read-only mode. They run one at a time with Develop calls and commit a slider change pending in Develop.
- **One JPEG codec for every image the server reads or sends** (#109). `get_photo_stats`, the preview tools' scaling and region crops, `get_photo_detail` and `find_duplicate_groups` decode JPEGs at full scale with the WebAssembly decoder `measure_image` uses. Its pixels match libjpeg-turbo's full-scale decode within the tolerances `measure_image` is held to; the decoder it replaces read mean luma about 0.4 levels darker than libjpeg-turbo on average, up to 0.55 levels on one test image, with less clipping in blown saturated areas, so `get_photo_stats` values on the same preview change by that difference. Every preview or crop the server re-encodes is written at full chroma (4:4:4), at JPEG quality 95, lowered in steps of 5 only as far as the 3.5 MiB image limit needs. Each `get_photo_detail` region is held within that limit on its own: a small region keeps quality 95 beside a large one that is lowered, and a region that fits at no quality fails the call, naming it. An image the decoder cannot read fails with the decoder's own words, and a preview that is not a whole JPEG comes back re-encoded rather than as received.
- **Faster previews and profiles** (#102, #103). `get_photo_preview`, `get_photo_previews` and `render_photo` take a JPEG's width and height from its header and decode it only to scale, crop or recompress it; on synthetic JPEGs a preview that fits took 1 ms in place of 118 ms. `list_profiles` and `set_profile` keep each parsed profile file between calls and read a file again only when it is added, changed or removed; a repeated `list_profiles` took 32 ms in place of 218 ms.
- **One reply limit for every client** (#119). A reply larger than about 34.7 MiB (the base64 of four 3.5 MiB `get_photo_detail` regions, plus 16 MiB of text) is answered as too large, with a hint to page with `limit` and `offset`. The limit is the same for the client of the server that owns the Lightroom connection and for clients forwarded through it, so a four-region `get_photo_detail` succeeds for both.
- **Mask writes accept the fields Lightroom fills after a write** (#114). Shortly after a mask write, Lightroom adds sync ids, reference points and defaults, so a mask written by an earlier call could fail the next call's read-back. Every mask read-back now accepts only the fields recorded runs show Lightroom filling, each in its place, and compares every field the call wrote with what it sent.
- **`apply_denoise` judges each photo's Enhance panel after opening that photo** (#117). A photo whose panel Lightroom does not show fails on its own, and the other photos go on; the call is no longer refused as a whole when the panel is missing before the first photo.
- **`match_photo_style` answers `not_found`** for its targets when none of them is in the catalog, without reading the reference (#117).
- **`install-plugin` no longer cleans up after 0.3 and earlier** (#119). It no longer removes the two profile presets versions before 0.4.0 wrote into Camera Raw's settings folder, and no longer puts back a bundle a killed install left aside under the bare `.replaced` name.
- **The Plug-in Manager panel shows the server status itself** (#118); its Show Status button is gone, and the Library menu item stays.
- **The skill** culls on a render with a base development (a profile and Auto Tone on a lab copy), since an underexposed raw at default settings can hide the subject, its pose and its eye at 864 px; it checks channel clipping in a region over the subject after Auto adjustments and before export, because a blue sky puts most of the frame near 255 in blue; and it matches a reference picture with `measure_image` (#108).
- **Cleanup** (#117, #118, #119, #120). Duplicated rules, dead code and tests that could not fail were removed from the plug-in, the server, the scripts and CI.

## Known limits

The known issues of 0.5.0 still apply, except the one on fractional HDR values. New in this release:

- HDR and panorama merge DNGs are untried, and the other DNG kinds named above are served untried.
- On a photo with object-aware Remove areas (`RemoveAreas`), `update_spot` and `delete_spot` go through Develop's Remove tool: they confirm the selected spot's `MaskID` immediately before each write, and a click on another spot between that check and the write can still redirect it. That route has not been run in Lightroom, for lack of a photo holding `RemoveAreas`.
- `measure_image` refuses a file over 848 MiB, an image over 110 megapixels, CMYK JPEGs, interlaced PNGs and TIFF.
- The cast's chroma bound and its 1 % floor rest on one reading of four renders.
- Lightroom reports no slideshow playing state, so nothing refuses another call while a slideshow plays: call `stop_slideshow` first. A slideshow plays in Lightroom's order and with its playback settings, not the order given. The 3 s watch after a stop is a chosen window, not a measured bound.
- The crop-tool refusal only covers calls that open a photo or the masking or Remove tool: a settings write to the photo under the crop tool goes through.
- `stop_slideshow` did not put back a two-photo selection in one Lightroom run (one photo was the top of an expanded stack) and answered `restored` false with a warning saying so.
- The mask certification failed once in two runs on this build: Lightroom answered "error loading thumb" for one photo's preview until the time ran out. The rerun passed.

## Known issues fixed in 0.9.0

Present through 0.8.1.

- `get_photo_stats` and `measure_image` enlarged an image under 512 px before measuring it, so its sharpness, histograms and clipping shares were off (#166).

# lightroom-agent 0.5.0

This release adds HDR editing and HDR export: `set_develop_settings` turns Lightroom's HDR editing on and sets the HDR limit and the SDR rendition sliders, and `export_photos` writes HDR files in JPEG, AVIF and JPEG XL. A new tool, `edit_point_colors`, edits global Point Color, and the strength of a lens profile's distortion and vignetting corrections can be set from 0 to 200. It ships 99 tools.

## Install

- Claude Code: `/plugin marketplace add fadedDexofan/lightroom-agent`, then `/plugin install lightroom-agent@lightroom-agent`; to update, `claude plugin marketplace update lightroom-agent`, then `claude plugin update lightroom-agent@lightroom-agent`.
- Codex CLI: `codex plugin marketplace add fadedDexofan/lightroom-agent`, then `codex plugin add lightroom-agent@lightroom-agent`; to update, `codex plugin marketplace upgrade lightroom-agent`, then start a new session.
- Claude Desktop: open the `.mcpb` attached to this release; to update, open a newer release's `.mcpb`.
- Any MCP client: `npx -y lightroom-agent@0.5.0` over stdio. The default toolset, `core`, leaves out the develop and mask tools; set `LIGHTROOM_AGENT_TOOLSETS=all` to load every tool.
- From a checkout: run `npm --prefix server run build`, quit every client, run `node server/dist/index.js install-plugin`, restart Lightroom, then start the clients.
- The focus component for `assess_focus`: run `npx -y lightroom-agent@0.5.0 install-focus`, which downloads it from this release.

After updating, restart every client, then restart Lightroom Classic and bring its window to the front once. The plug-in has new files, and Reload Plug-in does not load files added after Lightroom started. Run the mask certification again (`docs/reference.md`), since its record does not name the plug-in revision it was made with, and run `install-focus` again: the focus worker must be the server's version.

## New tools and capabilities

- **`edit_point_colors`** (develop) edits the photo's global Point Color swatches in its saved settings, without opening Develop, with the actions of `edit_mask_point_colors`: `add`, `update`, `delete` and `clear`, swatches indexed from 1 in stored order. An added swatch's source is rounded to two decimals, as Lightroom's own add rounds it, and its other fields take Lightroom's defaults; every value written is rounded to hundredths, the form Lightroom stores, while the other swatches and the fields an update leaves out are written back as stored. Lightroom silently drops a swatch it finds invalid, so a swatch is refused before the write unless each range orders its edges, has a full-strength band at least 0.01 wide, and holds the source's saturation and its sRGB-encoded luminance in those bands. The list is read back 2.5 s after the write; a stored list that differs from the written one is `unknown`, naming the swatches. Masks' Point Color is unchanged. It returns the action, the affected index, whether anything changed and the resulting swatches (#15).
- **HDR editing** (#21). `set_develop_settings` and `set_develop_settings_batch` take nine per-photo keys: `HDREditMode` (0 off, 1 on), `HDRMaxValue` (the HDR limit, 1 to 8 on the scale Lightroom stores, which caps the gain map's capacity at the photo's own headroom: on one raw, 5 gave a capacity of 3.69) and the SDR rendition sliders `SDRBrightness`, `SDRContrast`, `SDRClarity`, `SDRHighlights`, `SDRShadows`, `SDRWhites` and `SDRBlend` (-100 to 100). `HDRMaxValue` and the SDR sliders act only on an HDR-edited photo, the SDR sliders on its SDR rendition. The keys are written as saved settings and read back; they are sent as given, because Lightroom's storage increments for them are not established, so a value stored differently comes back in `adjusted`. `match_photo_style` does not carry them.
- **HDR export** (#82). `export_photos` writes HDR files when `settings.enableHDRDisplay` is true or its preset turns HDR output on: JPEG with a gain map in Rec2020_hdr; AVIF in Rec2020_hdr at 10 bits, with an SDR base and a gain map or, with `maximumCompatibility` false, as native PQ; AVIF in sRGB at 8 bits with a gain map; JPEG XL in Rec2020_hdr at 16 bits, with a gain map or as native PQ. These are the combinations Lightroom Classic 16.0.1 was seen to export. `format` takes `avif` and `jxl`, both only with HDR output.
- **Lens profile scales** (#40). `LensProfileDistortionScale` and `LensProfileVignettingScale` (0 to 200 per photo, 100 the profile's full correction) are written as saved settings, since writing them through Develop switched the lens profile setup to Custom. A photo without an enabled lens profile Lightroom resolved keeps the scale, which renders nothing until a profile resolves, and its result carries a warning.

## Changes

- **HDR export settings and refusals** (#82). Every HDR combination is judged on the settings after the preset, the arguments and `settings` are layered, before any folder is made; a combination outside the list above, HDR PNG, TIFF or original, and `quality` with AVIF or JPEG XL (their quality settings are not established) fail with nothing written, naming the settings. A setting left unset takes the combination's default: Rec2020_hdr, `maximumCompatibility` true for a Rec2020_hdr AVIF or JPEG XL and none for an sRGB AVIF, 10 bits for a Rec2020_hdr AVIF, 8 for an sRGB AVIF, 16 for JPEG XL and no bit depth for JPEG. The tool's sRGB default for JPEG applies only without HDR output, so a preset's own sRGB fails an HDR JPEG or JPEG XL, naming the colour space. Without HDR output, `maximumCompatibility`, `export_bitDepth` and `export_colorSpace` Rec2020_hdr in the `settings` argument are refused unless the preset supplies the same value, and `avif` and `jxl` by `format` are refused; a saved AVIF or JPEG XL preset without HDR output exports as it stands.
- **HDR export only of HDR-edited photos** (#82). An HDR export first waits for the Develop calls queued before it and reads each photo's `HDREditMode` once. A photo not edited in HDR is failed before its export starts, since Lightroom would write its SDR rendition into the HDR file, and the others export; when none is HDR-edited, nothing is written, not even the destination folder. While another export runs, an HDR export is refused before the modes are read. An export without HDR output waits for no Develop call and works as in 0.4.0.
- **Turning HDR editing off can remove the extended tone curves** (#21). A write of `HDREditMode` 0 reads the four `ExtendedToneCurvePV2012` curves back and lists those Lightroom removed in `removed`, with a warning, without changing the outcome.
- **`rotate_photos` closes Develop's crop tool** (#85). When the crop tool is open as the call starts, on any photo, and the time left covers it, the tool closes it once, which may save a pending crop on the photo active in Develop, and watches that photo's saved crop for 5 to 7 s after Lightroom confirms the close. A reply with data carries `crop_tool_closed` `[{photo_id, crop_changed}]`: false when the crop stayed as it was, true when the close saved a changed crop (a warning gives both crops), null when the close was not confirmed or the crop could not be read or did not settle (a warning asks for a read). A crop that may have been saved counts as written: when every photo fails, the call is `unknown`, naming that crop, and `failed`, with a warning naming the close, only when the crop read back unchanged. When the active photo or tool changes during the close, the call was cancelled or too little time is left, the crop tool stays open and a warning names each crop the commit of pending edits may have saved. A photo is still refused when the crop tool opens again while it is selected, or when Lightroom does not report its open tool.
- **The skill's publishing step covers HDR.** It offers an SDR JPEG, an HDR JPEG and an HDR AVIF or JPEG XL recipe, and checks each file against the recipe's colour space and gain map.

## Fixes

- **`assess_focus` ranks a virtual copy with its master** (#96). The requested photos of one original are assessed once, in the master's orientation, and take one place in the burst, under the master when it was requested, otherwise under the first requested copy; that entry lists the others in `same_original`.
- **Stop Server cancels the requests in flight after the plug-in's panel was drawn again.** A redraw evaluates the plug-in's provider again, and Stop Server from the new panel now reaches the requests the first one started (#65).

## Known issues

The known issues of 0.4.0 still apply. New in this release:

- Lightroom's global Point Color swatch limit is not measured; `edit_point_colors` takes up to 8, the mask limit, and refuses a ninth.
- P3 HDR output is not offered, and AVIF and JPEG XL quality cannot be set.
- The HDR keys are sent as given. In one reading each, Lightroom stored the SDR sliders as whole numbers and `HDRMaxValue` at hundredths (2.345 became 2.35), so a fractional value comes back in `adjusted` and the outcome is `partial`.
- A photo's HDR mode is read once, before the export; a mode another client changes during the export is not checked again.
- Lightroom saves a finished crop drag at mouse-up, so closing the crop tool after it finds nothing pending. Whether the close commits a drag still held, and whether a crop can land after the 7 s window, are not established.
- A lens profile scale on a photo with an embedded profile was not tried.
- The Stop Server fix was proved on the plug-in's test fakes; the live check on a panel redraw in Lightroom has not been made.

## Known issues fixed in 0.9.0

Present through 0.8.1.

- An SDR `export_photos` request over a preset saved with HDR output exported with the preset's HDR settings (#167).
- `export_photos` accepted `quality` for formats that ignore it, and size or rendering settings with format `original` (#167).
- Turning a lens profile on together with a distortion or vignetting scale stored the scale as 100 on a photo Lightroom had not rendered since (#186).

# lightroom-agent 0.4.0

This release adds five tools: `remove_distracting_people` and `set_reflection_removal` take people and reflections out of a photo through Lightroom's Remove panel, `enhance_photo` runs Raw Details and Super Resolution, `list_profiles` lists the profiles a photo can take, and `assess_focus` ranks the frames of a bird burst by how blurred the eye is, with a focus component installed separately. `create_spot` now adds spots beside existing ones and can turn a Remove into Generative Remove, `set_profile` sets any profile `list_profiles` lists as settable, and a preset can carry a photo's masks. It ships 98 tools.

## Install

- Claude Code: `/plugin marketplace add fadedDexofan/lightroom-agent`, then `/plugin install lightroom-agent@lightroom-agent`; to update, `claude plugin marketplace update lightroom-agent`, then `claude plugin update lightroom-agent@lightroom-agent`.
- Codex CLI: `codex plugin marketplace add fadedDexofan/lightroom-agent`, then `codex plugin add lightroom-agent@lightroom-agent`; to update, `codex plugin marketplace upgrade lightroom-agent`, then start a new session.
- Claude Desktop: open the `.mcpb` attached to this release; to update, open a newer release's `.mcpb`.
- Any MCP client: `npx -y lightroom-agent@0.4.0` over stdio. The default toolset, `core`, leaves out the develop and mask tools; set `LIGHTROOM_AGENT_TOOLSETS=all` to load every tool.
- From a checkout: run `npm --prefix server run build`, quit every client, run `node server/dist/index.js install-plugin`, restart Lightroom, then start the clients.
- The focus component for `assess_focus`: run `npx -y lightroom-agent@0.4.0 install-focus`, which downloads it from this release.

After updating, restart every client, then restart Lightroom Classic and bring its window to the front once. The plug-in has new files, and Reload Plug-in does not load files added after Lightroom started. Then run the mask certification again (`docs/reference.md`): its spot steps now take `create_spot`'s new write paths, a new step applies a preset with masks, and the record does not name the plug-in revision it was made with. To use `assess_focus`, run `install-focus` (above), and run it again after each update: the worker must be the server's version.

## New tools

- **`remove_distracting_people`** (develop) removes the people Lightroom's Distracting People detection finds in one photo. It opens the photo in Develop with Remove's Distracting People panel, asks Lightroom to detect, and applies the removal once Lightroom's detection count is above 0 and has held for 3 s. It returns `detections`, Lightroom's count rather than a verified number of people, and `people_filter` "applied" once both the saved settings and Develop show the people filter; Lightroom records the history step Remove Distracting People. Lightroom gives no signal that it found nobody, so a count still 0 after 30 s is `unknown` with nothing written. A photo that already holds the people filter is refused, since Lightroom cannot apply it twice; `undo: true` removes that filter instead. Lightroom fills the removed areas with Adobe's generative service (Firefly), so the call needs an Adobe sign-in and a network connection (#17).
- **`set_reflection_removal`** (develop) turns Lightroom's Reflection Removal on or off for one photo, or changes its `amount` (-100 to 100) and `quality` (`preview`, `standard` or `best`), through Remove's Reflection Removal panel. It first waits until the panel has settled on the photo, and a request the photo already shows is `done` with nothing sent. Each change is sent alone and confirmed when the panel shows the whole request and the saved settings hold the reflection filter with the amount asked, or no longer hold it for off; the panel shows a new amount before Lightroom saves it, so the panel alone confirms no amount. Lightroom computes in the background (turning on took about 18 s and a quality change about 6 s on one photo); a change not confirmed within 40 s is `unknown`. When turning on leaves no filter, Lightroom may lack its Reflection Removal model, which Remove's panel offers to download (#17).
- **`enhance_photo`** (develop) turns Raw Details or Super Resolution on or off for one photo through Develop's Enhance panel. Lightroom changes the original in place, with no new DNG and no new catalog photo. Raw Details needs a Bayer or X-Trans raw; Super Resolution also takes eligible JPEGs, doubles the developed size, excludes Denoise and, on a raw, turns Raw Details on with it. A mode the panel does not offer for the photo is failed with Lightroom's own reason and nothing sent. The call waits up to 40 s until the panel shows the mode as asked, the saved Enhance filter agrees and, for Super Resolution, the cropped dimensions have doubled (or halved when turned off); it returns every mode's state and `cropped_dimensions` before and after. The panel does not name its photo and can lag behind a photo switch, so check the pixels with `render_photo` before building on a `done` reply (#14).
- **`list_profiles`** (develop) lists the profiles one photo can take, read from Lightroom Classic's bundled profiles and the user's Camera Raw folders: the Look profiles that take the photo's input (raw or rendered) and whose camera restriction, if any, names its camera, and, for a raw, the camera profiles made for its camera. Profiles are grouped as Artistic, B&W, Modern, Vintage, Adaptive, Adobe Raw, Camera Matching, Legacy and the like; the grouping is inferred from the files and not yet compared with the Profile Browser. Each profile says whether `set_profile` can set it (`settable`) and, when not, why (`why_not`). A raw for which no camera-specific profile matched gets a warning (#87).
- **`assess_focus`** (core) ranks bird photos by how blurred the eye is, so the agent inspects the likely missed-focus and motion frames of a burst at 1:1 first. The focus worker decodes each original raw once, so develop settings do not change the result, finds the bird and its eye, and measures `blur_on_edges` around the eye (0 sharp, 1 blurred). Photos are grouped into bursts by capture time (neighbours at most 3 whole seconds apart), and each burst lists its `ranked` photos, worst first, and its `not_assessed` photos (no bird, no confident eye, or a file the worker cannot decode) outside the ranking. It was validated on birds only: a pooled AUC of 0.80 for missed focus and motion against sharp frames over 181 labelled frames from five shoots, the shoot it was tuned on included; it is weaker at dusk, on smooth plumage, in splash and against the light. The order is a reading order, never a verdict: the tool rejects, rates and flags nothing, writes nothing to the catalog and leaves a slider change pending in Develop uncommitted. It takes up to 500 photos; a photo the worker crashes on, or takes more than 15 s for, is failed with the cause and the photos not started are `remaining` (#92).

`assess_focus` needs the focus component: the worker for this computer (macOS on Apple silicon, Linux x64 or Windows x64) and its two models. `lightroom-agent install-focus` downloads them from the GitHub release of the server's own version, checks every file against the release's `focus-SHA256SUMS` and only then replaces `~/.config/lightroom-agent/focus`; the previous component stays until the new one is in place. Without the component, or with a worker of another version, `assess_focus` fails and names the command, and every other tool works as before. The component is attached to this release as separate assets, never inside the npm package, the plug-in zip or the `.mcpb`, which stay MIT. The worker's own code is MIT and links rawler statically, under LGPL-2.1; it is built from the published source, so it can be rebuilt with a modified rawler. The models are ONNX conversions of the synthet bird-detect and eye-pose weights, under AGPL-3.0; the repository holds the pinned weights and the conversion script. The release attaches both licence texts and `focus-SOURCE.md`, which links the source of each.

## Changes

- **`create_spot` beside existing spots, without a render** (#78). It adds a Remove or Heal spot after the photo's existing spots. A Remove is written into the saved settings and gets its patch from one Update AI Settings, which the call runs and waits for; a Heal is written by Lightroom's native settings write, which processes it at once in one history step. Neither renders or exports, so no Export step or exported mark is left on the photo, and `left_on_photo` leaves the reply. Every earlier spot must read back unchanged, and any change seen to one during the call makes the result `unknown`, naming it by index with the keys that changed. A Heal is refused on a photo holding a Heal or Clone spot with an automatic source, naming those spots, because writing a Heal recomputed such a source on Lightroom Classic 16.0.1: add a Remove instead, or the Heal with Lightroom's Remove tool. A photo holding derived spot rows without spots is refused too. After a spot Lightroom did not take, a photo that had no spots is emptied again and the call is `failed` only when nothing else changed; on a photo that had spots, the earlier spots are written back and the call is `unknown`, naming them, so read `list_spots` before the next write. Nothing is written back while an AI mask is computing. The refusals of photos with out-of-date AI settings, object-aware Remove areas, a Remove on anything but a camera raw and a Heal on anything but a camera raw or a JPEG stay.
- **Generative Remove** (#78). `create_spot` with `generative: true` converts the confirmed Remove to Generative Remove: it opens the photo in Develop with the Remove tool, selects the spot by its id and switches it to generative fill. Lightroom generates the fill with Adobe's generative service (Firefly), so it needs an Adobe sign-in, a network connection and generative credits; an alert Lightroom shows for that service is not something the call can answer. A stop before the switch is sent leaves only the confirmed Remove, which is `done` with `generative.converted` false and the reason. Once the switch is sent, the call is `done` when the saved spot reads Lightroom's generative fill with a new patch and the earlier spots unchanged within 30 s; anything else is `unknown`, naming the confirmed Remove, and nothing is restored.
- **`set_profile` sets any settable profile** (#87). `profile` takes any name `list_profiles` lists for the photo, with `group` when two groups use the name, and `uuid` names a Look profile. The server reads the profile from its own file and writes it in one history step: a Look with the base camera profile its file names, if any, and its tables; a camera profile with the photo's Look removed. On Lightroom Classic 16.0.1 these writes rendered identically to Lightroom's own pick for Adobe Color, Artistic 01 and a Canon EOS R7's Camera Standard. Settable are a colour Look that names a base camera profile installed for the photo's camera, a colour Look without one on a photo on Adobe Standard, and a colour camera profile; black and white and Adaptive profiles, and every profile on a rendered photo or a DNG, are listed as not settable yet, with the reason. `amount` works as before. The two profile presets earlier versions installed into Camera Raw's settings folder, "lightroom-agent Adobe Color" and "lightroom-agent Adobe Landscape", are no longer used: each install, and each server start that holds the Lightroom connection, removes them while they are byte for byte as written, and leaves an edited copy alone.
- **Presets that carry masks** (#19). `create_develop_preset` from a photo takes `masks: true` and saves the photo's masks as seeds: each keeps its adjustments, tools, combine modes, inversion, AI selector, sync ids and reference point, and leaves out what Lightroom computed for the source photo and the source's mask and tool ids. Subject, Sky, Background, People parts and Landscape categories are carried; any other AI selection, such as an object or a single person, and a mask outside the tested format are refused, writing no preset. `apply_develop_preset` with such a preset replaces every mask on the photo, as Lightroom applies a plug-in preset, so a photo holding masks needs `replace_masks: true`, and `replaced_masks` names what was replaced. It is a mask construction: it needs the certification for the running Lightroom build and the photo's process version, checked inside the write gate. After the apply the masks are read back and compared with the preset's, and one Update AI Settings computes the AI masks for the photo itself; on Lightroom Classic 16.0.1 a Subject preset found the target's own subject on the other side of the frame. Importing an exported mask preset into Lightroom's Presets panel has not been verified.
- **`find_duplicate_groups` returns `capture_time` as `get_photo_metadata` does,** ISO 8601 text as the file gives it, instead of Lightroom seconds.
- **The skill lets the destination decide.** A social feed allows generative and radical edits, judged by visible artefacts at delivery size and at 1:1; a contest or documentary brief has its own rules, and the agent asks which applies. It says which softness can be recovered and never promises to rescue a frame, checks that a 1:1 crop holds the eye before judging it, starts the cull of bird bursts from `assess_focus`'s order, and places Distracting People, Reflection Removal, Super Resolution, profiles and presets with masks in the workflow. Its Glow and black and white starting points are stated as what one trial observed: on soft backlight, Range decides whether Glow shows, and the black and white mix step that shows depends on the colour family's saturation.
- **README and installation guide in Japanese,** beside English, Russian and Traditional Chinese. The README compares lightroom-agent with the other Lightroom Classic MCP servers and lists what comes next.

## Fixes

- **Quitting Lightroom after an update made while it was open** stops the server the earlier release started: the plug-in's quit script loads no module and sets the fields that server's loop reads to exit.
- **A Develop controller write needs its photo selected alone.** With Auto Sync on, Lightroom can apply a controller write to every selected photo, so Denoise, process version, Auto, reset, Lens Blur and the other Develop-driving writes now refuse, writing nothing, when another photo has joined the selection. A refusal for a lost selection starts no recovery write.
- **Develop waits count elapsed time.** A wait no longer accepts a sample whose read ended after its deadline, and no poll or retry starts after it.
- **Installing the plug-in** puts back a bundle that an interrupted install by an earlier release left set aside, leaves the leftovers of an installer that is still running, and fails a first install whose destination fills while it copies, instead of replacing a bundle it never examined.
- **`get_develop_settings_file`** reads a photo once when a second path resolves to it, and writes no file when nothing was sent to Lightroom.
- **`create_develop_preset` from values** names the rounded value when a rule is broken only because rounding changed a value.
- **Warnings about masks Lightroom found nothing for** offer `delete_masks` only for a mask or tool that has an id.

## Known issues fixed in 0.9.0

Present through 0.8.1.

- `assess_focus` developed every raw with a 14-bit white, so 12-bit raws read about four times too dark and 16-bit raws clipped (#173).
- `assess_focus` scored an axis without edges as the sharpest value, so a featureless window could read sharpest (#173).
- A focus worker that did not start in time was reported as a broken install with advice to reinstall (#173).
- `assess_focus` could take about 15 s, the per-photo limit, on a frame-filling subject (#173).
- `list_profiles` and `set_profile` missed Camera Matching profiles for Pentax, Olympus, OM System and some Nikon models, whose names Adobe spells differently (#163).

# lightroom-agent 0.3.1

This release adds seven tools: `update_ai_settings` brings a photo's AI settings up to date so it can be exported, `create_spot` adds a Remove or Heal spot to a photo without spots, `delete_collection_set` and `set_keyword_synonyms` keep the catalog's organisation in order, and `get_photo_preview_files`, `get_develop_settings_file` and `resolve_file_names` write large answers to files instead of the reply. `create_develop_preset` saves a preset from given values, gradients and range masks combine by intersect, and `get_photo_metadata` and `export_photo_metadata` return one photo row. It ships 93 tools.

## Install

- Claude Code: `/plugin marketplace add fadedDexofan/lightroom-agent`, then `/plugin install lightroom-agent@lightroom-agent`; to update, `claude plugin marketplace update lightroom-agent`, then `claude plugin update lightroom-agent@lightroom-agent`.
- Codex CLI: `codex plugin marketplace add fadedDexofan/lightroom-agent`, then `codex plugin add lightroom-agent@lightroom-agent`; to update, `codex plugin marketplace upgrade lightroom-agent`, then start a new session.
- Claude Desktop: open the `.mcpb` attached to this release; to update, open a newer release's `.mcpb`.
- Any MCP client: `npx -y lightroom-agent@0.3.1` over stdio. The default toolset, `core`, leaves out the develop and mask tools; set `LIGHTROOM_AGENT_TOOLSETS=all` to load every tool.
- From a checkout: run `npm --prefix server run build`, quit every client, run `node server/dist/index.js install-plugin`, restart Lightroom, then start the clients.

After updating, restart every client, then restart Lightroom Classic and bring its window to the front once. The plug-in has new files, and Reload Plug-in does not load files added after Lightroom started. To create spots, run the mask certification again (`docs/reference.md`): a record written before this release admits no spot writes.

## New tools

- **`update_ai_settings`** (develop) runs Lightroom's Update AI Settings on each photo, one at a time, without opening Develop or selecting anything. A photo already current, with no AI mask computing, gets no update (`updated: false`). Any other photo is updated and read until Lightroom reports it current with no AI mask computing, for up to 30 s; it is returned with `updated: true` and a warning naming every develop setting the update changed, its AI masks included. The update covers the whole photo, can also refresh Lens Blur depth, Enhance, Remove areas or an adaptive profile, and is not rolled back. A photo still computing when the wait ends is `unknown`, with nothing more written to it; when Lightroom cannot say whether a photo is current, it is failed before the update and `unknown` after it, with the cause. The refusal of `export_photos`, `render_photo`, `get_photo_detail` and `apply_guided_upright` for a photo with out-of-date AI settings now names this tool. It is in the develop toolset, so load that toolset (or `all`) to use it (#80).
- **`create_spot`** (develop) adds one Remove or Heal spot to one photo that holds no spots, at a position and radius read off a fresh preview, by writing it into the photo's saved settings. A Heal needs a source and takes feather and opacity. Lightroom processes a written spot only when the photo is rendered, so the call renders it once by a temporary export that it deletes unread: a finished render leaves one Export history step and the exported mark on the photo, listed in `left_on_photo`. A Remove then gets its patch from one Update AI Settings, which the call waits for; a Heal runs it only when it leaves the photo's AI settings out of date. The call answers `done` once Lightroom has processed the spot and every written value reads back, and otherwise removes the spot again: `failed` when the photo reads back without spots and nothing else changed, `unknown` when an export ran or the restore cannot be proven. It needs spot-write admission, which `get_mask_write_admission` now reports. It refuses, before writing, a photo that already holds any spot (on Lightroom Classic 16.0.1 a spot written beside existing spots was not processed: add those with Lightroom's Remove tool), object-aware Remove areas, a photo whose AI settings are already out of date, a Remove on anything but a camera raw and a Heal on anything but a camera raw or a JPEG. While it runs, the plug-in's other exports are refused. `undo_last_step` right after a Heal removed the spot and left the Export step and the exported mark.
- **`delete_collection_set`** (core) deletes a collection set by its path, as `list_collections` names it, matching names ignoring case; photos stay in the catalog. A set holding collections or sets is refused, deleting nothing, unless `with_contents` is true. A set or anything inside it that changed between the check and the delete makes the call refuse with nothing deleted. It returns `deleted_sets` and `deleted_collections` with each collection's photo count (#72).
- **`set_keyword_synonyms`** (core) adds and removes one keyword's synonyms, named by a unique name or a `Parent|Child` path as `rename_keyword` takes it; its name, parent, children and photos stay. Entries are trimmed and compared ignoring case; one already present, repeated or missing from the remove list is skipped with a warning, and one in both lists fails the call unchanged. It returns the synonyms read back (#73).
- **`get_photo_preview_files`** (core) writes JPEG thumbnails of up to 1000 photos to files, one `<photo_id>.jpg` each, and returns their paths, sizes and dimensions instead of the images (#47).
- **`get_develop_settings_file`** (develop) writes the develop settings of up to 1000 photos, every setting or the keys you list, to one JSON file (#47).
- **`resolve_file_names`** (core) finds the photo ids of up to 1000 file names in one call and writes `resolved`, `missing` and `ambiguous` (with each name's candidates) to `photo-ids.json`. Names are compared whole, extension included, ignoring letter case and the composed or decomposed form of accented letters; a master and its virtual copies share a name, so they are ambiguous (#47).

The three file tools write into the folder you name, created if missing, or into a new folder for the call under the system temporary directory. They only create files: a name already taken gets `-2`, `-3` and so on, and no file is overwritten. Inputs not started within the time budget are `remaining`, and the error names what stopped the call. Because they write files, they count as write tools: read-only mode hides them and the allowed-catalogs list applies to them, though they leave the catalog unchanged.

## Changes

- **`create_develop_preset` from values** (#49). Besides a source photo with `settings`, it takes `values`, develop keys with the values to save, and needs no photo. It runs on the server: values outside the settings schema are refused, a number finer than Lightroom keeps is rounded with a warning, and the develop rules are judged on the rounded values alone, so a key whose rule needs a companion key (such as `GrayMixerRed` and `ConvertToGrayscale`) needs it in the same values. `Temperature` and `Tint` go together and are saved with `WhiteBalance` "Custom"; their range is not checked, because it depends on the photo the preset is applied to. A label alone, which holds no white balance, is refused.
- **Adaptive presets that find nothing for a mask answer `done`** (#38). When every preset AI component Lightroom failed is one it found nothing for, `apply_develop_preset` leaves the photo as Lightroom's own apply leaves it and answers `done`, with a warning naming each empty mask by mask id and, in a mask that also holds a working component, each empty component by tool id, for `delete_masks`. `ai_updated` includes such photos. Lightroom kept such a component failed on a read 4 minutes later. Any other failure is still `unknown`.
- **Mask combine modes as the Masks panel labels them.** `list_masks` reports each component's `operation` (add, subtract or intersect) beside `inverted`, which is on for every intersect. `create_gradient_mask` and `create_range_mask` now also take `intersect`, and return the mode as `list_masks` reads it. A radial's area outside or a range's `invert` true is accepted only with add: beside subtract or intersect Lightroom stores the other operation, so the call is refused, naming the equivalent input. `update_gradient_mask` keeps a component's operation and refuses an area change on a subtract or intersect radial.
- **One refusal for unknown mask and tool ids** (#53). Every tool that addresses masks in the saved settings refuses an unknown id with one text naming the photo, every unknown id of the call and the photo's saved ids, and writes nothing. `delete_masks` and `copy_sample_from` name all unknown ids at once.
- **One photo row in `get_photo_metadata` and `export_photo_metadata`** (#59). `get_photo_metadata` adds `uuid`, `capture_time` (ISO 8601 as the file gives it) and `cropped_dimensions`, and returns `dimensions` as `width`/`height` numbers instead of Lightroom's formatted text. `export_photo_metadata` writes a version 3 file whose `photos` entries are that row without `lens_profile`, so the file now also carries EXIF, camera, copyright, IPTC, virtual-copy and stack fields.
- **Repeated argument errors are named once** (#69). A problem repeated across array items is answered as one line, its indexes shown as `[*]`, with its count and first three paths; distinct problems are listed as before.
- **A bulk read's stop reason is in the error.** When a read stops `get_photo_previews`, `get_photo_stats` or `find_duplicate_groups` before the time budget, such as an allowed-catalogs refusal, the error now names the photo it stopped at and why; before, the reason sat only in warnings.
- **The skill names the tasks no tool does** (#86). Photo Merge, print, book, slideshow and web gallery, naming faces, an open Lightroom dialog, the HDR display toggles and an enhanced DNG: the skill tells the agent to ask the person, then work in Lightroom's window with a computer-use tool or tell them what to click, and to check the result with the tools.

## Fixes

- **The Plug-in Manager fields show and keep their values** (#88). The request and response port fields and the auto-start checkbox are bound to the plug-in's preferences, so they show the saved values and a port typed in is saved and used at the next Start.
- **A photo removed during a Develop call** is left out when the call restores the selection, instead of producing a warning; the other photos are selected again (#56).
- **`rename_keyword` and `set_keywords`** refuse an ambiguous keyword name with one text listing the matching paths, and `set_keywords` gives that reason when a keyword becomes ambiguous before its write (#58).

## For contributors

- One plug-in rule pages every list tool (`Paging.lua`); the pages are the same as in 0.3.0 (#57). One lookup resolves a keyword by name or path (`KeywordTree`), one check says which photos are still in the catalog (`PhotoLookup.inCatalog`), one module addresses masks by id and places new components (`MaskAddressing.lua`), and `MaskTypes` owns the combine modes (#53, #55, #56, #58).
- The certification kit adds two spot steps and writes `spots.process_versions` only when both pass on one process version.

## Known issues

The known issues of 0.3.0 still apply. New in this release:

- `create_spot` writes only to photos without spots. A photo with AI masks was not tried.
- `set_develop_settings` refuses `Temperature` and `Tint` on a non-raw photo because the result is not predictable, but a preset from values carries them to any photo it is applied to. On the one JPEG tried, Lightroom stored the pair with "Custom" and rendered it as the same values written directly.

## Known issues fixed in 0.9.0

Present through 0.8.1.

- `render_photo` refused every photo when one photo's stored companion values broke a develop rule (#164).

# lightroom-agent 0.3.0

This release adds three tools: `get_catalog_info` shows which catalog Lightroom has open, `apply_guided_upright` straightens a photo along guide lines, and `rotate_photos` turns photos by 90°. `export_photos` takes export-dialog settings and keeps the file names of one call apart, a new setting limits writes to the catalogs you list, and white balance is written and copied only where Lightroom applies it. It ships 86 tools.

## Install

- Claude Code: `/plugin marketplace add fadedDexofan/lightroom-agent`, then `/plugin install lightroom-agent@lightroom-agent`; to update, `claude plugin marketplace update lightroom-agent`, then `claude plugin update lightroom-agent@lightroom-agent`.
- Codex CLI: `codex plugin marketplace add fadedDexofan/lightroom-agent`, then `codex plugin add lightroom-agent@lightroom-agent`; to update, `codex plugin marketplace upgrade lightroom-agent`, then start a new session.
- Claude Desktop: open the `.mcpb` attached to this release; to update, open a newer release's `.mcpb`.
- Any MCP client: `npx -y lightroom-agent@0.3.0` over stdio. The default toolset, `core`, leaves out the develop and mask tools; set `LIGHTROOM_AGENT_TOOLSETS=all` to load every tool.
- From a checkout: run `npm --prefix server run build`, quit every client, run `node server/dist/index.js install-plugin`, restart Lightroom, then start the clients.

After updating, restart every client, then restart Lightroom Classic and bring its window to the front once. The plug-in has new files, and Reload Plug-in does not load files added after Lightroom started.

## New tools

- **`get_catalog_info`** (core) returns the open catalog's absolute path and name, and the running Lightroom version with its build when Lightroom reports one. It is a read, so it works in read-only mode, and it does not commit a slider change pending in Develop. Check it before writing (#46).
- **`apply_guided_upright`** (develop) straightens one photo with Lightroom's Guided Upright from two to four guide lines, each read from one fresh preview along an edge that should be vertical or horizontal. It opens the photo in Develop, writes the guides and sets Upright to Guided. It confirms the result only when Lightroom stores the Guided mode and the guides as written, computes a correction that is not the identity, and renders an image that differs from the one before; the two small renditions this takes each add an Export history step and the exported mark, which the reply lists in `left_on_photo`. On a straightened crop Lightroom sets the angle back to 0, and it sets `PerspectiveVertical` to 0; `reset` names both. A photo with manual lens distortion, an enabled lens profile whose distortion scale is not stored as 0, a manual transform other than `PerspectiveVertical`, or a crop constrained to the warp is refused before anything is written. When a check fails, the tool tries to write the previous Upright mode, transform, crop and guides back; the call is then `unknown`, and the error says whether that restore was confirmed. It was checked in Lightroom on one uncropped, unrotated PNG; raw, rotated and cropped photos are untested (#70).
- **`rotate_photos`** (develop) turns photos 90° left or right with Lightroom's own rotate command, sent once per photo. It selects each photo alone while it turns, restores the module, view source and selection afterwards, and returns each photo's orientation before and after. A photo that does not read the expected orientation is `unknown`: look at a fresh render before retrying, because a second call turns it again. While Develop's crop tool is open, every photo that would start fails with nothing written. In the turns checked in Lightroom, the stored crop, a linear mask and Guided Upright guides stayed as they were, and the crop turned with the photo; positions read from an earlier preview no longer fit.

## Changes

- **Writes limited to listed catalogs** (#46). `LIGHTROOM_AGENT_ALLOWED_CATALOGS`, a JSON array of absolute catalog paths or globs, makes the plug-in refuse every request of a write tool unless the open catalog is listed and its path can be read. Exports, `get_photo_detail` and `render_photo` count as writes, because they add an Export step to a photo's history. Reads are not checked. Each request is checked when the plug-in starts it, and two listed catalogs are not told apart. An invalid value stops the server at start, and the server's start-up line on stderr says whether the check is on. `docs/reference.md` gives the syntax.
- **Export-dialog settings in `export_photos`** (#71). `settings` takes output sharpening (`outputSharpeningOn`, `outputSharpeningMedia`, `outputSharpeningLevel`), `export_colorSpace`, embedded metadata (`embeddedMetadataOption`, `removeLocationMetadata`, `removeFaceMetadata`) and file naming (`renamingTokensOn`, `tokens`, `tokenCustomString`, `extensionCase`), named as presets store them and layered over the preset or the tool's defaults. Any other key is refused, and an unknown nested argument is named by its full path. `list_export_presets` returns a usable preset's values of these settings in `settings`, and names in `settings_left_out`, with the reason, each stored value `export_photos` would refuse.
- **File names kept apart within one export call.** When an earlier photo of the same `export_photos` call has a photo's file name (letter case ignored), as a master and its virtual copies do, that photo's name gets `_` and its copy name, or `_` and its photo ID. In a call for several photos, a photo for which no free name is left, or whose file name Lightroom does not give, fails without being exported. A naming template can use `{{copy_name}}`. Names are kept apart only within one call, so resend `remaining` or failed photos into a new folder.
- **Exports refuse photos with out-of-date AI settings.** `export_photos`, `render_photo`, `get_photo_detail` and `apply_guided_upright` fail a photo whose AI settings Lightroom reports as out of date, with nothing exported, instead of starting an export that waits on the "AI Updates Recommended" dialog. Update the photo's AI settings in Lightroom, then call again. Other photos of an `export_photos` call are still exported. If the check itself raises an error, the export goes ahead with a warning, which `render_photo` and `get_photo_detail` now pass on. The dialog can still appear, for example when the settings go out of date after the check.
- **White balance only where Lightroom applies it.** `set_develop_settings`, each item of `set_develop_settings_batch`, and a copy by name between two raw or two non-raw photos follow one rule. On a raw photo, `Temperature`, `Tint` or `WhiteBalance` "Custom" is written only when the write has both values or the photo already stores both. On any other or unknown kind of photo, `Temperature` and `Tint` are refused, because the result is not predictable; a label alone is still written. A refused photo gets nothing written, its other settings included. A DNG counts as raw. A full copy does not follow this rule.
- **White balance copied between raw and JPEG through Lightroom** (#20). Between a camera raw and a JPEG, `copy_develop_settings` moves white balance with Lightroom's own Copy Settings and Paste Settings, so Lightroom maps the values; this overwrites Lightroom's Develop clipboard, and a warning says so. When the paste changes nothing, the copy goes on and a warning names the photos, because either their white balance already matched or Lightroom did not apply the paste. Between other raw and non-raw files, a copy that names white balance fails the target with nothing written, and a full copy leaves the target's white balance and lists it in `white_balance_left`. A dry run shows what would happen to each target's white balance and lists in `remaining` the targets its reply cannot fit.
- **Guided Upright in copies and presets** (#70). `copy_develop_settings` refuses a list that names `PerspectiveUpright` when the source is in Guided Upright, in a dry run too, because the mode without its guides computes nothing; a full copy carries the guides. `create_develop_preset` refuses `PerspectiveUpright` from such a source, because a preset cannot hold the guides.
- **The Codex plugin passes your settings on.** The ports, `LIGHTROOM_AGENT_READ_ONLY` and `LIGHTROOM_AGENT_ALLOWED_CATALOGS` exported in the environment Codex starts in now reach its server.
- The descriptions promise a refusal before writing only for values outside the settings schema's ranges. `Temperature` and `Tint` have no fixed range there: read the photo's live range with `describe_develop_keys`.

## Fixes

- **Writing `Temperature` or `Tint` stores the label "Custom".** Lightroom's settings write left `WhiteBalance` at "As Shot" while the photo rendered the written values. The setters now add "Custom" in the same write and read it back, and so does a copy by name between photos of one kind when the list leaves the label out and the source stores the value. The setters refuse `Temperature` or `Tint` beside any other label.
- **The `Temperature` and `Tint` Lightroom fills in are no change.** On an untouched raw, Lightroom stores both on its first develop write while the label stays "As Shot". `set_profile`, `copy_develop_settings` and the AI mask tools no longer answer `unknown` for them while the label is "As Shot" or absent, and `reset_develop_adjustments` no longer takes them as proof that a reset landed.
- **A photo switch during a Develop call no longer edits or answers from the other photo** (#51). Develop's controller writes go to whichever photo is active. Denoise, process version, Auto, reset, Lens Blur, `update_spot`, `delete_spot`, `invert_mask` and its cleanup now refuse a write once another photo is active, and Develop state read while another photo is active neither confirms a write or a rollback nor appears in a result. Such a call is `failed` when nothing was written and `unknown`, naming the writes, when something was; no recovery write starts. `update_spot` no longer reports success when its last read shows another Opacity.
- **`invert_mask` changes only its own copy.** It writes values to its copy, or deletes it after a failure, only while a complete mask list shows that copy and no mask list read during the call has shown another new mask; otherwise it stops, answers `unknown` and says the copy may still be on the photo. When Denoise cannot confirm that it put back the previous amount, or `invert_mask` that it removed its copy, the error includes what Lightroom raised.
- **`set_treatment` and `create_virtual_copies`** no longer send their command when their check just before it finds that the photo is no longer the only one selected.
- **`remove_photos_from_catalog`** answers by the removal, with the removed count, when the photos are gone and only restoring the module, source or selection failed; a warning names what was not restored. Before, it answered `unknown` without the count (#52).
- **`set_crop`** returns the planned frame only when its write is `done`; any other reply holds only what was read back.
- **Develop dry runs** of `copy_develop_settings` and `apply_develop_preset` count each photo once, and a copy's dry run keeps `profiles_left` within its reply limit.
- **The plug-in retries a listener that fails while it binds** (#68). When a listener's socket closed or failed during a rebind, or another process held its port, nothing listened and nothing more was logged. The plug-in now binds that port again about once a second and logs the reason without filling the log. A plug-in server run that is still finishing no longer acts on a new run's listeners.
- **Point Color swatches** are written and read with decimal points whatever the system's number format. Under the C locale the stored text can differ from 0.2.1 in the last digit of a tie, which now rounds away from zero, and in the sign of a rounded zero, which is now dropped (#50).

## For contributors

- `GuardedSettingsWrite.lua` is the one guarded write of a saved-settings part: it commits pending Develop edits, builds the payload on a read inside the gate, writes, reads back and restores. The mask write is built on it.
- Mask admission reads a certification record's process-version lists strictly: a list that is not exactly an array of strings admits nothing. Certification fails a mask step whose read after the call holds no `ProcessVersion`.
- The e2e runner's wrong-token mode keeps its fake token file in a private temporary directory and removes it, also when the server fails to start.
- The plug-in's listeners bind and recover in one place, and Lightroom's public version and build, the catalog's path, the active-photo check, Lightroom's copy and paste, a photo's file kind and the export lock each have one home.

## Known issues

The known issues of 0.2.0 still apply. New in this release:

- A DNG that Lightroom exported from a JPEG holds linear image data, yet the tools count every DNG as raw. On one such DNG a written `Temperature` and `Tint` were stored, but once the photo was opened in Develop it read `IncrementalTemperature` 3 and `IncrementalTint` -1 instead. Check such a DNG on a render.
- Copying white balance from an "As Shot" source onto a JPEG with "Custom", or from a JPEG with "Auto" onto a raw, ends `unknown` although the target then holds what Lightroom's own paste stores. Read the target before writing to it.
- A white-balance label written alone, other than "Custom" or "As Shot", changes only the label: on one raw nothing else changed, and "Auto" on one JPEG changed only the label and `AutoWhiteVersion`, not its render. For Lightroom's automatic white balance use `apply_auto_adjustments`. "As Shot" alone on a JPEG resets its increments to 0/0.
- In an `export_photos` call for several photos, reading the file names for a preset that exports to the desktop into a missing subfolder creates that subfolder. When every photo of the call then fails, the answer says nothing was written although the empty folder stays.
- Whether `rotate_photos` on the top photo of a collapsed stack also turns its hidden photos is unchecked.

## Known issues fixed in 0.9.0

Present through 0.8.1.

- A full `copy_develop_settings` carried the source's lens profile file and Upright matrices onto another camera and lens, and changed its render (#162).
- `apply_guided_upright` with the guides the photo already held answered `unknown` and restored the previous geometry (#181).

# lightroom-agent 0.2.1

A maintenance release. A tool call made while the server is still connecting to the plug-in no longer fails at once when the plug-in's first connection drops: it waits for the reconnect while the connect wait lasts. And the plug-in now takes its tables from the server instead of keeping its own copies. The tools are the same 83 as in 0.2.0.

## Install

- Claude Code: `/plugin marketplace add fadedDexofan/lightroom-agent`, then `/plugin install lightroom-agent@lightroom-agent`; to update, `claude plugin marketplace update lightroom-agent`, then `claude plugin update lightroom-agent@lightroom-agent`.
- Codex CLI: `codex plugin marketplace add fadedDexofan/lightroom-agent`, then `codex plugin add lightroom-agent@lightroom-agent`; to update, `codex plugin marketplace upgrade lightroom-agent`, then start a new session.
- Claude Desktop: open the `.mcpb` attached to this release; to update, open a newer release's `.mcpb`.
- Any MCP client: `npx -y lightroom-agent@0.2.1` over stdio. The default toolset, `core`, leaves out the develop and mask tools; set `LIGHTROOM_AGENT_TOOLSETS=all` to load every tool.
- From a checkout: run `npm --prefix server run build`, quit every client, run `node server/dist/index.js install-plugin`, restart Lightroom, then start the clients.

After updating, restart every client, then restart Lightroom Classic and bring its window to the front once. The plug-in has a new file, and Reload Plug-in does not load files added after Lightroom started.

## Fixes

- **A call made during the connect no longer fails on a dropped first connection** (#63). A call polls up to 3 s for the plug-in's connection. The plug-in's first check then has its own 5 s, and a diagnosis of the ports can add a wait after that. When the connection dropped before the plug-in answered that first check, the call was refused with "Lightroom plugin not connected" at once, with most of the 3 s left. It now polls for the reconnect with whatever remains of the 3 s, and a reconnect in time gets a new check with its own 5 s. This is one race that produces the intermittent failure seen in the CLI tests; the cause of the reported failure itself was never observed.
- **The plug-in takes its tables from the server** (#54). The process versions, the Point Color format and its eight-swatch limit, the default ports and the 1000-photo limit of `export_photo_metadata` on the selection now reach the plug-in only through the generated contract. The values have not changed. The default ports in the Claude Desktop bundle and the MCP registry entry are generated from the same place, so the bundle can no longer override the server's default with a stale one.
- The descriptions of `set_process_version` and `edit_mask_point_colors` were reworded: the first no longer repeats the version list its schema gives, and the second states the swatch limit as a count.

## For contributors

- The server tests run on Vitest 5 with v8 coverage instead of Jest and ts-jest. The test transform no longer type-checks each file; `npm run check` remains the type check of the sources and the tests. TypeScript 7 is the only TypeScript left in the dev dependencies. Coverage is enforced over the same 50 source files; the floors are 95% statements, 89% branches, 90% functions and 95% lines, with `src/index.ts` apart (#26, #66).
- The plug-in's server loop takes its restart, takeover and log-throttling decisions from a new module, `PluginServerPolicy.lua`, and `PluginInfoProvider.lua` exports only what Lightroom and the plug-in's own scripts call (#64).

## Known issues

The known issues of 0.2.0 still apply.

# lightroom-agent 0.2.0

This release adds `set_profile` for a raw photo's base profile, makes `copy_develop_settings` copy the profile the way Lightroom does, and names the photos every tool acts on `photo_ids`. It ships 83 tools.

## Install

- Claude Code: `/plugin marketplace add fadedDexofan/lightroom-agent`, then `/plugin install lightroom-agent@lightroom-agent`; to update, `claude plugin marketplace update lightroom-agent`, then `claude plugin update lightroom-agent@lightroom-agent`.
- Codex CLI: `codex plugin marketplace add fadedDexofan/lightroom-agent`, then `codex plugin add lightroom-agent@lightroom-agent`; to update, `codex plugin marketplace upgrade lightroom-agent`, then start a new session.
- Claude Desktop: open the `.mcpb` attached to this release; to update, open a newer release's `.mcpb`.
- Any MCP client: `npx -y lightroom-agent@0.2.0` over stdio. The default toolset, `core`, leaves out the develop and mask tools; set `LIGHTROOM_AGENT_TOOLSETS=all` to load every tool.
- From a checkout: run `npm --prefix server run build`, quit every client, run `node server/dist/index.js install-plugin`, restart Lightroom, then start the clients.

After updating, restart every client, then Lightroom Classic, and bring the Lightroom window to the front once; Lightroom picks up the new profile presets only when it starts.

## Breaking

- **Photos are passed as `photo_ids`,** an array of photo IDs or absolute paths. A single-photo tool takes exactly one; `get_mask_write_admission` takes an optional one. The old names are refused before anything reaches Lightroom, and the refusal names the new one:

  | old | new |
  |---|---|
  | `photo_id` (32 single-photo tools) | `photo_ids: [id]` |
  | `copy_develop_settings` `source_id`, `target_ids` | `source_photo_id`, `photo_ids` |
  | `match_photo_style` `reference_id`, `target_ids` | `reference_photo_id`, `photo_ids` |
  | `create_range_mask` `copy_sample_from.photo_id` | `copy_sample_from.source_photo_id` |

  Unchanged: `set_develop_settings_batch`'s `photos[].photo_id` and every reply field (`photo_id` per item, `match_photo_style`'s `reference_id`). A single-photo tool given several photos is refused and pointed to its plural tool where one exists: `get_photo_previews`, `set_develop_settings_batch`, and `create_mask_batch` for Subject, Sky and Background (#41).

## New

- **`set_profile`** sets a colour raw photo's profile by name, Adobe Color or Adobe Landscape, in one history step: it applies one of the two presets below, so Lightroom fits the profile to the photo's camera. It refuses a photo that is not raw, a black and white raw (convert it with `set_treatment` first) and one on an Adaptive profile. With `amount` (0–200, 100 as the profile was made) it sets the strength of the creative profile a photo already has, such as Artistic, Modern or Vintage, and refuses a profile without an amount, such as the Adobe Raw ones, and an Adaptive profile. About 2 s after the write it reads the photo back and answers `unknown`, naming the difference, when the stored profile is not the one requested or anything outside the profile changed. Profile keys in `settings` (`CameraProfile`, `Look`, `ProfileAmount`) are still refused; the refusal now points to `set_profile`, or to `"profile"` in `copy_develop_settings` (#18).
- **Two profile presets** (#18). Each install (the one the server makes when it starts, and `install-plugin`) writes two Develop presets that hold only a profile, "lightroom-agent Adobe Color" and "lightroom-agent Adobe Landscape", into Camera Raw's settings folder (`~/Library/Application Support/Adobe/CameraRaw/Settings` on macOS, `%APPDATA%\Adobe\CameraRaw\Settings` on Windows), in the group "lightroom-agent profiles". They live outside the catalog and show in Lightroom's Presets panel and in Camera Raw. Each install restores a preset of its own that was changed or deleted, and leaves alone a file of the same name it did not write; `set_profile` then refuses that profile. `install-plugin` reports each preset it wrote or left alone, and exits non-zero when one is not in place. To uninstall, delete the two files by hand.
- **The profile copies as one unit** (#18). `copy_develop_settings` takes `"profile"` in `settings`, and a full copy includes it. Each target gets it through Lightroom's own Copy Settings and Paste Settings, so Lightroom applies it to that photo as it would itself; this overwrites Lightroom's Develop clipboard, and the reply warns when it did. The profile is left, with the reason in `profiles_left`, between a raw and a non-raw photo, between raw photos of different camera models, from or onto an Adaptive profile, across colour and black and white, for a DNG, when the profile is made for another camera, and when a photo's file type or camera model is unknown. A copy of the profile alone lists a target already on the source's profile in `unchanged`. A dry run counts the profile change and lists the profiles it would leave.
- **Render advice for the photo open in Develop** (#42). The preview tools still refuse that photo, whose Lightroom thumbnail can be stale. Their refusal and `render_photo` now advise one render before editing and one after, not one per step, since each render adds an Export history step.

## Fixes

- A full `copy_develop_settings` no longer writes the source's `Look` and `CameraProfile` as plain settings, which left parts of the target's old profile behind (#18).
- `copy_develop_settings` reads each target back at the end and answers `unknown`, naming the settings, when a setting it did not write changed, apart from companion keys Lightroom derives from a written key, or when Lightroom's Update AI Settings, run to compute copied AI masks, refreshed other settings such as the Enhance filters. A named setting the source does not have is no longer skipped silently: named alone, it refuses the call; beside others, the call is partial and names it.
- Mask certification fails when the server itself refuses a call's arguments or tool name, instead of recording that as the refusal it expected from Lightroom.

## Known issues

- `set_profile` sets only Adobe Color and Adobe Landscape by name; the other Adobe Raw profiles, such as Adobe Neutral, Adobe Portrait and Adobe Vivid, cannot be set yet.
- A DNG's profile is neither set by name nor copied, because the tools do not tell whether a DNG holds raw data.
- An Adaptive preset whose AI mask Lightroom finds nothing for (no teeth on a closed-mouth portrait, say) answers `unknown` for that photo, though the preset was applied and its other masks computed.
- The first reset after Lightroom starts can come back `unknown` with nothing changed, most often right after a read of that photo's settings; read the photo and call again.
- Windows is not tested against Lightroom: the server builds and passes CI there, but nobody has run it with Lightroom on Windows, so the profile presets' Windows folder is unverified too.

## Known issues fixed in 0.9.0

Present through 0.8.1.

- `copy_develop_settings` judged a Look's camera restriction against the bare model with exact case, so it left Looks `set_profile` accepted (#163).

# lightroom-agent 0.1.0

The first release of lightroom-agent: an MCP server and a Lightroom Classic plug-in that let an AI agent cull, develop, mask and export your photos, and check every change on Lightroom's own render. It ships 82 tools and a bundled skill, `lightroom-agent`, that teaches an agent to work with them.

## Install

- Claude Code: `/plugin marketplace add fadedDexofan/lightroom-agent`, then `/plugin install lightroom-agent@lightroom-agent`; to update, `claude plugin marketplace update lightroom-agent`, then `claude plugin update lightroom-agent@lightroom-agent`.
- Codex CLI: `codex plugin marketplace add fadedDexofan/lightroom-agent`, then `codex plugin add lightroom-agent@lightroom-agent`; to update, `codex plugin marketplace upgrade lightroom-agent`, then start a new session.
- Claude Desktop: open the `.mcpb` attached to this release; to update, open a newer release's `.mcpb`.
- Any MCP client: `npx -y lightroom-agent@0.1.0` over stdio. The default toolset, `core`, leaves out the develop and mask tools; set `LIGHTROOM_AGENT_TOOLSETS=all` to load every tool.
- From a checkout: run `npm --prefix server run build`, quit every client, run `node server/dist/index.js install-plugin`, restart Lightroom, then start the clients.

After installing or updating, restart every client, then Lightroom Classic, and bring the Lightroom window to the front once. The server holding the Lightroom connection installs the matching plug-in when it starts, and Lightroom loads plug-ins only when its window is first activated.

## Requirements

- Lightroom Classic 15.0 or later, tested on Lightroom Classic 16.0.1 on macOS. Lightroom (the cloud app) is not supported.
- Node.js 20 or later.
- `LightroomAgent.lrplugin` cannot run next to `LightroomMCP.lrplugin`, because both use the same ports; remove `LightroomMCP.lrplugin` first if it is installed.

## What an agent can do

- **Find and organise photos.** Search by rating, date, camera, lens, ISO, focal length, keyword, folder, flag, colour label, edited state and file type; set ratings, flags, colour labels, keywords, metadata, GPS and location; build regular and smart collections; import, make virtual copies, and remove photos from the catalog (the files stay on disk). The agent can also keep its own score (0–100) and reason for each photo in private plug-in data, which is not written to IPTC, XMP, keywords or exported files.
- **Look at photos.** Previews of any photo, whole or a region, at a chosen size, except the photo open in Develop, whose Lightroom thumbnail can be out of date. `render_photo` renders any photo, that one included, through a temporary export at a chosen long edge. `get_photo_detail` cuts 1:1 crops from a full-resolution render, so sharpness is judged on full-resolution pixels rather than a scaled preview. Both add one Export history step to the photo and mark it as exported.
- **Develop** (#16, #35, #37). 131 Develop settings, named as in the Lightroom SDK (`Exposure2012`, `ShadowTint`), including calibration, perspective offsets, lens and post-crop vignetting, and the tone curve's saturation refinement. Before anything is written, each value is checked against its range and against the rules that link settings to the photo's current ones. Every write is then read back, and any value Lightroom stored differently from the request is reported. `set_develop_settings_batch` gives up to 50 photos their own settings in one call. Crop and straighten in the frame the agent sees, switch between colour and black and white, set the process version (the version of Lightroom's processing engine a photo is edited with), run Auto, Denoise and Lens Blur, copy settings between photos, match one photo's look on others, and keep earlier edits recoverable with snapshots and named virtual copies. A reset reports `reset` only when a read afterwards shows the photo's edits changed; otherwise it reports `unknown`, because an unedited photo reads the same before and after.
- **Presets** (#31). List presets, with a query that matches every word in a preset's folder or name, so `sky` finds Lightroom's built-in Adaptive: Sky group; read and compare them; apply one by the id the list returns or by name; save settings as versioned plug-in presets and export them. When a preset contains AI masks, Lightroom computes them for each photo, and the call waits up to 30 s per photo.
- **Mask.** Subject, Sky, Background, People parts and Landscape masks; linear and radial gradients, brushes, colour, luminance and depth ranges; per-mask sliders, curves and Point Color. Every mask write is read back from the photo's saved settings. If Lightroom finds nothing for an AI mask, the empty mask is removed and the call says so. Creating a mask works only after a test run (certification) has passed on your Mac for the installed Lightroom build and the photo's process version; rerun it after each Lightroom update. Editing or deleting existing masks works without it.
- **Export.** To a folder or through an export preset; the reply lists the files written.

## How it works

- Every call ends with one of four statuses, set by what the plug-in wrote: `done`, `partial`, `failed` or `unknown`. `failed` means nothing changed; `unknown` names what may have changed, so read the photo before calling again.
- Calls that open Develop or read or write develop settings run one at a time, in the order they arrive, across all clients; catalog reads, previews and other catalog writes run alongside them. One export or detail render runs at a time, and a second is refused rather than queued.
- Several clients can share one Lightroom. The server checks that the plug-in comes from its own build and refuses, saying what to update, when it does not.
- The package also works from the command line: `npx -y lightroom-agent@0.1.0 tools` lists the tools, `call <tool> [json]` runs one, and `install-plugin` installs the plug-in.

## Known issues

- The first reset after Lightroom starts can come back `unknown` with nothing changed, most often right after a read of that photo's settings; read the photo and call again.
- An Adaptive preset whose AI mask Lightroom finds nothing for (no teeth on a closed-mouth portrait, say) answers `unknown` for that photo, though the preset was applied and its other masks computed.
- Windows is not tested against Lightroom: the server builds and passes CI there, but nobody has run it with Lightroom on Windows.

## Known issues fixed in 0.9.0

Present through 0.8.1.

- `export_photos` with `on_existing: "overwrite"` into a link or other spelling of a catalog folder was not refused, and Lightroom deleted the cataloged original at that path (#167).
- `copy_develop_settings` copied an `As Shot` or `Auto` white balance as a label over the source's slider values; `set_develop_settings` with that mode could not repair the target (#161).
- Develop writes did not read back keys outside the develop key set, so a key Lightroom dropped went unreported (#162).
- `apply_develop_snapshot` answered done without reading the photo, also when Lightroom applied nothing outside Develop (#162).
- Brush strokes, gradients, colour sample points and `set_crop` used the frame read before the call waited for the catalog, so a crop or orientation changed meanwhile moved the result (#169).
- On a photo turned a quarter with a square crop, a radial gradient resized the axis the call did not name (#169).
- AI mask writers did not name the settings outside the masks that Update AI Settings also changed (#170).
- `get_mask` reported an unparseable mask curve as the plain or linear curve, so `set_mask_curves` answered unchanged without writing, and one unreadable Point Color swatch failed the whole `get_mask` (#171).
- A mask write Lightroom rejected was restored anyway, leaving a "Restore masks" history step (#172).
- A mask's reference point that Lightroom resets was compared as written, so a correct write with masks could fail its check (#179).
- `set_keywords` did not remove a keyword named in another case and still answered done (#168).
- `import_photos` read both files whole to compare a file with an existing one of the same size (#168).
- A wrong token was reported as a different plug-in build; a cancel while the token file was rewritten could stop the server; an unresponsive plug-in was reported as a lost connection (#174).
- A reply lost to a timeout, an exit or a dropped connection left full-size render JPEGs in Lightroom's temp folder (#175).
- `match_photo_style` carried the reference's exposure, sharpening and noise reduction (#177).
- Preview tools asked Lightroom for up to 2048 px and served at most 2000, resampling twice; for the photo active in Develop the refusal advised a switch to Library, which returns the same stale image (#165).
- After a tool opened a photo in Develop, previews of it could show the image from before later edits for minutes (#184).
- A batch's first photo that failed only at the start limit came back as remaining, so a resend could repeat it (#185).
- Copies, setters and presets wrote an Extended curve beside every curve, so a photo could get an identity Extended curve that overrides later plain curve writes (#180).

# lightroom-agent 0.1.0-rc.4

The fifth release candidate of lightroom-agent. Previews now work for the photo you are editing in Develop.

**Install**

- Claude Code: `/plugin marketplace add fadedDexofan/lightroom-agent`, then `/plugin install lightroom-agent@lightroom-agent`; to update, `claude plugin marketplace update lightroom-agent`, then `claude plugin update lightroom-agent@lightroom-agent`.
- Codex CLI: `codex plugin marketplace add fadedDexofan/lightroom-agent`, then `codex plugin add lightroom-agent@lightroom-agent`; to update, `codex plugin marketplace upgrade lightroom-agent`, then start a new session.
- Claude Desktop: open the `.mcpb` attached to this release.
- Any MCP client: `npx -y lightroom-agent@0.1.0-rc.4` over stdio.
- From a checkout: run `npm --prefix server run build`, quit every client, run `node server/dist/index.js install-plugin`, restart Lightroom, then start the clients.

After updating, restart every client, then Lightroom Classic.

**Changes since 0.1.0-rc.3**

- Lightroom renders no preview of the photo open in Develop after an edit, so `get_photo_preview`, `get_photo_previews`, `get_photo_stats` and `find_duplicate_groups` failed for it after about 20 s. They now render that photo from Library: Lightroom shows Library for about a second and returns to Develop with the photo, selection and source restored; an open masking panel and the Develop tool are not restored. In a batch, that photo is rendered last.

**Known issue**

- The first reset after Lightroom starts can come back `unknown` with nothing changed, most often right after a read of that photo's settings; read the photo and call again.

The full description of this release candidate's behaviour is in the 0.1.0-rc.1 notes below.

# lightroom-agent 0.1.0-rc.3

The fourth release candidate of lightroom-agent. Codex now offers every tool, and a server started from an outdated client no longer replaces a newer Lightroom plug-in.

**Install**

- Claude Code: `/plugin marketplace add fadedDexofan/lightroom-agent`, then `/plugin install lightroom-agent@lightroom-agent`; to update, `claude plugin marketplace update lightroom-agent`, then `claude plugin update lightroom-agent@lightroom-agent`.
- Codex: `codex plugin marketplace add fadedDexofan/lightroom-agent`, then `codex plugin add lightroom-agent@lightroom-agent`; to update, `codex plugin marketplace upgrade lightroom-agent`, then start a new session.
- Claude Desktop: open the `.mcpb` attached to this release.
- Any MCP client: `npx -y lightroom-agent@0.1.0-rc.3` over stdio.
- From a checkout: run `npm --prefix server run build`, quit every client, run `node server/dist/index.js install-plugin`, restart Lightroom, then start the clients.

After updating, restart every client, then Lightroom Classic: the server that holds the Lightroom connection installs the new plug-in when it starts.

**Changes since 0.1.0-rc.2**

- Codex installs the plugin from a separate package in `codex/`. Codex hides the tools of an Agent Plugins server beyond 64 KB of tool descriptions and offered 17 of 80; the separate package is outside that limit. In `codex exec` the tools arrive a few seconds after the session starts.
- A server installs the Lightroom plug-in on its own only where none is installed, over an older version, or to repair its own build. Over a newer version, or over another build of the same version, it leaves the plug-in alone, does not connect, and every call says what to update. `install-plugin` still replaces any copy and says when that is a downgrade.

**Known issue**

- The first reset after Lightroom starts can come back `unknown` with nothing changed, most often right after a read of that photo's settings; read the photo and call again.

The full description of this release candidate's behaviour is in the 0.1.0-rc.1 notes below.

# lightroom-agent 0.1.0-rc.2

The third release candidate of lightroom-agent, for testing the installs before 0.1.0. It fixes resets that answered done while nothing was reset.

**Install**

- Claude Code: `/plugin marketplace add fadedDexofan/lightroom-agent`, then `/plugin install lightroom-agent@lightroom-agent`; to update, `claude plugin marketplace update lightroom-agent`, then `claude plugin update lightroom-agent@lightroom-agent`.
- Codex: `codex plugin marketplace add fadedDexofan/lightroom-agent`, then `codex plugin add lightroom-agent@lightroom-agent`.
- Claude Desktop: open the `.mcpb` attached to this release.
- Any MCP client: `npx -y lightroom-agent@0.1.0-rc.2` over stdio.

After updating, restart every client, then Lightroom Classic: the server that holds the Lightroom connection installs the new plug-in when it starts.

**Changes since 0.1.0-rc.1**

- `reset_develop_adjustments` answers `reset` only when a read of the photo 4 s after the reset shows its edits changed; otherwise the photo is `unknown`, to be read before grading on top.
- Every call that reads a photo's develop settings waits for the Develop calls before it, across all clients, instead of reading while another call works in Develop; such a read could void a running reset. Catalog work, previews and metadata writes still run alongside.

**Known issues**

- In `codex exec`, Codex does not yet offer the plugin's tools to the model, although the server starts.
- The first reset after Lightroom starts can come back `unknown` with nothing changed, most often right after a read of that photo's settings; read the photo and call again.

The full description of this release candidate's behaviour is in the 0.1.0-rc.1 notes below.

# lightroom-agent 0.1.0-rc.1

The second release candidate of lightroom-agent, for testing the installs before 0.1.0.

**Install**

- Claude Code: `/plugin marketplace add fadedDexofan/lightroom-agent`, then `/plugin install lightroom-agent@lightroom-agent`.
- Codex: `codex plugin marketplace add fadedDexofan/lightroom-agent`, then `codex plugin add lightroom-agent@lightroom-agent`.
- Claude Desktop: open the `.mcpb` attached to this release.
- Any MCP client: `npx -y lightroom-agent@0.1.0-rc.1` over stdio.
- From a checkout: after pulling, run `npm --prefix server run build`, restart every client, then restart Lightroom.

The server that holds the Lightroom connection installs the plug-in when it starts, or `install-plugin` does with every client quit: then restart Lightroom Classic and bring its window to the front; the plug-in starts its server. Needs Lightroom Classic 15.0 or later (checked on 15.6 and 16.0) on macOS.

**Known issue**

In `codex exec`, Codex does not yet offer the plugin's tools to the model, although the server starts; under investigation.

**What it does** (the design decisions behind it are in [docs/adr](https://github.com/fadedDexofan/lightroom-agent/tree/main/docs/adr))

- Every tool answers in one result envelope: `done`, `partial`, `failed` or `unknown`, decided by a per-call ledger of what the plug-in wrote, so `failed` always means nothing changed.
- Masks are listed, adjusted and deleted by id in the photo's saved settings, without opening Develop or depending on the selected mask; `invert_mask` still works in Develop. Constructing writes name the masks they add, so the ids they return work in the next call. While a mask on the photo has no id yet, value edits, `delete_masks` and constructing writes on that photo refuse and ask to call again (#10).
- Subject, Sky, Background, People and Landscape masks and `combine_mask` components are written for Lightroom to compute and judged on the photo afterwards; a mask Lightroom finds nothing for is removed.
- Writes that construct masks are admitted by a per-machine certification of the running Lightroom build and the photo's process version; the live kit's throwaway catalog needs none.
- Develop writes are read back after Lightroom normalises them; a value stored differently is reported in `adjusted`. Slider changes pending in Develop are committed before a call reads or writes anything. `apply_auto_adjustments` returns once the saved values settle; `reset_develop_adjustments` returns without a read-back (#13).
- The server checks that the Lightroom plug-in comes from its own build, and two clients sharing one Lightroom check each other's build. A server whose build does not match its plug-in folder refuses until it is rebuilt or reinstalled. The plug-in is installed by the server that holds the Lightroom connection or by `install-plugin` while no client runs, replacing an installed copy whose files differ.
- One repository installs as a plugin in Claude Code and Codex, and per their documentation in Cursor, Copilot CLI, Kiro and Goose; the npm package carries the plug-in and the bundled skill `lightroom-agent`, which teaches an agent to cull, develop, mask and export with these tools.
- A command line runs any tool: `tools`, `call <tool> [json]` and `install-plugin`.
- The Lightroom plug-in is `LightroomAgent.lrplugin`, with environment variables `LIGHTROOM_AGENT_*` and configuration in `~/.config/lightroom-agent/`. It uses the same ports as `LightroomMCP.lrplugin`, so remove that plug-in first if it is installed.
- Lightroom Classic 15.0 is the minimum.
