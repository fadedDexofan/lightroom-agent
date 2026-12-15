import { type Dispatcher, PluginNotSentError } from "./dispatcher.js";
import { BUILD_FIELDS, identityIn, sameIdentity, type BuildIdentity } from "./build-identity.js";
import type { PluginIdentity } from "./contract-lua.js";

/**
 * Whether the plugin is actually answering, as opposed to merely accepting TCP
 * connections.
 *
 * The plugin serves one client per port. A second bridge still connects
 * successfully -- the kernel accepts, the plugin never reads -- so socket state
 * alone reports "ready" while every request sits unanswered until it times out
 * (issue 215). Pings settle that question, so readiness follows the pings:
 *
 *   unknown      no ping has settled yet. A tool call waits for the in-flight
 *                probe rather than racing it, so no call is ever dispatched
 *                into a connection nobody is reading.
 *   responsive   a ping came back with the paired identity.
 *   refused      a ping returned an error. Calls get the plug-in's message
 *                until a later ping changes the verdict.
 *   unsent       a ping could not be sent, for example because the token
 *                was missing. Calls get the send error. The recovery timer
 *                and settled() retry the probe.
 *   unresponsive a ping timed out. Tool calls fail immediately with an
 *                explanation instead of burning the full request timeout each.
 *   incompatible a ping came back from a plug-in of another version or build
 *                than the server's bundled one. Tool calls fail immediately,
 *                naming both.
 */
export type PluginLivenessState =
  | { kind: "unknown" | "responsive" | "unresponsive" }
  | { kind: "incompatible"; identity: BuildIdentity }
  | { kind: "refused" | "unsent"; reason: string };

export const HEARTBEAT_INTERVAL_SECONDS = 30;

export interface LivenessOptions {
  dispatcher: Pick<Dispatcher, "call">;
  connected: () => boolean;
  reporter: { report(): void; clear(): void };
  heartbeatIntervalMs: number;
  heartbeatTimeoutMs: number;
  probeTimeoutMs: number;
  recoveryIntervalMs: number;
  plugin: PluginIdentity;
}

type PingAnswer =
  | { answered: false; unsent?: string }
  | { answered: true; refused: string }
  | { answered: true; identity: BuildIdentity };

export class PluginLiveness {
  private state: PluginLivenessState = { kind: "unknown" };
  private pending: Promise<void> | null = null;
  private resolvePending: (() => void) | null = null;
  private generation = 0;
  private heartbeat: NodeJS.Timeout | null = null;
  private recovery: NodeJS.Timeout | null = null;

  constructor(private readonly opts: LivenessOptions) {}

  start(): void {
    this.heartbeat = setInterval(() => {
      if (this.opts.connected()) this.check(this.opts.heartbeatTimeoutMs);
    }, this.opts.heartbeatIntervalMs);
  }

  stop(): void {
    if (this.heartbeat) clearInterval(this.heartbeat);
    this.heartbeat = null;
    this.stopRecovery();
  }

  check(timeoutMs = this.opts.probeTimeoutMs): void {
    if (this.pending) return;
    this.pending = new Promise<void>((resolve) => {
      this.resolvePending = resolve;
    });
    const token = this.generation;
    void this.ping(timeoutMs).then((answer) => this.settle(token, answer));
  }

  reset(): void {
    this.state = { kind: "unknown" };
    this.generation += 1;
    this.release();
    this.opts.reporter.clear();
    this.stopRecovery();
  }

  async settled(): Promise<void> {
    if (this.state.kind === "unsent") this.check();
    else if (this.state.kind !== "unknown") return;
    await this.pending;
  }

  admitted(): number | null {
    return this.state.kind === "responsive" ? this.generation : null;
  }

  connectionGeneration(): number {
    return this.generation;
  }

  incompatibility(): BuildIdentity | null {
    return this.state.kind === "incompatible" ? this.state.identity : null;
  }

  refusal(): string | null {
    return "reason" in this.state ? this.state.reason : null;
  }

  private settle(token: number, answer: PingAnswer): void {
    if (token !== this.generation) return;
    if (!answer.answered && !this.opts.connected()) {
      this.reset();
      return;
    }
    this.release();
    if (answer.answered) {
      if ("refused" in answer) this.state = { kind: "refused", reason: answer.refused };
      else
        this.state = sameIdentity(answer.identity, this.opts.plugin)
          ? { kind: "responsive" }
          : { kind: "incompatible", identity: answer.identity };
      this.opts.reporter.clear();
      this.stopRecovery();
      return;
    }
    if (answer.unsent !== undefined) {
      this.state = { kind: "unsent", reason: answer.unsent };
    } else {
      this.state = { kind: "unresponsive" };
      this.opts.reporter.report();
    }
    this.recovery ??= setInterval(() => this.check(), this.opts.recoveryIntervalMs);
  }

  private ping(timeoutMs: number): Promise<PingAnswer> {
    return this.opts.dispatcher.call("ping", {}, timeoutMs).then(
      (reply) => {
        if (reply.error !== undefined) return { answered: true, refused: reply.error };
        return { answered: true, identity: identityIn(reply.result?.data, BUILD_FIELDS) };
      },
      (error: unknown) =>
        error instanceof PluginNotSentError ? { answered: false, unsent: error.message } : { answered: false },
    );
  }

  private stopRecovery(): void {
    if (this.recovery) clearInterval(this.recovery);
    this.recovery = null;
  }

  private release(): void {
    const resolve = this.resolvePending;
    this.pending = null;
    this.resolvePending = null;
    resolve?.();
  }
}
