import { realpathSync } from "node:fs";
import os from "node:os";

export const ALLOWED_CATALOGS_SETTING = "LIGHTROOM_AGENT_ALLOWED_CATALOGS";

type NamePart = string | { readonly any: "run" | "character" };
type NamePattern = readonly NamePart[] | { readonly any: "names" };
interface CatalogPattern {
  readonly root: string;
  readonly names: readonly NamePattern[];
}
export type AllowedCatalogs = readonly CatalogPattern[];

const NAME_PART = /\[([*?[])\]|([*?[])|[^*?[]+/g;

function invalid(problem: string): Error {
  return new Error(
    `${ALLOWED_CATALOGS_SETTING} is invalid: ${problem}. ` +
      "Accepted form: a JSON array of one or more absolute catalog paths or globs " +
      "(* and ? within a name, ** as a whole name, a literal *, ? or [ as [*], [?] or [[]); " +
      "unset or empty turns the check off.",
  );
}

const onWindows = () => process.platform === "win32";
const separator = () => (onWindows() ? "\\" : "/");

function splitPath(path: string, entry: string): { root: string; names: string[] } {
  const spelled = onWindows() ? path.replaceAll("/", "\\") : path;
  const root = (onWindows() ? /^(?:[A-Za-z]:\\|\\\\)/ : /^\//).exec(spelled)?.[0];
  if (root === undefined) throw invalid(`${JSON.stringify(entry)} is not an absolute path`);
  return { root, names: spelled.slice(root.length).split(separator()) };
}

function unmatchable(name: string): string | undefined {
  if (name === "" || name === "." || name === "..") return 'an empty, "." or ".." name';
  if (name.includes("\0")) return "a NUL character";
  if (/\p{Surrogate}/u.test(name)) return "a lone surrogate";
  if (!onWindows() && name.includes("\\")) return "a backslash";
  return undefined;
}

function escaped(path: string): string {
  return path.replace(/[*?[]/g, "[$&]");
}

function namePattern(name: string, entry: string): NamePattern {
  if (name === "**") return { any: "names" };
  return Array.from(name.matchAll(NAME_PART), ([text, literal, special]): NamePart => {
    if (special === "[") throw invalid(`${JSON.stringify(entry)} has a [ outside [*], [?] and [[]`);
    if (special) return { any: special === "*" ? "run" : "character" };
    return literal ?? text;
  });
}

function catalogPattern(entry: string): CatalogPattern {
  const inHome = (onWindows() ? /^~[\\/]/ : /^~\//).test(entry);
  const expanded = inHome ? escaped(os.homedir()) + entry.slice(1) : entry;
  const { root, names } = splitPath(expanded, entry);
  const problem = names.map(unmatchable).find((found) => found !== undefined);
  if (problem !== undefined) throw invalid(`${JSON.stringify(entry)} has ${problem}`);
  return { root, names: names.map((name) => namePattern(name, entry)) };
}

function literalPath({ root, names }: CatalogPattern): string | undefined {
  const literal: string[] = [];
  for (const name of names) {
    if ("any" in name || !name.every((part) => typeof part === "string")) return undefined;
    literal.push(name.join(""));
  }
  return root + literal.join(separator());
}

function realPath(path: string, entry: string): string {
  try {
    return realpathSync.native(path);
  } catch (error) {
    const { code, message } = error as NodeJS.ErrnoException;
    if (code !== "ENOENT" && code !== "ENOTDIR") {
      console.error(
        `${ALLOWED_CATALOGS_SETTING}: the real path of ${JSON.stringify(entry)} could not be read, so it counts only as written: ${JSON.stringify(message)}`,
      );
    }
    return path;
  }
}

function spellings(entry: string): CatalogPattern[] {
  const written = catalogPattern(entry);
  const literal = literalPath(written);
  if (literal === undefined) return [written];
  const real = realPath(literal, entry);
  if (real === literal) return [written];
  const { root, names } = splitPath(real, entry);
  return [written, { root, names: names.map((name) => [name]) }];
}

export function parseAllowedCatalogs(raw?: string): AllowedCatalogs | undefined {
  const value = raw?.trim() ?? "";
  if (value === "") return undefined;
  let entries: unknown;
  try {
    entries = JSON.parse(value);
  } catch (error) {
    throw invalid(`it is not JSON: ${(error as Error).message}`);
  }
  if (!Array.isArray(entries) || entries.length === 0) throw invalid("it is not an array with at least one entry");
  return entries.flatMap((entry: unknown) => {
    if (typeof entry !== "string") throw invalid(`${JSON.stringify(entry)} is not a string`);
    return spellings(entry);
  });
}
