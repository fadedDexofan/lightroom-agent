---
name: lightroom-agent
description: Operate Lightroom Classic through the lightroom-agent tools and make photographic decisions with them - find and cull photos, judge sharpness, develop RAWs, mask, crop, build looks and presets, export, and verify every change on Lightroom's own render. Use whenever you are about to read or change a Lightroom catalog through these tools, or when someone asks to select, critique, edit, compare, prepare or export their photographs in Lightroom, even if they do not name the tools.
---

# Lightroom agent

Write tools change edits, ratings, metadata and collections, remove photos from the catalog and export files, and Lightroom's history is shared with them.

The tool descriptions and the server instructions are the authority on what each tool does. This skill tells you how to combine them well and how to judge photographs; when the two seem to disagree, follow the tool description and say so.

## Ground rules

- **Keep a way back before any Develop change**: a snapshot (`create_develop_snapshot`) or a named virtual copy (`create_virtual_copies` with `copy_name`), checked to exist. Snapshots do not store ratings, flags, labels or metadata: note those separately if you will change them.
- **Before a copy or batch write**, keep each target's previous values of the keys it will write, from `get_develop_settings` with those keys (follow `remaining`); for `copy_develop_settings`, run it with `dry_run` first. A full copy can remove masks and change the process version: give every target a snapshot or named copy first, or edit named virtual copies and leave the masters untouched.
- **Recorded values are a way back only when a tool can write them back.** White balance, the profile unit (`profile`) and Guided Upright (`PerspectiveUpright` 5: the setters take only 0 to 4, and `apply_guided_upright` needs new guides) may not be writable: give such targets a checked snapshot or named copy; in a mixed batch, only the affected targets need one.
- **Anything that deletes, removes, overwrites or replaces the person's work needs their word for that action first.** Examples: `remove_photos_from_catalog`, `reset_develop_adjustments`, `delete_collection`, `delete_collection_set`, `remove_from_collection`, `delete_develop_snapshot`, `apply_develop_snapshot` (it overwrites the current edit), `delete_masks`, `delete_empty_masks`, `delete_spot`, `undo_last_step`, `set_process_version`, keyword subtree removal, a full `copy_develop_settings` (it replaces or removes the target's masks) and exports over existing files. Files on disk are never yours to delete. A request to "prepare" or "improve" photos is not permission for any of these. When the current state of every affected photo is preserved (a snapshot or a virtual copy you checked) and the person has allowed reversible edits, applying a snapshot or a full copy onto those photos needs no separate word; removal from the catalog, deletion and overwriting files always do.
- **Write within the request.** Selection is not development, development is not publication. Ratings, flags and labels carry the person's meaning: read the existing ones first and change them only as asked.
- **One writer.** Send one write at a time and wait for its reply; do not work on a photo the person is editing at that moment.
- **Verify by reading back and looking.** Only report the whole edit as complete after a `done` reply. With `partial` or `unknown`, report only items confirmed by their own read-back and name what remains unresolved. For every outcome, read back the changed values and inspect a fresh render of each affected photo before reporting a visual edit. For metadata alone, read-back is enough.
- **Say what you did not check.** Preview size, unverified full-resolution detail, a mask edge you did not inspect: name them.

## Before the first call

1. Check which tools the session exposes. Toolsets are fixed when the server starts (`LIGHTROOM_AGENT_TOOLSETS`: core, develop, masks or all); read-only mode (`LIGHTROOM_AGENT_READ_ONLY`) hides every write, exports and `get_photo_detail` included. If a tool is missing, check the server's toolsets, read-only mode and version before deciding it is unsupported, and tell the person.
2. Check with `get_catalog_info` that Lightroom has the intended catalog open, then identify the actual source: a folder (`list_folders`, `get_folder_photos`), a collection (`list_collections`, `get_collection_photos`), the selection (`get_selected_photos`, which falls back to the filmstrip) or a search. Address photos by their catalog ids; paths are ambiguous with virtual copies.
3. Read what is already there: `get_photo_metadata` (ratings, flags, labels, virtual-copy and stack identity), `get_develop_settings`, `get_ai_metadata` for earlier private notes.

## Read every reply's outcome

Every tool answers `{outcome, data, error, failed, unknown, not_found, remaining, warnings}`. The class comes from what the call wrote, not from the kind of error.

| outcome | your next step |
| --- | --- |
| `done` | verify the effect as usual |
| `partial` | resend exactly `remaining`; fix and retry `failed` items; read `unknown` items first; never repeat what succeeded |
| `failed` | read the reason, fix the cause, retry is safe |
| `unknown` | read the photo's current state before anything else; a blind retry duplicates |

For a long Auto, Denoise or export batch over MCP, use `background: true` to keep working. Save `data.job_id` and poll `get_job` until `data.state` is `finished`. Apply the table to **`data.result.outcome`**. To stop, call `cancel_job` and keep polling. If the job is `not_found`, check the photos or files before retrying.

`warnings` never change the outcome but often matter (a mask placed through Upright, a mask shown again, a key a JPEG cannot store). Cancelled batches, photo-list recovery and ordering: [tools](references/tools/tools.md#outcomes-ordering-and-time); a tool's time budget, where it has one, is in its description.

## Judge pictures on the right evidence

- **A preview's size is not the detail it holds**, as the preview tools' descriptions explain, and every whole-frame preview is a downscale. A preview can hide a slight smear or defocus and can make a sharp frame look soft; streaks or doubled contours across the subject are strong evidence of motion, but check a neighbouring frame or a detail crop when unsure.
- **On sharpness, reject from a preview only a gross smear:** motion streaks, doubled edges, a subject blurred where the same preview holds sharper areas. A frame that only looks uniformly soft is uncertain, not rejected.
- **Everything finer comes from `get_photo_detail`:** whether a frame is critically sharp, which of two near-identical frames is sharper, and any keep that rests on sharpness. Each call renders the whole frame once, from the negative Lightroom holds or on a temporary copy, and leaves no Export history step or exported mark on the photo; ask for all regions of a photo in one call.
- **Check what a frame can become** before discarding it for flat light or a dark subject. Use `render_photo` with the same temporary `develop` on up to 20 frames, or compare 2–8 labelled `variants` of one photo. Include a label alone for the saved frame. Use `sheet: true` for one numbered contact sheet and match the numbers to `data.cells`. A refused render gives no evidence about the frame.
- **Look again after every change** on a fresh preview. If a tool refuses a write because the crop or orientation changed, measure the positions again on the new preview before retrying. The photo open in Develop gets no preview: use `render_photo` before and after editing. Check `route` and `left_on_photo`. Neither route adds an Export history step or the exported mark to the original: a private render exports nothing, and a `temporary_copy` render exports only the copy. A first render of a photo Lightroom never rendered can still fill in its default settings, as the warning says. A saved-settings render the private route misses opens the photo in Develop for a moment, then restores the view. Check `failed` and `unknown` for a `copy_photo_id`. After any unconfirmed catalog removal, leave the selection alone and check the catalog first. Lightroom may still act on the selection.

## The destination decides which edits are allowed

- **A social feed** allows generative and radical edits: Generative Remove, Distracting People, Reflection Removal, Lens Blur, AI sharpening, sky and light tools. A visible artefact rules an edit out, judged at delivery size and at 1:1.
- **A contest or documentary brief** has its own rules: ask the person which applies. For example, [Wildlife Photographer of the Year](https://www.nhm.ac.uk/visit/wpy/competition/adult-competition/rules.html) bans adding, moving or removing objects, animals, plants or people, and [Bird Photographer of the Year](https://www.birdpoty.com/rules) allows only Denoise and Sharpening among AI tools.

## The workflow

1. **Name the job and how it will be checked:** scope, selection or development, the destination and its delivery size, what must stay true (skin, product colour, a building's proportions), any stop after a pass.
2. **Cull** whole frames first, then detail crops for the candidates whose verdict depends on sharpness, bird and portrait bursts in `assess_focus`'s order; two separate gates, technical and editorial: [cull](references/workflow/cull.md).
3. **Develop one representative per lighting situation** in small, rendered passes before anything is copied across a set: [development](references/workflow/development.md).
4. **Mask** only where a global change cannot do the job, and check each mask on the render: [masks](references/tools/masks.md).
5. **Transfer** only what is truly shared (a look, not one photo's white balance, crop or masks), then read back and render every target.
6. **Report** per photo by filename and catalog id: decision or treatment, what changed, the trade-off, preview resolution, what was not verified, and whether you stopped at a requested pause.

## Load the reference for the branch you are on

- A write you have not made in this session, an outcome or error you do not understand, a connection or build error, a catalog switch, finding photos by file name or inside stacks, many previews or settings at once, `assess_focus` failing for a missing focus component (ask the person before installing: its bird models are AGPL-3.0 and YuNet is MIT licensed), a cancelled batch, exports: [tools](references/tools/tools.md).
- Writing develop settings, crop or re-crop, Guided Upright, rotation, spots, Distracting People, Reflection Removal, black and white, snapshots, virtual copies, history, presets, copying and automatic adjustments: [Develop tools](references/tools/develop.md).
- Any mask: creation, AI masks, values, positions, admission: [masks](references/tools/masks.md).
- Selecting frames, judging sharpness, sequences, readiness for publication: [cull](references/workflow/cull.md).
- Developing a RAW, the closed loop of passes, matching a reference picture, copying settings across a set: [development](references/workflow/development.md).
- Composition, crop, colour and light decisions on a new set: [foundations](references/workflow/foundations.md).
- Birds and animals: [wildlife](references/genres/wildlife.md). Buildings, cities, landscapes, Upright: [architecture and landscape](references/genres/architecture-landscape.md). People, products, food: [portrait and product](references/genres/portrait-product.md).
- Looks, profiles, Color Grading, Glow, black and white, building and saving a preset: [looks and presets](references/workflow/looks.md).
- Preparing photos for a named destination, formats, export settings: [publishing](references/workflow/publishing.md).
- A task no tool does (Photo Merge, print, book, slideshow export, web gallery, faces, an open dialog, the HDR display toggles, an enhanced DNG): [Lightroom's window](references/tools/tools.md#tasks-that-stay-in-lightrooms-window).

The references carry their findings inline; their sources are provenance, not required reading. Observations marked "observed on Lightroom Classic 16.0" were made on that version and can change with Lightroom updates; recheck with `describe_develop_keys` and a render when a result surprises you.
