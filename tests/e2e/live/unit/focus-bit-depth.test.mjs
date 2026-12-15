import assert from "node:assert/strict";
import { test } from "node:test";
import { checkFocus } from "../focus-bit-depth.mjs";

const eye = { x: 0.3, y: 0.4 };
const ranked = { photo_id: "1", reading: "eye", blur_on_edges: 0.6, rank: 1, size: 1, subject: { kind: "bird", eye } };
const reference = [{ photo_id: "1", kind: "bird", eye, blur_on_edges: 0.6, rank: 1, size: 1 }];
const noSubject = { photo_id: "2", reason: "no_subject" };

function check(rows, unranked, outcome = "done") {
  const checks = [];
  const report = { check: (label, passed, detail) => checks.push({ label, passed, detail }) };
  const envelope = { outcome, data: { bursts: [{ ranked: rows, not_assessed: unranked }] } };
  checkFocus(report, envelope, reference, ["2"]);
  assert.deepEqual(checks[0].detail.envelope, envelope);
  return checks.every(({ passed }) => passed);
}

test("the focus check accepts a matching reference and a reason or a measured subject", () => {
  assert.ok(check([ranked], [noSubject]));
  assert.ok(check([ranked, { photo_id: "2", reading: "subject", blur_on_edges: 0.4 }], []));
});

for (const [label, patch] of [
  ["shifted eye", { subject: { kind: "bird", eye: { x: 0.31, y: 0.4 } } }],
  ["changed blur", { blur_on_edges: 0.61 }],
  ["changed rank", { rank: 2 }],
  ["changed burst size", { size: 2 }],
  ["changed detection", { subject: { kind: "person", eye } }],
]) {
  test(`the focus check catches a ${label}`, () => assert.equal(check([{ ...ranked, ...patch }], [noSubject]), false));
}

test("every requested original needs exactly one result with a positive fixture score or a reason", () => {
  assert.equal(check([ranked], []), false);
  assert.equal(check([ranked], [noSubject, noSubject]), false);
  assert.equal(check([ranked], [{ photo_id: "2" }]), false);
  assert.equal(check([ranked, { photo_id: "2", reading: "subject", blur_on_edges: 0 }], []), false);
  assert.equal(check([], [noSubject, { photo_id: "1", reason: "no_subject" }]), false);
  assert.equal(check([ranked], [noSubject], "partial"), false);
});
