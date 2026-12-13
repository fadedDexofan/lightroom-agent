# Lightroom Agent

A Lightroom Classic API for agents, served by one backend behind an MCP server and a scriptable CLI.

Local, untracked facts about the owner and this machine are in `CLAUDE.local.md` when it exists; read it first.

The aim is a better tool than the existing ones, judged by the quality of the photographs an agent can produce with it and by how much of Lightroom it can drive. Those two outrank token cost and development effort.

## Ownership

This codebase is yours: what it's for and how it's built are your call, and you'll keep building on it.

- The API is pre-release. A tool's shape, name, default or vocabulary stays only while it is the best one for the calling agent; "it was like this before" is not a reason. Update README and its translations, docs/ (reference, installation and their translations), GLOSSARY, the ADRs, the bundled skill and the `CLAUDE.md` that describes the area in the same change as the API.
- Outside your ownership: the user's catalog and photographs, what is installed into their Lightroom and when a live session takes it over, publication (push, release, the MIT license) and the order of work the maintainer has set. These need the maintainer's explicit word.

## Working rules

- Every change meets the execution covenant in [`.claude/rules/00-covenant.md`](.claude/rules/00-covenant.md); Claude Code loads it, other agents read it before their first change.
- Keep the MIT license and its copyright notices.
- Keep each `AGENTS.md` a symlink to the `CLAUDE.md` beside it. Verify any behavior claim in these files against the current source before relying on it, and fix the file in the change that makes it stale.
- This repository holds technical API facts, contracts and mechanics. API work supplies capabilities, stable identities, render provenance and verifiable outcomes; it never silently turns an experimental score into a culling rule.
- `skills/lightroom-agent` is the bundled skill. `npm run build` regenerates from it the skill files the server serves through the MCP skills extension (unless `LIGHTROOM_AGENT_SERVE_SKILL` is false, which the plugins' launch lines set), the MCP prompt `guide` and the mcpb prompt, and fails when a file passes 100,000 bytes or the skill 400,000, Claude Code's limits for a served skill; the npm package, the repository-root plugin and `codex/` carry the folder itself. `agents/openai.yaml` is its metadata for Codex.
- CLI and MCP share tool contracts and access policy. Reuse the existing bridge and Develop session lifecycle; do not add a second Lua protocol or catalog model.
- Develop and test offline by default. Never install or reload a plug-in, restart Lightroom, switch the open catalog or change a user's photos as a side effect of development or tool discovery.
- The Lightroom tools act on whatever catalog Lightroom has open; do not call them without the user's permission. To run this checkout's server from a client, add it as CONTRIBUTING.md describes.
- For undocumented APIs, distinguish a discovered symbol, a callable signature, a persisted effect and a verified render. Widen a version or format guard only with evidence from that exact Lightroom version.
- Keep one mutating worker; delegate independent read-only investigation. The parent owns integration, final checks and exact staging. Do not push, release or publish without the maintainer's instruction.
- Add no source comments, docstrings or diagnostic suppressions unless explicitly required.
- Test behavior through existing boundaries.

## Commands and checks

Run from the repository root; `.mise.toml` and `server/package.json` define the tasks.

- `mise run build` (`npm run build` in `server/`) regenerates the generated files from their sources (`server/package.json` and `server/scripts/` say how). Never edit `skill-content.ts`, `focus-release.ts`, `Contract.lua`, `codex/skills/`, the manifest's `prompts`, `tools` and port defaults, or `server.json`'s port defaults by hand; `version`, `description` and `author` come from `server/package.json` through `bump-version`; its other fields are edited in place.
- `lightroom.yml` holds the SDK globals; `.luacheckrc` reads it from the repository root, so run luacheck through `lua:lint`.

Before committing, run the checks in CONTRIBUTING.md "Check your change" after your final edit; commit messages follow its "Commits and pull requests".

CI (`.github/workflows/`) runs those checks. On a pull request that changes only documentation (`scripts/ci-changes.mjs` decides), the three Build & Test legs report success without building or testing. A live-kit unit run never substitutes for validation in Lightroom.

## Layout

- `server/`: TypeScript MCP server and CLI (strict, ESM with NodeNext: imports carry the `.js` extension). Its modules sit in capability folders under `src/`: `bridge` (plug-in sockets, broker, liveness, pairing, ports, identities, the generated contract), `tools` (tool contracts, one module per tool group in `tools/contracts/`, access policy and dispatch), `develop`, `export` (previews and renders), `catalog` (server-run catalog reads), `profiles` (profile files), `focus` (the focus component and its installer), `install` and `cli` (command line and MCP server start); `src/index.ts`, the bin, and `src/version.ts` stay at the root. `tests/` mirrors the folders beside the shared `helpers/` and `fixtures/`.
- `plugin/LightroomAgent.lrplugin/`: the Lua plug-in, pure Lua and the same on macOS and Windows. Its modules sit in capability folders (`masks`, `develop`, `spots`, `profiles`, `catalog`, `export`, `views`, `bridge`, `shared`); the root keeps `Info.lua`, the generated `Contract.lua`, `PluginLoader.lua` and the scripts `Info.lua` names, which Lightroom loads by file name. Specs are in `plugin/spec/`.
- `focus-worker/`: the focus worker, a Rust binary (MIT; it links rawler, LGPL-2.1).
- `image-orientation/`: the one home of image orientation geometry (MIT): the eight orientations, the size swap and the displayed-to-stored position, used by both Rust crates as a plain path dependency, so each keeps its own lockfile, release profile and cargo-deny config (both allow wildcard paths for this unpublished crate); EXIF numbers are parsed in `measure-image/src/exif.rs`, catalog codes (`AB`…`DA`) in `focus-worker/src/orientation.rs`. Its `LICENSE` is the licence text `build-measure-wasm.mjs` collects for it.
- `measure-image/`: the server's image codec, a Rust crate built to `wasm32-wasip1` with SIMD128 (`.cargo/config.toml`) and shipped as `dist/measure-image.wasm`, with `dist/measure-image-licenses.txt`, in the npm package and the `.mcpb` (the Lua plug-in never runs it); its decode fixtures, their generator and libjpeg-turbo's reference measures are in `fixtures/`.
- `tests/e2e/live/`: the live kit. `tests/e2e/mcp-runner.mjs` drives the built server; `manual-test.mjs` probes the plug-in over raw TCP.
- `docs/adr/`: accepted decisions. `GLOSSARY.md`: the terms these documents use.
- Repository root: the plugin for agent hosts (`plugin.json`, `mcp.json`, `.claude-plugin/`, `.agents/plugins/marketplace.json`), the Codex package `codex/` (a legacy `.codex-plugin` manifest, `.mcp.json` and a generated copy of the skill, so Codex does not budget its tools as an Agent Plugins server), the MCP registry entry `server.json` and the Claude Desktop bundle `mcpb/`.

## Subsystem notes

Each subsystem's mechanics are in a `CLAUDE.md` beside its code, which loads when a file in that folder is read; read the one that covers a change before making it, also from elsewhere. The plug-in's install, its packages and the live kit's candidate install leave the file names `server/src/install/agent-docs.ts` lists out of the bundle, and `release.mjs check-packages` refuses a package whose plug-in holds one.

- [`plugin/LightroomAgent.lrplugin/CLAUDE.md`](plugin/LightroomAgent.lrplugin/CLAUDE.md): any plug-in Lua: module loading, catalog writes and the outcome classes (ADR 0001, with `server/src/tools/tool-result.ts`).
- [`plugin/LightroomAgent.lrplugin/bridge/CLAUDE.md`](plugin/LightroomAgent.lrplugin/bridge/CLAUDE.md): the plug-in's sockets, its start, reload and log (`PluginInfoProvider.lua`, `PluginInit.lua`, `PluginShutdown.lua`, `shared/Log.lua`), request budgets and timeouts.
- [`server/src/bridge/CLAUDE.md`](server/src/bridge/CLAUDE.md): ports, leader election and the broker, the server's timing log, pairing and build identities.
- [`server/src/install/CLAUDE.md`](server/src/install/CLAUDE.md): installing the plug-in.
- [`plugin/LightroomAgent.lrplugin/catalog/CLAUDE.md`](plugin/LightroomAgent.lrplugin/catalog/CLAUDE.md): catalog reads, `PhotoBatch`, import and metadata writes.
- [`plugin/LightroomAgent.lrplugin/develop/CLAUDE.md`](plugin/LightroomAgent.lrplugin/develop/CLAUDE.md): Develop sessions, pending edits, the crop tool, read-back, Point Color, Guided Upright, Enhance, rotation and treatment.
- [`server/src/develop/CLAUDE.md`](server/src/develop/CLAUDE.md): the Develop queue, develop keys, `set_develop_settings` and `set_crop`.
- [`plugin/LightroomAgent.lrplugin/masks/CLAUDE.md`](plugin/LightroomAgent.lrplugin/masks/CLAUDE.md): masks and AI masks (ADR 0002, ADR 0003).
- [`plugin/LightroomAgent.lrplugin/spots/CLAUDE.md`](plugin/LightroomAgent.lrplugin/spots/CLAUDE.md): spots, Distracting People and Reflection Removal.
- [`plugin/LightroomAgent.lrplugin/profiles/CLAUDE.md`](plugin/LightroomAgent.lrplugin/profiles/CLAUDE.md): profiles, white balance and Lightroom's copy and paste.
- [`server/src/profiles/CLAUDE.md`](server/src/profiles/CLAUDE.md): reading profile files.
- [`plugin/LightroomAgent.lrplugin/views/CLAUDE.md`](plugin/LightroomAgent.lrplugin/views/CLAUDE.md): modules and the slideshow.
- [`plugin/LightroomAgent.lrplugin/export/CLAUDE.md`](plugin/LightroomAgent.lrplugin/export/CLAUDE.md): export sessions, export presets and file names.
- [`server/src/export/CLAUDE.md`](server/src/export/CLAUDE.md): previews, renders and the export settings and formats.
- [`server/src/catalog/CLAUDE.md`](server/src/catalog/CLAUDE.md): the image measures, `measure_image` and the codec loader.
- [`measure-image/CLAUDE.md`](measure-image/CLAUDE.md): the image codec's decoders, encoder and resample.
- [`focus-worker/CLAUDE.md`](focus-worker/CLAUDE.md): the focus worker and its release assets.
- [`server/src/focus/CLAUDE.md`](server/src/focus/CLAUDE.md): `install-focus` and `assess_focus`.
- [`scripts/CLAUDE.md`](scripts/CLAUDE.md): versions and releases.
- [`tests/e2e/live/CLAUDE.md`](tests/e2e/live/CLAUDE.md): any live run.

## Adding a tool

- Add its contract to its tool group's module in `server/src/tools/contracts/` with `run: { plugin: "<folder>/HandlerX.fn" }`, naming the handler's module path, `run: { server }` for a server-run tool, or `run: { local }` for a tool that never reaches Lightroom; internal plug-in actions go in `PLUGIN_ACTIONS`. The registry `server/src/tools/tool-contracts.ts` collects the groups in the order the tools are listed. `server/tests/fixtures/published-tools.json` pins every published tool; CONTRIBUTING.md says how to rewrite it. Put the handler in `plugin/LightroomAgent.lrplugin/<folder>/HandlerX.lua`, in the capability folder it belongs to, and declare new SDK globals in `lightroom.yml`.
- Mark the action `develop` when its handler reads or writes a photo's develop state or opens Develop: `drives` when it opens a photo in Develop or calls `LrDevelopController`, `settings` when it writes saved settings without either (a mask batch that runs through `DevelopBatch` without switching to Develop is `settings`), `reads` for a read. The queue treats the three alike; the value states why the tool waits and selects its published sentence. Mark a server-run tool only when its requests must share one turn, as a read before its write does. A new SDK getter or write of develop state joins the scan's list in `tests/helpers/lua-reach.ts`.
- Run `npm run build` to regenerate `Contract.lua`, whose `BUILD` changes with any plug-in Lua file; a Vitest test fails while it is stale, so rebuild after a Lua edit.
- `tools/call` refuses a name with no contract, so internal actions such as `write_develop_settings` are reachable only over the raw TCP probe.

## Live kit

- Live runs need the user's permission and exclusive control of Lightroom; one agent writes at a time.
- Before any live run, read [`tests/e2e/live/CLAUDE.md`](tests/e2e/live/CLAUDE.md): its rules bind.
