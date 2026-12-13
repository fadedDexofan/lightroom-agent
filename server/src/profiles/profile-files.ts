import fs from "node:fs";
import os from "node:os";
import path from "node:path";

export interface LookProfile {
  kind: "look";
  group: string;
  name: string;
  uuid: string;
  restriction: string | null;
  raw: boolean;
  rendered: boolean;
  base: string | null;
  monochrome: boolean;
  adaptive: boolean;
  unbuilt: string | null;
}

export interface CameraProfile {
  kind: "dcp";
  group: string;
  name: string;
  camera: string;
  monochrome: boolean;
}

export type ProfileFile = LookProfile | CameraProfile;

export type ProfileSettings = Record<string, unknown>;

export interface ReadProfile {
  profile: ProfileFile;
  settings: ProfileSettings;
}

function withSettings(profile: ProfileFile, settings: ProfileSettings): ReadProfile {
  if (profile.monochrome) settings.ConvertToGrayscale = true;
  return { profile, settings };
}

export function cameraRawDir(): string {
  if (process.platform === "win32") {
    const appData = process.env.APPDATA || path.join(os.homedir(), "AppData", "Roaming");
    return path.join(appData, "Adobe", "CameraRaw");
  }
  return path.join(os.homedir(), "Library", "Application Support", "Adobe", "CameraRaw");
}

function lightroomResourcesDir(): string {
  if (process.platform === "win32") {
    return path.join(process.env.ProgramFiles || "C:\\Program Files", "Adobe", "Adobe Lightroom Classic", "Resources");
  }
  return "/Applications/Adobe Lightroom Classic/Adobe Lightroom Classic.app/Contents/Resources";
}

const UNIQUE_CAMERA_MODEL = 0xc614;
const PROFILE_NAME = 0xc6f8;
const MONOCHROME_MARKER = /(^|[^a-z0-9])(monochrome?|monotone|bw|b&w)([^a-z0-9]|$)/i;
const BUNDLED_MONOCHROME_FILTER = /\bFilter\b/;

function monochromeCameraProfile(name: string, bundled: boolean): boolean {
  return MONOCHROME_MARKER.test(name) || (bundled && BUNDLED_MONOCHROME_FILTER.test(name));
}
const GENERIC_LOOK_GROUP = "Profiles";

function lookGroup(xmpGroup: string, restriction: string | null): string {
  if (xmpGroup !== GENERIC_LOOK_GROUP) return xmpGroup;
  return restriction ? "Camera Matching" : "Adobe Raw";
}

function cameraProfileGroup(name: string): string {
  return name === "Adobe Standard" ? "Legacy" : "Camera Matching";
}

const LOOK_METADATA = new Set([
  "PresetType",
  "Cluster",
  "UUID",
  "SupportsAmount",
  "SupportsColor",
  "SupportsMonochrome",
  "SupportsHighDynamicRange",
  "SupportsNormalDynamicRange",
  "SupportsSceneReferred",
  "SupportsOutputReferred",
  "RequiresRGBTables",
  "ShowInPresets",
  "ShowInQuickActions",
  "CameraModelRestriction",
  "Copyright",
  "ContactInfo",
  "HasSettings",
]);
const KEPT_AS_TEXT = new Set(["Version", "ProcessVersion", "CameraProfile", "ToneCurveName2012"]);
const LOOK_FLAGS = ["SupportsAmount", "SupportsMonochrome", "SupportsOutputReferred"] as const;
const DESCRIPTIVE_ELEMENTS = new Set(["Name", "ShortName", "SortName", "Group", "Description"]);
const TONE_CURVE = /^ToneCurvePV2012(Red|Green|Blue)?$/;

const ENTITIES: Record<string, string> = { quot: '"', apos: "'", lt: "<", gt: ">", amp: "&" };

function decoded(text: string): string {
  return text.replace(/&(#x[0-9A-Fa-f]+|#[0-9]+|quot|apos|lt|gt|amp);/g, (_, reference: string) => {
    if (!reference.startsWith("#")) return ENTITIES[reference];
    return String.fromCodePoint(
      reference[1] === "x" ? Number.parseInt(reference.slice(2), 16) : Number(reference.slice(1)),
    );
  });
}

function valueOf(key: string, text: string): unknown {
  if (text === "True") return true;
  if (text === "False") return false;
  if (KEPT_AS_TEXT.has(key) || key.endsWith("Table")) return text;
  return /^[+-]?\d+(\.\d+)?$/.test(text) ? Number(text) : text;
}

function attributesOf(text: string): { attributes: Record<string, string>; body: string } | null {
  const start = /<rdf:Description(?=[\s/>])/.exec(text);
  if (!start) return null;
  const attribute = /\s+([\w:.-]+)\s*=\s*(?:"([^"]*)"|'([^']*)')/y;
  attribute.lastIndex = start.index + start[0].length;
  const attributes: Record<string, string> = {};
  let position = attribute.lastIndex;
  for (let match = attribute.exec(text); match; match = attribute.exec(text)) {
    if (match[1].startsWith("crs:")) attributes[match[1].slice(4)] = decoded(match[2] ?? match[3]);
    position = attribute.lastIndex;
  }
  const end = /\s*(\/?)>/y;
  end.lastIndex = position;
  const closing = end.exec(text);
  if (!closing) return null;
  return { attributes, body: closing[1] ? "" : text.slice(end.lastIndex) };
}

function altOf(body: string, tag: string): string | undefined {
  const found = new RegExp(
    `<crs:${tag}\\s*>\\s*<rdf:Alt\\s*>\\s*<rdf:li\\s+xml:lang\\s*=\\s*(["'])x-default\\1\\s*>([^<]*)</rdf:li\\s*>`,
  ).exec(body);
  return found ? decoded(found[2]) : undefined;
}

function sequencesOf(body: string): { sequences: Record<string, number[]>; other: string[] } {
  const sequences: Record<string, number[]> = {};
  const other: string[] = [];
  for (const [, tag] of body.matchAll(/<crs:([A-Za-z0-9_]+)(?=[\s/>])/g)) {
    if (DESCRIPTIVE_ELEMENTS.has(tag) || tag in sequences || other.includes(tag)) continue;
    const items = TONE_CURVE.test(tag)
      ? new RegExp(`<crs:${tag}\\s*>\\s*<rdf:Seq\\s*>([\\s\\S]*?)</rdf:Seq\\s*>`).exec(body)?.[1]
      : undefined;
    if (items === undefined) {
      other.push(tag);
      continue;
    }
    sequences[tag] = [...items.matchAll(/<rdf:li\s*>([^<]*)<\/rdf:li\s*>/g)].flatMap(([, pair]) =>
      decoded(pair)
        .split(",")
        .map((number) => Number(number.trim())),
    );
  }
  return { sequences, other };
}

function parseLook(text: string): ReadProfile | null {
  const parsed = attributesOf(text);
  if (!parsed || parsed.attributes.PresetType !== "Look" || !parsed.attributes.UUID) return null;
  const { attributes, body } = parsed;
  const parameters: Record<string, unknown> = {};
  const tables: Record<string, string> = {};
  for (const [key, value] of Object.entries(attributes)) {
    if (key.startsWith("Table_")) tables[key] = value;
    else if (!LOOK_METADATA.has(key)) parameters[key] = valueOf(key, value);
  }
  const { sequences, other } = sequencesOf(body);
  Object.assign(parameters, sequences);
  const missing = Object.entries(parameters)
    .filter(([key, value]) => key.endsWith("Table") && typeof value === "string" && !(`Table_${value}` in tables))
    .map(([, value]) => value as string);
  const name = altOf(body, "Name");
  if (!name) return null;
  const xmpGroup = altOf(body, "Group") ?? "";
  const restriction = attributes.CameraModelRestriction || null;
  const base = attributes.CameraProfile || null;
  const look = {
    Name: name,
    UUID: attributes.UUID,
    Amount: 1,
    ...Object.fromEntries(LOOK_FLAGS.map((flag) => [flag, attributes[flag] === "True"])),
    Copyright: attributes.Copyright ?? "",
    Group: { "x-default": xmpGroup },
    Parameters: parameters,
  };
  const unbuilt =
    missing.length > 0
      ? `its table ${missing.join(", ")} is not in its file`
      : other.length > 0
        ? `its file holds ${other.join(", ")}, which set_profile does not build`
        : null;
  return withSettings(
    {
      kind: "look",
      group: lookGroup(xmpGroup, restriction),
      name: look.Name,
      uuid: attributes.UUID,
      restriction,
      raw: attributes.SupportsSceneReferred === "True",
      rendered: attributes.SupportsOutputReferred === "True",
      base,
      monochrome: attributes.ConvertToGrayscale === "True",
      adaptive: "ProfileGainTableMap" in attributes,
      unbuilt,
    },
    { ...(base ? { CameraProfile: base } : {}), Look: look, ...tables },
  );
}

function readAt(fd: number, length: number, position: number): Buffer {
  const buffer = Buffer.alloc(length);
  const read = fs.readSync(fd, buffer, 0, length, position);
  return buffer.subarray(0, read);
}

const BYTE_ORDERS: Record<string, "LE" | "BE"> = { IIRC: "LE", MMCR: "BE" };

function parseCameraProfile(file: string, bundled: boolean): ReadProfile | null {
  const fd = fs.openSync(file, "r");
  try {
    const header = readAt(fd, 8, 0);
    const order = header.length === 8 ? BYTE_ORDERS[header.toString("latin1", 0, 4)] : undefined;
    if (!order) return null;
    const u16 = (buffer: Buffer, offset: number) =>
      order === "LE" ? buffer.readUInt16LE(offset) : buffer.readUInt16BE(offset);
    const u32 = (buffer: Buffer, offset: number) =>
      order === "LE" ? buffer.readUInt32LE(offset) : buffer.readUInt32BE(offset);
    const directory = u32(header, 4);
    const count = readAt(fd, 2, directory);
    if (count.length < 2) return null;
    const entries = readAt(fd, u16(count, 0) * 12, directory + 2);
    const texts = new Map<number, string>();
    for (let offset = 0; offset + 12 <= entries.length; offset += 12) {
      const tag = u16(entries, offset);
      if (tag !== UNIQUE_CAMERA_MODEL && tag !== PROFILE_NAME) continue;
      const length = u32(entries, offset + 4);
      const bytes =
        length <= 4 ? entries.subarray(offset + 8, offset + 8 + length) : readAt(fd, length, u32(entries, offset + 8));
      texts.set(tag, bytes.toString("utf8").replace(/\0+$/, ""));
    }
    const camera = texts.get(UNIQUE_CAMERA_MODEL);
    const name = texts.get(PROFILE_NAME);
    if (!camera || !name) return null;
    return withSettings(
      {
        kind: "dcp",
        group: cameraProfileGroup(name),
        name,
        camera,
        monochrome: monochromeCameraProfile(name, bundled),
      },
      { CameraProfile: name, Look: {} },
    );
  } finally {
    fs.closeSync(fd);
  }
}

function filesUnder(dir: string, extension: string): string[] {
  if (!fs.existsSync(dir)) return [];
  return fs
    .readdirSync(dir, { withFileTypes: true })
    .sort((left, right) => (left.name < right.name ? -1 : 1))
    .flatMap((entry) => {
      const file = path.join(dir, entry.name);
      if (entry.isDirectory()) return filesUnder(file, extension);
      return entry.isFile() && entry.name.toLowerCase().endsWith(extension) ? [file] : [];
    });
}

function profileRoots(): { root: string; bundled: boolean }[] {
  const resources = lightroomResourcesDir();
  if (!fs.existsSync(resources)) {
    throw new Error(`Lightroom Classic's profiles were not found: no folder ${resources}`);
  }
  return [
    { root: resources, bundled: true },
    { root: cameraRawDir(), bundled: false },
  ];
}

interface ParsedFile {
  size: bigint;
  mtimeNs: bigint;
  read: ReadProfile | null;
}

const parsedFiles = new Map<string, ParsedFile>();

export function readProfiles(): ReadProfile[] {
  const roots = profileRoots();
  const seen = new Set<string>();
  const parsedOnce = (file: string, parse: () => ReadProfile | null): ReadProfile[] => {
    const { size, mtimeNs } = fs.statSync(file, { bigint: true });
    seen.add(file);
    let parsed = parsedFiles.get(file);
    if (parsed?.size !== size || parsed.mtimeNs !== mtimeNs) {
      parsed = { size, mtimeNs, read: parse() };
      parsedFiles.set(file, parsed);
    }
    return parsed.read ? [parsed.read] : [];
  };
  const profiles = [
    ...roots
      .flatMap(({ root }) => filesUnder(path.join(root, "Settings"), ".xmp"))
      .flatMap((file) => parsedOnce(file, () => parseLook(fs.readFileSync(file, "utf8")))),
    ...roots.flatMap(({ root, bundled }) =>
      filesUnder(path.join(root, "CameraProfiles"), ".dcp").flatMap((file) =>
        parsedOnce(file, () => parseCameraProfile(file, bundled)),
      ),
    ),
  ];
  for (const file of parsedFiles.keys()) if (!seen.has(file)) parsedFiles.delete(file);
  return profiles;
}
