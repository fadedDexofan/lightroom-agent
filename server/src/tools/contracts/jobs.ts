import type { ToolContract } from "./contract.js";
import { FINISHED_JOBS } from "../jobs.js";

const start =
  "Return a job_id immediately on a long-lived MCP server. Poll get_job for the result or use cancel_job to stop.";

export const developBackground = {
  type: "boolean",
  description: `${start} Starts another batch with only remaining photos when time runs out, until finished or cancelled.`,
};

export const exportBackground = {
  type: "boolean",
  description: `${start} Runs one batch only. Resend remaining into a new folder.`,
};

const inputSchema = {
  type: "object" as const,
  additionalProperties: false,
  properties: {
    job_id: { type: "string", minLength: 1, description: "Job id returned by a call with background true" },
  },
  required: ["job_id"],
};

export const JOB_TOOLS: readonly ToolContract[] = [
  {
    name: "get_job",
    toolset: "core",
    title: "Get background job",
    annotations: { readOnlyHint: true, openWorldHint: false },
    run: { job: "get" },
    description: `Read a background job by job_id. Returns state queued, running with optional progress {done, total, message}, or finished with the original tool's result envelope in result. Progress counts attempts, not confirmed writes. The leader keeps the last ${FINISHED_JOBS.kept} finished jobs for ${FINISHED_JOBS.minutes} minutes. A missing, expired or lost job is not_found and says nothing about what changed. Check the photos before retrying.`,
    inputSchema,
  },
  {
    name: "cancel_job",
    toolset: "core",
    title: "Cancel background job",
    annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    run: { job: "cancel" },
    description:
      "Request cancellation of a background job. Stops further batches and asks Lightroom to stop the current one. Work in progress can still finish. Poll get_job for the final result. A missing job is not_found.",
    inputSchema,
  },
];
