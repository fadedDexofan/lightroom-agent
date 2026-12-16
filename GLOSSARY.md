# Glossary

Terms used by lightroom-agent's API, its documentation and the live kit that tests it against a real Lightroom. Photographic terms (technical gate, delivery size, look, preset) are defined in the bundled skill, `skills/lightroom-agent`.

## Language

### Profile Look

The `Look` develop setting: Lightroom's stored form of a profile (name, id, amount, parameters, and the tables its parameters reference), beside `CameraProfile` and its digest. `set_profile` writes the Look a Look profile's own file holds, with its tables, removes it when it sets a camera profile, and rewrites its amount.

- Avoid: profile settings, look (the skill's photographic look)

### Profile unit

The profile family (camera profile, its digest, the profile Look and its tables, treatment and Lightroom's treatment memory) moved or left as one by `copy_develop_settings`, named `"profile"` in its settings and part of a full copy. Lightroom moves it with its own copy and paste of the profile; a target it is left on is named in `profiles_left` with the reason.

- Avoid: profile keys, look settings

### White-balance unit

The setters write an `As Shot` or `Auto` mode without slider values as a separate unit before the other keys. Lightroom derives the values for that photo. A matching label triggers two steps, `Custom` and then the requested mode. The white-balance family (`WhiteBalance`, the `AutoWhiteVersion` marker, the absolute pair `Temperature` and `Tint`, and the incremental pair `IncrementalTemperature` and `IncrementalTint`) is moved, refused or left as one by `copy_develop_settings` between a raw and a non-raw photo. Lightroom moves it with its own copy and paste of white balance, only between camera raw and JPEG; a target a full copy leaves it on is named in `white_balance_left` with the reason. Between two raw or two non-raw photos a copy that includes `WhiteBalance` uses the same mode write for `As Shot` and `Auto`. A preset captured from a photo also keeps the mode without the source values. Other values travel as ordinary develop keys. A named copy of `Temperature` or `Tint` without `WhiteBalance` also writes the label "Custom" when the source stores the value. Such a named copy refuses a target whose file kind or stored values do not allow the white balance it would write. A DNG groups with raw photos for copy and paste, but its saved pair determines which values it accepts. A full copy involving a DNG leaves incompatible white balance on the target and lists it in `white_balance_left`.

- Avoid: converted white balance (the tools convert no values)

### Look profile and camera profile

The two kinds of profile Lightroom's Profile Browser offers. A Look profile is an XMP file with `PresetType="Look"`: its settings become the photo's profile Look, and it may name a base camera profile. A camera profile is a DCP file made for one camera model (its `UniqueCameraModel`), set as `CameraProfile` with no Look. `list_profiles` reads both from Lightroom's bundled folders and Camera Raw's user folders and lists those the photo can take. Each entry names its treatment and whether `set_profile` can apply it to that photo. A black and white profile also sets the photo's treatment to `black_and_white` in the same write.

- Avoid: profile preset, DCP look

### Focus worker

The separate Rust process that decodes a raw once, looks for a bird, then a face if no bird was found, and measures `blur_on_edges` (0 sharp, 1 blurred). An eye reading measures a window around the bird’s eye or the sharper usable eye of a face. An eye window needs edges along at least one axis. Without a usable eye a subject reading measures the entire unpadded detection rectangle. If that too has no edges, the reading fails as `unmeasurable`. Without either detection the result is `not_assessed` with reason `no_subject`. When the source path is unchanged and the developed width and height before orientation match Lightroom’s stored frame, `assess_focus` projects that rectangle and any measured eye into each photo’s displayed frame. `assess_focus` starts it for each call and stops it at the end. The worker and its models are the focus component, an optional download `install-focus` puts in `~/.config/lightroom-agent/focus`, not part of the package; the worker must be the server's version.

- Avoid: focus model, sharpness score (it measures blur)

### Burst

A run of photos sorted by capture time in which each photo follows the one before by at most 3 s, counted between capture times cut to whole seconds as the focus validation counted them, so photos at 0, 3 and 6 s are one burst, and so are 0.0 and 3.4 s. `assess_focus` ranks the assessed originals of each burst worst first, separately for eye and subject readings. For each reading `rank` starts at 1 and `size` counts the ranked originals, with virtual copies sharing one place. Not a duplicate group: `find_duplicate_groups` requires every pair within its window and with similar previews.

- Avoid: sequence (the skill's editorial term), duplicate group

### Guarded write

A write of the photo's mask array through Lightroom's undocumented mask setting, made only through the one module that writes the whole array in one gate, reads it back and restores it on a mismatch. A guarded write that constructs a mask entry or component also needs admission and is checked against the pinned format; one that only changes values or deletes constructs nothing and needs neither. A full copy that copies or removes masks counts as constructing.

- Avoid: raw mask write, direct write

### Spot

One entry of the photo's saved `RetouchAreas`: a Remove (`SpotType` `heal_patchmatch`, whose patch Lightroom computes with Update AI Settings), a Heal (`heal`, which copies from its source), or another kind `list_spots` returns, such as a Clone. A circle has an equal-axis `Mask/Ellipse` as its first mask and contributes a derived row to `RetouchInfo`. A stroke starts with `Mask/Paint` and contributes no row. `create_spot` appends a circular Remove through an ordinary settings write or a free-form Remove stroke through Lightroom's native settings write. Both run Update AI Settings once for the patch. A circular Heal uses the native write and is processed at once. The native write is refused while an earlier Heal or Clone has an automatic source. A spot's `spot_id` is the `MaskID` of its first mask, which Lightroom gives it when it processes the spot (opening the photo in Develop processes an unprocessed one): `list_spots` lists Develop's spots in Lightroom's order, each with its `spot_id` or null, `create_spot` returns it, and `update_spot` and `delete_spot` take it. On a photo without `RemoveAreas` those two rewrite `RetouchAreas` (and, for a deletion, `RetouchInfo` without the spot's derived row) by an ordinary settings write; on a photo with `RemoveAreas` they act through Develop's Remove tool on the selected spot, confirmed to show that `MaskID` before every write. With `generative`, `create_spot` then converts a confirmed circular Remove to Generative Remove (`fill_method` "firefly") through Develop's Remove tool, addressing it by its `MaskID`.

- Avoid: spot removal (Lightroom's old panel name), retouch

### People filter

The photo's Distracting People result: the entry with `FilterID` 4 in its saved `FilterList`, which Lightroom names `remove_people`. `remove_distracting_people` commits it from Lightroom's detections and removes it with `undo`.

- Avoid: people removal, people mask (an AI mask of a person)

### Reflection filter

The photo's Reflection Removal result: the entry with `FilterID` 3 in its saved `FilterList`, holding the amount and quality Lightroom computed it with. `set_reflection_removal` adds it, changes it and removes it. The amount is saved in the filter's `BlendParams`, as a fraction of 100; the quality is not decoded and is read from Develop's Remove panel, which reads it from the filter while it is present.

- Avoid: reflection mask

### Enhance filter

The photo's Raw Details, Super Resolution and Denoise result: the entry named "Enhance" in its saved `FilterList`, one for all three, present while any of them is on. `enhance_photo` turns Raw Details or Super Resolution on or off and confirms the change by the filter beside Develop's Enhance panel; `apply_denoise` writes Denoise.

- Avoid: enhanced DNG (Lightroom applies Enhance to the original in place)

### Pinned format

The exact set of keys and value types a guarded write accepts for each kind of mask component it constructs or changes. Entries a write leaves alone are Lightroom's own data: they are not checked against it, only required to read back with every field they held, gaining at most the fields Lightroom fills on a write.

- Avoid: pinned schema

### Mask-write admission

The decision, taken before a write that constructs a mask or a spot changes anything, whether it may be made in the open catalog on the running Lightroom build. For the same build, catalog and process version, masks, circular spots and Remove strokes each need their own passed checks outside the throwaway catalog.

- Avoid: version gate, tested versions

### Certification

A passed run of the live kit's mask suite on the throwaway catalog of this machine, on the installed Lightroom build. So does a `--rejudge` of a saved run file of the suite, without Lightroom, when every step passes under the thresholds it applies (the shipped ones, overlaid by the saved run's own and then by any `--threshold` overrides; the record names the result). It is the only thing that admits writes that construct masks outside the throwaway catalog.

- Avoid: live check (too wide: any observation against Lightroom is a live check)

### Certification record

The file a certification leaves on this machine, naming the Lightroom version and build, the process versions exercised and the checks that passed, and the process versions certified for circles (`spots.process_versions`, Heal and Remove together) and painted Remove strokes (`spots.stroke_process_versions`, a separate step) when those checks passed. Admission reads it; nothing else writes it.

### Catalog identity

The open catalog's absolute path and name (its file name without the extension), as `get_catalog_info` returns them. Lightroom's version and build are not part of it.

- Avoid: catalog id, catalog info

### Throwaway catalog

A catalog the live kit creates from its own fixtures and marks with its marker file. Anything may be written to it and it may be deleted at any time. Use only the kit's fixtures in it.

- Avoid: test catalog, disposable catalog, sandbox

### Personal catalog

A user's working Lightroom catalog, as distinct from a throwaway catalog. An agent changes it only with that user's permission, and writes that construct masks also need admission.

### Live kit

The scripts that install a build into Lightroom, create and open the throwaway catalog, run observations and certification against the real application, and put Lightroom back on the personal catalog.

### Live session

A period in which an agent drives the real Lightroom, usually with a restart and a switch to the throwaway catalog. It runs only with the user's explicit permission and while no one else uses Lightroom; one agent writes at a time.

### Result envelope

The one shape every tool call answers in: an outcome, the data confirmed, and lists of the items that failed, are unknown, were not found or are still to process.

- Avoid: response format, result object

### Outcome

One of four statements about a call. `done`: everything asked for happened and was confirmed. `partial`: some of it happened, and the lists say which items did not. `failed`: nothing changed (the call wrote nothing, or every write was read back as undone). `unknown`: something may have changed, the error names what the plug-in reported writing (a lost reply carries only its transport error), and the state must be read before any retry.

- `status` is not an alias of `outcome`.

### Background job

A batch that a long-lived MCP server accepts with `background: true`. The bridge leader returns a `job_id`. Use it with `get_job` to read progress and the finished tool result, or with `cancel_job` to request a stop. Each slice has its own time budget. Auto and Denoise continue with unstarted photos when time runs out. Export takes one slice. A missing job record says nothing about what changed.

### Write ledger

The record of what one call wrote, kept on the call's request context. A write enters it where it can no longer be taken back, and only a read that shows its effect undone voids it. When a call stops, no live entry means `failed` and any live entry means `unknown`; a successful reply's data and lists decide the rest.

### Module path

A plug-in Lua module's path under the plug-in folder, without `.lua`: `masks/MaskTypes`, `Contract`. `PluginLoader.load` takes it, and a contract's `run.plugin` names its handler module by it.

- Avoid: module name (the file's own name, which a module path ends with)

### Refusal

An error a tool raises to say a rule stopped it. It words the problem; it does not decide the class, which comes from the write ledger.

### Mask id

A mask's `CorrectionID` in the photo's saved mask array, and a component's `MaskID` inside it. Mask tools address masks by these, not by what Develop has selected.

### Colour range sample

One pin and the three values Lightroom uses to select similar colours on that photo. `create_range_mask` takes either a point in the displayed frame (`color.sample_point`) for Lightroom to sample, the pin and values together (`color.sample`), or the address of an existing single-sample range (`copy_sample_from`). The values are photo-specific and cannot be inferred from the preview's RGB alone.

### AI mask component state

The saved computation result of one `Mask/Image` component, reported by `get_mask_status`. A nonzero numeric `ErrorReason` means `failed` and supplies `error_reason`, even when a digest is present. Otherwise a nonempty `MaskDigest` string means `computed` and any other value means `pending`. The state says nothing about coverage, freshness or whether a computation is running.

### Develop key

The name of one develop setting of a photo, exactly as Lightroom's SDK spells it (for example `Exposure2012`). The same name is used to write and to read. A key in `unavailable` is present but Lightroom has yet to fill in its value. A key in `absent` is missing from the photo. A **Reading** represents each saved key as settled, absent or unavailable. An unavailable value on either side of a comparison proves neither a change nor that the setting stayed the same.

- Avoid: setting name, slider name (not every key is a slider)

### Local key

The name of one adjustment of a mask, as the SDK spells it with the `local_` prefix (for example `local_Exposure`). Used when a mask is created and when it is adjusted.

- Avoid: creation name, mask slider

### Flag

Lightroom's pick state of a photo: `pick`, `reject` or `none`. One word for reading, writing and filtering.

- Avoid: pick status

### Color label

One of `red`, `yellow`, `green`, `blue`, `purple` or `none`. A photo without a label reads `none`.

- Avoid: gray (what Lightroom's raw read returns for an unlabelled photo)

### Versioned export name

The first free name `export_photos` finds with `on_existing: "version"`. It tries the name assigned within the call, including any copy name or photo id suffix, then adds `-v2`, `-v3` and so on before the extension. A probe reserves no file on disk.

### Temporary development

A set of Develop changes for a render only. `render_photo` accepts one `develop` for 1–20 photos or 2–8 labelled `variants` for one photo. Each render starts from saved settings and applies the requested profile, preset, explicit settings and Auto Tone in that order. A label alone requests the saved settings unchanged.

### Render route

How `render_photo` or `get_photo_detail` made the image. The private render route (`private`) uses a final-quality negative Lightroom holds in memory, which for saved settings may first take opening the photo in Develop. A development that needs a write, and any render the private route misses, uses a temporary copy (`temporary_copy`). Neither route adds an Export history step or the exported mark to the requested photo, so `left_on_photo` is empty; a first render of a photo Lightroom never rendered can still fill in its default settings. `get_subject_box` reads its sidecar from a temporary copy's Original export, and `apply_guided_upright` confirms its correction with private renders of the photo open in Develop, so no tool that renders a photo for its own check marks it; only `export_photos` exports the photo itself.

### Temporary copy

A virtual copy named `Lightroom Agent temporary render` that `render_photo` develops and exports. The tool attempts removal even after cancellation or failure. If removal is refused or unconfirmed, the reply identifies the copy by `copy_photo_id`. When removal is unconfirmed, Lightroom may still act on the selection, so the plug-in leaves it in place.

### Contact sheet

One JPEG that `render_photo` returns with `sheet: true`. Its numbered cells follow the input order of the photos or variants. Each number identifies an entry in `data.cells`. A blank numbered cell marks a missing render.

### Displayed frame

The photo as a preview shows it: after orientation, crop and straighten. It is the frame an agent reads coordinates from. For an image file `measure_image` reads, it is the file turned upright by its EXIF orientation.

### Colourfulness

The Hasler–Süsstrunk measure of colour intensity and variation in 8-bit sRGB. The red–green and yellow–blue differences are R − G and (R + G) / 2 − B. `colourfulness` is the length of the pair of population standard deviations plus 0.3 times the length of the pair of means.

### Log-average lightness

`log_average_lightness` expresses Reinhard’s log-average luminance on the CIELAB L\* scale (0–100). Each pixel contributes its linear sRGB luminance Y (0–1) plus the offset `LOG_AVERAGE_OFFSET`, whose value `get_photo_stats` and `measure_image` state. The tool takes the geometric mean, subtracts the offset and converts the result to L\*.

### Upright guide

A line along an edge that should be vertical or horizontal. `apply_guided_upright` takes two to four in the displayed frame and Lightroom stores them in the stored frame; they correct the photo only once Lightroom computes Guided Upright (mode 5) from them.

- Avoid: segment (Lightroom's key name), guideline

### Stored frame

The unrotated, uncropped frame in which Lightroom stores mask geometry and Upright guides.

- Avoid: base coordinates, raw frame

### Subject box

The rectangle Lightroom's Subject mask covers on a photo, in the displayed frame, as `get_subject_box` returns it: the mask's origin in its grid and the size of its trimmed backing image, read from the `.acr` sidecar block whose fingerprint is the mask's `MaskDigest`. It bounds the soft mask, not the subject's outline, so part of it is background.

- Avoid: subject bounds, bounding box of the bird
