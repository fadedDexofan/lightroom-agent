import type { JSONObject } from "@modelcontextprotocol/server";

interface ExportSetting {
  readonly name: string;
  readonly type: "boolean" | "number" | "string";
  readonly values?: readonly (number | string)[];
  readonly note?: string;
}

export const EXPORT_SETTINGS: readonly ExportSetting[] = [
  { name: "outputSharpeningOn", type: "boolean" },
  { name: "outputSharpeningMedia", type: "string", values: ["screen", "matte", "glossy"] },
  { name: "outputSharpeningLevel", type: "number", values: [1, 2, 3], note: "1 low, 2 standard, 3 high" },
  { name: "export_colorSpace", type: "string", values: ["sRGB", "AdobeRGB", "ProPhotoRGB", "DisplayP3"] },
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
