# Installation

Install lightroom-agent in each agent you use; every route ends with the same [Lightroom step](#finish-in-lightroom).

## Claude Code

Install it as in the [Quick start](../README.md#quick-start). The plugin brings the server with every toolset and the bundled [skill](../README.md#the-bundled-skill). To update, run `claude plugin marketplace update lightroom-agent`, then `claude plugin update lightroom-agent@lightroom-agent`; to uninstall, `claude plugin uninstall lightroom-agent@lightroom-agent`. After installing or updating, restart Claude Code.

## Codex CLI

```sh
codex plugin marketplace add fadedDexofan/lightroom-agent
codex plugin add lightroom-agent@lightroom-agent
```

To update, run `codex plugin marketplace upgrade lightroom-agent`, start a new session, then restart Lightroom once; if the session has no Lightroom tools, remove the plugin and add it again. To uninstall, `codex plugin remove lightroom-agent@lightroom-agent`. `codex exec` starts the first turn without waiting for MCP servers, so the Lightroom tools can appear several seconds into the session. With Codex CLI 0.170.0, `codex exec` offered no MCP tools while `approval_policy` was `"never"`.

If the plugin's tools do not appear, declare the server in `~/.codex/config.toml`, with `<version>` replaced by your release (`codex plugin list` shows it). This entry replaces the plugin's server; keep its version equal to the plugin's when you update.

```toml
[mcp_servers.lightroom]
command = "npx"
args = ["-y", "lightroom-agent@<version>"]
env = { LIGHTROOM_AGENT_TOOLSETS = "all", LIGHTROOM_AGENT_SERVE_SKILL = "false" }
env_vars = ["LIGHTROOM_AGENT_REQUEST_PORT", "LIGHTROOM_AGENT_RESPONSE_PORT", "LIGHTROOM_AGENT_READ_ONLY"]
```

## Claude Desktop

Download `lightroom-agent-<version>.mcpb` from the [latest release](https://github.com/fadedDexofan/lightroom-agent/releases) and open it; Claude Desktop installs it as an extension. Its settings set the toolsets, read-only mode and the plug-in's request and response ports. To update, open the newer release's `.mcpb`; to uninstall, remove the extension in Claude Desktop's settings.

## Any other MCP client

Set the command, arguments and environment below in your client's MCP settings. The example is for clients that accept an `mcpServers` object. Replace `<version>` with the [latest release](https://github.com/fadedDexofan/lightroom-agent/releases)'s version.

```json
{
  "mcpServers": {
    "lightroom": {
      "command": "npx",
      "args": ["-y", "lightroom-agent@<version>"],
      "env": { "LIGHTROOM_AGENT_TOOLSETS": "all" }
    }
  }
}
```

`all` adds the Develop and mask tools to the default `core` set. Keep the version pinned: the server refuses to work with a plug-in of another build, so every client should run the same one. To update, change the version in every client. The server serves the skill to clients that load skills from MCP servers, and offers it to every client as the MCP prompt `guide`.

## The plug-in from the release zip

The server installs the Lightroom plug-in when an MCP client starts it. The command line's `call` does not, so if you use only `call`, install the plug-in first:

1. Quit Lightroom Classic.
2. From the release that matches your server's version, download `LightroomAgent.lrplugin-<version>.zip` and unzip it.
3. If `LightroomAgent.lrplugin` is already in Lightroom's Modules or Plugins folder, update it in place with `npx -y lightroom-agent@<version> install-plugin` instead (see [Finish in Lightroom](#finish-in-lightroom)). Otherwise move the unzipped folder into the Modules folder: `~/Library/Application Support/Adobe/Lightroom/Modules/` on macOS, `%APPDATA%\Adobe\Lightroom\Modules\` on Windows. Create `Modules` if it does not exist. If `LightroomMCP.lrplugin` is installed, delete it: both plug-ins use the same ports.
4. Open Lightroom and check its status as in steps 2 and 3 of [Finish in Lightroom](#finish-in-lightroom). Then run `npx -y lightroom-agent@<version> call list_collections` with the version from step 2. It prints the result as JSON and exits with code 0 when the call succeeds.

The zip and the npm package of one release carry the same plug-in build, so that release's server accepts the copy and leaves it alone.

## From source

The build needs Node.js and [rustup](https://rustup.rs/), which installs the pinned Rust toolchain with its `wasm32-wasip1` target on the first build, for the server's image codec, which measures images and scales, crops or recompresses the JPEGs the server sends; a preview that already fits passes through unchanged.

```sh
git clone https://github.com/fadedDexofan/lightroom-agent.git
cd lightroom-agent
npm --prefix server ci
npm --prefix server run build

# Claude Code, in this directory only (add --scope user for all projects)
claude mcp add lightroom -e LIGHTROOM_AGENT_TOOLSETS=all -- node "$PWD/server/dist/index.js"
# Codex
codex mcp add lightroom --env LIGHTROOM_AGENT_TOOLSETS=all --env LIGHTROOM_AGENT_REQUEST_PORT=58763 --env LIGHTROOM_AGENT_RESPONSE_PORT=58764 --env LIGHTROOM_AGENT_READ_ONLY=false -- node "$PWD/server/dist/index.js"
```

Before running the Codex command, adjust the ports to match Plug-in Manager and change `LIGHTROOM_AGENT_READ_ONLY=false` to `LIGHTROOM_AGENT_READ_ONLY=true` for read-only access.

To update, pull, run `npm --prefix server run build`, quit every client, run `node server/dist/index.js install-plugin`, restart Lightroom, then start the clients. A server updates an older plug-in on its own; a checkout whose version equals the installed one but whose build differs needs this explicit install. [CONTRIBUTING.md](../CONTRIBUTING.md) covers working on the code.

## Finish in Lightroom

1. Start your agent. Its lightroom-agent server installs the Lightroom plug-in, updates an older one or repairs its own build.
2. Quit Lightroom Classic if it is running, open it and bring its window to the front. Lightroom starts plug-ins only then.
3. In **File → Plug-in Manager**, select **Lightroom Agent**: its status reads `Running: true`. If it reads `false`, click **Start Server**.
4. Ask your agent: *List my Lightroom collections.* It answers with your collection names, or says the catalog has none. If it does not, see [Something not working?](../README.md#something-not-working)

After any update, restart all your clients first, then Lightroom, so that it loads the installed plug-in. Until it does, tool calls fail with "Lightroom has loaded a different plug-in build". If a client refuses the plug-in installed on disk, find its message in [Troubleshooting](../README.md#troubleshooting).

## The focus component

`assess_focus` ranks bursts of birds and people by eye blur, with a separate ranking by blur across the bird or face when no eye is usable. A region needs measurable edges to receive a score. It uses the focus worker and its three models, an optional component outside the MIT packages. It can locate the subject and any measured eye for any camera whose developed frame matches Lightroom’s stored dimensions. Without it the call fails and names the command below; the other tools work without it. `npx -y lightroom-agent@<version> install-focus` (or `node server/dist/index.js install-focus` in a checkout) downloads, from the GitHub release of the server's own version, the worker built for this computer (macOS on Apple silicon or Windows x64), the three models, their licence texts and the source notice, checks each file against the release's `focus-SHA256SUMS`, and only then replaces `~/.config/lightroom-agent/focus` with them; the previous component stays until the new one is in place, and an install that was interrupted is put right by the next one. Its last line names the licences: the worker's own code is MIT and links rawler under LGPL-2.1, the bird models are AGPL-3.0 and YuNet is MIT licensed. The worker must be the server's version, so run the command again after updating lightroom-agent. A checkout between releases has no release of its own version to download from.

## install-plugin and uninstalling

`node server/dist/index.js install-plugin` (or `npx -y lightroom-agent@<version> install-plugin`) copies the server's plug-in over its existing copy in Lightroom's Modules or Plugins folder, otherwise into the Modules folder. It replaces an installed copy whose Lua files differ from its build's, older or newer alike, says so when that is a downgrade, and leaves an identical one alone. It refuses while a running lightroom-agent server on the same ports owns the plug-in, so quit your clients first; with custom ports, see [the reference](reference.md#configuration). If a `LightroomMCP.lrplugin` is installed, it refuses, because both use the same ports: quit Lightroom and delete that folder first.

To uninstall, remove the agent's plugin or server entry, then delete the installed `LightroomAgent.lrplugin` folder (Plug-in Manager shows where it is) and `~/.config/lightroom-agent`.
