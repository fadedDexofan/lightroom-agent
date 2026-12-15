import type { JSONObject } from "@modelcontextprotocol/server";

export const EXPORT_JPEG_QUALITY_DEFAULT = 90;
export const SDR_JPEG_COLOR_SPACE = "sRGB";
export const RENDER_COLOR_SPACE = "sRGB";
export const EXPORT_LOCK_STALE_SECONDS = 300;
export const LEFT_BY_EXPORT = ["one Export history step", "the exported mark"] as const;
export const LEFT_BY_EXPORT_TEXT = LEFT_BY_EXPORT.join(" and ");
export const LEFT_BY_EXPORT_QUOTED = LEFT_BY_EXPORT.map((phrase) => `"${phrase}"`);

interface ExportSetting {
  readonly name: string;
  readonly type: "boolean" | "number" | "string";
  readonly values?: readonly (number | string)[];
  readonly note?: string;
  readonly rendering?: true;
}

export const EXPORT_SETTINGS: readonly ExportSetting[] = [
  { name: "outputSharpeningOn", rendering: true, type: "boolean" },
  { name: "outputSharpeningMedia", rendering: true, type: "string", values: ["screen", "matte", "glossy"] },
  {
    name: "outputSharpeningLevel",
    rendering: true,
    type: "number",
    values: [1, 2, 3],
    note: "1 low, 2 standard, 3 high",
  },
  {
    name: "export_colorSpace",
    rendering: true,
    type: "string",
    values: ["sRGB", "AdobeRGB", "ProPhotoRGB", "DisplayP3", "Rec2020_hdr"],
    note: "Rec2020_hdr is the HDR colour space, for HDR output",
  },
  { name: "export_bitDepth", rendering: true, type: "number", values: [8, 10, 16], note: "Bits per channel" },
  {
    name: "enableHDRDisplay",
    rendering: true,
    type: "boolean",
    note: "HDR output: JPEG, AVIF or JPEG XL in the combinations the description lists, of HDR-edited photos only",
  },
  {
    name: "maximumCompatibility",
    rendering: true,
    type: "boolean",
    note: "HDR AVIF and JPEG XL in Rec2020_hdr: true writes an SDR base with a gain map, false native PQ",
  },
  {
    name: "embeddedMetadataOption",
    type: "string",
    values: ["copyrightOnly", "copyrightAndContactOnly", "allExceptCameraRawInfo", "allExceptCameraInfo", "all"],
  },
  { name: "removeLocationMetadata", type: "boolean" },
  { name: "removeFaceMetadata", type: "boolean" },
  { name: "renamingTokensOn", type: "boolean", note: "Name the files by tokens" },
  {
    name: "tokens",
    type: "string",
    note: "Lightroom's file-naming template, passed through, e.g. web_{{image_name}}; {{copy_name}} is a virtual copy's name, empty for a master or a copy whose name was cleared (Lightroom Classic 16.0.1 on macOS); needs renamingTokensOn true here or in the preset",
  },
  { name: "tokenCustomString", type: "string", note: "The template's custom text" },
  { name: "extensionCase", type: "string", values: ["lowercase", "uppercase"] },
];

export const CATALOG_OVERWRITE_REFUSAL =
  "on_existing overwrite would export into %s, a folder of this catalog, and could replace a cataloged photo's file; choose a folder outside the catalog or on_existing rename or skip";

interface ExportFormat {
  readonly name: string;
  readonly session: string;
  readonly argumentNeedsHdr?: true;
  readonly quality: "jpeg" | "none" | "unverified";
}

export const EXPORT_FORMATS: readonly ExportFormat[] = [
  { name: "jpeg", session: "JPEG", quality: "jpeg" },
  { name: "png", session: "PNG", quality: "none" },
  { name: "tiff", session: "TIFF", quality: "none" },
  { name: "original", session: "ORIGINAL", quality: "none" },
  { name: "avif", session: "AVIF", argumentNeedsHdr: true, quality: "unverified" },
  { name: "jxl", session: "JXL", argumentNeedsHdr: true, quality: "unverified" },
];

interface HdrOutput {
  readonly format: string;
  readonly colorSpace: string;
  readonly bitDepth: number;
  readonly bitDepthSent: boolean;
  readonly maximumCompatibility: readonly boolean[];
}

export const HDR_OUTPUTS: readonly HdrOutput[] = [
  { format: "JPEG", colorSpace: "Rec2020_hdr", bitDepth: 8, bitDepthSent: false, maximumCompatibility: [] },
  { format: "AVIF", colorSpace: "Rec2020_hdr", bitDepth: 10, bitDepthSent: true, maximumCompatibility: [true, false] },
  { format: "AVIF", colorSpace: "sRGB", bitDepth: 8, bitDepthSent: true, maximumCompatibility: [] },
  { format: "JXL", colorSpace: "Rec2020_hdr", bitDepth: 16, bitDepthSent: true, maximumCompatibility: [true, false] },
];

function hdrOutputText({ format, colorSpace, bitDepth, bitDepthSent, maximumCompatibility }: HdrOutput): string {
  const depth = bitDepthSent
    ? `export_bitDepth ${bitDepth}`
    : `export_bitDepth ${bitDepth} or unset (unset by default)`;
  const compatibility = maximumCompatibility.length
    ? `maximumCompatibility ${maximumCompatibility.join(" or ")} (default ${maximumCompatibility[0]})`
    : "no maximumCompatibility";
  const name = EXPORT_FORMATS.find(({ session }) => session === format)?.name ?? format;
  return `${name} in ${colorSpace} with ${depth} and ${compatibility}`;
}

export const HDR_OUTPUTS_TEXT = HDR_OUTPUTS.map(hdrOutputText).join("; ");

export function exportSettingsSchema(): JSONObject {
  return {
    type: "object",
    properties: Object.fromEntries(
      EXPORT_SETTINGS.map(({ name, type, values, note }) => [
        name,
        { type, ...(values ? { enum: [...values] } : {}), ...(note ? { description: note } : {}) },
      ]),
    ),
    additionalProperties: false,
  };
}
