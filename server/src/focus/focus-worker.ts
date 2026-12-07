export const INSTALL_FOCUS_COMMAND = "lightroom-agent install-focus";

export type NotAssessedReason = "no_bird" | "no_confident_eye" | "undecodable";

export interface FocusSource {
  path: string;
  orientation: string;
}

export type FocusAnswer =
  | { kind: "assessed"; blurOnEdges: number }
  | { kind: "not_assessed"; reason: NotAssessedReason; detail?: string }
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
