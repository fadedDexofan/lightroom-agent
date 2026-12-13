export const INSTALL_FOCUS_COMMAND = "lightroom-agent install-focus";

interface StoredBox {
  frame_size: [number, number];
  bounds: [number, number, number, number];
}

type Registration<T> = { stored: T } | { absent: "unregistered_crop" };

export interface FocusSource {
  path: string;
  orientation: string;
}

export type FocusAnswer =
  | ({ kind: "assessed"; subject: "bird" | "person"; blur_on_edges: number } & (
      | ({ reading: "eye" } & Registration<StoredBox & { eye: [number, number] }>)
      | ({ reading: "subject" } & Registration<StoredBox>)
    ))
  | { kind: "not_assessed"; reason: "no_subject" }
  | { kind: "not_assessed"; reason: "undecodable"; detail: string }
  | { kind: "failed"; reason: string };

export interface FocusSession {
  assess(source: FocusSource, timeoutMs: number): Promise<FocusAnswer>;
  stop(): void;
}

export interface FocusWorker {
  start(timeoutMs: number): Promise<FocusSession>;
}

export class FocusUnavailable extends Error {
  constructor(reason: string, remedy: "install" | "reinstall") {
    super(
      `${reason}. ${remedy === "install" ? "Install" : "Reinstall"} it with \`${INSTALL_FOCUS_COMMAND}\`, then call again.`,
    );
  }
}

export class FocusWorkerLost extends Error {
  readonly timedOut: boolean;

  constructor(cause: string, timedOut: boolean) {
    super(cause);
    this.timedOut = timedOut;
  }
}
