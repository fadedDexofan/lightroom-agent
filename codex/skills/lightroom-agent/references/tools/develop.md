# Develop tools

## Temporary copies

- Try `render_photo` with `develop: {"profile":"Adobe Color","auto_tone":true}` to judge a frame before changing it. Auto Tone runs last and can override explicit tone sliders. The tool exports a virtual copy named `Lightroom Agent temporary render`, attempts removal and restores the view once removal is confirmed. Leave the selection alone until the call finishes. Creating a copy can expand a collapsed stack, which stays expanded even after cleanup. Check the warning for the photo id.
- On `route: "temporary_copy"`, `left_on_photo` describes the original. If removal failed, `failed[].copy_photo_id` names the copy left in the catalog. If removal is unconfirmed, Lightroom may still remove the selected photo. Leave the selection alone and check `unknown[].copy_photo_id` in the catalog before taking any other action. If the reason says the copy was removed, check the reported missing photos. A returned JPEG can still be used.
- A plug-in preset carrying masks needs mask-write admission and cannot replace inherited masks in a trial. Resend only unstarted photos or variants listed in `remaining`.

## Write develop settings

- Check each photo’s `unavailable` in `get_develop_settings` before saving values for recovery. If a key you need appears there, open the photo in Develop and read again. A request for that value is `partial`. Keep the other values and never substitute zero for a missing reading.
- A write that cannot confirm a written or derived key is `unknown`. Read the photo before retrying. A warning about another key becoming unavailable can accompany a confirmed write. A value becoming available alone cannot confirm a reset.
- Auto waits for the sliders it needs in Develop. A timeout before it sends anything is `failed`. If Auto Tone ran first, the photo is `unknown`.
- When a private render lacks saved values, check the warning and route: with saved settings the tool opens the photo in Develop and tries again, and a photo still missed, or a development, renders on a temporary copy; neither adds an Export history step or the exported mark to the original. A photo whose companion needed to validate the settings is unavailable or breaks the key's rule, or that the profile does not fit, fails alone in `failed` with the reason; the others render.
- Check missing sample counts in `summarize_develop_settings` warnings before relying on a group median. A style match needs the reference sliders available before it takes snapshots.

- `set_develop_settings` writes by the SDK names; never invent key names, since the schema lists every key it accepts. Never write the raw `Crop*` keys: use `set_crop`.
- Colour Grading's shadow and highlight hue and saturation, and Balance, are stored under the `SplitToning*` names (`SplitToningShadowHue`, `SplitToningHighlightSaturation`, `SplitToningBalance`); their luminance (`ColorGradeShadowLum`, `ColorGradeHighlightLum`), midtones, global and blending under `ColorGrade*`.
- To restore the camera white balance or let Lightroom choose it, send `WhiteBalance` as `As Shot` or `Auto` without slider values in `set_develop_settings` or its batch form. The mode gets its own history step before the other keys. If Lightroom already shows that label, the tool refreshes the values in two history steps, `Custom` then the requested mode. If the reply says only `Custom` was written, request the mode again. If the mode or slider pair is unconfirmed, the photo is `unknown` and the tool skips the other keys. Read the settings and check a fresh render before retrying.
- To recompute Auto even when the label already says `Auto`, use `apply_auto_adjustments` with `white_balance` set to `true`. Auto Tone runs first when requested. If no tone change settles in time, the tool reports that photo as `unknown` and skips Auto White Balance. When the tool reaches the `white_balance` step, it runs Auto White Balance even if the saved settings already show `Auto` with `AutoWhiteVersion`. If the sliders stay unchanged it reports `unknown`. Read the settings before writing again.
- Send `Temperature` and `Tint` only to RAWs and DNGs that store this pair without increments. If a DNG has no clear pair, leave out slider values and the `Custom` label. A refusal before writing also blocks the other keys for that photo. Resend those without the white-balance keys.
- For JPEG, TIFF, PNG, HEIC and DNGs that store both increments without absolute values, send both slider positions together in `set_develop_settings` or its batch form. `IncrementalTemperature` runs from −150 (cooler) to +100 (warmer), `IncrementalTint` from −100 (greener) to +100 (more magenta). To move just one slider, read the other first and send its current value. The write sets `WhiteBalance` to `Custom` even at 0/0. If a JPEG, TIFF, PNG or HEIC stores `Temperature` or `Tint`, reset its white balance first and check that both absolute keys are gone before sending the increments. For DNG, read `get_develop_settings` first. If the pairs are mixed or neither is complete, omit explicit white balance values. Check the cast on a fresh render.
- Keys that need their own tool: `ConvertToGrayscale` (`set_treatment`), Denoise (`apply_denoise`), Raw Details and Super Resolution (`enhance_photo`), Lens Blur (`set_lens_blur`), process version (`set_process_version`), crop (`set_crop`), Guided Upright (`apply_guided_upright`), global Point Color (`edit_point_colors`), the profile (`set_profile`).
- `edit_point_colors` moves one colour family across the whole frame; masks keep their own swatches (`edit_mask_point_colors`).

Groups observed on Lightroom Classic 16.0 and 16.0.1 (range, read-back and a render that changed as expected, on test images):

| Group | Keys |
| --- | --- |
| Chromatic aberration | `AutoLateralCA` 0/1 (Remove Chromatic Aberration) |
| Lens profile | `LensProfileEnable` 0/1; `LensProfileDistortionScale` and `LensProfileVignettingScale` 0..200 (100 is the profile's full correction): distortion changes the frame's geometry, vignetting only the corners' brightness. An enabled profile is resolved when `get_photo_metadata` `lens_profile` shows a `name` or `filename`, and Lightroom resolves it only when it renders the photo. `set_develop_settings`, the batch, `copy_develop_settings`, `apply_develop_preset` and `render_photo`'s temporary copy render a photo they turn the profile on for, or set a scale for on an unresolved one, and wait for the profile, so one call, or one preset, can turn it on and dose it. A scale has no effect until the profile resolves, and Lightroom may store another value for it meanwhile (100 for a requested 150 was seen): read `adjusted` in the result. A photo whose profile stays unresolved also gets a warning, unless the write sets `LensProfileEnable` 0. |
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
- For a wire or fibre, use `create_spot` with `type: "remove"` and `stroke: {points, size}`. Trace the centreline on a fresh preview with at least two ordered `{x, y}` points. Use the same units as `list_spots`. Even a two-point path can exceed the limit of 2,000 sampled dabs. The plug-in refuses strokes over that limit without writing. Shorten the path or increase `size` if the wider brush will spare nearby detail. The visible strip measured about 0.3–0.8 of the brush diameter on three strokes, narrowest on low-contrast sky. Check the render for remnants and nearby detail. For a circle give `position` and `size` instead. Heal and generative fill take circles only. A Heal or stroke cannot be added beside an automatic-source Heal or Clone.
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

- On a RAW, check `list_profiles` for `treatment: "black_and_white"` and `settable: true`. Use `set_profile` to choose Adobe Monochrome, a B&W profile such as B&W 01 or the camera's own Camera Monochrome. It converts the photo in the same step. Check `treatment` in the result and judge the new base on a render before tuning the Gray Mixer. Adaptive profiles need per-photo AI data and cannot be set or replaced.
- `set_treatment` swaps a RAW's profile with the treatment. On a RAW Lightroom also removes or restores Saturation and Vibrance; a conversion to black and white removes them and the HSL keys, and one to colour removes the `GrayMixer*` keys; the reply lists the keys removed in `removed`, and Adobe Monochrome brings its own tone curve and a little Clarity (observed on Lightroom Classic 16.0): judge the converted base on a render. To return to colour, use `set_treatment` with `color` before choosing a colour profile. Work on a virtual copy when the original profile or colour edits matter.
- `match_photo_style` fails a target whose treatment differs from the reference: convert it first.
- An amount needs a creative profile (Artistic, Modern, Vintage and the like): the Adobe Raw profiles have none.

## Snapshots, virtual copies, history

- Name a snapshot after the photo and the moment (filename plus "before grading") and check the name before applying or deleting it. Deleting a snapshot through a virtual copy deletes it for the master and every copy.
- After an `unknown` photo or a cancelled call, read `list_develop_snapshots` on each affected master before creating again: a snapshot leaves the develop settings and masks as they were, so `get_develop_settings` and `list_masks` cannot show whether it was made.
- Edit a virtual copy through its `copy_photo_id`. A new copy joins its master's stack, and `create_virtual_copies` occasionally fails inside Lightroom without creating anything (both observed on Lightroom Classic 16.0): read the master's `copy_photo_ids` before one retry.
- `match_photo_style` makes a recovery snapshot per target before writing; use `apply_develop_snapshot` to restore it. If it warns of no visible change, check the photo before continuing. It may have matched already or Lightroom may have ignored the command.

## Presets, copying and automatic adjustments

- Run `copy_develop_settings` with `dry_run` first, and for a set always name the keys. A full copy skips unavailable settings and leaves white balance intact if any part is unavailable. A named white-balance copy needs the whole family available. Check the preview’s `unavailable` rows even for targets outside `details`. Resend `remaining`. A full copy replaces the targets' masks. Each profile or white-balance paste overwrites Lightroom's Develop clipboard: tell the person if they rely on it. Between two RAWs or two rendered photos, a full copy or a list naming `WhiteBalance` applies `As Shot` or `Auto` separately to each target. The dry run lists the sliders in `derived_on_write`. To transfer RAW values as `Custom`, name `Temperature` and `Tint` without `WhiteBalance`. For a full copy involving a DNG, check `white_balance_left` for targets that kept their own white balance. Judge white balance moved between a RAW and a JPEG on a render.
- A full copy carries the lens profile name, file and digest only between photos with the same known lens. It carries the setup and scales and skips all Upright matrices. For modes 1–4, copied or already on the target, allow about two seconds for Lightroom to compute the target’s matrices and `UprightPreview`. A full copy from a Guided source skips the mode and guides. Use `apply_guided_upright` with fresh guides on each target the warning names. Check the target’s lens profile, corners and verticals on a fresh render.
- After a copy or preset, check `not_stored` and warnings. Beyond the develop settings schema the tool checks presence only. Inspect the actual result, especially for spots and Lens Blur.
- `apply_develop_preset` and `copy_develop_settings` compute AI masks on each target ([masks](masks.md#ai-masks-judged-on-the-photo)).
- `match_photo_style` transfers the global look: tone apart from exposure, presence, color, grain, post-crop vignette and glow. Each target keeps its own exposure, sharpening and noise reduction, which follow its light and ISO: write those per photo with `set_develop_settings_batch`. It leaves out what describes one photo; transfer a crop, white balance or masks by other means, one photo at a time. HDR editing stays per photo: `match_photo_style` never carries `HDREditMode`, `HDRMaxValue` or the SDR sliders, so turn HDR on per target with `set_develop_settings`. The point curves carry their extended companions: the reference's curve replaces an HDR target's extended curve too.
- Saving, comparing and exporting presets: [looks](../workflow/looks.md#make-a-preset-from-a-tuned-look).
- `update_ai_settings` rolls nothing back: render the photo after it before going on.
- `apply_denoise` computes in the background: a done reply does not mean every preview has caught up.
- `enhance_photo`: Lightroom's panel can lag behind a photo switch, so render the photo before building on a done reply. Turning Super Resolution off turned Raw Details off too on the probed raw: read `after.modes.raw_details`.
- `set_process_version` can change the look and `reset_develop_adjustments` removes every edit, crop and masks included: both need the person's word. Read a reset photo before grading on top. The first reset after Lightroom starts can come back `unknown` with nothing changed, most often right after a read of that photo's settings.
