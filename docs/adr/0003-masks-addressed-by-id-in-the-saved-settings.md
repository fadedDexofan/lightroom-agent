---
status: accepted
date: 2026-11-17
---

# Mask edits address the saved settings by mask id, not Develop's selection

## Context

The SDK's mask calls (`LrDevelopController`) act on the photo open in Develop and on the mask selected there. Selecting a mask, checking the selection and then writing always leaves a window: the user, Lightroom or a pending Develop edit can change the selection or the settings between the check and the write.

## Decision

Mask value edits, creation, combine, inversion and deletion address the photo and the mask's `CorrectionID` in the photo's saved `MaskGroupBasedCorrections`. The call reads the array inside its write gate, changes the named entry, writes the whole array and reads it back: every field written returns with its value, except an entry's reference point (`CorrectionReferenceX`/`Y`), which Lightroom owns and is never compared (it set a preset's captured point to 0.5/0.5 on the photo the preset was applied to, Lightroom Classic 16.0.1), and only the fields Lightroom fills on a write may appear. AI masks (Subject, Sky, Background, People and Landscape parts, combine) are written as a seed component in the same way, Lightroom's Update AI Settings computes them, and the call judges them on the photo by their stored state.

These facts were observed on Lightroom Classic 16.0 before the code was written:

- a saved write by id is kept and reads back as written, gaining only the fields Lightroom fills about a second after a write (sync ids, reference points);
- slider values are stored to six decimals and colour-grade values as whole numbers;
- a written seed equals the component Lightroom's own command makes, after the compute, in every field but the ids;
- Lightroom resends its own entries unchanged in a whole-array write;
- a pending Develop edit overwrites a saved write about 2 s later unless Develop's pending edits are committed first.

Inversion followed later observations on Lightroom Classic 16.0.1: Lightroom's own Duplicate and Invert and Invert store the complement of the whole mask by De Morgan's rule on its components in order. The first component's inversion flips; each later active component swaps add and subtract and keeps its own inversion, so an intersect becomes an inverted add; an inactive component stays as it is. The duplicate is named "<name> Inverted", has new ids and keeps each component's `MaskSyncID` and every field Lightroom computed for an AI component. `invert_mask` writes that rewrite by id, as a new entry for a copy and into the same entry in place, for the recorded shapes with either inversion of each component, and gives a component without a `MaskSyncID` one it shares with the copy, as Lightroom did for a colour range.

## Considered options

- Keeping the selection and adding checks around it. Rejected: every check leaves a window between the check and the write.
- Using the controller for value edits and the saved settings only for geometry. Rejected: two ways to change one mask's values, and the controller path still depends on the selection.

## Consequences

- The call commits pending Develop edits before writing. Do not edit the same photo in Lightroom while a call runs: an edit made during the call may be lost.
- "Nothing found" for an AI mask is Lightroom's stored `ErrorReason` 1. The call refuses and puts the masks back; no alert appears.
- The fields Lightroom computes for the photo in an AI component (digests, sizes, origin, reference point, error) are never compared and never copied to another photo, so a mask copied to a photo of another size or orientation is computed for that photo. An inverted copy stays on its photo and keeps them, as Lightroom's own duplicate does, so nothing is recomputed.
- A constructing write names every entry and component it adds: `GuardedMaskWrite.apply` gives each one without an id a `CorrectionID` or `MaskID` in Lightroom's form (an uppercase dashed GUID) and requires it back exactly, so the reply's ids work in the next call. Lightroom Classic 16.0 keeps ids written this way; it assigns its own only some seconds after a write that carries none. Existing ids, a full copy's included, are never changed. A plug-in preset that carries masks is the exception: Lightroom's preset apply copies its masks with no ids, and Lightroom names them some seconds later, so its reply names no new ids. While a mask or top-level component on the photo has no id yet, every whole-array write that keeps or addresses the photo's existing entries refuses and writes nothing, and a full copy checks before its first write: resent before Lightroom names it, that mask may not come back exactly, and Lightroom names it within seconds. A plug-in preset applied with `replace_masks` keeps none of them, so it may replace unnamed masks; its reply names those by their names.
- Listing masks reads the same saved array: `list_masks` opens no Develop session and names each component in the words `create_mask` uses.
- Develop's live slider ranges for a selected mask still use the Develop controller. Spots are addressed by the first mask's `MaskID` (`spot_id`), including for painted strokes: `list_spots` reads Develop's spot list, `RemoveAreas` included, and gives each spot's id; on a photo without `RemoveAreas`, `update_spot` and `delete_spot` rewrite the saved `RetouchAreas` (and `RetouchInfo` for a deletion) by that id through the ordinary settings write, which landed at once and left every other spot exact on Lightroom Classic 16.0.1, while on a photo with `RemoveAreas` they use the Develop controller, resolving the id to one index and confirming the selected spot's id before every write; `create_spot` writes the saved `RetouchAreas` and confirms the id Lightroom gives the first ellipse or paint mask. Generative conversion of a circle selects that spot under Develop's selection only after the spot list holds the id at one index and the selected spot shows it, then judges the saved entry by the id.
