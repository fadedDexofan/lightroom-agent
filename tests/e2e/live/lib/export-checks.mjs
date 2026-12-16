import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { BUNDLED_FIXTURES_DIR } from "./paths.mjs";

const portrait = path.join(BUNDLED_FIXTURES_DIR, "portrait_cc0.jpg");

export function createPresetFolder(root, name) {
  const first = fs.mkdirSync(root, { recursive: true });
  const directory = path.join(root, name);
  fs.mkdirSync(directory);
  function remove() {
    fs.rmdirSync(directory);
    if (first) {
      for (let folder = root; folder !== path.dirname(first); folder = path.dirname(folder)) {
        try {
          fs.rmdirSync(folder);
        } catch (error) {
          if (error.code === "ENOTEMPTY") break;
          throw error;
        }
      }
    }
  }
  return { directory, remove };
}

export async function checkOverwrite(session, root, preset) {
  const originals = path.join(root, "originals");
  fs.mkdirSync(originals);
  const files = ["first.jpg", "second.jpg"].map((name) => path.join(originals, name));
  for (const file of files) fs.copyFileSync(portrait, file);
  const imported = await session.toolOrThrow("import_photos", { source_path: originals });
  const photo_ids = imported.data.imported.map(({ photo_id }) => photo_id);
  assert.equal(photo_ids.length, 2);
  const link = path.join(root, "alias");
  fs.symlinkSync(originals, link, "dir");
  fs.writeFileSync(
    preset,
    `s = { title = "Alias", type = "Export", value = { format = "JPEG", export_destinationType = "specificFolder", export_destinationPathPrefix = ${JSON.stringify(link)} } }`,
    { flag: "wx" },
  );
  const expected = fs.readFileSync(portrait);
  const verifyOriginals = () => {
    for (const file of files) assert.ok(fs.readFileSync(file).equals(expected), "Changed original " + file);
  };
  const request = { photo_ids, on_existing: "overwrite", format: "jpeg" };
  for (const args of [
    { destination: link },
    { destination: "/System/Volumes/Data" + originals },
    { export_preset: preset },
    { destination: link, background: true },
  ]) {
    const answer = await session.tool("export_photos", { ...request, ...args });
    let reply = answer.envelope;
    if (args.background) {
      const job_id = answer.data.job_id;
      const deadline = Date.now() + 310000;
      while (true) {
        const { data } = await session.toolOrThrow("get_job", { job_id });
        if (data.state === "finished") {
          reply = data.result;
          break;
        }
        if (Date.now() > deadline) throw new Error(`Unfinished export job ${job_id}`);
        await sleep(250);
      }
    }
    console.log(args, reply);
    verifyOriginals();
    assert.equal(reply.outcome, "failed", JSON.stringify(reply));
    assert.deepEqual(
      reply.failed.map((item) => item.photo_id),
      photo_ids,
    );
    for (const item of reply.failed) assert.match(item.reason, /on_existing overwrite .*a folder of this catalog/);
  }
  const destination = path.join(root, "delivery");
  fs.mkdirSync(destination);
  fs.writeFileSync(path.join(destination, "first.jpg"), "old");
  const delivered = await session.toolOrThrow("export_photos", { ...request, destination });
  assert.equal(delivered.data.files.length, 2);
  for (const file of files) {
    const exported = path.join(destination, path.basename(file));
    assert.ok(delivered.data.files.some((row) => row.path === exported));
    assert.ok(fs.statSync(exported).size > 3);
  }
  verifyOriginals();
  const removed = await session.toolOrThrow("remove_photos_from_catalog", { photo_ids, confirm: true });
  assert.equal(removed.data.removed, 2);
}

export async function preparePreview(session, directory) {
  const root = fs.mkdtempSync(path.join(directory, "lragent-preview-"));
  const source_path = path.join(root, "portrait.jpg");
  fs.copyFileSync(portrait, source_path);
  const { data } = await session.toolOrThrow("import_photos", { source_path });
  const master = data.imported[0].photo_id;
  console.log("Disposable original", source_path, master);
  for (const role of ["Subject", "Upright"]) {
    const copy = await session.toolOrThrow("create_virtual_copies", {
      photo_ids: [master],
      copy_name: "LRAGENT preview " + role,
    });
    const id = copy.data.copies[0].copy_photo_id;
    console.log(role, id);
    if (role === "Subject")
      await session.toolOrThrow("create_mask", {
        photo_ids: [id],
        type: "subject",
        adjustments: { local_Exposure: -1 },
      });
  }
  console.log(
    `Build a Smart Preview for ${master}, leave it cold, then run export-presets.mjs --smart-preview ${master}`,
  );
}

export async function checkPreview(session, directory, master, destination) {
  const photo = await session.photoMetadata(master);
  const original = photo.path;
  const root = path.dirname(original);
  assert.equal(photo.is_virtual_copy, false);
  assert.equal(photo.photo_id, master);
  assert.equal(path.dirname(fs.realpathSync(root)), fs.realpathSync(directory));
  assert.match(path.basename(root), /^lragent-preview-[a-zA-Z0-9]{6}$/);
  assert.equal(path.basename(original), "portrait.jpg");
  const file = fs.openSync(original, fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW | fs.constants.O_NONBLOCK);
  try {
    assert.ok(fs.fstatSync(file).isFile() && fs.readFileSync(file).equals(fs.readFileSync(portrait)));
  } finally {
    fs.closeSync(file);
  }
  const roles = new Map();
  for (const id of photo.virtual_copy.copy_photo_ids) {
    const copy = await session.photoMetadata(id);
    assert.equal(copy.virtual_copy.master_photo_id, master);
    roles.set(copy.virtual_copy.copy_name, id);
  }
  const subject = roles.get("LRAGENT preview Subject");
  const upright = roles.get("LRAGENT preview Upright");
  assert.ok(subject && upright);
  const away = path.join(fs.mkdtempSync(path.join(root, "offline-")), "portrait.jpg");
  const ids = { photo_ids: [master] };
  function warned({ outcome, envelope }, id) {
    console.log(envelope);
    assert.equal(outcome, "done");
    const warning = envelope.warnings?.find(
      (text) => text.includes("Photo " + id + ":") && text.includes("Smart Preview"),
    );
    assert.ok(warning, "Missing Smart Preview warning for " + id);
    return warning;
  }
  function rendered(answer, routes) {
    console.log(answer.envelope);
    assert.equal(answer.outcome, "done");
    assert.equal(answer.data.photo_id, master);
    assert.ok(routes.includes(answer.data.route), "Unexpected route " + answer.data.route);
    assert.deepEqual(answer.data.left_on_photo, []);
    if (answer.data.route === "temporary_copy") warned(answer, master);
    assert.ok(answer.image);
  }
  function refused({ outcome, envelope }, id, reason) {
    console.log(envelope);
    assert.equal(outcome, "failed");
    if (envelope.failed) assert.equal(envelope.failed[0].photo_id, id);
    assert.match(envelope.failed?.[0].reason ?? envelope.error, reason);
  }
  const options = { timeoutMs: 310000 };
  console.log("Smart Preview evidence", { original, away, destination, master, subject, upright });
  fs.renameSync(original, away);
  try {
    rendered(await session.tool("render_photo", ids, options), ["private", "temporary_copy"]);
    const exported = await session.tool("export_photos", { ...ids, destination }, options);
    assert.match(warned(exported, master), /2560/);
    assert.equal(exported.data.files[0].photo_id, master);
    assert.ok(fs.statSync(exported.data.files[0].path).size > 0);
    const detail = await session.tool(
      "get_photo_detail",
      {
        ...ids,
        regions: [{ x: 0.4, y: 0.4, width: 0.05, height: 0.05 }],
      },
      options,
    );
    refused(detail, master, /Smart Preview/);
    rendered(await session.tool("render_photo", { ...ids, develop: { auto_tone: true } }, options), ["temporary_copy"]);
    const guided = await session.tool(
      "apply_guided_upright",
      {
        photo_ids: [upright],
        guides: [
          { start: { x: 0.27, y: 0.12 }, end: { x: 0.22, y: 0.88 } },
          { start: { x: 0.73, y: 0.12 }, end: { x: 0.78, y: 0.88 } },
        ],
      },
      options,
    );
    warned(guided, upright);
    assert.equal(guided.data.photo_id, upright);
    refused(
      await session.tool("get_subject_box", { photo_ids: [subject] }, options),
      subject,
      /The file could not be found/,
    );
  } finally {
    fs.linkSync(away, original);
    fs.unlinkSync(away);
    fs.rmdirSync(path.dirname(away));
  }
}

export async function checkOutputSettings(writePreset, exportTo) {
  writePreset("Default HDR", 'format = "JPEG", enableHDRDisplay = true', { plain: true });
  writePreset(
    "PQ",
    'format = "AVIF", enableHDRDisplay = true, export_colorSpace = "Rec2020_hdr", export_bitDepth = 10, maximumCompatibility = false',
    { plain: true },
  );
  writePreset("SDR", "enableHDRDisplay = false, export_bitDepth = 8");
  for (const [args, reason] of [
    [{ export_preset: "Default HDR", settings: { enableHDRDisplay: false } }, "HDR preset"],
    [{ export_preset: "PQ", format: "jpeg", settings: { enableHDRDisplay: false } }, "HDR preset"],
    [{ format: "png", quality: 80 }, "quality"],
    [{ format: "original", width: 120 }, "width"],
  ]) {
    const { result, files } = await exportTo(args);
    console.log(args, result.envelope, files);
    assert.equal(result.outcome, "failed");
    assert.ok(result.envelope.error.includes(reason), reason);
    assert.deepEqual(files, []);
  }
  const sdr = await exportTo({ export_preset: "SDR" });
  assert.equal(sdr.result.outcome, "done");
  assert.equal(sdr.files.length, 1);
}
