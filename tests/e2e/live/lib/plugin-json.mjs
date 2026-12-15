const trimmed = (text) => (text.includes(".") ? text.replace(/0+$/, "").replace(/\.$/, "") : text);

function significant(value, digits) {
  const [mantissa, exponentText] = value.toExponential(digits - 1).split("e");
  const exponent = Number(exponentText);
  if (exponent >= -4 && exponent < digits) return trimmed(value.toFixed(digits - 1 - exponent));
  return `${trimmed(mantissa)}e${exponent < 0 ? "-" : "+"}${String(Math.abs(exponent)).padStart(2, "0")}`;
}

function numberText(value) {
  if (Number.isInteger(value) && Math.abs(value) < 2 ** 53) return String(value);
  for (const digits of [15, 16]) {
    const text = significant(value, digits);
    if (Number(text) === value) return text;
  }
  return significant(value, 17);
}

const stringText = (text) => JSON.stringify(text).replaceAll("\u007f", "\\u007f");

function encoded(value) {
  if (typeof value === "number") return numberText(value);
  if (typeof value === "string") return stringText(value);
  if (Array.isArray(value)) return `[${value.map(encoded).join(",")}]`;
  if (value !== null && typeof value === "object")
    return `{${Object.entries(value)
      .map(([key, item]) => `${stringText(key)}:${encoded(item)}`)
      .join(",")}}`;
  return JSON.stringify(value);
}

export function pluginJsonBytes(value) {
  return Buffer.byteLength(encoded(value));
}
