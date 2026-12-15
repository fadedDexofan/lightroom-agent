import type { CallOptions, Dispatcher } from "../bridge/dispatcher.js";
import { outOfRange, roundToPrecision } from "./develop-keys.js";
import { beforeWrite, roundingNote, writeDevelopSettings } from "./develop-write.js";
import { finishReply, withWarnings, type OnePhoto, type PluginReply } from "../tools/tool-result.js";

export const CROP_ARGUMENT_DEFAULTS = { scale: 1, angle: 0 } as const;

interface Rectangle {
  left: number;
  top: number;
  right: number;
  bottom: number;
}

export interface CropArgs {
  photo_ids: OnePhoto;
  rectangle?: Rectangle;
  aspect?: { width: number; height: number };
  center?: { x: number; y: number };
  scale?: number;
  angle?: number;
  relative_to?: "photo" | "crop";
}

interface PlannedCrop {
  settings: Record<string, number>;
  crop_basis: unknown;
  rectangle: Rectangle;
  angle: number;
  size: { width: number; height: number };
}

export async function setCrop(
  args: CropArgs,
  dispatcher: Pick<Dispatcher, "call">,
  budgetMs: number,
  options?: CallOptions,
): Promise<PluginReply> {
  const deadline = performance.now() + budgetMs;
  const {
    photo_ids: [photoId],
    ...geometry
  } = args;
  const requested = roundToPrecision({ CropAngle: args.angle ?? CROP_ARGUMENT_DEFAULTS.angle });
  const plan = await beforeWrite(
    dispatcher.call(
      "plan_crop",
      { ...geometry, photo_id: photoId, angle: requested.settings.CropAngle },
      budgetMs,
      options,
    ),
  );
  if (plan.error !== undefined || plan.result?.data === undefined) return plan;
  const planned = plan.result?.data as PlannedCrop;
  const { settings } = roundToPrecision(planned.settings);
  const outside = outOfRange(settings);
  if (outside.length) {
    const needs = outside.map(
      ({ key, value, range }) => `${key} ${value}, outside the range ${range[0]} to ${range[1]} Lightroom keeps`,
    );
    return { error: `This frame needs ${needs.join("; ")}; nothing was written`, effect: "none" };
  }
  const written = withWarnings(
    await writeDevelopSettings(
      { photo_id: photoId, settings, crop_basis: planned.crop_basis },
      dispatcher,
      deadline - performance.now(),
      options,
    ),
    roundingNote(requested.rounded),
  );
  if (finishReply(false, written).outcome !== "done") return written;
  const { rectangle, angle, size } = planned;
  return { result: { ...written.result, data: { ...(written.result?.data as object), rectangle, angle, size } } };
}
