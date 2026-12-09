# Reference

What the tools do, configuration, toolsets, the command line and mask certification. Each tool describes its own arguments, limits and outcomes in its schema; `LIGHTROOM_AGENT_TOOLSETS=all node server/dist/index.js tools` prints every schema without connecting to Lightroom (with `LIGHTROOM_AGENT_READ_ONLY` unset or false; read-only mode prints only the read tools).

## What the tools do

- **Catalog.** `get_catalog_info` names the catalog Lightroom has open by its absolute path and name, with Lightroom's version and, when Lightroom reports one, its build.
- **Cull.** Search by rating, date, camera, lens, keyword or folder, find the photos of a list of file names, rank each burst of bird photos by how blurred the eye is in the original raw (`assess_focus`, which needs the [focus component](installation.md#the-focus-component); virtual copies are reported with the master's result, assessed in the master's orientation), compare frames on previews, measure each RGB channel's clipping, the colour cast and named rectangles such as subject and background on Lightroom's sRGB preview at 512 px (`get_photo_stats`; a render's measures, not raw data), take the same measures of a JPEG or PNG reference outside the catalog, with its top and bottom thirds (`measure_image`, which works with Lightroom closed: turned upright by its EXIF orientation; an sRGB, Display P3 or Adobe RGB (1998) profile, the last two converted to sRGB, a camera JPEG whose EXIF names Adobe RGB converted too, or none, read as sRGB; any other profile, an interlaced or damaged PNG, TIFF, an image over 110 megapixels (a full-chroma JPEG from about 97), and a file over 848 MiB are refused), and judge sharpness on 1:1 crops of a full-resolution render rather than on a scaled preview. The photo open in Develop gets no preview; `render_photo` renders it, or any photo, by a short export.
- **Develop.** Set develop sliders by their Lightroom SDK names; a value outside the settings schema's range is refused before the write, and values are read back after Lightroom normalises them. Temperature and Tint have no fixed range there; `describe_develop_keys` reports the photo's live range. Dose a lens profile's corrections with `LensProfileDistortionScale` and `LensProfileVignettingScale`, 0..200 per photo (100 is the profile's full correction); a photo whose lens profile is not enabled with a name or file Lightroom resolved keeps the scale, which has no effect until a lens profile resolves, and its result carries a warning. Turn HDR editing on or off per photo and set its HDR limit and the SDR rendition sliders, which act only on an HDR-edited photo; turning HDR off can remove the extended tone curves, and the write names those Lightroom removed. Crop and straighten in the frame the agent sees, rotate photos by 90° (`rotate_photos` closes an open crop tool first, which can save a pending crop on the photo active in Develop, reported in `crop_tool_closed`; every other call that would open a photo or the masking or Remove tool in Develop is refused, with nothing written, while Develop shows the crop tool), straighten perspective with Guided Upright along two to four lines read from a preview, add a Remove or Heal spot after the photo's existing spots (a Heal is refused beside a Heal or Clone with an automatic source) at a position read off a preview, list spots with their `spot_id` and change a Heal's opacity or delete a spot by it (in the saved settings, or through Develop's Remove tool on a photo with object-aware Remove areas, where a click on another spot just before the write can still redirect it), convert a new Remove to Generative Remove (Adobe's generative fill, which needs an Adobe sign-in, a network connection and generative credits), remove the people Lightroom's Distracting People detection finds (Adobe's generative fill, which needs an Adobe sign-in and a network connection), turn Reflection Removal on or off and set its amount and quality, shift one colour family across the whole photo with global Point Color swatches (`edit_point_colors`), turn Raw Details or Super Resolution on or off (`enhance_photo`; Super Resolution doubles the developed size), list the profiles Lightroom offers a photo and set any of them the tools can set, on several photos in one call (`list_profiles`, `set_profile`), apply presets and save them, a photo's masks included (Lightroom computes the AI masks again for each target), match one photo's look on others, copy settings between photos, and keep the previous edit recoverable with snapshots and named virtual copies. Setting Temperature or Tint also writes the white-balance label "Custom", and so does copying either by name between two raw or two non-raw photos when the list leaves the label out and the source stores the value; setting either beside another label is refused. On a raw (a DNG counts as one), either value or the label "Custom" is written only when the write has both values or the photo already stores both; one DNG Lightroom exported from a JPEG kept a written pair only until it was opened in Develop, then read as increments; on any other or unknown kind of photo both values are refused, because the result is not predictable. A copy by name between two raw or two non-raw photos follows the same limits. Between a camera raw and a JPEG, Lightroom's own copy and paste moves the white balance and maps its values, which overwrites Lightroom's Develop clipboard; a paste that changes nothing gives a warning and the rest is still copied, and other raw and non-raw pairs keep the target's white balance or refuse the copy. Copying Upright by name from a photo in Guided Upright is refused; a full copy carries its guides.
- **Mask.** Subject, Sky, Background, People and Landscape masks; linear and radial gradients, brushes, colour, luminance and depth ranges (depth photos only); per-mask sliders, curves and Point Color; inverting a whole mask in place or as a copy. If Lightroom finds no sky or subject, the call removes the empty mask and says so. Building a mask needs a [certification](#mask-construction-and-certification) on this machine that covers your Lightroom build and the photo's process version, rerun after each Lightroom update; slider, curve and Point Color edits work without it.
- **Organise.** Ratings, flags, colour labels, keywords, collections, metadata and GPS, plus a private score and reason per photo, kept out of IPTC and XMP; a flag or rating takes its reason in the same call.
- **Show.** Open a Lightroom module or Library's People view on the person's screen (`show_module`; the module is read back, the People view only requested, and it clears the selection), and play a slideshow of two or more chosen photos (`start_slideshow`), then stop it and bring back the module, source and selection from before (`stop_slideshow`). Lightroom reports no playing state, so call `stop_slideshow` before any other call.
- **Export.** To a folder or through an export preset, with output sharpening, colour space, metadata and file naming set for the call; the reply lists the files written. HDR output writes JPEG, AVIF or JPEG XL, with an SDR base and a gain map or, for AVIF and JPEG XL, as native PQ, in the combinations Lightroom was seen to export; a photo without an HDR edit is refused from an HDR export before its export starts.

## Configuration

The server reads these environment variables when it starts:

| Variable | Default | Values |
| --- | --- | --- |
| `LIGHTROOM_AGENT_TOOLSETS` | `core` | `core` plus `develop`, `masks`, or `all`, comma-separated |
| `LIGHTROOM_AGENT_READ_ONLY` | `false` | `true`/`1` hides and refuses every tool that writes |
| `LIGHTROOM_AGENT_ALLOWED_CATALOGS` | empty (off) | JSON array of absolute catalog paths or globs; a write is refused unless the open catalog is [listed](#allowed-catalogs) |
| `LIGHTROOM_AGENT_REQUEST_PORT` | `58763` | Must match the plug-in's request port |
| `LIGHTROOM_AGENT_RESPONSE_PORT` | `58764` | Must match the plug-in's response port |
| `LIGHTROOM_AGENT_TOKEN_PATH` | `~/.config/lightroom-agent/token` | Where the server reads the token |

The Codex plugin takes both ports, `LIGHTROOM_AGENT_READ_ONLY` and `LIGHTROOM_AGENT_ALLOWED_CATALOGS` from the environment Codex starts in. It always sets `LIGHTROOM_AGENT_TOOLSETS` to `all`, and it does not pass on `LIGHTROOM_AGENT_TOKEN_PATH`.

To change the ports, set both variables and enter the same values in the plug-in's Plug-in Manager panel. Installation is serialised only among servers on one port pair, while every pair installs into the same folder: run `install-plugin` with the same port variables, and quit clients on other ports before installing. The plug-in always writes the token to `~/.config/lightroom-agent/token`.

## Toolsets

| Toolset | Contents |
| --- | --- |
| `core` | The open catalog's path and name, catalog search, metadata (with GPS, location and private AI scores), keywords, collections, ratings, flags and labels, previews, renders and detail crops, focus triage, import, export, undo and removal from the catalog, modules, the People view and slideshows. Always on. |
| `develop` | Develop settings, global Point Color, crop, rotation, Guided Upright, presets, style match, snapshots, virtual copies, treatment, profile, process version, Lens Blur, Denoise, Raw Details and Super Resolution, Auto, reset, Update AI Settings, creating Remove and Heal spots, deleting spots and editing a Heal spot's opacity, removing distracting people, Reflection Removal. |
| `masks` | Every mask tool: listing, geometry, AI masks, sliders, curves, Point Color, deletion. |
| `all` | All of the above. |

## Read-only mode

`LIGHTROOM_AGENT_READ_ONLY=true` hides every tool that writes and refuses calls to them before they reach Lightroom. A read still commits a slider change pending in Develop, as every call does except `get_photo_preview`, `get_photo_previews`, `get_photo_preview_files`, `get_photo_stats`, `find_duplicate_groups`, `assess_focus` and `get_catalog_info`; `measure_image` does not reach Lightroom.

- Exports count as writes.
- Tools that write files count as writes, `get_photo_preview_files`, `get_develop_settings_file` and `resolve_file_names` included, though they leave the catalog unchanged.
- `get_photo_detail` and `render_photo` count as writes: their renders are exports, which leave an Export step in the photo's history and mark the photo exported.
- `show_module`, `start_slideshow` and `stop_slideshow` stay available: they change Lightroom's module, source and selection, not the catalog.
- Previews come from Lightroom's preview cache and stay available.

## Allowed catalogs

With `LIGHTROOM_AGENT_ALLOWED_CATALOGS` set, the plug-in refuses every request of a write tool, its own reads included, when the open catalog is not in the list and when its path cannot be read. The refused request does nothing and commits no slider change pending in Develop. For example:

```sh
LIGHTROOM_AGENT_ALLOWED_CATALOGS='["~/Pictures/Lightroom/Main.lrcat", "/Volumes/Photos/Catalogs/**/*.lrcat"]'
```

The value is a JSON array of one or more absolute catalog paths or globs; unset or empty turns the check off, and any other value stops the server when it starts. `install-plugin` does not read it. When an MCP server starts, its log on stderr says whether the check is on. Each client's own setting applies to its calls, also when several clients share one connection to Lightroom.

- **Paths.** `/…` on macOS; a drive or UNC path on Windows, where `\` and `/` both separate names (in JSON, write `\\` for `\`). `~/` expands to the home folder. An entry with a name that no catalog path can have is invalid: an empty, `.` or `..` name (a trailing separator included), or one with a NUL, a lone surrogate or, on macOS, a backslash.
- **Globs.** `*` matches any run of characters within one name, `?` one character within one name, and `**` as a whole name any number of names, none included. Write a literal `*`, `?` or `[` as `[*]`, `[?]` or `[[]`; any other `[` is invalid.
- **Matching.** An entry must match the whole path Lightroom reports for the catalog file. The composed and decomposed forms of Latin, Greek, Cyrillic, kana and Hangul letters are equal; not all of Unicode is covered. `?` counts the characters left after that, so a letter with several marks can need more than one `?`. Upper and lower case are equal only on Windows.
- **Links.** An entry without wildcards that exists when the server starts also counts under its real path, in the spelling on disk; if that path cannot be read, the server says so on stderr and keeps the entry as written. A glob is not resolved. A symbolic link retargeted later is followed under the entry as written: the catalog it then points to is allowed if Lightroom reports it under that path.

Limits:

- The plug-in checks each request when it starts it, not while its handler runs, and it does not tell two listed catalogs apart: a call whose requests run on two of them is not refused.
- Reads are not checked, `show_module` and the slideshow tools included: they change Lightroom's screen and selection, not the catalog. On an unlisted catalog they still commit a slider change pending in Develop, except the calls named under [Read-only mode](#read-only-mode) that do not commit.
- Exports, `get_photo_detail` and `render_photo` are checked as writes, because they add an Export step to the photo's history.
- The setting does not replace read-only mode: every write tool stays available on the listed catalogs.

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

`call` uses the same toolsets, read-only setting and allowed catalogs as the MCP server, so `call set_develop_settings` needs `LIGHTROOM_AGENT_TOOLSETS=develop` (or `all`).

It prints the MCP response on stdout, for example `{"content":[{"type":"text","text":"{\"outcome\":\"done\",…}"}]}`. The first text block is the result envelope as JSON, with `outcome` and, depending on it, `data`, `error`, `failed`, `unknown`, `not_found`, `remaining` and `warnings`; image results follow as image blocks. `isError` is `true` for every outcome except `done`.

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
