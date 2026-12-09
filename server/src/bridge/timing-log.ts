import { AsyncLocalStorage } from "node:async_hooks";

let sink: ((line: string) => void) | null = null;
let calls = 0;
const currentCall = new AsyncLocalStorage<number>();

export function logTimingTo(next: ((line: string) => void) | null): void {
  sink = next;
}

export function logTiming(fields: string, startedAt: number): void {
  const call = currentCall.getStore();
  sink?.(`[timing] ${call === undefined ? "" : `call=${call} `}${fields} ms=${Date.now() - startedAt}`);
}

export function timedCall<T>(tool: string, run: () => Promise<T>): Promise<T> {
  const startedAt = Date.now();
  calls += 1;
  return currentCall.run(calls, async () => {
    try {
      return await run();
    } finally {
      logTiming(`tool=${tool} phase=tool`, startedAt);
    }
  });
}
