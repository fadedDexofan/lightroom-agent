import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { compareVersions, treeDigest, type BuildIdentity } from "../bridge/build-identity.js";
import { PairingLost, PLUGIN_FOLDER, validateBundle, type Paired } from "../bridge/plugin-pairing.js";
import { AGENT_DOCS } from "./agent-docs.js";
import { recoverInterruptedSwap, stagingFolderOf, swapIntoPlace } from "./folder-swap.js";

const CONFLICTING_PLUGIN_FOLDER = "LightroomMCP.lrplugin";

type InstallLocation = { destination: string; other?: string };

export type InstallResult =
  | ({ status: "installed" | "current" | "repaired" } & InstallLocation)
  | ({ status: "replaced"; from: BuildIdentity; to: BuildIdentity } & InstallLocation)
  | ({ status: "foreign"; toolkitId: string | null } & InstallLocation)
  | { status: "conflict"; conflicting: string }
  | { status: "invalid"; source: string };

export type InstallPlan =
  | { kind: "conflict"; conflicting: string }
  | ({ kind: "foreign"; toolkitId: string | null } & InstallLocation)
  | { kind: "absent"; destination: string }
  | ({ kind: "same-build" | "older" | "newer" | "unordered"; installed: BuildIdentity } & InstallLocation);

const TOOLKIT_ID = /LrToolkitIdentifier\s*=\s*['"]([^'"]+)['"]/;
const CONTRACT_VERSION = /\n    VERSION = "([^"]+)",\n/;
const CONTRACT_BUILD = /\n    BUILD = "([^"]+)",\n/;

export function lightroomModulesDir(): string {
  if (process.platform === "win32") {
    const appData = process.env.APPDATA || path.join(os.homedir(), "AppData", "Roaming");
    return path.join(appData, "Adobe", "Lightroom", "Modules");
  }
  return path.join(os.homedir(), "Library", "Application Support", "Adobe", "Lightroom", "Modules");
}

export function lightroomPluginsDir(): string {
  if (process.platform === "win32") {
    const appData = process.env.APPDATA || path.join(os.homedir(), "AppData", "Roaming");
    return path.join(appData, "Adobe", "Lightroom", "Plugins");
  }
  return path.join(os.homedir(), "Library", "Application Support", "Adobe", "Lightroom", "Plugins");
}

function installedBundles(folder: string): string[] {
  const targets = [path.join(lightroomModulesDir(), folder), path.join(lightroomPluginsDir(), folder)];
  return targets.filter((p) => {
    try {
      return fs.statSync(path.join(p, "Info.lua")).isFile();
    } catch {
      return false;
    }
  });
}

function readMatch(file: string, pattern: RegExp): string | null {
  try {
    return pattern.exec(fs.readFileSync(file, "utf8").replace(/\r\n/g, "\n"))?.[1] ?? null;
  } catch {
    return null;
  }
}

function identityOf(bundle: string): BuildIdentity & { toolkitId: string | null } {
  return {
    toolkitId: readMatch(path.join(bundle, "Info.lua"), TOOLKIT_ID),
    version: readMatch(path.join(bundle, "Contract.lua"), CONTRACT_VERSION),
    build: readMatch(path.join(bundle, "Contract.lua"), CONTRACT_BUILD),
  };
}

function describeChange(from: BuildIdentity, to: BuildIdentity): string {
  if (from.version !== to.version) {
    const older = compareVersions(from.version, to.version) === 1 ? ", older" : "";
    return `version ${from.version ?? "unknown"} → ${to.version ?? "unknown"}${older}`;
  }
  return `version ${to.version ?? "unknown"}, build ${from.build ?? "unknown"} → ${to.build ?? "unknown"}`;
}

function copyAdvice(copy: InstallPlan | InstallResult): string {
  if (!("other" in copy) || !copy.other) return "";
  return `The installer targets ${copy.destination}. Another folder named ${PLUGIN_FOLDER} exists at ${copy.other}. Check which path is enabled in Lightroom's Plug-in Manager. `;
}

export function describeInstall(result: InstallResult): string {
  return copyAdvice(result) + describeResult(result);
}

function describeResult(result: InstallResult): string {
  switch (result.status) {
    case "installed":
      return `installed ${result.destination}; restart Lightroom to load it`;
    case "replaced":
      return `replaced ${result.destination} (${describeChange(result.from, result.to)}); restart Lightroom to load it`;
    case "current":
      return `${result.destination} is already this build`;
    case "foreign":
      return (
        `${result.destination} holds another plug-in (${result.toolkitId ?? "no toolkit id"}) and was left alone. ` +
        "Remove it, then install again."
      );
    case "conflict":
      return `The installed ${result.conflicting} binds the same ports. Quit Lightroom, remove that folder, then install again.`;
    case "repaired":
      return `repaired the installed plug-in's files in ${result.destination}; restart Lightroom to load them`;
    case "invalid":
      return `refused: the bundled plug-in ${result.source} does not validate against this server's build, so nothing was installed`;
  }
}

function recoverInterruptedSwaps(): void {
  for (const dir of [lightroomModulesDir(), lightroomPluginsDir()]) {
    recoverInterruptedSwap(path.join(dir, PLUGIN_FOLDER), (aside) => fs.existsSync(path.join(aside, "Info.lua")));
  }
}

function standing(installed: BuildIdentity, own: Paired["plugin"]): "same-build" | "older" | "newer" | "unordered" {
  if (installed.build === own.build) return "same-build";
  const order = compareVersions(installed.version, own.version);
  if (order === null || order === 0) return "unordered";
  return order < 0 ? "older" : "newer";
}

function planInstall(pairing: Paired, recovering: boolean): InstallPlan {
  const [conflicting] = installedBundles(CONFLICTING_PLUGIN_FOLDER);
  if (conflicting) return { kind: "conflict", conflicting };
  if (recovering) recoverInterruptedSwaps();
  const [destination = path.join(lightroomModulesDir(), PLUGIN_FOLDER), other] = installedBundles(PLUGIN_FOLDER);
  if (!fs.existsSync(destination)) return { kind: "absent", destination };
  const { toolkitId, ...installed } = identityOf(destination);
  if (toolkitId !== identityOf(pairing.source).toolkitId) return { kind: "foreign", destination, other, toolkitId };
  return { kind: standing(installed, pairing.plugin), destination, other, installed };
}

function actionFor(plan: InstallPlan): string {
  switch (plan.kind) {
    case "same-build":
      return plan.other
        ? "Restart Lightroom once the installer's copy is enabled."
        : "This server's build is the installed one: restart Lightroom to load it.";
    case "newer":
      return "Update lightroom-agent in this client, or remove an outdated server entry, then restart the client.";
    case "unordered":
      return "To use this server's build, quit the lightroom-agent clients, run this build's install-plugin, restart Lightroom, then start the clients again.";
    default:
      return "Quit the lightroom-agent clients, run this build's install-plugin, check its result, restart Lightroom, then start the clients again.";
  }
}

function installedRefusal(
  plan: { kind: "newer" | "unordered"; installed: BuildIdentity } & InstallLocation,
  own: Paired["plugin"],
): string {
  const leaves = "so this server leaves it alone and does not connect to Lightroom.";
  const facts =
    plan.kind === "newer"
      ? `Lightroom's installed plug-in is version ${plan.installed.version}, newer than this server's version ${own.version}, `
      : `Lightroom's installed plug-in is another build (installed: version ${plan.installed.version ?? "unknown"}, ` +
        `build ${plan.installed.build ?? "unknown"}; this server's: version ${own.version}, build ${own.build}), `;
  return `${copyAdvice(plan)}${facts}${leaves} ${actionFor(plan)}`;
}

function installedFacts(plan: InstallPlan): string {
  switch (plan.kind) {
    case "newer":
      return `The installed plug-in, version ${plan.installed.version}, is newer than this server. `;
    case "unordered":
      return (
        `The installed plug-in is another build of version ${plan.installed.version ?? "unknown"} ` +
        `(build ${plan.installed.build ?? "unknown"}). `
      );
    default:
      return "";
  }
}

export function loadedBuildRefusal(pairing: Paired, loaded: BuildIdentity): string {
  const own = pairing.plugin;
  const plan = planInstall(pairing, false);
  const named =
    loaded.version === null
      ? "an older build that reports no version"
      : `version ${loaded.version}, build ${loaded.build ?? "unknown"}`;
  return (
    `Lightroom has loaded a different plug-in build (loaded: ${named}; this server's: version ${own.version}, ` +
    `build ${own.build}). ${copyAdvice(plan)}${installedFacts(plan)}${actionFor(plan)}`
  );
}

function performInstall(pairing: Paired, plan: InstallPlan): InstallResult {
  if (plan.kind === "conflict") return { status: "conflict", conflicting: plan.conflicting };
  if (plan.kind === "foreign")
    return { status: "foreign", destination: plan.destination, other: plan.other, toolkitId: plan.toolkitId };
  const { destination } = plan;
  const staging = stagingFolderOf(destination);
  try {
    copyDirRecursive(pairing.source, staging);
    if (!validateBundle(staging, pairing.plugin.build)) return { status: "invalid", source: pairing.source };
    if (plan.kind === "absent") {
      fs.renameSync(staging, destination);
      return { status: "installed", destination };
    }
    if (sameFiles(destination, staging)) return { status: "current", destination, other: plan.other };
    swapIntoPlace(staging, destination);
  } finally {
    fs.rmSync(staging, { recursive: true, force: true });
  }
  if (plan.kind === "same-build") return { status: "repaired", destination, other: plan.other };
  return { status: "replaced", destination, other: plan.other, from: plan.installed, to: pairing.plugin };
}

export function installPlugin(pairing: Paired): InstallResult {
  return performInstall(pairing, planInstall(pairing, true));
}

function sameFiles(installed: string, staged: string): boolean {
  const lua = (file: string) => file.endsWith(".lua");
  return treeDigest(installed, lua) === treeDigest(staged, lua);
}

export function admitLeader(pairing: Paired, install: boolean, log: (msg: string) => void): void {
  let plan: InstallPlan;
  try {
    plan = planInstall(pairing, install);
  } catch (err) {
    log(`[install-plugin] failed: ${(err as Error).message}`);
    return;
  }
  if (plan.kind === "newer" || plan.kind === "unordered") {
    throw new PairingLost(installedRefusal({ ...plan, kind: plan.kind }, pairing.plugin));
  }
  if (!install) return;
  try {
    const result = performInstall(pairing, plan);
    if (result.status !== "current" || result.other) log(`[install-plugin] ${describeInstall(result)}`);
  } catch (err) {
    log(`[install-plugin] failed: ${(err as Error).message}`);
  }
}

function copyDirRecursive(src: string, dest: string): void {
  fs.mkdirSync(dest, { recursive: true });
  for (const entry of fs.readdirSync(src, { withFileTypes: true })) {
    const s = path.join(src, entry.name);
    const d = path.join(dest, entry.name);
    if (entry.isDirectory()) copyDirRecursive(s, d);
    else if (entry.isFile() && !AGENT_DOCS.includes(entry.name)) fs.copyFileSync(s, d);
  }
}
