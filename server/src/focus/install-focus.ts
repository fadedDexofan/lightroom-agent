import { createHash } from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { VERSION } from "../version.js";
import { recoverInterruptedSwap, stagingFolderOf, swapIntoPlace } from "../install/folder-swap.js";
import { FOCUS_RELEASE } from "./focus-release.js";
import { focusFolder, workerAsset } from "./focus-component.js";

const DOWNLOAD_SECONDS = 300;

async function download(name: string): Promise<Buffer> {
  const url = `${FOCUS_RELEASE.downloads}/v${VERSION}/${name}`;
  const response = await fetch(url, { signal: AbortSignal.timeout(DOWNLOAD_SECONDS * 1000) });
  if (!response.ok) throw new Error(`${url} answered ${response.status} ${response.statusText}`);
  return Buffer.from(await response.arrayBuffer());
}

function checksumsOf(text: string): Map<string, string> {
  return new Map(
    text.split("\n").flatMap((line) => {
      const entry = /^([0-9a-f]{64}) {2}(.+)$/.exec(line);
      return entry ? [[entry[2], entry[1]] as const] : [];
    }),
  );
}

export async function installFocus(): Promise<string> {
  const worker = workerAsset();
  const { checksums, licences, source, models } = FOCUS_RELEASE;
  const folder = focusFolder();
  const live = recoverInterruptedSwap(folder, (aside) => fs.existsSync(aside));
  const sums = checksumsOf((await download(checksums)).toString("utf8"));
  const staging = stagingFolderOf(folder);
  fs.mkdirSync(staging, { recursive: true });
  try {
    for (const name of [worker, ...models, ...Object.values(licences), source]) {
      const expected = sums.get(name);
      if (expected === undefined) throw new Error(`${checksums} of release v${VERSION} lists no ${name}`);
      const bytes = await download(name);
      const actual = createHash("sha256").update(bytes).digest("hex");
      if (actual !== expected) {
        throw new Error(
          `${name} does not match its checksum: ${checksums} lists ${expected}, the download is ${actual}`,
        );
      }
      fs.writeFileSync(path.join(staging, name), bytes);
    }
    fs.chmodSync(path.join(staging, worker), 0o755);
    if (fs.existsSync(folder)) swapIntoPlace(staging, folder);
    else fs.renameSync(staging, folder);
  } finally {
    fs.rmSync(staging, { recursive: true, force: true });
  }
  return (
    `Installed the focus worker ${VERSION} and its models in ${folder}. ` +
    `Licences: the worker's own code is MIT and it links rawler under LGPL-2.1 (${licences.worker}); ` +
    `the bird models are AGPL-3.0 (${licences.models}) and YuNet is MIT (${licences.yunet}); ${source} links their sources.` +
    (live.length === 0
      ? ""
      : ` Left the folders of another installer that is still running: ${live
          .map(({ folder: leftover, pid }) => `${leftover} (pid ${pid})`)
          .join(", ")}.`)
  );
}
