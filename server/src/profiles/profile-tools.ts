import type { CallOptions, Dispatcher } from "../bridge/dispatcher.js";
import type { Input, OnePhoto, PluginReply } from "../tools/tool-result.js";
import { readProfiles, type ProfileFile, type ReadProfile } from "./profile-files.js";

export interface ListProfilesArgs {
  photo_ids: OnePhoto;
}

export type SetProfileArgs =
  | { photo_ids: readonly Input[]; amount: number }
  | { photo_ids: readonly Input[]; profile: string; group?: string }
  | { photo_ids: readonly Input[]; uuid: string };

interface Choices {
  photo_id: string;
  camera: string;
  camera_matched?: boolean;
  choices: { index: number; settable: boolean; reason?: string }[];
}

interface ListedProfile {
  name: string;
  uuid?: string;
  settable: boolean;
  why_not?: string;
}

function installedProfiles(): ReadProfile[] | PluginReply {
  try {
    return readProfiles();
  } catch (error) {
    return { error: `${(error as Error).message}; nothing was sent to Lightroom`, effect: "none" };
  }
}

function grouped(profiles: ProfileFile[], choices: Choices["choices"]): { group: string; profiles: ListedProfile[] }[] {
  const groups = new Map<string, ListedProfile[]>();
  for (const { index, settable, reason } of choices) {
    const profile = profiles[index - 1];
    const listed: ListedProfile = {
      name: profile.name,
      ...(profile.kind === "look" ? { uuid: profile.uuid } : {}),
      settable,
      ...(reason ? { why_not: reason } : {}),
    };
    groups.set(profile.group, [...(groups.get(profile.group) ?? []), listed]);
  }
  return [...groups]
    .sort(([left], [right]) => left.localeCompare(right))
    .map(([group, listed]) => ({ group, profiles: listed.sort((left, right) => left.name.localeCompare(right.name)) }));
}

export async function listProfiles(
  args: ListProfilesArgs,
  dispatcher: Pick<Dispatcher, "call">,
  budgetMs: number,
  options?: CallOptions,
): Promise<PluginReply> {
  const read = installedProfiles();
  if (!Array.isArray(read)) return read;
  const profiles = read.map(({ profile }) => profile);
  const reply = await dispatcher.call(
    "read_profile_choices",
    { photo_ids: args.photo_ids, profiles },
    budgetMs,
    options,
  );
  const answer = reply.result?.data as Choices | undefined;
  if (reply.error !== undefined || answer === undefined) return reply;
  const warnings = answer.camera_matched === false ? [`no camera-specific profiles matched '${answer.camera}'`] : [];
  return {
    ...reply,
    result: {
      ...reply.result,
      data: { photo_id: answer.photo_id, camera: answer.camera, groups: grouped(profiles, answer.choices) },
      ...(warnings.length ? { warnings: [...(reply.result?.warnings ?? []), ...warnings] } : {}),
    },
  };
}

function wanted(args: Exclude<SetProfileArgs, { amount: number }>): (profile: ProfileFile) => boolean {
  if ("uuid" in args) return (profile) => profile.kind === "look" && profile.uuid === args.uuid;
  return (profile) => profile.name === args.profile && (args.group === undefined || profile.group === args.group);
}

function nameOf(args: Exclude<SetProfileArgs, { amount: number }>): string {
  if ("uuid" in args) return `with the uuid ${args.uuid}`;
  return `named ${args.profile}${args.group === undefined ? "" : ` in ${args.group}`}`;
}

export async function setProfile(
  args: SetProfileArgs,
  dispatcher: Pick<Dispatcher, "call">,
  budgetMs: number,
  options?: CallOptions,
): Promise<PluginReply> {
  if ("amount" in args) {
    return dispatcher.call("write_profile", { photo_ids: args.photo_ids, amount: args.amount }, budgetMs, options);
  }
  const read = installedProfiles();
  if (!Array.isArray(read)) return read;
  const candidates = read.filter(({ profile }) => wanted(args)(profile));
  if (candidates.length === 0) {
    return {
      error: `No installed profile is ${nameOf(args)}: list_profiles lists the profiles a photo can take; nothing was written`,
      effect: "none",
    };
  }
  const bases = new Set(
    candidates.flatMap(({ profile }) => (profile.kind === "look" && profile.base ? [profile.base] : [])),
  );
  return dispatcher.call(
    "write_profile",
    {
      photo_ids: args.photo_ids,
      candidates: candidates.map(({ profile, settings }) => ({ ...profile, settings })),
      bases: read.flatMap(({ profile }) => (profile.kind === "dcp" && bases.has(profile.name) ? [profile] : [])),
    },
    budgetMs,
    options,
  );
}
