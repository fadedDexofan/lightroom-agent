# Reference

What the tools do, configuration, toolsets, the command line and mask certification. Each tool describes its own arguments, limits and outcomes in its schema; `LIGHTROOM_AGENT_TOOLSETS=all node server/dist/index.js tools` prints every schema without connecting to Lightroom (with `LIGHTROOM_AGENT_READ_ONLY` unset or false; read-only mode prints only the read tools).

## What the tools do

- **Catalog.** `get_catalog_info` names the catalog Lightroom has open by its absolute path and name, with Lightroom's version and, when Lightroom reports one, its build.
- **Cull.** Search by rating, date, camera, lens, keyword or folder, find the photos of a list of file names, rank each burst of bird photos by how blurred the eye is in the original raw (`assess_focus`, which needs the [focus component](installation.md#the-focus-component); virtual copies are reported with the master's result, assessed in the master's orientation), compare frames on previews, measure each RGB channel's clipping, the colour cast and named rectangles such as subject and background on Lightroom's sRGB preview at 512 px (`get_photo_stats`; a render's measures, not raw data), take the same measures of a JPEG or PNG reference outside the catalog, with its top and bottom thirds (`measure_image`, which works with Lightroom closed: turned upright by its EXIF orientation; an sRGB, Display P3 or Adobe RGB (1998) profile, the last two converted to sRGB, a camera JPEG whose EXIF names Adobe RGB converted too, or none, read as sRGB; any other profile, a CMYK JPEG, an interlaced or damaged PNG, TIFF, an image over 110 megapixels and a file over 848 MiB are refused; besides those measures, taken at 512 px, it counts on the file's own pixels, for the frame and each named rectangle, the shares near clipping, fully clipped, crushed and clipped out of gamut and the L* percentiles, `full_resolution`, which catch clipping too narrow to survive the 512 px average), and judge sharpness on 1:1 crops of a full-resolution render rather than on a scaled preview. `get_subject_box` reads the rectangle Lightroom's Subject mask covers on a photo, in the displayed frame, ready to pass, with a name added, as a `get_photo_stats` or `measure_image` region (on an export made after it), or as a bare `get_photo_detail` region within its size limit; it holds a Develop turn for its whole call; it reads the mask's size from the `.acr` sidecar of a temporary Original export, so it counts as an export. The box is the soft mask's backing, not the subject's outline, and much of it can be background. The photo open in Develop gets no preview; `render_photo` renders it, or any photo, by a short export.
- **Image codec.** The server decodes every JPEG it measures, scales or crops at full scale with one image codec (`measure-image/`, WebAssembly), whose pixels match libjpeg-turbo's decode within the tolerances `measure_image` is held to, and re-encodes previews, region crops and detail crops at full chroma (4:4:4) and JPEG quality 95, lowered only as far as the 3.5 MiB image limit needs.
- **Develop.** Set develop sliders by their Lightroom SDK names; a value outside the settings schema's range is refused before the write, and values are read back after Lightroom normalises them. Temperature and Tint have no fixed range there; `describe_develop_keys` reports the photo's live range. Dose a lens profile's corrections with `LensProfileDistortionScale` and `LensProfileVignettingScale`, 0..200 per photo (100 is the profile's full correction); a photo whose lens profile is not enabled with a name or file Lightroom resolved keeps the scale, which has no effect until a lens profile resolves, and its result carries a warning. Turn HDR editing on or off per photo and set its HDR limit and the SDR rendition sliders, which act only on an HDR-edited photo; turning HDR off can remove the extended tone curves, and the write names those Lightroom removed. Crop and straighten in the frame the agent sees, rotate photos by 90° (`rotate_photos` closes an open crop tool first, which can save a pending crop on the photo active in Develop, reported in `crop_tool_closed`; every other call that would open a photo or the masking or Remove tool in Develop is refused, with nothing written, while Develop shows the crop tool), straighten perspective with Guided Upright along two to four lines read from a preview, add a Remove or Heal spot after the photo's existing spots (a Heal is refused beside a Heal or Clone with an automatic source) at a position read off a preview, list spots with their `spot_id` and change a Heal's opacity or delete a spot by it (in the saved settings, or through Develop's Remove tool on a photo with object-aware Remove areas, where a click on another spot just before the write can still redirect it), convert a new Remove to Generative Remove (Adobe's generative fill, which needs an Adobe sign-in, a network connection and generative credits), remove the people Lightroom's Distracting People detection finds (Adobe's generative fill, which needs an Adobe sign-in and a network connection), turn Reflection Removal on or off and set its amount and quality, shift one colour family across the whole photo with global Point Color swatches (`edit_point_colors`), turn Raw Details or Super Resolution on or off (`enhance_photo`; Super Resolution doubles the developed size), list the profiles Lightroom offers a photo and set any of them the tools can set, on several photos in one call (`list_profiles`, `set_profile`), apply presets and save them, a photo's masks included (Lightroom computes the AI masks again for each target), match one photo's look on others, copy settings between photos, and keep the previous edit recoverable with snapshots and named virtual copies. Each tool's description gives its own white-balance, profile and copy rules; `LIGHTROOM_AGENT_TOOLSETS=develop node server/dist/index.js tools copy_develop_settings` prints one.
- **Mask.** Subject, Sky, Background, People and Landscape masks; linear and radial gradients, brushes, colour, luminance and depth ranges (depth photos only); per-mask sliders, curves and Point Color; inverting a whole mask in place or as a copy. When Lightroom reports finding nothing for a new AI mask, the call removes that mask and fails, naming it; `create_mask_batch` fails only that photo and goes on. When the removal cannot be confirmed, or the same Update AI Settings also changed another setting (stale Lens Blur depth, Enhance filters, Remove areas or an adaptive profile, which stay), the call is `unknown` instead: inspect the masks and the settings the reply names before retrying. Lightroom does not always report an empty result, so check each AI mask on a preview. Building a mask needs a [certification](#mask-construction-and-certification) on this machine that covers your Lightroom build and the photo's process version, rerun after each Lightroom update; slider, curve and Point Color edits work without it.
- **Organise.** Ratings, flags, colour labels, keywords, collections, metadata and GPS, plus a private score and reason per photo, kept out of IPTC and XMP; a flag or rating takes its reason in the same call.
- **Show.** Open a Lightroom module or Library's People view on the person's screen (`show_module`; the module is read back, the People view only requested, and it can clear the selection), and play a slideshow of two or more chosen photos (`start_slideshow`), then stop it and bring back the module, source and selection from before (`stop_slideshow`). Lightroom reports no playing state, so call `stop_slideshow` before any other call.
- **Export.** To a folder or through an export preset, with output sharpening, colour space, metadata and file naming set for the call; the reply lists the files written. HDR output writes JPEG, AVIF or JPEG XL, with an SDR base and a gain map or, for AVIF and JPEG XL, as native PQ, in the combinations Lightroom was seen to export; a photo without an HDR edit is refused from an HDR export before its export starts.

## Configuration

The server reads these environment variables when it starts:

| Variable | Default | Values |
| --- | --- | --- |
| `LIGHTROOM_AGENT_TOOLSETS` | `core` | `core` plus `develop`, `masks`, or `all`, comma-separated |
| `LIGHTROOM_AGENT_READ_ONLY` | `false` | `true`/`1` hides and refuses every tool that writes |
| `LIGHTROOM_AGENT_SERVE_SKILL` | `true` | `false`/`0` stops serving the bundled skill to clients that load skills from MCP servers |
| `LIGHTROOM_AGENT_REQUEST_PORT` | `58763` | Must match the plug-in's request port |
| `LIGHTROOM_AGENT_RESPONSE_PORT` | `58764` | Must match the plug-in's response port |
| `LIGHTROOM_AGENT_TOKEN_PATH` | `~/.config/lightroom-agent/token` | Where the server reads the token |

The Codex plugin takes both ports and `LIGHTROOM_AGENT_READ_ONLY` from the environment Codex starts in. It always sets `LIGHTROOM_AGENT_TOOLSETS` to `all` and `LIGHTROOM_AGENT_SERVE_SKILL` to `false`, as the Claude Code plugin does, since both plugins carry the skill themselves, and it does not pass on `LIGHTROOM_AGENT_TOKEN_PATH`.

The server and the CLI read no other `LIGHTROOM_AGENT_` variable: when one is set, the operational commands (the MCP server, `tools`, `call`, `install-plugin` and `install-focus`) name it on stderr at start, beside the names above, and run on without reading its value. Names are compared as the system compares them: exactly on macOS, in any case on Windows.

To change the ports, set both variables and enter the same values in the plug-in's Plug-in Manager panel. Installation is serialised only among servers on one port pair, while every pair installs into the same folder: run `install-plugin` with the same port variables, and quit clients on other ports before installing. The plug-in always writes the token to `~/.config/lightroom-agent/token`.

## Toolsets

| Toolset | Contents |
| --- | --- |
| `core` | The open catalog's path and name, catalog search, metadata (with GPS, location and private AI scores), keywords, collections, ratings, flags and labels, previews, renders and detail crops, the Subject box, focus triage, import, export, undo and removal from the catalog, modules, the People view and slideshows. Always on. |
| `develop` | Develop settings, global Point Color, crop, rotation, Guided Upright, presets, style match, snapshots, virtual copies, treatment, profile, process version, Lens Blur, Denoise, Raw Details and Super Resolution, Auto, reset, Update AI Settings, creating Remove and Heal spots, deleting spots and editing a Heal spot's opacity, removing distracting people, Reflection Removal, and `get_mask_write_admission`, which reports admission for spot creation and guarded mask writes (conditions in [Mask construction and certification](#mask-construction-and-certification)). |
| `masks` | Every mask tool: listing, geometry, AI masks, sliders, curves, Point Color, deletion. |
| `all` | All of the above. |

## Read-only mode

`LIGHTROOM_AGENT_READ_ONLY=true` hides every tool that writes and refuses calls to them before they reach Lightroom. A read still commits a slider change pending in Develop, as every call does except `get_photo_preview`, `get_photo_previews`, `get_photo_preview_files`, `get_photo_stats`, `find_duplicate_groups`, `assess_focus` and `get_catalog_info`; `measure_image` does not reach Lightroom.

- Exports count as writes.
- Tools that write files count as writes, `get_photo_preview_files`, `get_develop_settings_file` and `resolve_file_names` included, though they leave the catalog unchanged.
- `get_photo_detail`, `render_photo` and `get_subject_box` count as writes: their renders are exports, which leave an Export step in the photo's history and mark the photo exported.
- `show_module`, `start_slideshow` and `stop_slideshow` stay available: they change Lightroom's module, source and selection, not the catalog.
- Previews come from Lightroom's preview cache and stay available.

## Command line

The server runs tools from a shell:

```sh
node server/dist/index.js tools [name]          # print tool schemas
node server/dist/index.js call <tool> [json]    # call one tool, arguments as a JSON object
node server/dist/index.js install-plugin        # copy the plug-in into Lightroom
node server/dist/index.js install-focus         # download the focus worker and its models
node server/dist/index.js --version
node server/dist/index.js --help
```

`tools` and `call` use the same toolsets and read-only setting as the MCP server, so `call set_develop_settings` needs `LIGHTROOM_AGENT_TOOLSETS=develop` (or `all`).

`call` prints the MCP response on stdout, for example `{"content":[{"type":"text","text":"{\"outcome\":\"done\",…}"}]}`. The first text block is the result envelope as JSON, with `outcome` and, depending on it, `data`, `error`, `failed`, `unknown`, `not_found`, `remaining` and `warnings`; image results follow as image blocks. `isError` is `true` for every outcome except `done`.

| Exit code | Meaning |
| --- | --- |
| 0 | `done` |
| 1 | Any other outcome, including arguments the tool's schema rejects or an invalid environment value |
| 2 | A malformed command line |

When the reply to a sent write is lost, the outcome is `unknown` and carries only the transport error, since the server cannot name writes it never heard about. A lost read, or a call that was never sent, is `failed`.

Each request carries the time its server timer expires, and the plug-in stops the call at that time or at the end of its own budget, whichever comes first. A call that was cancelled or whose time is spent starts no handler and no further write: the plug-in checks before the call starts, again just before the handler, after the commit of a pending Develop edit, and at every write it makes through its one catalog writer, which covers catalog write gates (checked again once a gate is granted after a wait), Develop controller writes, selection commands such as virtual copies and rotation, pastes, undo, Remove from Catalog, export sessions and the files it creates. A write already running completes. The rollback of the call's own write still runs after a stop, because it puts the photo back as it was before the call: a guarded mask or spot write's restore, the Guided Upright restore (a deadline reached before its mode write leaves the new guides stored and the mode unchanged; a cancellation restores the previous geometry only while the restore reserve remains, otherwise the guides stay; once the mode write landed, Guided may remain active; after `unknown`, read the photo before retrying), a spot update's rollback after its write was sent, the removal of an inverted copy and Denoise's amount revert. A stopped call is `failed` when nothing was written yet and `unknown`, naming what was, otherwise. When the server's timer has already fired, the client already holds its own answer, `failed` for a read and `unknown` for a sent write, and the plug-in's answer arrives as a late reply; no write starts after that time.

```sh
LIGHTROOM_AGENT_READ_ONLY=true node server/dist/index.js call search_photos '{"limit":5}'
```

## Mask construction and certification

The tools that construct masks (gradients, brushes, range masks, AI masks, combined masks, inverted copies, full copies of develop settings when the source has masks to copy or the target has masks to remove, and applying a plug-in preset saved with masks) write an undocumented Lightroom format. Outside the live kit's throwaway catalog they run only when this machine holds a certification for the running Lightroom build and the photo's process version. Value edits (sliders, curves, Point Color), inverting a mask in place and deletions need none. Creating a Remove or Heal spot (`create_spot`) needs the same record, and in it the photo's process version under `spots`: the run writes that only when its two spot steps passed on one process version, so a record from an older run, or one whose spot step failed, admits masks and no spot writes. `get_mask_write_admission` reports both decisions for a photo, and under `spots` also the photo's `file_format` and, for each of `heal`, `remove` and `generative_remove`, whether `create_spot` serves that format, with the reason when it does not; for a DNG, `dng_admission` says how DNG is admitted, `"whole_format"`: every DNG is served, whatever its kind. `create_spot` serves a Heal on camera raw, DNG and JPEG photos and a Remove, generative or not, on camera raw and DNG photos. All three were tried on a Nikon LS-5000 colour film scan and on a Canon EOS R7 raw Lightroom exported as DNG (Lightroom Classic 16.0.1). Only the metadata was read on Plustek SilverFast black-and-white scans, a Nikon D80 mosaic DNG, a lossy Adobe DNG Converter file and a DNG Lightroom exported from a JPEG, which are served untried; HDR and panorama merge DNGs are untried. A spot on an untried kind is judged as on any photo: after a failed or unknown result, follow the reply's restore status and read the photo before retrying; a generative conversion still unconfirmed at its timeout is not restored.

To certify, set up the live kit as its [README](../tests/e2e/live/README.md) describes and run `node tests/e2e/live/certify-mask-writes.mjs` with the throwaway catalog open. The kit needs macOS. The record names the Lightroom build and the process versions the run exercised, not a plug-in revision, so rerun it after updating lightroom-agent. After a Lightroom update, mask construction is refused until the run passes again. [ADR 0002](adr/0002-mask-write-admission-by-certification.md) records why.
