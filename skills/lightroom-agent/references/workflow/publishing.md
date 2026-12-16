# Publishing to a destination

From "prepare these for Instagram" to verified files. Preparing ends in exported files in a folder the person uploads from; posting is the person's own act. Do not change the masters' edits, ratings, flags or collections unless asked.

## Delivery facts

Examples; add the destination the person names, and check its current limits, since platforms change their formats (first-party pages, checked November 2026).

| Destination | Ratios (width:height) | Delivery size |
| --- | --- | --- |
| Instagram feed | app 1.91:1 to 3:4; publishing API 1.91:1 to 4:5; other ratios are cropped | 1080 px wide (the API accepts up to 1440 and converts to sRGB) |
| Pinterest | 2:3 recommended; taller pins may be cut off in feeds | 1000×1500 for 2:3, 1000 px wide otherwise |

Upload routes may resize or recompress the image: suggest posting one file privately first and checking the downloaded result.

From third-party guides, not Meta's help (checked November 2026): Instagram's profile grid shows posts as 3:4 tiles, so keep the subject inside the central 3:4 of a 4:5 frame ("Adjust Preview" moves the grid crop after posting). By default a carousel crops every slide to the first slide's ratio; the app's "Mixed" resize setting can keep each slide's own ratio, but give one carousel one format.

## 1. Read the final crop

Read each photo's crop with `get_crop`: rectangle, angle and the cropped frame's `size` in pixels. Its ratio r = width ÷ height of that size. Do not compute size or ratio from the raw crop keys: with a straighten angle or a vertical frame they mislead.

## 2. Choose the format

A format fits when a box of its ratio inside the final crop (full height for a narrower format, full width for a wider one) contains the whole subject (with its reflection when that is part of the picture), cuts no second subject, and leaves room on the side the subject faces or moves. Plan the box on a preview of the final edit. For a destination that accepts several ratios, choose the accepted ratio that best preserves the composition; a taller format takes more of a feed's screen, and a common series ratio only when the person wants one. When nothing fits, say which subjects each format would cut instead of forcing one.

## 3. Make a variant only when the format needs a new crop

1. Make a virtual copy of the master named for the format (`create_virtual_copies` with `copy_name`, such as `IG 4x5`); it inherits the edit, crop and masks.
2. Inside the final crop (the usual choice): on the copy, `set_crop` with `relative_to: "crop"`, the format as `aspect` and the planned box's `center` and `scale`, placed on the ordinary preview.
3. Outside the final crop only when the format needs room the crop lacks and that area holds nothing the person cropped out on purpose, by the re-crop route in [tools](../tools/develop.md#crop).
4. Check a fresh preview of the copy: the ratio, the whole subject and its room, nothing the final crop had removed on purpose, and mask effects still on the right areas (Lightroom stores masks before the crop, so they stay on the same part of the photo). Otherwise restore the kept crop on the copy and report the format as not made.
5. Add the copy to a collection when the person keeps variants that way; `add_to_collection` reports `already_in_collection` for photos already there.

## 4. Gates before export

- The crop is at least the delivery size in both dimensions, without enlargement (the `size` from `get_crop` or `set_crop`). A crop below it can get twice the pixels from Super Resolution (`enhance_photo`, [development](development.md#order-of-ai-and-enhance-work)), whose `after.cropped_dimensions` gives the new size.
- The technical gate holds at that destination's delivery size; a tighter variant enlarges the subject on screen, so check its critical detail again ([cull](cull.md#the-procedure)).

## 5. Export and verify

Call `export_photos` with the master's or the copy's id, the delivery `width`/`height` as maxima, `on_existing: "skip"` and a new destination folder. For a new delivery in the same folder, use `on_existing: "version"` to keep earlier files. Check each warning for a Smart Preview. Its long edge is at most 2560 pixels. Reconnect the original and export again before a full-resolution delivery. For SDR, choose an SDR preset or omit the preset. Turning off HDR on an HDR preset is refused. Only JPEG accepts `quality`. Pick one recipe.

- **SDR JPEG** (any feed): `format: "jpeg"` and an explicit `quality` (90–95 for web). Without an export preset it is sRGB unless `settings` sets another colour space.
- **HDR JPEG** (feeds that show HDR): the photo edited in HDR (`HDREditMode` 1), `format: "jpeg"`, `settings.enableHDRDisplay` true and an explicit `quality`; it is `Rec2020_hdr` with a gain map.
- **HDR AVIF or JPEG XL**: the photo edited in HDR, `format: "avif"` or `"jxl"`, `settings.enableHDRDisplay` true and no `quality` (refused for both); `Rec2020_hdr` with a gain map by default, native PQ with `maximumCompatibility` false.

Without an export preset the export never enlarges, and output sharpening is set only by `settings`. Use `settings` for the sharpening, metadata and file names the destination needs ([exports](../tools/tools.md#exports)). State sharpening as unknown unless the preset or `settings` sets it. Export a few photos per call, one call at a time; after an error inspect the folder before retrying.

Check every written file against the recipe's effective settings: one per photo, the recipe's format, the expected pixel size and the embedded profile of its colour space: sRGB for an SDR JPEG with no preset and no `export_colorSpace`, otherwise the colour space the preset or `settings` sets; for an HDR recipe, Rec. 2020 (or the sRGB base of an sRGB AVIF) and a gain map unless `maximumCompatibility` was false. Report per photo the format chosen and, for a new crop, the copy id and what was given up; frames that do not suit the destination and why; the folder and file sizes; and what was not verified (full-resolution mask edges, output sharpening, how the platform renders the upload).

### Tone check inside the subject

Check each exported file for clipping inside the subject, where clipping matters; a sky at 255 behind the subject is fine.

**Which files.** Decide by the recipe before measuring, then by `measure_image`'s `profile`:

- An SDR export in `format` `"jpeg"` or `"png"` whose colour space is sRGB is checked when `profile.conversion` is null: the figures are the delivered file's own pixels. A JPEG without a preset is sRGB unless `settings` sets another colour space; a PNG is sRGB only when the preset or `settings.export_colorSpace` says so.
- A 16-bit PNG (`settings.export_bitDepth` 16, or a preset's) is measured after rounding to 8 bits, so a sample just under the maximum (65500 of 65535) reads as 255. Label its figures 8-bit-quantised, and do not attribute a full-clip or crushed flag from them: report it as not attributable from these figures, or export the same recipe at 8 bits and check that file.
- An SDR JPEG or PNG in Display P3 or Adobe RGB is measured after conversion to sRGB, with out-of-gamut values clipped (`profile.conversion` names it). That clipping can raise near clip and gamut clip where the delivered file has none, so report its figures as results of the sRGB conversion and raise no subject flags.
- `format` `"original"` is skipped by recipe, even when the file is a JPEG or PNG that `measure_image` reads: it carries neither the edit nor the crop the box was read in.
- Files `measure_image` refuses (the HDR recipes, AVIF, JPEG XL, TIFF, raw originals, other profiles) are reported as "tone check not run: format", with the refusal.

**Steps.**

1. **Read the box.** Call `get_subject_box` on the id that was exported (a virtual copy made for a format has its own crop), after that photo's last Develop change, with no Develop change between the read and the export: the box and the file then share one frame. The tool reads the box from a temporary copy and leaves no Export history step or exported mark on the photo.
2. **Build the regions** from `box` (`x`, `y`, `width`, `height`, normalized in the displayed frame, which is the export's frame). When the reply carries the warning that Upright, Transform or manual distortion can move the box, pad the box by 0.05 on each side first, clipped to the frame, and say so in the report. Then name five regions: `subject` (the box) and four surround strips outside its edges, each a quarter of the box's width (`left`, `right`) or height (`above`, `below`), clipped to the frame. Leave out a strip with no area left after clipping.
3. **Measure** the exported file with `measure_image` and those regions, and read each region's `full_resolution` (counted on the file's own pixels; the 512 px measures beside it average narrow clipping away).
4. **Flag** the subject when its `full_resolution` exceeds a threshold:

   | Flag | Fires when |
   | --- | --- |
   | subject near clip | `near_clip_any_channel` > 0.005 |
   | subject full clip | `full_clip_all_channels` > 0.001 |
   | subject crushed | `crushed` > 0.005 |
   | subject gamut clip | `gamut_clip` > 0.005 |

   The thresholds are provisional: they were calibrated on 2560 px sRGB JPEG exports at quality 95 against a hand-drawn subject rectangle, and the person's judgement of the flagged files settles them. Compare `colourfulness` and `log_average_lightness` in `full_resolution` with the same region of a base export. The latter reports log-average linear luminance on the L\* scale. Check the shadow detail in the images when that reading changes. Both readings, `lightness_percentiles`, the whole frame's `full_resolution` and the 512 px measures are description, never flags. On a JPEG export a reading above 0 and at most 0.003 under its threshold is borderline: decoders round sharp near-white edges differently by that much, so give it the look in step 6 like a flag. A reading of 0, or a PNG's reading, is not borderline.
5. **Attribute** each flag. When the same measure is at or below its threshold in every strip, report the flag as the subject's. When any strip also exceeds it, report the flag as ambiguous: the box is Lightroom's soft mask backing, not the subject's outline, and often holds more background than subject, so the background may have raised it.
6. **Confirm** every flag, attributed or ambiguous, on the delivered file at its own pixel scale: look at the flagged area of the file at 100 %, and narrow it with smaller `measure_image` regions inside the box. Report what you saw; a glint inside the box but in no strip is attributed to the subject, so this look decides. Call `get_photo_detail` only to investigate which processing step caused a confirmed artifact: it renders the photo again (JPEG quality 100, output sharpening off, regions up to its 2048 px `max_edge`), not the delivered file, so it can lack an edge the export's resize or sharpening produced.

**Without a box.** A failed read (outdated AI settings, another export running) is not `absent`: fix the cause and read again, or report the check as not run. When `get_subject_box` answers `digest_not_in_sidecar`, the mask was recomputed after its read: call it again. For any other `absent`, measure the file without regions, report the whole frame's `full_resolution` and the 512 px measures as description with no flags, and name the reason, its `detail` and its remedy:

- `no_subject`: add a Subject mask (`create_mask` subject, a Develop write the task must allow), re-export, and check again;
- `not_computed`: a pending Subject computes with `update_ai_settings`, then read again; "ErrorReason 1, no result" means Lightroom found no subject;
- `subjects_disagree`: delete the stale Subject mask the detail names, then read again;
- `outside_frame`: the subject is cropped out of this format;
- `no_sidecar` or `undecodable`: the box could not be read; report the detail.

## Sources

- [Instagram Help: photo sizes](https://help.instagram.com/1631821640426723); [Instagram Content Publishing API](https://developers.facebook.com/docs/instagram-platform/instagram-graph-api/reference/ig-user/media).
- [Pinterest product specs](https://help.pinterest.com/en/business/article/pinterest-product-specs).
- Third-party: [Planoly: Instagram's vertical grid](https://planoly.com/blog/guide-to-instagrams-new-vertical-grid) (updated October 2025); [Kapwing: multiple image sizes in one Instagram post](https://www.kapwing.com/resources/how-to-post-multiple-images-with-different-sizes-to-instagram/) (December 2025).
