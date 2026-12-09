#!/usr/bin/env node
import fs from "node:fs";
import path from "node:path";
import { isDeepStrictEqual } from "node:util";

const isObject = (value) => typeof value === "object" && value !== null && !Array.isArray(value);

function* runFiles(target) {
  const stat = fs.statSync(target);
  if (stat.isFile()) {
    if (target.endsWith(".json")) yield target;
    return;
  }
  for (const name of fs.readdirSync(target).sort()) {
    if (name === "backup" || name.endsWith("-previews")) continue;
    yield* runFiles(path.join(target, name));
  }
}

function photoOf(node, inherited) {
  if (!isObject(node)) return inherited;
  if (node.photo_id !== undefined) return String(node.photo_id);
  if (Array.isArray(node.photo_ids) && node.photo_ids.length === 1) return String(node.photo_ids[0]);
  if (Array.isArray(node.steps) && node.steps.length > 0 && node.steps[0]?.photo_id !== undefined)
    return String(node.steps[0].photo_id);
  return inherited;
}

function snapshots(node, photo, label, out) {
  if (Array.isArray(node)) {
    for (const item of node) snapshots(item, photo, label, out);
    return;
  }
  if (!isObject(node)) return;
  const here = photoOf(node, photoOf(node.args, photo));
  const named = typeof node.label === "string" ? node.label : typeof node.name === "string" ? node.name : label;
  if (isObject(node.settings) && here !== undefined) {
    const entries = node.settings.MaskGroupBasedCorrections;
    out.push({ photo: here, label: named, entries: Array.isArray(entries) ? entries : [] });
    return;
  }
  if (Array.isArray(node.MaskGroupBasedCorrections) && here !== undefined)
    out.push({ photo: here, label: named, entries: node.MaskGroupBasedCorrections });
  for (const value of Object.values(node)) snapshots(value, here, named, out);
}

function kindOf(holder, holderKey) {
  if (holderKey === "CorrectionRangeMask") return `range mask (Type ${holder.Type})`;
  if (holder.What === "Correction") return "entry";
  if (typeof holder.What === "string") return holder.What;
  return holderKey ?? "?";
}

function fieldsOf(node, place, holderKey, out, appended = false) {
  if (Array.isArray(node)) {
    node.forEach((item, index) => fieldsOf(item, `${place}[${index}]`, holderKey, out, appended));
    return;
  }
  if (!isObject(node)) return;
  for (const [key, value] of Object.entries(node)) {
    out.push({ field: key, value, holder: kindOf(node, holderKey), place, inverted: node.MaskInverted, appended });
    if (typeof value === "object" && value !== null)
      fieldsOf(value, place === "" ? key : `${place}.${key}`, key, out, appended);
  }
}

function keepsValues(before, after) {
  if (isObject(before) && isObject(after))
    return Object.keys(before).every((key) => Object.hasOwn(after, key) && keepsValues(before[key], after[key]));
  if (Array.isArray(before) && Array.isArray(after))
    return before.length === after.length && before.every((item, index) => keepsValues(item, after[index]));
  return isDeepStrictEqual(before, after);
}

function additions(before, after, place, holderKey, out) {
  if (Array.isArray(before) && Array.isArray(after)) {
    before
      .slice(0, after.length)
      .forEach((item, index) => additions(item, after[index], `${place}[${index}]`, holderKey, out));
    after
      .slice(before.length)
      .forEach((item, index) => fieldsOf(item, `${place}[${before.length + index}]`, holderKey, out, true));
    return;
  }
  if (!isObject(before) || !isObject(after)) return;
  for (const [key, value] of Object.entries(after)) {
    if (!Object.hasOwn(before, key)) {
      out.push({ field: key, value, holder: kindOf(after, holderKey), place, inverted: after.MaskInverted });
    } else {
      additions(before[key], value, place === "" ? key : `${place}.${key}`, key, out);
    }
  }
}

const found = new Map();
for (const target of process.argv.slice(2)) {
  for (const file of runFiles(target)) {
    let data;
    try {
      data = JSON.parse(fs.readFileSync(file, "utf8"));
    } catch {
      continue;
    }
    const seen = [];
    snapshots(data, undefined, undefined, seen);
    const last = new Map();
    for (const snapshot of seen) {
      const previous = last.get(snapshot.photo);
      last.set(snapshot.photo, snapshot);
      if (!previous) continue;
      for (const entry of snapshot.entries) {
        if (entry.CorrectionID === undefined) continue;
        const was = previous.entries.find((candidate) => candidate.CorrectionID === entry.CorrectionID);
        const added = [];
        let state = "new";
        if (isObject(was)) {
          state = keepsValues(was, entry) ? "kept" : "changed";
          additions(was, entry, "", null, added);
        } else {
          fieldsOf(entry, "", null, added);
        }
        for (const addition of added) {
          const listed = addition.appended ? `${state}, appended child` : state;
          if (typeof addition.value === "object" && addition.value !== null && (state === "new" || addition.appended))
            continue;
          const key = `${listed}\t${addition.holder}\t${addition.field}`;
          const row = found.get(key) ?? { count: 0, examples: [] };
          row.count += 1;
          if (row.examples.length < 3)
            row.examples.push({
              file: path.basename(file),
              between: `${previous.label} -> ${snapshot.label}`,
              photo: snapshot.photo,
              place: addition.place,
              value: addition.value,
              inverted: addition.inverted,
            });
          found.set(key, row);
        }
      }
    }
  }
}

for (const [key, row] of [...found.entries()].sort()) {
  console.log(`${key}\t${row.count}`);
  for (const example of row.examples) console.log(`    ${JSON.stringify(example)}`);
}
