import { randomFillSync } from "node:crypto";

const SUCCESS = 0;
const EBADF = 8;

class Exit extends Error {
  constructor(readonly code: number) {
    super(`exit ${code}`);
  }
}

export interface CommandRun {
  code: number;
  stdout: Buffer;
  stderr: string;
}

export function runWasiCommand(module: WebAssembly.Module, args: readonly string[], stdin: Uint8Array): CommandRun {
  const encoded = args.map((arg) => Buffer.from(`${arg}\0`));
  const out: Buffer[] = [];
  const err: Buffer[] = [];
  let memory: WebAssembly.Memory | undefined;
  let readAt = 0;
  const buffer = () => {
    if (!memory) throw new Error("The WASI command has no memory.");
    return memory.buffer;
  };
  const view = () => new DataView(buffer());
  const bytes = () => new Uint8Array(buffer());
  const iovecs = (pointer: number, count: number) =>
    Array.from({ length: count }, (_, i) => ({
      at: view().getUint32(pointer + i * 8, true),
      length: view().getUint32(pointer + i * 8 + 4, true),
    }));
  const wasi = {
    args_sizes_get(countPointer: number, sizePointer: number) {
      view().setUint32(countPointer, encoded.length, true);
      view().setUint32(
        sizePointer,
        encoded.reduce((total, arg) => total + arg.length, 0),
        true,
      );
      return SUCCESS;
    },
    args_get(argvPointer: number, bufferPointer: number) {
      let at = bufferPointer;
      encoded.forEach((arg, i) => {
        view().setUint32(argvPointer + i * 4, at, true);
        bytes().set(arg, at);
        at += arg.length;
      });
      return SUCCESS;
    },
    environ_sizes_get(countPointer: number, sizePointer: number) {
      view().setUint32(countPointer, 0, true);
      view().setUint32(sizePointer, 0, true);
      return SUCCESS;
    },
    environ_get: () => SUCCESS,
    random_get(pointer: number, length: number) {
      randomFillSync(bytes(), pointer, length);
      return SUCCESS;
    },
    fd_write(fd: number, iovs: number, count: number, writtenPointer: number) {
      if (fd !== 1 && fd !== 2) return EBADF;
      let total = 0;
      for (const { at, length } of iovecs(iovs, count)) {
        (fd === 1 ? out : err).push(Buffer.from(bytes().slice(at, at + length)));
        total += length;
      }
      view().setUint32(writtenPointer, total, true);
      return SUCCESS;
    },
    fd_read(fd: number, iovs: number, count: number, readPointer: number) {
      if (fd !== 0) return EBADF;
      let total = 0;
      for (const { at, length } of iovecs(iovs, count)) {
        const chunk = stdin.subarray(readAt, readAt + length);
        bytes().set(chunk, at);
        readAt += chunk.length;
        total += chunk.length;
        if (chunk.length < length) break;
      }
      view().setUint32(readPointer, total, true);
      return SUCCESS;
    },
    proc_exit(code: number) {
      throw new Exit(code);
    },
  };
  const instance = new WebAssembly.Instance(module, { wasi_snapshot_preview1: wasi });
  memory = instance.exports.memory as WebAssembly.Memory;
  let code = 0;
  try {
    (instance.exports._start as () => void)();
  } catch (error) {
    if (!(error instanceof Exit)) {
      const stderr = Buffer.concat(err).toString("utf8").trim();
      throw new Error(stderr || (error instanceof Error ? error.message : String(error)), { cause: error });
    }
    code = error.code;
  }
  return { code, stdout: Buffer.concat(out), stderr: Buffer.concat(err).toString("utf8") };
}
