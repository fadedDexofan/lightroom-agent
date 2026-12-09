/**
 * Polls `predicate` until it holds or the timeout elapses. Returns whether it
 * held. Used to wait out the socket connect that follows process start, so a
 * tool call made in that window is not answered with a false "not connected".
 */
export async function waitUntil(predicate: () => boolean, timeoutMs: number, pollMs: number): Promise<boolean> {
  const deadline = Date.now() + timeoutMs;
  while (!predicate()) {
    if (Date.now() >= deadline) return false;
    await new Promise((resolve) => setTimeout(resolve, pollMs));
  }
  return true;
}
