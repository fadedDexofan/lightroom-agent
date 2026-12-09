const ORIENTATION = 0x0112;
const EXIF_IFD = 0x8769;
const COLOR_SPACE = 0xa001;
const INTEROP_IFD = 0xa005;
const INTEROP_INDEX = 0x0001;
const UNCALIBRATED = 0xffff;
const ADOBE_RGB_INDEX = "R03";

export interface ExifFacts {
  orientation: number;
  adobeRgb: boolean;
}

export function readExif(tiff: Buffer | undefined): ExifFacts {
  const none = { orientation: 1, adobeRgb: false };
  if (!tiff || tiff.length < 8) return none;
  const order = tiff.toString("latin1", 0, 2);
  if (order !== "II" && order !== "MM") return none;
  const little = order === "II";
  const u16 = (at: number) => (little ? tiff.readUInt16LE(at) : tiff.readUInt16BE(at));
  const u32 = (at: number) => (little ? tiff.readUInt32LE(at) : tiff.readUInt32BE(at));
  const entries = (ifd: number): Map<number, number> => {
    const found = new Map<number, number>();
    if (ifd < 8 || ifd + 2 > tiff.length) return found;
    for (let entry = ifd + 2, left = u16(ifd); left > 0 && entry + 12 <= tiff.length; left--, entry += 12) {
      found.set(u16(entry), entry);
    }
    return found;
  };
  const ifd0 = entries(u32(4));
  const orientationEntry = ifd0.get(ORIENTATION);
  const orientationValue = orientationEntry === undefined ? 1 : u16(orientationEntry + 8);
  const exifEntry = ifd0.get(EXIF_IFD);
  const exif = exifEntry === undefined ? new Map<number, number>() : entries(u32(exifEntry + 8));
  const colorSpace = exif.get(COLOR_SPACE);
  const interopEntry = exif.get(INTEROP_IFD);
  const interop = interopEntry === undefined ? new Map<number, number>() : entries(u32(interopEntry + 8));
  const indexEntry = interop.get(INTEROP_INDEX);
  return {
    orientation: orientationValue >= 1 && orientationValue <= 8 ? orientationValue : 1,
    adobeRgb:
      colorSpace !== undefined &&
      u16(colorSpace + 8) === UNCALIBRATED &&
      indexEntry !== undefined &&
      tiff.toString("latin1", indexEntry + 8, indexEntry + 11) === ADOBE_RGB_INDEX,
  };
}
