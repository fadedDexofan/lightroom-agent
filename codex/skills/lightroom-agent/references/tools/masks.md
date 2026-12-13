# Masks

Use a mask when a global change cannot do the job: a subject that needs light the background must not get, a sky that needs restraint, an eye that needs a touch of clarity. Every mask is checked on the render, at its edges, before you go on.

## Addressing and vocabulary

- Masks and their components are addressed by the ids `list_masks` returns (masks, and per mask its tools with `type`, `subtype`, `part`, `operation`, `inverted`), or by the ids a creating call returns. Edits can regenerate ids: use the latest ones.
- Before exporting a sequence, call `get_mask_status` with up to 200 `photo_ids`. Check each saved mask's `tools` in `results`. Only AI components have `state`. A `failed` component carries `error_reason` even on a successful read. `pending` means there is no saved result yet and says nothing about whether AI is running. `computed` alone cannot tell you whether the mask is current or covers the right area. Check the render. The call leaves pending Develop edits alone and runs no AI. Resend `remaining` after a time or batch size limit. A photo whose mask status alone exceeds 1 MB appears in `failed` and cannot fit on retry.
- `list_masks` reads the saved settings without Develop, newest mask first; an empty list means the photo holds no masks.
- A component's `operation` (add, subtract or intersect) and `inverted` read as Lightroom's Masks panel shows them: the badge and the Invert check, which is on for every intersect. Gradients and range masks take `mode` add, subtract or intersect (subtract and intersect need `mask_id`), `combine_mask` its three operations, brushes add only. A radial's `area` outside and a range's `invert` true are accepted only with add: beside subtract Lightroom stores them as intersect, beside intersect as subtract, so the call is refused naming the mode to give instead, and the tools read `area` outside and `invert` true only on an add component. `update_gradient_mask` keeps a gradient's operation and changes `area` only on an add gradient. An intersect gradient or range is stored as Lightroom's own Intersect, but its render has not been checked live: check it on the preview.
- Sliders use one vocabulary everywhere: the `local_*` SDK names (`local_Exposure` −4..4, `local_Contrast`, `local_Highlights`, `local_Shadows`, `local_Texture`, `local_Clarity`, `local_Dehaze`, `local_Sharpness`, `local_LuminanceNoise`, `local_Defringe`, `local_colorgrade*`, `local_glow`, …), in the `adjustments` of creating calls and in `set_mask_adjustments`; People and Landscape creates take none, so adjust each returned mask afterwards. Each range is in the schema; `describe_develop_keys` with a `mask_id` shows where Lightroom's live range differs.
- A new geometry mask without `adjustments`, and every new People or Landscape mask, applies no local adjustment until `set_mask_adjustments`, though on a RAW its creation can trigger a re-render ([below](#mask-writes-re-render-a-raw)).

## Values: read and written in the saved settings

Value edits construct nothing and need no certification; the server instructions give their read-back rules.

- **A value write turns the mask on**, as Lightroom's own sliders do: check before writing to a mask the person switched off.
- Point Color: `add` needs `SrcHue`, `SrcSat`, `SrcLum`; like Lightroom's own add it stores the source rounded to two decimals and gives the other fields Lightroom's defaults. A mask holds at most eight swatches, with no repeated source colour; `delete` moves later swatches up. Each range's edges must be ordered (`LowerNone ≤ LowerFull ≤ UpperFull ≤ UpperNone`), because Lightroom drops every swatch of the mask otherwise.
- `delete_masks` removes masks or top-level components from the saved settings in one history step; `delete_empty_masks` removes masks with no tools over many photos, and keeps every mask that has a component, adjusted or not.

## Constructing writes need admission

Writes that construct mask data in Lightroom's undocumented format are guarded: `create_gradient_mask`, `update_gradient_mask`, `create_brush_mask`, `add_brush_strokes`, `create_range_mask`, `create_mask`, `create_mask_batch`, `combine_mask`, `invert_mask` `copy`, a full `copy_develop_settings` when the source has masks to copy or the target has masks to remove, and `apply_develop_preset` with a plug-in preset saved with `masks: true`.

- They run on the throwaway catalog of the project's live test kit. On any other catalog they need a certification run on that machine that passed for the running Lightroom version and build and the photo's process version.
- `get_mask_write_admission` (with `photo_ids`, one photo) reports admitted or not and why, without writing.
- A refusal names the reason. After a Lightroom update the guarded writes refuse until certification is rerun: report that to the person instead of working around it. A refusal that a mask has no id yet clears when Lightroom names it a few seconds later: retry that call, or in a batch that item.
- They check what they construct against the certified format, leave every other mask as Lightroom stored it, read the whole mask list back and roll back on a mismatch. A preset with masks is the exception: its masks replace the photo's, and a mismatch on the read-back is `unknown` with nothing restored, since the preset also wrote its other settings.
- Before `create_spot`, call `get_mask_write_admission` with the photo. In `photo.spots`, check `admitted` for circles or `stroke_admitted` for a Remove stroke. Each needs its own certification for the photo's process version. A missing or failed stroke step leaves circles available if certified. Read `reason` or `stroke_reason` on refusal. Check `file_format` and `operations` too (`remove` covers both shapes, `heal` and `generative_remove` only circles). For a DNG it adds `dng_admission` `"whole_format"`: every DNG is served, whatever its kind.

## Positions

Read gradient, brush and range positions straight off a fresh preview; the server instructions give the frame. A brush radius defaults to 0.14 of the preview's longer edge, and dabs are spaced at most half a radius apart.

Lightroom stores masks before the crop, so a mask stays on the same part of the photo when the crop changes; re-read a mask's geometry after a crop change before reshaping it. With Upright, a manual Transform or manual distortion active, a position can land up to about 0.05 of the frame away near the edges (observed on Lightroom Classic 16.0); the write answers with a warning: check the render and move the geometry by the offset you see.

Keep luminance and depth bands at least 0.01 wide. For a depth range, open a photo with a device depth map in Develop first. Lightroom can miss the map until it has loaded the photo there.

For a colour range, pick a point well inside the target on a fresh preview. For example, pass `"type":"color","color":{"sample_point":{"x":0.5,"y":0.25}}` to `create_range_mask` to sample halfway across and a quarter of the way down. Check the target and nearby colours on a render. Reduce `color.amount` if the selection spreads too far.

If Lightroom cannot sample the point, the tool refuses before writing a mask. If Lightroom lacks a full-quality negative, retry after the photo has been open in Develop. To reuse a sample, check its pin on the current crop. Pass one `range.samples` entry from `list_masks` as `color.sample` only if both `x` and `y` are in [0, 1]. If the pin falls outside the crop, use `copy_sample_from` for a single-sample range. Lightroom's l, a and b depend on the photo. Converting preview RGB to Lab cannot supply them. Use one source per call and add another range to the same mask for another sample. Writing two samples in one range crashed Lightroom.

## AI masks judged on the photo

Four calls write AI masks: `create_mask` (Subject, Sky, Background, People parts, Landscape categories), `create_mask_batch` (one Subject, Sky or Background mask on up to 200 photos), `combine_mask` (add, subtract or intersect a Subject, Sky or Background component) and a full copy with AI masks. Each writes the new mask into the saved settings, lets Lightroom compute it with one Update AI Settings, and judges its own masks on the photo:

- computed: `done`;
- Lightroom reports finding nothing, or could not compute: the new masks are removed, the photo's own masks are restored exactly, and the call fails naming the failed components; no alert needs dismissing. If that restore cannot be confirmed, the call is `unknown` and asks you to check the photo's masks in Develop before writing to it;
- if that same compute also refreshed other settings (stale Lens Blur depth, Enhance filters, Remove areas, an adaptive profile), those are not rolled back: the call is `unknown` and names them, and the masks are as before;
- anything on the photo still computing when the wait the tool states ends: `unknown`, and nothing more may be written to that photo until a read shows the compute finished;
- a preset is the exception (a plug-in preset saved with `masks: true` computes its AI masks this way too, after replacing the target's masks): `apply_develop_preset` keeps the preset and answers `unknown` (check the masks in Develop before writing to the photo), and a photo whose apply stops does not stop the photos after it. When Lightroom found nothing for some of the preset's AI tools and computed the rest, the photo is `done` and everything stays, as Lightroom's own apply leaves it. A warning names each mask left with no working tool by `mask_id` (`delete_masks` `mask_ids` removes it) and, in a mask that also holds a working tool, each failed tool by its tool id (`delete_masks` `tool_ids` removes only that tool, keeping the mask and its adjustments). A mask or tool without an id is named by its name, or a mask by its `list_masks` position, in a separate warning without a `delete_masks` offer, and while the photo holds one, `delete_masks` refuses until Lightroom has given every mask and tool an id, so read `list_masks` again before deleting;
- existing AI masks are never written, but the compute covers the whole photo: a warning names an existing mask whose result changed or was already failed. Render it before going on.

**Done is not found.** Lightroom does not always report an empty result (a Sky on a frame without sky computed a mask, observed on Lightroom Classic 16.0), and a computed mask can miss what matters. Verify every AI mask by giving it an obvious adjustment and comparing previews, or by its first real adjustment. An AI mask was in the preview about a second after the call (observed on Lightroom Classic 16.0); if a mask shows no effect, fetch the preview again before concluding.

`combine_mask` worked in all three forms on a dense subject with Exposure −1 (observed on Lightroom Classic 16.0): add darkened the subject like Subject alone, subtract left the subject and darkened the rest, intersect darkened only the overlap. People parts: each part becomes its own mask, and there is no single-person choice (Lightroom masks the first person).

`invert_mask` inverts the whole mask in the photo's saved settings, without Develop, as Lightroom's own Duplicate and Invert stores it: the first tool's Invert check flips and every later active tool swaps add and subtract (A − B becomes ¬A ∪ B, A ∩ B becomes ¬A ∪ ¬B, an inactive tool stays). `in_place` rewrites the mask itself and needs no admission; `copy` keeps the source and adds "<name> Inverted" with the source's sliders, curves, Point Color and amount, under mask-write admission. An inverted AI tool keeps its computed result, so nothing is recomputed; the copy is read back, AI results included, and a mismatch puts the masks back and fails. It serves one gradient, radial gradient, brush, luminance or colour range, Subject, Sky, Background, People part or Landscape category, or two of them with the second an active add, subtract or intersect or an inactive add, each tool with or without its Invert check; anything else (an empty mask, three tools, a depth range, an object selection) fails with the reason. Inverting in place twice gives the mask back. Use the returned `mask_id`.

## Mask writes re-render a RAW

On a RAW, the first gradient or brush mask, even one without adjustments, can make Lightroom re-render with a fine texture-level difference, and so can a parametric mask write on a photo that already holds an AI mask. The difference touched a fifth to a third of the pixels by more than 0.01 of full scale, with a mean near zero and no region (observed on Lightroom Classic 16.0, not on non-RAW files). After a mask change, wait for a fresh stable preview and compare regional tone as well as detail; do not assume that every unexpected change has this cause. Judge sharpening and noise reduction on the final state.

## Check every mask on the render

Look at the edges the mask had to find: hair, whiskers, feathers, fur against foliage, glass, thin branches against sky, the gap between a limb and the body. A successful selection or a mask overlay does not prove the final edge. Look for halos, a cut-out look, colour contamination and a background mask that treats very different areas the same. For a batch, inspect representatives plus every failed or exceptional target; do not substitute reading slider values for looking.
