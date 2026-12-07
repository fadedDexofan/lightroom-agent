import fs from "node:fs";
import path from "node:path";
import { configDir } from "../bridge/config-dir.js";
import { FOCUS_RELEASE } from "./focus-release.js";
import { FocusUnavailable, type FocusWorker } from "./focus-worker.js";
import { stdioFocusWorker } from "./stdio-focus-worker.js";

export function focusFolder(): string {
  return path.join(configDir(), "focus");
}

export function workerAsset(): string {
  const host = `${process.platform}-${process.arch}`;
  const entry = FOCUS_RELEASE.platforms.find(({ platform }) => platform === host);
  if (entry === undefined) {
    const built = FOCUS_RELEASE.platforms.map(({ platform }) => platform).join(", ");
    throw new Error(`No focus worker is built for ${host}, only for ${built}`);
  }
  return entry.asset;
}

export function installedFocusWorker(): FocusWorker {
  return {
    start: async (timeoutMs) => {
      const folder = focusFolder();
      const command = path.join(folder, workerAsset());
      const args = FOCUS_RELEASE.models.map((model) => path.join(folder, model));
      const missing = [command, ...args].filter((file) => !fs.existsSync(file)).map((file) => path.basename(file));
      if (missing.length > 0) {
        throw new FocusUnavailable(
          `The focus component is not installed: ${folder} lacks ${missing.join(", ")}`,
          "install",
        );
      }
      return stdioFocusWorker({ command, args }).start(timeoutMs);
    },
  };
}
