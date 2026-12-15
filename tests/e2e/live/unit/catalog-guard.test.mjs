import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { test } from "node:test";
import {
  assertThrowawayCatalog,
  isRealCatalog,
  isThrowawayCatalog,
  parseOpenCatalogs,
  lightroomPid,
} from "../lib/catalog-guard.mjs";
import { startSessionWhenPluginAnswers } from "../lib/catalog-setup.mjs";
import { McpSession, PluginNotReady } from "../lib/mcp.mjs";
import { LIGHTROOM_PROCESS_NAME, THROWAWAY_CATALOG_ENV, THROWAWAY_MARKER_FILE } from "../lib/paths.mjs";
import { fakeServerBin } from "./fake-server.mjs";
import { unreachableOwnerMessage } from "../../../../server/dist/bridge/bridge.js";
import { refusedResponse } from "../../../../server/dist/tools/tool-result.js";

const HOME = path.resolve("/Users/tester");
const REAL = path.join(HOME, "Pictures", "Lightroom", "Lightroom Catalog.lrcat");
const THROWAWAY = path.join(HOME, "Documents", "lragent-live-1", "lragent-live-1.lrcat");
const markerFor = (catalog) => path.join(path.dirname(catalog), THROWAWAY_MARKER_FILE);
const options = (extra = {}) => ({ home: HOME, environment: {}, fileExists: () => false, ...extra });

test("the real catalog is recognised, also with different case and nested copies", () => {
  assert.equal(isRealCatalog(REAL, HOME), true);
  assert.equal(isRealCatalog(REAL.toUpperCase(), HOME), true);
  assert.equal(isRealCatalog(path.join(HOME, "Pictures", "Lightroom", "Backups", "x.lrcat"), HOME), true);
  assert.equal(isRealCatalog(THROWAWAY, HOME), false);
  assert.equal(isRealCatalog(path.join(HOME, "Pictures", "LightroomOther", "a.lrcat"), HOME), false);
});

test("relative segments cannot smuggle the real catalog past the check", () => {
  const sneaky = path.join(HOME, "Documents", "..", "Pictures", "Lightroom", "Lightroom Catalog.lrcat");
  assert.equal(isRealCatalog(sneaky, HOME), true);
});

test("open catalogs are parsed from lsof field output and sidecar files are ignored", () => {
  const output = [
    "p123",
    "fcwd",
    "n/",
    "f20",
    `n${THROWAWAY}`,
    `n${THROWAWAY}-wal`,
    `n${THROWAWAY}-shm`,
    `n${path.dirname(THROWAWAY)}/lragent-live-1.lrcat-data/LOG`,
    `n${THROWAWAY}`,
  ].join("\n");
  assert.deepEqual(parseOpenCatalogs(output), [THROWAWAY]);
});

test("a catalog is throwaway only with its marker file or an explicit environment declaration", () => {
  assert.equal(isThrowawayCatalog(THROWAWAY, options()), false);
  assert.equal(isThrowawayCatalog(THROWAWAY, options({ fileExists: (file) => file === markerFor(THROWAWAY) })), true);
  assert.equal(isThrowawayCatalog(THROWAWAY, options({ environment: { [THROWAWAY_CATALOG_ENV]: THROWAWAY } })), true);
  assert.equal(
    isThrowawayCatalog(THROWAWAY, options({ environment: { [THROWAWAY_CATALOG_ENV]: "/elsewhere.lrcat" } })),
    false,
  );
});

test("a marker beside the real catalog never makes it throwaway", () => {
  const withMarker = options({ fileExists: () => true, environment: { [THROWAWAY_CATALOG_ENV]: REAL } });
  assert.equal(isThrowawayCatalog(REAL, withMarker), false);
});

test("the guard refuses the real catalog, an unmarked catalog, none and several", () => {
  assert.throws(() => assertThrowawayCatalog([REAL], options({ fileExists: () => true })), /real catalog/);
  assert.throws(() => assertThrowawayCatalog([THROWAWAY], options()), /not a throwaway catalog/);
  assert.throws(() => assertThrowawayCatalog([], options()), /exactly one/);
  assert.throws(() => assertThrowawayCatalog([THROWAWAY, REAL], options({ fileExists: () => true })), /exactly one/);
});

test("the guard returns the throwaway catalog path when it is marked", () => {
  assert.equal(assertThrowawayCatalog([THROWAWAY], options({ fileExists: () => true })), THROWAWAY);
});

test("Lightroom PID uses executable identity instead of AdobeIPCBroker launched-by arguments", () => {
  const pid = lightroomPid((command, args) => {
    assert.equal(command, "ps");
    assert.deepEqual(args, ["-axo", "pid=,comm="]);
    return [
      "81947 /Applications/Adobe Lightroom Classic/Adobe Lightroom Classic.app/Contents/Frameworks/AdobeIPCBroker.app/Contents/MacOS/AdobeIPCBroker",
      "84715 /Applications/Adobe Lightroom Classic/Adobe Lightroom Classic.app/Contents/MacOS/Adobe Lightroom Classic",
    ].join("\n");
  });

  assert.equal(pid, 84715);
});

test("multiple Lightroom executables do not select an arbitrary catalog owner", () => {
  const pid = lightroomPid(() =>
    [
      "100 /Applications/LrA.app/Contents/MacOS/Adobe Lightroom Classic",
      "200 /Applications/LrB.app/Contents/MacOS/Adobe Lightroom Classic",
    ].join("\n"),
  );

  assert.equal(pid, null);
});

test("no Lightroom executable or process-query failure reports no catalog owner", () => {
  assert.equal(
    lightroomPid(() => "81947 /Applications/AdobeIPCBroker"),
    null,
  );
  assert.equal(
    lightroomPid(() => {
      throw new Error("process query denied");
    }),
    null,
  );
});

test("the runner's mutating modes refuse before starting a server when the open catalog has no throwaway marker", () => {
  const runner = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..", "mcp-runner.mjs");
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "lragent-runner-guard-"));
  try {
    const bin = path.join(root, "bin");
    const catalog = path.join(root, "unmarked", "Unmarked.lrcat");
    fs.mkdirSync(bin);
    fs.writeFileSync(
      path.join(bin, "ps"),
      `#!/bin/sh\necho "4242 /Applications/X.app/Contents/MacOS/${LIGHTROOM_PROCESS_NAME}"\n`,
      { mode: 0o755 },
    );
    fs.writeFileSync(path.join(bin, "lsof"), `#!/bin/sh\necho "p4242"\necho "n${catalog}"\n`, { mode: 0o755 });
    for (const mode of ["write", "develop", "export", "preset-roundtrip", "all"]) {
      const result = spawnSync(process.execPath, [runner, mode], {
        encoding: "utf8",
        timeout: 20_000,
        env: { PATH: bin, HOME: root, LIGHTROOM_AGENT_READ_ONLY: "true" },
      });
      assert.match(
        `${result.stdout}${result.stderr}`,
        /refusing to run: .*Unmarked\.lrcat is not a throwaway catalog/,
        mode,
      );
      assert.notEqual(result.status, 0, mode);
    }
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

function catalogsDuringStart(t, { personalFromStart }) {
  const { root, bin } = fakeServerBin(t, {
    ps: `#!/bin/sh\necho "4242 /Applications/X.app/Contents/MacOS/${LIGHTROOM_PROCESS_NAME}"\n`,
  });
  const answered = path.join(root, "answered");
  const calls = path.join(root, "calls");
  const throwaway = path.join(root, "throwaway", "Throwaway.lrcat");
  const personal = path.join(root, "personal", "Personal.lrcat");
  fs.mkdirSync(path.dirname(throwaway));
  fs.writeFileSync(markerFor(throwaway), JSON.stringify({ fixtures: {} }));
  const switched = personalFromStart ? "true" : `[ -f "${answered}" ]`;
  fs.writeFileSync(
    path.join(bin, "lsof"),
    `#!/bin/sh\necho "p4242"\nif ${switched}; then echo "n${personal}"; else echo "n${throwaway}"; fi\n`,
    { mode: 0o755 },
  );
  const run = (args) =>
    spawnSync(process.execPath, args, {
      encoding: "utf8",
      timeout: 20_000,
      env: {
        PATH: bin,
        HOME: root,
        FAKE_SERVER_BEHAVIOUR: "accepts",
        FAKE_SERVER_ANSWERED: answered,
        FAKE_SERVER_CALLS: calls,
      },
    });
  const sent = () => (fs.existsSync(calls) ? fs.readFileSync(calls, "utf8").split("\n").filter(Boolean) : []);
  return { run, sent };
}

const REFUSED = /refusing to run: .*Personal\.lrcat is not a throwaway catalog/;
const openLiveSessionScript = [
  "--input-type=module",
  "-e",
  `import { openLiveSession } from ${JSON.stringify(new URL("../lib/live-catalog.mjs", import.meta.url).href)};
   const { session } = await openLiveSession();
   await session.stop();
   console.log("opened");`,
];

test("a live session refuses a personal catalog open at start before it starts a server", (t) => {
  const { run, sent } = catalogsDuringStart(t, { personalFromStart: true });
  const result = run(openLiveSessionScript);
  assert.match(`${result.stdout}${result.stderr}`, REFUSED);
  assert.notEqual(result.status, 0);
  assert.deepEqual(sent(), []);
});

test("a live session checks the open catalog again after the plug-in answers, so a switch while it waits is refused", (t) => {
  const { run, sent } = catalogsDuringStart(t, { personalFromStart: false });
  const result = run(openLiveSessionScript);
  assert.match(`${result.stdout}${result.stderr}`, REFUSED);
  assert.notEqual(result.status, 0);
  assert.deepEqual(sent(), ["started", "list_collections"]);
});

test("the runner's writing modes check the open catalog again after the plug-in answers, before any write", (t) => {
  const { run, sent } = catalogsDuringStart(t, { personalFromStart: false });
  const runner = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..", "mcp-runner.mjs");
  const result = run([runner, "write"]);
  assert.match(`${result.stdout}${result.stderr}`, REFUSED);
  assert.notEqual(result.status, 0);
  assert.deepEqual(sent(), ["started", "list_collections"]);
});

const BUILD_REFUSAL =
  '{"outcome":"failed","error":"Lightroom has loaded a different plug-in build (loaded: version 0.8.1, build 1111111111111111)."}';

function adoption(t, switchWhen, behaviour = "accepts") {
  const { root, bin } = fakeServerBin(t, {
    ps: `#!/bin/sh\necho "4242 /Applications/X.app/Contents/MacOS/${LIGHTROOM_PROCESS_NAME}"\n`,
    osascript: `#!/bin/sh\necho "${LIGHTROOM_PROCESS_NAME}"\n`,
  });
  const calls = path.join(root, "calls");
  const adopted = path.join(root, "adopted", "Adopted.lrcat");
  const other = path.join(root, "other", "Other.lrcat");
  const fixture = path.join(root, "fixture.jpg");
  fs.mkdirSync(path.dirname(adopted));
  fs.writeFileSync(fixture, "jpeg");
  const switchAfter = { never: "", readiness: "list_collections", search: "search_photos" }[switchWhen];
  fs.writeFileSync(
    path.join(bin, "lsof"),
    [
      "#!/bin/sh",
      'echo "p4242"',
      `if [ -f "${calls}" ]; then while IFS= read -r line; do [ "$line" = "${switchAfter}" ] && { echo "n${other}"; exit 0; }; done < "${calls}"; fi`,
      `echo "n${adopted}"`,
    ].join("\n") + "\n",
    { mode: 0o755 },
  );
  const setup = new URL("../lib/catalog-setup.mjs", import.meta.url).href;
  const result = spawnSync(
    process.execPath,
    [
      "--input-type=module",
      "-e",
      `import { adoptableOpenCatalog, setUpCatalog } from ${JSON.stringify(setup)};
       await setUpCatalog(adoptableOpenCatalog(), [{ key: "fixture", source: ${JSON.stringify(fixture)} }], { adopt: true });`,
    ],
    {
      encoding: "utf8",
      timeout: 20_000,
      env: {
        PATH: bin,
        HOME: root,
        FAKE_SERVER_BEHAVIOUR: behaviour,
        FAKE_SERVER_REFUSAL: BUILD_REFUSAL,
        FAKE_SERVER_CALLS: calls,
        FAKE_SERVER_REPLIES: JSON.stringify({
          search_photos: [{ photos: [] }],
          import_photos: [{ imported: [{ path: fixture, photo_id: "41" }] }],
        }),
      },
    },
  );
  return {
    output: `${result.stdout}${result.stderr}`,
    status: result.status,
    sent: fs.existsSync(calls) ? fs.readFileSync(calls, "utf8").split("\n").filter(Boolean) : [],
    marker: fs.existsSync(markerFor(adopted)) ? JSON.parse(fs.readFileSync(markerFor(adopted), "utf8")) : null,
    copied: fs.existsSync(path.join(path.dirname(adopted), "images")),
  };
}

for (const { switchWhen, sent } of [
  { switchWhen: "readiness", sent: ["started", "list_collections"] },
  { switchWhen: "search", sent: ["started", "list_collections", "search_photos"] },
]) {
  test(`adopting the open catalog writes no marker and imports nothing when another catalog opens after the ${switchWhen === "readiness" ? "plug-in answers" : "adoption search"}`, (t) => {
    const result = adoption(t, switchWhen);
    assert.match(result.output, /refusing to run: expected .*Adopted\.lrcat open in Lightroom, found .*Other\.lrcat/);
    assert.notEqual(result.status, 0);
    assert.deepEqual(result.sent, sent);
    assert.equal(result.marker, null);
    assert.equal(result.copied, false);
  });
}

test("adopting the open catalog writes the marker and imports when the catalog stays open", (t) => {
  const result = adoption(t, "never");
  assert.equal(result.status, 0, result.output);
  assert.deepEqual(result.sent, ["started", "list_collections", "search_photos", "import_photos"]);
  assert.equal(result.marker.fixtures.fixture.id, "41");
  assert.equal(result.marker.fixtures.fixture.file, "fixture.jpg");
});

for (const { behaviour, refusal } of [
  { behaviour: "refuses", refusal: "Lightroom has loaded a different plug-in build" },
  { behaviour: "errors", refusal: "-32603" },
]) {
  test(`setting up a catalog stops at once when the server ${behaviour === "refuses" ? "refuses to reach the plug-in" : "answers a JSON-RPC error"}`, (t) => {
    const result = adoption(t, "never", behaviour);
    assert.deepEqual(result.sent, ["started", "list_collections"]);
    assert.notEqual(result.status, 0);
    assert.ok(result.output.includes("the server refused to reach the plugin"), result.output);
    assert.ok(result.output.includes(refusal), result.output);
    assert.equal(result.marker, null);
  });
}

async function settingUp(t, start) {
  const { bin } = fakeServerBin(t, { osascript: `#!/bin/sh\necho "${LIGHTROOM_PROCESS_NAME}"\n` });
  const savedPath = process.env.PATH;
  process.env.PATH = bin;
  t.after(() => (process.env.PATH = savedPath));
  const events = [];
  t.mock.method(McpSession.prototype, "start", async function () {
    events.push("start");
    await start.call(this, events.filter((event) => event === "start").length);
    return this;
  });
  t.mock.method(McpSession.prototype, "stop", async () => events.push("stop"));
  t.mock.timers.enable({ apis: ["setTimeout", "Date"] });
  let settled;
  startSessionWhenPluginAnswers(() => events.push("catalog checked")).then(
    (session) => (settled = { session }),
    (error) => (settled = { error }),
  );
  while (!settled) {
    await new Promise((resolve) => setImmediate(resolve));
    t.mock.timers.tick(500);
  }
  return { ...settled, events };
}

test("setting up a catalog starts a new session after the plug-in did not answer in time", async (t) => {
  const { session, error, events } = await settingUp(t, async (starts) => {
    if (starts === 1) {
      throw new PluginNotReady("plugin did not answer within 30s; last answer: Lightroom plugin not connected");
    }
  });

  assert.ok(session instanceof McpSession, error?.message);
  assert.deepEqual(events, ["catalog checked", "start", "stop", "catalog checked", "start", "catalog checked"]);
});

test("setting up a catalog closes the session and stops at the owner refusal the server answers after its 10 s wait for a role", async (t) => {
  const refusal = unreachableOwnerMessage(4242);
  const { error, events } = await settingUp(t, async function () {
    this.send = (message) => {
      const reply = {
        jsonrpc: "2.0",
        id: message.id,
        result: refusedResponse(refusal),
      };
      setTimeout(() => this.onStdout(`${JSON.stringify(reply)}\n`), 10_000);
    };
    await this.waitUntilPluginAnswers();
  });

  assert.ok(
    error?.message.includes(
      `the server refused to reach the plugin: ${JSON.stringify({ outcome: "failed", error: refusal })}`,
    ),
    error?.message,
  );
  assert.deepEqual(events, ["catalog checked", "start", "stop"]);
});
