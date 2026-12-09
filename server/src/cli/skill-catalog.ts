import { memorySkillFiles, SkillsExtension, type SkillCatalog } from "@modelcontextprotocol/server/ext/skills";
import { parseBooleanSetting } from "./settings.js";
import { SKILL_FILES } from "./skill-content.js";

export async function servedSkills(raw?: string): Promise<SkillCatalog | null> {
  if (!parseBooleanSetting("LIGHTROOM_AGENT_SERVE_SKILL", raw, true)) return null;
  return SkillsExtension.load(memorySkillFiles({ ...SKILL_FILES }), { strict: true });
}
