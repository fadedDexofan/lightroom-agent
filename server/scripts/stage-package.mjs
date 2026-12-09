import { cp, rm } from 'node:fs/promises';
import path from 'node:path';
import { AGENT_DOCS } from '../dist/install/agent-docs.js';

const staged = [
  {
    root: '../LightroomAgent.lrplugin/',
    copies: [['../../plugin/LightroomAgent.lrplugin/', '../LightroomAgent.lrplugin/']],
    filter: (source) => !AGENT_DOCS.includes(path.basename(source)),
  },
  { root: '../skills/', copies: [['../../skills/lightroom-agent/', '../skills/lightroom-agent/']] },
];
const removing = process.argv.includes('--remove');
for (const { root, copies, filter } of staged) {
  await rm(new URL(root, import.meta.url), { recursive: true, force: true });
  if (removing) continue;
  for (const [source, destination] of copies) {
    await cp(new URL(source, import.meta.url), new URL(destination, import.meta.url), { recursive: true, filter });
  }
}
