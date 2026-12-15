import { LATE_REPLY_GRACE_MS } from "../bridge/dispatcher.js";

export const TIMEOUT_MS_BY_DURATION = { quick: 30_000, long: 300_000 } as const;
export const LONGEST_CALL_MS = Math.max(...Object.values(TIMEOUT_MS_BY_DURATION));
export const DETAIL_RENDER_STALE_MS = LONGEST_CALL_MS + LATE_REPLY_GRACE_MS;
