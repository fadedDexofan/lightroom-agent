import { BrokerClient, BrokerServer, type ToolCaller } from "./broker.js";
import { PairingLost } from "./plugin-pairing.js";
import type { ServerIdentity } from "./server-identity.js";
import { LockHeldError, type InstanceLock } from "./instance-lock.js";
import type { CallOptions } from "./dispatcher.js";
import { refusedResponse, type ToolResponse } from "../tools/tool-result.js";
import { Jobs } from "../tools/jobs.js";
import { isReadOnlyTool } from "../tools/tool-contracts.js";
import { withinReplyLimit } from "../tools/reply-limit.js";

export interface Leader {
  callTool: ToolCaller;
  stop: () => void;
}

export interface BridgeOptions {
  ipcPath: string;
  server: ServerIdentity;
  acquireLock: () => InstanceLock;
  startLeader: (jobs: Jobs) => Leader;
  readToken: () => string | null;
  /** True when the lock holder stopped beating; followers then re-elect. */
  holderUnresponsive: () => boolean;
  /** The pid the lock names now; a follower whose owner lost the lock re-elects. */
  lockHolder: () => number | null;
}

const RETRY_MS = 200;
export const READY_WAIT_MS = 10_000;
const HOLDER_CHECK_MS = 5_000;

export const NO_OWNER_MESSAGE = "No Lightroom Agent bridge owns the plugin connection yet. Retry in a few seconds.";

export function unreachableOwnerMessage(pid: number): string {
  return (
    `Lightroom Agent bridge pid ${pid} holds the plugin connection but does not accept ` +
    "other bridges. Quit that MCP client, then retry."
  );
}

type RoleState =
  | { kind: "none" }
  | { kind: "leader"; leader: Leader; server: BrokerServer; lock: InstanceLock; jobs: Jobs }
  | { kind: "follower"; client: BrokerClient; watch: NodeJS.Timeout };

/**
 * Elects one bridge per port pair to own the plugin connection. The lock
 * holder becomes the leader and serves the others; followers forward tool
 * calls and re-run the election when the leader goes away.
 */
export class Bridge {
  private state: RoleState = { kind: "none" };
  private retryTimer: NodeJS.Timeout | null = null;
  private stopped = false;
  private started: Promise<void> | null = null;
  private unreachableOwner: number | null = null;
  private electionError: string | null = null;
  private terminal: string | null = null;
  private waiters: Array<() => void> = [];
  constructor(private readonly opts: BridgeOptions) {}

  start(): Promise<void> {
    this.started ??= this.elect();
    return this.started;
  }

  async callTool(name: string, args: unknown, options?: CallOptions): Promise<ToolResponse> {
    await this.start();
    if (this.state.kind === "none" && this.terminal === null) await this.waitForRole();
    switch (this.state.kind) {
      case "leader":
        return this.state.leader.callTool(name, args, options);
      case "follower":
        return this.state.client.callTool(name, args, options);
      case "none":
        return this.noOwnerResponse();
    }
  }

  private noOwnerResponse(): ToolResponse {
    return refusedResponse(this.noOwnerMessage());
  }

  private noOwnerMessage(): string {
    if (this.terminal !== null) return this.terminal;
    if (this.unreachableOwner !== null) return unreachableOwnerMessage(this.unreachableOwner);
    if (this.electionError !== null) return `${NO_OWNER_MESSAGE} Last error: ${this.electionError}`;
    return NO_OWNER_MESSAGE;
  }

  /**
   * Stops once the calls other bridges forwarded here have finished, so a
   * leader whose own client exits does not throw away their results. Gives
   * up after graceMs; calls still running then get the owner-lost error.
   */
  async shutdown(graceMs: number): Promise<void> {
    if (this.state.kind === "leader") {
      const { server, jobs } = this.state;
      server.beginDrain();
      const pending = server.inFlightCalls();
      if (pending > 0) console.error(`[bridge] finishing ${pending} call(s) from other bridges before exiting`);
      const deadline = performance.now() + graceMs;
      await jobs.shutdown(graceMs);
      const idle = await server.whenIdle(Math.max(0, deadline - performance.now()));
      if (!idle) console.error("[bridge] calls from other bridges still running, exiting anyway");
    }
    this.stop();
  }

  stop(): void {
    this.stopped = true;
    if (this.retryTimer) clearTimeout(this.retryTimer);
    this.retryTimer = null;
    const state = this.state;
    this.state = { kind: "none" };
    if (state.kind === "leader") {
      state.server.close();
      state.leader.stop();
      state.lock.release();
    } else if (state.kind === "follower") {
      clearInterval(state.watch);
      state.client.close();
    }
    this.notify();
  }

  private async elect(): Promise<void> {
    if (this.stopped) return;
    let lock: InstanceLock | null = null;
    let holder: number | null = null;
    try {
      lock = this.opts.acquireLock();
    } catch (err) {
      if (err instanceof LockHeldError) {
        holder = err.pid;
        this.electionError = null;
      } else {
        this.noteElectionError("cannot take the bridge lock", err);
      }
    }
    if (lock) {
      this.unreachableOwner = null;
      await this.lead(lock);
    } else {
      await this.follow(holder);
    }
  }

  private async lead(lock: InstanceLock): Promise<void> {
    let callTool: ToolCaller = async () => this.noOwnerResponse();
    const server = new BrokerServer({
      path: this.opts.ipcPath,
      server: this.opts.server,
      callTool: (name, args, options) => callTool(name, args, options),
      readToken: this.opts.readToken,
    });
    // Listen before taking the plugin: a bridge that cannot serve the others
    // (a hung owner still holds the named pipe) must not churn its sockets.
    try {
      await server.listen();
    } catch (err) {
      this.noteElectionError("failed to serve other bridges", err);
      lock.release();
      this.scheduleElection();
      return;
    }
    if (this.stopped) {
      server.close();
      lock.release();
      return;
    }
    const jobs = new Jobs();
    let leader: Leader;
    try {
      const started = this.opts.startLeader(jobs);
      leader = { ...started, callTool: withinReplyLimit(started.callTool, isReadOnlyTool) };
    } catch (err) {
      server.close();
      lock.release();
      if (err instanceof PairingLost) {
        this.terminate(err.message);
        return;
      }
      this.noteElectionError("failed to start as owner", err);
      this.scheduleElection();
      return;
    }
    callTool = leader.callTool;
    this.electionError = null;
    this.state = { kind: "leader", leader, server, lock, jobs };
    console.error("[bridge] owning the plugin connection");
    lock.onLost(() => this.stepDown(lock));
    this.notify();
  }

  private terminate(reason: string): void {
    console.error(`[bridge] not taking the plugin connection: ${reason}`);
    this.terminal = reason;
    this.stopped = true;
    this.notify();
  }

  /** Another bridge reclaimed the lock while this one was stalled; leave the plugin to it. */
  private stepDown(lock: InstanceLock): void {
    const state = this.state;
    if (state.kind !== "leader" || state.lock !== lock) return;
    console.error("[bridge] another bridge took over the plugin connection, stepping down");
    this.state = { kind: "none" };
    state.server.abandon();
    state.leader.stop();
    lock.release();
    this.scheduleElection();
  }

  private async follow(holder: number | null): Promise<void> {
    const client = new BrokerClient({
      path: this.opts.ipcPath,
      server: this.opts.server,
      readToken: this.opts.readToken,
      onClose: () => {
        if (this.state.kind !== "follower" || this.state.client !== client) return;
        clearInterval(this.state.watch);
        this.state = { kind: "none" };
        console.error("[bridge] owning bridge went away, re-electing");
        this.scheduleElection();
      },
    });
    try {
      await client.connect();
    } catch {
      this.unreachableOwner = holder;
      this.scheduleElection();
      return;
    }
    this.unreachableOwner = null;
    if (this.stopped) {
      client.close();
      return;
    }
    this.state = { kind: "follower", client, watch: this.watchHolder(client, holder) };
    this.electionError = null;
    console.error("[bridge] another bridge owns the plugin connection, forwarding to it");
    this.notify();
  }

  /**
   * A hung owner keeps its IPC socket open, so onClose never fires; drop it
   * once its heartbeat goes stale, or once another follower has reclaimed
   * its lock, and let the election sort out the new owner.
   */
  private watchHolder(client: BrokerClient, holder: number | null): NodeJS.Timeout {
    const { holderUnresponsive, lockHolder } = this.opts;
    let strikes = 0;
    const watch = setInterval(() => {
      const current = lockHolder();
      const moved = holder !== null && current !== null && current !== holder;
      strikes = holderUnresponsive() ? strikes + 1 : 0;
      // Two in a row: after a sleep the owner's overdue beat may just not have run yet.
      if (!moved && strikes < 2) return;
      clearInterval(watch);
      console.error(
        moved
          ? "[bridge] another bridge took over from the owning bridge, re-electing"
          : "[bridge] owning bridge stopped responding, re-electing",
      );
      client.close();
    }, HOLDER_CHECK_MS);
    watch.unref();
    return watch;
  }

  private noteElectionError(stage: string, err: unknown): void {
    const message = (err as Error).message;
    if (message !== this.electionError) console.error(`[bridge] ${stage}: ${message}`);
    this.electionError = message;
  }

  /** Jittered so followers orphaned together do not race for the lock in step. */
  private scheduleElection(): void {
    if (this.stopped || this.retryTimer) return;
    const delay = RETRY_MS + Math.random() * RETRY_MS;
    this.retryTimer = setTimeout(() => {
      this.retryTimer = null;
      void this.elect();
    }, delay);
  }

  private waitForRole(): Promise<void> {
    return new Promise((resolve) => {
      const waiter = () => {
        clearTimeout(timer);
        resolve();
      };
      const timer = setTimeout(() => {
        this.waiters = this.waiters.filter((w) => w !== waiter);
        resolve();
      }, READY_WAIT_MS);
      this.waiters.push(waiter);
    });
  }

  private notify(): void {
    const waiters = this.waiters;
    this.waiters = [];
    for (const w of waiters) w();
  }
}
