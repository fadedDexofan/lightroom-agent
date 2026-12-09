import type { ToolCaller } from "../bridge/broker.js";
import { MAX_DETAIL_REGIONS } from "../export/photo-detail.js";
import { BATCH_BUDGET_BYTES } from "../export/photo-preview.js";
import { MAX_IMAGE_BYTES } from "../export/preview-sizes.js";
import { isReadOnlyTool } from "./tool-contracts.js";
import { finishLost, toolResponse } from "./tool-result.js";

const MAX_REPLY_TEXT_BYTES = 16 * 1024 * 1024;

const base64Bytes = (bytes: number) => Math.ceil(bytes / 3) * 4;

export const MAX_REPLY_BYTES =
  base64Bytes(Math.max(MAX_DETAIL_REGIONS * MAX_IMAGE_BYTES, BATCH_BUDGET_BYTES)) + MAX_REPLY_TEXT_BYTES;

const TOO_LARGE = "The result is too large to return; request fewer items with limit and offset.";

export function withinReplyLimit(callTool: ToolCaller): ToolCaller {
  return async (name, args, options) => {
    const response = await callTool(name, args, options);
    if (Buffer.byteLength(JSON.stringify(response)) <= MAX_REPLY_BYTES) return response;
    return toolResponse(finishLost(isReadOnlyTool(name), TOO_LARGE, true));
  };
}
