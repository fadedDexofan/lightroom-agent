# Development: a closed loop on Lightroom's own render

Judge colour and tone only on Lightroom's render of the RAW (a preview or an export with current settings). A camera JPEG beside the RAW can help with composition, focus and expression, not with colour.

## Terms

- **Base development:** the per-image correction that makes a RAW look right before any look: profile, white balance, tone, detail, lens and geometry. It belongs to one photo or one consistent scene.
- **Look** and **preset:** see [looks](looks.md); a preset can carry a look or a base, and its name does not say which.
- **Lab copy:** a virtual copy made only to test a treatment, kept apart from the master's edit.

## Cluster before editing

Group the set by lighting and intent, not by folder or event: open shade, direct sun, backlight, warm or mixed interior light, stage or night light, high ISO. Pick one representative per cluster with ordinary light for that cluster, and keep difficult outliers separate. Do not build one universal treatment for visibly different light.

## Passes on the representative

Preserve the starting edit first (snapshot or named virtual copy). Then change one concern per pass and look at a fresh `review` preview after each:

1. **Baseline.** Read the settings, take a preview, write down the intent in one sentence and what must stay true.
2. **Base profile.** On a colour RAW, choose the base before any slider, since every later value is judged through it: `list_profiles` lists the profiles the photo can take and which of them `set_profile` can set: Adobe Color is the neutral default, Adobe Landscape adds saturation and contrast for foliage and sky, and the camera's own profiles (Camera Matching) follow the camera maker's rendering; a creative profile's strength takes `amount`. Look at a fresh preview after it.
3. **Technical correction.** White balance, Exposure, Highlights, Shadows, Whites, Blacks: usable exposure, protected highlights that hold information, plausible shadows. No creative colour yet. Lens profile and Remove Chromatic Aberration belong here, as part of the camera and lens base.
4. **Geometry.** Upright or manual transform, then the final crop ([architecture and landscape](../genres/architecture-landscape.md#upright-and-projection), [foundations](foundations.md#intent-attention-and-frame)). Solve geometry before the final crop.
5. **Remove.** Distractions the crop leaves, with the tools [the destination](../../SKILL.md#the-destination-decides-which-edits-are-allowed) allows: a Remove or Heal spot ([tools](../tools/develop.md#spots)), Distracting People ([tools](../tools/develop.md#distracting-people)) and Reflection Removal ([tools](../tools/develop.md#reflection-removal)), in the [order below](#order-of-ai-and-enhance-work).
6. **Tonal shape.** Contrast, curve, local relationships. Describe the tonal goal (soft highlight roll-off, deep but open blacks) before setting numbers.
7. **Colour.** White balance refinements, then bounded HSL changes on visible subjects (skin, foliage, sky, neutrals). Do not map a scene label to arbitrary HSL values. Calibration shifts the camera's red, green and blue primaries (`RedHue` … `BlueSaturation`) and tints the shadows green or magenta (`ShadowTint`) for the whole image; use it for a deliberate palette, after white balance, in small steps.
8. **Local light.** Masks where a global change cannot do it ([masks](../tools/masks.md)).
9. **Look,** if one is wanted ([looks](looks.md)).
10. **Detail and noise.** Judged on detail crops of the final state: sharpening, Texture, noise reduction. Low light is a modifier on any look, not a look.

Make one or two render-and-inspect cycles per pass. Stop when changes oscillate, the visible gain becomes negligible, or what remains is local or a matter of the person's taste; for the latter, show alternatives instead of deciding. Keep a short log per pass: values before and after, what improved, what got worse, accepted or reverted.

## Order of AI and Enhance work

Run Denoise early, before AI masks, Content-Aware Remove, Distracting People ([tools](../tools/develop.md#distracting-people)) and Reflection Removal ([tools](../tools/develop.md#reflection-removal)), then revisit sharpening and Texture (Adobe's guidance). Denoise computes in the background after the tool reports applied. Do not run heavy processing across an unculled shoot by habit: cull first, then spend compute on the frames that stay. More pixels from Super Resolution are not more optical detail: use it (`enhance_photo`) when a tight crop must hold up at its delivery size, and check the result with `render_photo`.

## Detail without damage

Inspect the eye or key detail, fine structure and a smooth area before accepting noise reduction. The amount depends on exposure, shadow lift, subject size and file, not only ISO; preserve structure rather than maximise cleanness. Texture works on mid-scale detail and barely raises noise; Clarity acts on broader structure and shifts tone and saturation and can look gritty. Sharpening's Masking slider keeps sharpening off smooth areas (sky, walls, skin) but a high value also withholds it from fine hair and feathers; lower Masking plus negative Texture in a background mask is the usual alternative. No slider restores focus. Judge sharpening on the final state, because mask writes on a RAW re-render it at texture level ([masks](../tools/masks.md#mask-writes-re-render-a-raw)).

## Highlights, shadows and mixed light

A Develop histogram shows the current rendering, not sensor clipping. A reversible Exposure or Highlights test shows whether bright detail and plausible colour remain; blank white turning blank grey is not recovered detail. When information is absent, consider allowed clipping, a silhouette, another crop or another frame. Lifting every shadow flattens the scene and shows noise; shadow visibility is not the objective. Extreme highlight recovery with strong shadow lifting can flatten tonal separation into the grey "HDR" look: inspect the result.

Check clipping per channel on the subject, not the whole frame: `get_photo_stats` with a `regions` rectangle over the subject, reading each channel's share at 255 and at 0. It measures an image of at most 512 px on the long edge, never enlarged, and area averaging hides clipping a few pixels wide, which the full-resolution check of the exported file ([publishing](publishing.md#tone-check-inside-the-subject)) catches. Take that rectangle from `get_subject_box` when the photo has a computed Subject mask: pass its `box`, with a name added, as the region. `get_photo_detail` takes only its `x`, `y`, `width` and `height`, no name, within its `max_edge`. Read it after the last Develop change and before the render or export you measure, so the frame it describes is the one measured. A warp warning beside it (Upright, Transform or manual distortion) means its edges can be off by about 0.05 of the frame: pad the region or check it on the render. The box bounds Lightroom's soft mask, not the subject's outline: on one bird about two thirds of it was background, so a bright sky behind a small subject lands inside it and its figures mix subject and background. An `absent` reply means there is no box; measure the whole frame and say so. On two observed frames, a blue sky put most of the frame near 255 in blue while the bird's white plumage clipped, so the whole-frame figure could not tell the plumage from the sky. On those frames Auto Tone had set Whites to +50 and the clipping went unseen by eye, so measure after any Auto adjustment and before export, not only when the render looks bright. Confirm what the figures flag on the render. After export, check the written file inside the subject as [publishing](publishing.md#tone-check-inside-the-subject) describes.

Choose white balance by the scene's intent: a fixed Kelvin number is not a transferable mood. Mixed sources can keep their character when the main subject is convincing; one white balance cannot neutralise every source, so correct an interfering cast locally when it matters.

## Match a reference picture

When the person approves a reference picture (a phone shot, an earlier edit, another photographer's frame), measure the gap instead of guessing it; no tool writes settings from the measures.

1. Measure the reference with `measure_image` and the target with `get_photo_stats`, naming the same `regions` over corresponding content (the subject, the sky, a neutral surface): whole-frame figures differ whenever the two pictures hold different amounts of sky or shadow. `measure_image` reads sRGB, Display P3 (a phone's pictures) and Adobe RGB (1998) files; ask for any other reference as an sRGB JPEG or PNG export first.
2. Compare what you mean to bring closer: luma mean and histogram for tone, `log_average_lightness` for the overall tone of a region (log-average linear luminance expressed as CIELAB L\*), `colourfulness` for the strength and variation of colours, each channel's clipping and the cast's a\*/b\* for white balance. Compare the 512 px measures on both sides. Skip the cast when either side's `a` and `b` are `null`.
3. Write one concern at a time with `set_develop_settings`, as in the passes above.
4. Measure the target again and look at its render.

Stop when the remaining difference does not show on the render, when a change moves one figure closer only by moving another away, or when values oscillate. A reference sets direction, not values: different light or content keeps some figures apart.

## Copy across the cluster

Show the representative's before and after, and get agreement when the direction is the person's choice, before copying. Then copy only the keys meant for the cluster: `copy_develop_settings` with a `settings` list, or a preset made from the look ([looks](looks.md#make-a-preset-from-a-tuned-look)). Exposure, white balance, crop, transform, lens, masks and detail are per photo unless the light is truly the same; evaluate them on each target, and write the per-photo values in one `set_develop_settings_batch` call. Read back every target and look at its render; if several targets need major rescue, reconsider the cluster or the look; handle an isolated outlier separately.

## Final check

Read back changed values and snapshot or copy identity, then look at a fresh whole-frame render plus enough subject detail: mask edges, clipping, colour contamination, geometry and crop losses, noise and halos, at the delivery size. Do not repeat a successful check without a new change or concern. Report as [SKILL.md](../../SKILL.md#the-workflow) says, separating executed changes from proposals.
