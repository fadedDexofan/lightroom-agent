export const DEFAULT_READ_ONLY = false;

export function parseBooleanSetting(name: string, raw: string | undefined, fallback: boolean): boolean {
  const value = raw?.trim() ?? "";
  if (value === "") return fallback;
  if (value === "false" || value === "0") return false;
  if (value === "true" || value === "1") return true;
  throw new Error(
    `${name} has invalid value "${value}". Accepted values: true, 1, false, 0; unset or empty means ${fallback}.`,
  );
}
