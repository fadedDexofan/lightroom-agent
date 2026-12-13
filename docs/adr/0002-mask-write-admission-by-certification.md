---
status: accepted
date: 2026-11-17
---

# Writes that construct masks are admitted only on a Lightroom build certified on this machine

## Context

Mask geometry and AI mask components have no SDK call. They are written through Lightroom's undocumented `MaskGroupBasedCorrections` setting. A list of tested Lightroom versions in the source cannot admit them: Lightroom updates itself, so such a list refuses every write the day a new version ships, and adding a version to it proves nothing about that version.

## Decision

Constructing writes are the ones that add or reshape a mask entry or component: gradients, brushes, range masks, Subject, Sky, Background, People and Landscape parts, combines, inverted copies (`invert_mask` `copy`), full copies when the source has masks to copy or the target has masks to remove, and applying a plug-in preset that carries masks. Outside the live kit's throwaway catalog they are admitted only when a certification record names the running Lightroom version and build and the photo's process version.

Creating a Remove or Heal spot (`create_spot`) is a constructing write too: it writes Lightroom's undocumented `RetouchAreas`, a setting the mask steps never touch, with its own two-key restore. Outside the throwaway catalog the record must name the photo's process version under the matching shape. Circles need `spots.process_versions`, written when both circular Heal and Remove passed on that version. A painted Remove needs `spots.stroke_process_versions`. It uses a direct paint mask and contributes no derived row, so its own step checks the saved dabs, identity, patch, unchanged earlier entries and rows, history and render. Each shape qualifies independently. A missing or failed stroke step leaves circle admission intact, including on older records. Neither shape affects mask admission. Spots a full copy carries are copied as ordinary settings and stay outside admission.

The record is written by one live-kit command, after its suite passed on a throwaway catalog on this machine, with read-back and render checks. A run whose step missed a threshold can be judged again from its run file without Lightroom (`--rejudge`); it writes the record when every mask step passes under the thresholds it applies, the shipped ones, overlaid by the saved run's own and then by any `--threshold` overrides; the record names the result. On the throwaway catalog, recognised by the kit's marker file, constructing writes are always admitted, because that is where certification runs.

Writes that construct nothing need no admission: changing a mask's adjustments, curves or Point Color swatches, inverting a mask in place, and deleting masks or components. They address the mask by id and are confirmed by a read-back of the whole mask array: every field written comes back with its value and only the fields the recorded runs show Lightroom filling after a write may appear, each in its place (sync ids and reference points on a mask, sync ids on its tools and a brush stroke's id, a radial's `Flipped` that agrees with its inversion, a luminance or depth range's sample info, a range's `Invert` false); a field the call wrote is always compared with what it sent, or the array is restored. A failed or changed AI result is never a fill.

Every write of the array keeps its own checks. The pinned format is checked on what the call constructs or changes. The whole array is written in one gate, read back, and restored on a mismatch, and the restore is confirmed by the same read-back. A plug-in preset that carries masks is the exception: Lightroom's preset apply writes the array. Its format is checked when the preset is saved from a photo and again on the preset's own masks inside the apply's write gate, where admission is decided on the target's process version; after the apply the array is read back and compared with the preset's masks, ids and computed data aside, and a mismatch makes the photo unknown with no restore: the apply also wrote the preset's other settings, so putting back only the masks could not return the photo to its earlier state. The suite exercises this route with a preset saved from its Subject copy and applied over a gradient; a run without that step, an older saved run judged again included, lists the route as not exercised. Read-back proves persistence. The live suite also checks selected renders and the constructions that are known to crash Lightroom: for example, a colour range written with two samples crashed Lightroom and crash-looped the catalog on reopen.

## Considered options

- Keeping the version list and adding 16.0 after a manual check. Rejected: each update would block masks until a code change, and admission would rest on someone remembering to test.
- Admitting by schema evidence alone. Rejected: it cannot see a crash or a rendering change when the keys are the same.
- Requiring certification for value edits too. Rejected: they construct no mask component, and the read-back of the whole array confirms them.
- Letting Lightroom create each mask through Develop and editing only known fields. Rejected: it acts on the mask selected in Develop, which the user can change during the call.

## Consequences

- After every Lightroom update, including a build change inside one version, constructing writes are refused on other catalogs until certification has run again. Value edits and deletions keep working. The refusal names the running build, the certified build and the command.
- Admission is bound to the Lightroom build, not the plug-in revision. Rerun certification after installing a changed plug-in.
- The record belongs to the machine: it lives beside the plug-in's token in the user's configuration directory. A record that cannot be read admits nothing.
- Certification is as strong as the suite. A mask kind the suite does not exercise is listed in the record as not exercised and is still admitted by the build match. Spots are not a mask kind: they need their own passed steps.
