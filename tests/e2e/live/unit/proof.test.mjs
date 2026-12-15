import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { createReport } from "../lib/proof.mjs";

for (const [form, argv] of [
  ["a separate value", (file) => ["node", "script.mjs", "--evidence", file]],
  ["an equals sign", (file) => ["node", "script.mjs", `--evidence=${file}`]],
  ["the last of two options", (file) => ["node", "script.mjs", "--evidence", "ignored.json", `--evidence=${file}`]],
]) {
  test(`writes the evidence file given with ${form}`, () => {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), "proof-"));
    const file = path.join(folder, "evidence.json");
    const report = createReport("argv", argv(file));
    report.check("ran", true);
    assert.equal(JSON.parse(fs.readFileSync(file, "utf8")).checks[0].label, "ran");
    fs.rmSync(folder, { recursive: true });
  });
}

for (const [form, argv] of [
  ["an option without a value", ["node", "script.mjs", "--evidence"]],
  ["an option whose value is not a string", ["node", "script.mjs", "--evidence", undefined]],
]) {
  test(`writes no evidence file given ${form}`, () => {
    const report = createReport("argv", argv);
    assert.equal(report.check("ran", true), true);
    assert.equal(report.preview("x", { jpeg: "AA==" }), null);
  });
}
