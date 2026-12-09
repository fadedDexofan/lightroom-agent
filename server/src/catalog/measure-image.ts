import { constants } from "node:fs";
import { open, stat } from "node:fs/promises";
import { pixelBox } from "../export/rendered-image.js";
import { reasonOf } from "../tools/input-batch.js";
import type { PluginReply } from "../tools/tool-result.js";
import { fullResolutionMeasures, MEASURE_EDGE, measures, type NamedRegion, regionMeasures } from "./image-measures.js";
import { decodeReference, type GridSize, type Remedy } from "./image-codec.js";

const BANDS = {
  top_third: { x: 0, y: 0, width: 1, height: 1 / 3 },
  bottom_third: { x: 0, y: 2 / 3, width: 1, height: 1 / 3 },
} as const;

export const MAX_MEGAPIXELS = 110;
const WIDEST_PNG_PIXEL_BYTES = 8;
const PNG_OVERHEAD = 1.01;
export const MAX_FILE_MIB = Math.ceil((MAX_MEGAPIXELS * 1e6 * WIDEST_PNG_PIXEL_BYTES * PNG_OVERHEAD) / 1024 / 1024);
const SMALLER = "export the reference smaller";
const REFERENCE_REMEDIES: Record<Remedy, string> = {
  srgb: "export the reference as sRGB and measure that file.",
  srgb_jpeg_or_png: "export the reference as an sRGB JPEG or PNG and measure that file.",
  eight_bit: "export the reference as an 8-bit JPEG or PNG and measure that file.",
};
const PNG_SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
const TIFF_SIGNATURES = [Buffer.from("II*\0", "latin1"), Buffer.from("MM\0*", "latin1")];

async function readReference(filePath: string): Promise<Buffer> {
  const notRegular = "The path is not a regular file; give the path of a JPEG or PNG.";
  const handle = await open(filePath, constants.O_RDONLY | (constants.O_NONBLOCK ?? 0)).catch(
    async (error: unknown) => {
      const found = await stat(filePath).catch(() => null);
      throw found && !found.isFile() ? new Error(notRegular) : error;
    },
  );
  try {
    const opened = await handle.stat();
    if (!opened.isFile()) throw new Error(notRegular);
    const { size } = opened;
    if (size > MAX_FILE_MIB * 1024 * 1024) {
      throw new Error(
        `The file holds ${(size / 1024 / 1024).toFixed(1)} MiB; measure_image reads files up to ${MAX_FILE_MIB} MiB: ${SMALLER}.`,
      );
    }
    const head = Buffer.alloc(8);
    await handle.read(head, 0, 8, 0);
    const isPng = head.equals(PNG_SIGNATURE),
      isJpeg = head[0] === 0xff && head[1] === 0xd8;
    if (!isPng && !isJpeg) {
      if (TIFF_SIGNATURES.some((signature) => head.subarray(0, 4).equals(signature)) || /\.tiff?$/i.test(filePath)) {
        throw new Error("TIFF files are not read; export the reference as a JPEG or PNG and measure that file.");
      }
      throw new Error(
        "The file is neither a JPEG nor a PNG; export the reference as a JPEG or PNG and measure that file.",
      );
    }
    return await handle.readFile();
  } finally {
    await handle.close();
  }
}

export async function measureImage({
  path: filePath,
  regions = [],
}: {
  path: string;
  regions?: NamedRegion[];
}): Promise<PluginReply> {
  try {
    const file = await readReference(filePath);
    const decode = async (size: GridSize) => {
      const decoded = await decodeReference(file, MAX_MEGAPIXELS * 1e6, size);
      if (decoded.kind === "too_many_pixels") {
        const { width, height } = decoded;
        throw new Error(
          `The image is ${width}×${height} (${((width * height) / 1e6).toFixed(1)} megapixels); measure_image reads images up to ${MAX_MEGAPIXELS} megapixels: ${SMALLER}.`,
        );
      }
      if (decoded.kind === "out_of_memory") {
        throw new Error(`Decoding this image needs more memory than measure_image's decoder may use: ${SMALLER}.`);
      }
      if (decoded.kind === "unmeasurable") {
        const { reason, remedy } = decoded;
        throw new Error(remedy ? `${reason.replace(/\.$/, "")}; ${REFERENCE_REMEDIES[remedy]}` : reason);
      }
      return decoded;
    };
    const { width, height, profile, grid } = await decode({ edge: MEASURE_EDGE });
    const { grid: native } = await decode({ cells: { width, height } });
    const nativeMeasures = (region: NamedRegion) =>
      fullResolutionMeasures(native, pixelBox(region, native.width, native.height));
    const band = (region: (typeof BANDS)[keyof typeof BANDS]) =>
      measures(grid, pixelBox(region, grid.width, grid.height));
    return {
      result: {
        data: {
          path: filePath,
          width,
          height,
          profile,
          ...measures(grid),
          full_resolution: fullResolutionMeasures(native),
          bands: { top_third: band(BANDS.top_third), bottom_third: band(BANDS.bottom_third) },
          ...(regions.length
            ? {
                regions: regionMeasures(grid, regions).map((region, index) => ({
                  ...region,
                  full_resolution: nativeMeasures(regions[index]),
                })),
              }
            : {}),
        },
      },
    };
  } catch (error) {
    return { error: `${filePath} was not measured: ${reasonOf(error)}` };
  }
}
