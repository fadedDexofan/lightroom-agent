import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { batchReply, reasonOf, type InputBatch } from "./input-batch.js";
import type { PluginReply } from "./tool-result.js";

export interface WrittenFile {
  path: string;
  bytes: number;
}

const TEMPORARY_FOLDER_PREFIX = "lightroom-agent-";

const errorOf = (promise: Promise<void>) =>
  promise.then(
    () => undefined,
    (error: unknown) => error,
  );

export class BulkFolder {
  readonly #named: string | undefined;
  #made: Promise<string> | undefined;
  #madePath: string | undefined;
  #written = 0;
  readonly #incomplete: string[] = [];

  private constructor(named: string | undefined) {
    this.#named = named;
  }

  static async open(named: string | undefined): Promise<BulkFolder> {
    if (named !== undefined) {
      const found = await fs.stat(named).catch((error: unknown) => {
        if ((error as NodeJS.ErrnoException).code === "ENOENT") return undefined;
        throw error;
      });
      if (found && !found.isDirectory()) throw new Error(`${named} is not a folder`);
    }
    return new BulkFolder(named);
  }

  folder(): Promise<string> {
    const named = this.#named;
    this.#made ??= (
      named === undefined
        ? fs.mkdtemp(path.join(os.tmpdir(), TEMPORARY_FOLDER_PREFIX))
        : fs.mkdir(named, { recursive: true }).then(() => named)
    ).then((made) => (this.#madePath = made));
    return this.#made;
  }

  async write(stem: string, extension: string, content: Buffer): Promise<WrittenFile> {
    const folder = await this.folder();
    for (let copy = 1; ; copy++) {
      const file = path.join(folder, `${copy === 1 ? stem : `${stem}-${copy}`}.${extension}`);
      const handle = await fs.open(file, "wx").catch((error: unknown) => {
        if ((error as NodeJS.ErrnoException).code === "EEXIST") return undefined;
        throw error;
      });
      if (!handle) continue;
      const writing = await errorOf(handle.writeFile(content));
      const closing = await errorOf(handle.close());
      const failure = writing ?? closing;
      if (failure !== undefined) throw await this.#withoutIncomplete(file, failure);
      this.#written++;
      return { path: file, bytes: content.length };
    }
  }

  async dropIfUnused(): Promise<string[]> {
    const made = this.#madePath;
    if (this.#named !== undefined || made === undefined || this.#written > 0) return [];
    try {
      await fs.rmdir(made);
      return [];
    } catch (error) {
      return [`Could not remove the empty folder ${made}: ${reasonOf(error)}`];
    }
  }

  async reply(batch: InputBatch, data: unknown): Promise<PluginReply> {
    const reply = batchReply({ ...batch, warnings: [...batch.warnings, ...(await this.dropIfUnused())] }, data);
    return this.#incomplete.length ? { result: { ...reply.result, written: [...this.#incomplete] } } : reply;
  }

  async #withoutIncomplete(file: string, failure: unknown): Promise<Error> {
    try {
      await fs.unlink(file);
      return failure instanceof Error ? failure : new Error(String(failure));
    } catch (error) {
      this.#incomplete.push(file);
      return new Error(`${reasonOf(failure)}; the incomplete file ${file} may remain: ${reasonOf(error)}`);
    }
  }
}
