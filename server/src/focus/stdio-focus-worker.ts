import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import { LineBuffer } from "../bridge/line-buffer.js";
import { VERSION } from "../version.js";
import {
  FocusUnavailable,
  FocusWorkerLost,
  type FocusAnswer,
  type FocusSession,
  type FocusWorker,
  type NotAssessedReason,
} from "./focus-worker.js";

export interface WorkerLaunch {
  command: string;
  args: readonly string[];
}

type WorkerStartup = { kind: "ready"; version: string } | { kind: "startup_failed"; message: string };

type WorkerReply =
  | { kind: "assessed"; blur_on_edges: number }
  | { kind: "not_assessed"; reason: NotAssessedReason; detail?: string }
  | { kind: "failed"; error: string; message: string };

const STDERR_TAIL_CHARACTERS = 2000;

interface Waiting {
  resolve: (line: string) => void;
  reject: (error: FocusWorkerLost) => void;
  timer: NodeJS.Timeout;
}

class WorkerProcess {
  private readonly child: ChildProcessWithoutNullStreams;
  private readonly lines: string[] = [];
  private waiting: Waiting | undefined;
  private ended: string | undefined;
  private stderr = "";

  constructor({ command, args }: WorkerLaunch) {
    this.child = spawn(command, args, { stdio: "pipe", windowsHide: true });
    const buffer = new LineBuffer();
    this.child.stdout.setEncoding("utf8");
    this.child.stdout.on("data", (chunk: string) => buffer.push(chunk, (line) => this.deliver(line)));
    this.child.stderr.setEncoding("utf8");
    this.child.stderr.on("data", (chunk: string) => {
      this.stderr = (this.stderr + chunk).slice(-STDERR_TAIL_CHARACTERS);
    });
    this.child.stdin.on("error", (error) => this.end(`its input closed: ${error.message}`));
    this.child.on("error", (error) => this.end(`it could not run: ${error.message}`));
    this.child.on("close", (code, signal) =>
      this.end(signal === null ? `it exited with status ${code}` : `it was ended by ${signal}`),
    );
  }

  next(timeoutMs: number): Promise<string> {
    const line = this.lines.shift();
    if (line !== undefined) return Promise.resolve(line);
    if (this.ended !== undefined) return Promise.reject(new FocusWorkerLost(this.ended, false));
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.waiting = undefined;
        this.child.kill("SIGKILL");
        reject(
          new FocusWorkerLost(`it gave no answer within ${(timeoutMs / 1000).toFixed(1)} s, so it was stopped`, true),
        );
      }, timeoutMs);
      this.waiting = { resolve, reject, timer };
    });
  }

  send(line: string): void {
    this.child.stdin.write(`${line}\n`);
  }

  close(): void {
    this.child.stdin.end();
  }

  private deliver(line: string): void {
    const waiting = this.waiting;
    if (waiting === undefined) {
      this.lines.push(line);
      return;
    }
    this.waiting = undefined;
    clearTimeout(waiting.timer);
    waiting.resolve(line);
  }

  private end(cause: string): void {
    if (this.ended !== undefined) return;
    const stderr = this.stderr.trim();
    this.ended = stderr === "" ? cause : `${cause}: ${stderr}`;
    const waiting = this.waiting;
    if (waiting === undefined) return;
    this.waiting = undefined;
    clearTimeout(waiting.timer);
    waiting.reject(new FocusWorkerLost(this.ended, false));
  }
}

function answerOf(line: string): FocusAnswer {
  const reply = JSON.parse(line) as WorkerReply;
  switch (reply.kind) {
    case "assessed":
      return { kind: "assessed", blurOnEdges: reply.blur_on_edges };
    case "not_assessed":
      return {
        kind: "not_assessed",
        reason: reply.reason,
        ...(reply.detail === undefined ? {} : { detail: reply.detail }),
      };
    case "failed":
      return { kind: "failed", reason: `${reply.error}: ${reply.message}` };
  }
}

async function startSession(launch: WorkerLaunch, timeoutMs: number): Promise<FocusSession> {
  const worker = new WorkerProcess(launch);
  try {
    const startup = JSON.parse(await worker.next(timeoutMs)) as WorkerStartup;
    if (startup.kind === "startup_failed") {
      throw new FocusUnavailable(`The focus worker could not start: ${startup.message}`, "reinstall");
    }
    if (startup.version !== VERSION) {
      throw new FocusUnavailable(
        `The installed focus worker is version ${startup.version} and this server is ${VERSION}`,
        "reinstall",
      );
    }
  } catch (error) {
    worker.close();
    if (error instanceof FocusWorkerLost) {
      throw new FocusUnavailable(`The focus worker did not start: ${error.message}`, "reinstall");
    }
    throw error;
  }
  return {
    assess: async (source, answerMs) => {
      worker.send(JSON.stringify({ path: source.path, orientation: source.orientation }));
      return answerOf(await worker.next(answerMs));
    },
    stop: () => worker.close(),
  };
}

export function stdioFocusWorker(launch: WorkerLaunch): FocusWorker {
  return { start: (timeoutMs) => startSession(launch, timeoutMs) };
}
