<p align="center"><b>English</b> | <a href="README.ru.md">Русский</a> | <a href="README.zh-TW.md">繁體中文</a> | <a href="README.ja.md">日本語</a></p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/banner-dark.png">
    <img src="docs/assets/banner-light.png" alt="lightroom-agent: let your AI agent edit in Lightroom Classic and check its own work" width="100%">
  </picture>
</p>

<div align="center">

[![npm](https://img.shields.io/npm/v/lightroom-agent?logo=npm&label=npm)](https://www.npmjs.com/package/lightroom-agent)
[![npm downloads](https://img.shields.io/npm/dm/lightroom-agent?logo=npm&label=downloads)](https://www.npmjs.com/package/lightroom-agent)
[![CI](https://img.shields.io/github/actions/workflow/status/fadedDexofan/lightroom-agent/ci.yml?branch=main&logo=github&label=CI)](https://github.com/fadedDexofan/lightroom-agent/actions/workflows/ci.yml)
[![License](https://img.shields.io/github/license/fadedDexofan/lightroom-agent)](LICENSE)
[![Lightroom Classic 15+](https://img.shields.io/badge/Lightroom_Classic-15%2B-31A8FF)](#quick-start)
[![macOS](https://img.shields.io/badge/macOS-tested-000000?logo=apple&logoColor=white)](#when-not-to-use-it)

**[Quick start](#quick-start)** · **[What it can do](#what-your-agent-can-do)** · **[Installation](docs/installation.md)** · **[Reference](docs/reference.md)** · **[Troubleshooting](#troubleshooting)**

</div>

lightroom-agent is an MCP server and a Lightroom Classic plug-in. It gives Claude Code, Codex or any other MCP client tools for your catalog, Develop, masks and export. A bundled skill teaches the agent to cull and edit with them, and to check each edit on Lightroom's own render.

<p align="center">
  <img src="docs/assets/demo-before.jpg" alt="The Louvre and the Seine as shot" width="49%">
  <img src="docs/assets/demo-after.jpg" alt="The same photo after the agent's edit" width="49%">
</p>
<p align="center"><sub>Left: a CC0 Sony raw as shot. Right: after the agent's edit, made with the two calls below.</sub></p>

| The agent called | What changed |
| --- | --- |
| `set_develop_settings` | The whole photo, with ten sliders: among them Highlights −45, Shadows +30, Contrast +12 and Vibrance +18 |
| `create_mask` (`sky`) | Only the sky: Exposure −0.35, Highlights −25, Dehaze +12, Saturation +12, Clarity +6 |

> **Works with:** Claude Code, Codex CLI, Claude Desktop and any other MCP client over stdio.<br>
> **Needs:** Lightroom Classic 15.0 or later on macOS (Windows is untested) and Node.js 20 or later.

## Quick start

1. In Claude Code, install the plugin:

   ```text
   /plugin marketplace add fadedDexofan/lightroom-agent
   /plugin install lightroom-agent@lightroom-agent
   ```

2. Quit Claude Code and start it again. Its lightroom-agent server starts with the session and installs the Lightroom plug-in: the folder `~/Library/Application Support/Adobe/Lightroom/Modules/LightroomAgent.lrplugin` appears.
3. Quit Lightroom Classic if it is running, open it and bring its window to the front. In **File → Plug-in Manager**, select **Lightroom Agent**: its status reads `Running: true`. If it reads `false`, click **Start Server**.
4. Ask Claude: *List my Lightroom collections.* It answers with your collection names, or says the catalog has none.

For Codex, Claude Desktop or another client, and to update or uninstall, see [Installation](docs/installation.md).

### Something not working?

1. Bring Lightroom's window to the front once: Lightroom starts plug-ins only then.
2. In **Plug-in Manager**, select Lightroom Agent and read its server status (also under **Library → Plug-in Extras → Lightroom Agent — Show Status**). If `Running` is `false`, click **Start Server**. Once your agent's server has connected, `Request socket connected` and `Response socket connected` both read `true`. The status shows the state at the moment you open it; open it again for a fresh reading. If either line stays `false`, check that your client started its lightroom-agent server and that its ports match the ones in Plug-in Manager.
3. Look up the agent's error message in [Troubleshooting](#troubleshooting).

## What your agent can do

| | With these tools | Ask, for example |
| --- | --- | --- |
| **Cull** | Search the catalog by file type (including HEIC) and other filters, rank bird and portrait bursts by blur along measurable edges of the eye or, separately, the whole bird or face, and locate the subject and eye on any camera whose developed frame matches Lightroom’s stored dimensions (an optional component, [installed separately](docs/installation.md#the-focus-component)), compare frames on previews, try one temporary development on up to 20 frames or compare 2–8 variants of one photo in memory when possible, using a temporary virtual copy for profiles, Auto Tone and other edits that need one, view the renders together on one numbered contact sheet, measure channel clipping, colour cast, colourfulness and log-average lightness across the frame and in named regions such as the subject, read the box around the subject Lightroom's Subject mask found, and judge sharpness on 1:1 crops of a full-resolution render | *Cull yesterday's bird photos. Reject what is soft at 1080 px wide and tell me why.* |
| **Develop** | Read saved settings with `get_develop_settings`, which lists values Lightroom has yet to fill in under `unavailable`. Open the photo in Develop and read again if you need those values. Set sliders, set or copy As Shot or Auto white balance so Lightroom derives values for each photo, adjust white balance on JPEG, TIFF, PNG, HEIC and DNG photos with a known slider pair, edit in HDR and set how its SDR version looks, set how strongly a lens profile corrects distortion and vignetting, crop, rotate, straighten perspective along guide lines, paint a free-form Remove stroke or add a Remove or Heal circle, including on DNG film scans, adjust a Heal's opacity or delete a spot by its id, remove distracting people and reflections, shift one colour family across the whole photo with global Point Color, add detail and resolution with Raw Details and Super Resolution, choose a colour or black and white profile for a raw photo, apply and save presets (masks included), match one photo's look on others while each keeps its own exposure, sharpening and noise reduction, bring a photo towards a reference picture outside the catalog by measuring both; keep the old edit in snapshots and virtual copies. Full copies skip Guided Upright and all Upright matrices and transfer lens profile identity only between matching known lenses. Applying a snapshot warns if nothing visibly changed in the saved settings | *Develop DSC_0412 for a quiet, warm look, but snapshot the current edit first.* |
| **Mask** | Check saved masks and the computation state of each AI component on up to 200 photos with `get_mask_status`. Read mask values with `get_mask` and check `unreadable` for fields it could not decode. Use `create_range_mask` to sample a colour from a preview point or select a depth range on a photo with a depth map. Only the depth range opens Develop. If the crop or orientation changes where a brush, gradient or colour sample would land, the tool stops before writing. Make AI, gradient, brush and range masks, each with its own sliders, curves and Point Color, and invert a whole mask ([setup needed](docs/reference.md#mask-construction-and-certification)) | *Darken the sky on the selected photos with a Sky mask and show me before and after.* |
| **Organise** | Set ratings, flags, labels, keywords, collections, metadata and GPS, plus a private score and reason per photo | *Give my Iceland photos place keywords and put the five-star ones in a collection.* |
| **Export** | Export to a folder or through a preset, see which folders appeared even if every photo failed, set sharpening, colour space, metadata and file names per call, keep earlier exports with `-v2`, `-v3` and so on, export HDR JPEG, AVIF and JPEG XL for HDR screens, then check an exported JPEG or PNG for clipping inside the subject. A warning identifies exports made from Smart Previews. Overwrite protection checks each photo’s destination, including links to online catalog folders. Other eligible photos still export. | *Prepare my five-star photos from this week for an Instagram feed at 4:5.* |
| **Background jobs** | Start Auto adjustments, Denoise or an export over MCP with `background: true`. Check progress and results with `get_job` or request a stop with `cancel_job`. | *Start Denoise on my picks and tell me which photos finished.* |
| **Show** | Open a Lightroom module or Library's People view, and play a slideshow of chosen photos on your screen | *Show me today's five-star photos as a slideshow.* |

[What the tools do](docs/reference.md#what-the-tools-do) has the details and limits.

## When not to use it

- **Lightroom (the cloud app) or Lightroom Classic before 15.0.** Only Lightroom Classic 15.0 or later runs the plug-in.
- **Windows, if you need it proven.** The server builds and passes CI on Windows, but nobody has run it against Lightroom there.
- **Building masks without a Mac.** Certification runs the live kit, which needs macOS.
- **A catalog that must stay unchanged.** The tools write to the open catalog, so open a copy of it in Lightroom before connecting. `LIGHTROOM_AGENT_READ_ONLY=true` turns off the write tools for browsing, but a read still commits a slider change you left pending in Develop ([which calls do not](docs/reference.md#read-only-mode)).

## The bundled skill

[`skills/lightroom-agent`](skills/lightroom-agent/SKILL.md) teaches an agent how to work with these tools on photographs. It culls in two passes (technical, then editorial), develops one representative frame per lighting situation before copying to the rest, inspects mask edges, and checks each exported file.

The Claude Code and Codex plugins load it. The server serves it to interactive Claude Code sessions that have MCP skills enabled (an organisation's default can turn them off), unless `LIGHTROOM_AGENT_SERVE_SKILL` is `false`, which the plugins set so their sessions do not list it twice. A Claude Code user who also installs the skill by hand sees it twice unless the server's entry sets that variable to `false` too. The server offers the skill to every client as the MCP prompt `guide`. For other agents, `npx skills add fadedDexofan/lightroom-agent -g` installs it and asks which agents to install it for; the server still needs its own MCP entry, as under [Any other MCP client](docs/installation.md#any-other-mcp-client). To install it by hand, copy or symlink the folder into `~/.claude/skills/` for Claude Code or `~/.codex/skills/` for Codex; `agents/openai.yaml` carries Codex's metadata. The skill describes the tools of the server it ships with, so install it again whenever you update the server.

## Configuration and reference

The server reads `LIGHTROOM_AGENT_TOOLSETS`, `LIGHTROOM_AGENT_READ_ONLY`, `LIGHTROOM_AGENT_SERVE_SKILL`, the two port variables and `LIGHTROOM_AGENT_TOKEN_PATH` when it starts. [docs/reference.md](docs/reference.md) lists them with their defaults, and covers the toolsets, read-only mode, the command line and mask certification.

## Security

Starting the plug-in's server writes a random token to `~/.config/lightroom-agent/token`. The MCP server sends it with every request, and the plug-in listens on localhost only, so the remaining risk is another user or process on the same machine. Lightroom's plug-in sandbox cannot set file permissions; on a shared machine run `chmod 700 ~/.config/lightroom-agent`. To report a vulnerability, see [SECURITY.md](SECURITY.md).

## Troubleshooting

The server writes its diagnostics to stderr, which MCP clients keep in their server log. The server status in **Plug-in Manager** (or **Library → Plug-in Extras → Lightroom Agent — Show Status**) shows both sockets, the last event, the number of requests processed and the path of the plug-in log (`~/Documents/LrClassicLogs/LightroomAgent.log` by default).

To see where a call spends its time: the plug-in log stamps each line to the millisecond and writes one `Phase` line per step of a call, finished or failed, with the call's request id and its duration in milliseconds (`task_wait`, `commit`, `gate_wait`, `photo_open`, `thumbnail`, `thumbnail_retry_wait`, `render`, `settle`, `ai_compute`, `view_restore`, `handler`, `reply`). The MCP server's `[timing]` lines on stderr number each tool call (`call=`) and give its whole time (`tool`), its wait for the Develop queue (`queue_wait`, only for calls that go through that queue), each plug-in request it sent (`plugin`, under the request id the plug-in logs) and each run of the image codec. A Lightroom tool's lines are in the stderr of the leading MCP server, also for calls another server forwarded to it; a tool that runs without Lightroom, such as `measure_image`, logs in the server that received it. Heartbeats are not logged.

| What you see | Cause and fix |
| --- | --- |
| Tools answer "Lightroom plugin not connected" | The server has no connection to one or both of the plug-in's sockets. Lightroom starts plug-ins only once its window has come to the front, so a Lightroom launched in the background has none yet: switch to it, or click **Start Server**. Otherwise follow [Something not working?](#something-not-working) |
| `ECONNREFUSED` in the server log, or `failed to open localhost:58763` in the plug-in log after Reload Plug-in | The old plug-in task still holds the ports. Quit Lightroom and reopen it. |
| "Lightroom Agent token file not found" / "Token file … is empty" | Click **Start Server** and check `LIGHTROOM_AGENT_TOKEN_PATH`. The server retries a missing or empty file on the next ping or call. |
| "The Lightroom Agent token does not match the running plug-in" | The server keeps the token for the connection. Check that `LIGHTROOM_AGENT_TOKEN_PATH` points to the current file, then click **Stop Server** and **Start Server**. |
| "Lightroom has loaded a different plug-in build" | The plug-in Lightroom has loaded is not this server's build. If both `Modules` and `Plugins` hold a copy, compare the path enabled in **Plug-in Manager** with the installer's target (`Modules`). The message names both builds and recommends an action based on the target copy. If the target matches this server, restart Lightroom once that copy is enabled. If the target is newer, update lightroom-agent in this client. Otherwise quit the clients and run this build's `install-plugin`. Wait for a successful install before restarting Lightroom and the clients. A conflict such as `LightroomMCP.lrplugin` prevents installation. |
| "Lightroom's installed plug-in is version …, newer than this server's" | This client runs an older lightroom-agent than the installed plug-in, so its server leaves the plug-in alone and does not connect. Update lightroom-agent in this client, or remove an outdated server entry, then restart the client. |
| "Lightroom's installed plug-in is another build" | The installed plug-in has this server's version but another build, for example a server built from source and a plug-in installed from a release; the same error appears when the builds differ and the versions cannot be compared. The message gives each side's version and build. To use the server's build, quit the lightroom-agent clients, run `install-plugin` from the server's build, restart Lightroom, then start the clients again. |
| "This server and the server that owns the Lightroom connection differ in …" | Two clients run different lightroom-agent builds, and the first one started holds the connection. Use one build in every client, then restart them. |
| "This server's build does not match its plug-in folder" | A checkout pulled or edited without a rebuild. Run `npm --prefix server run build` in the checkout, then restart your client. |
| "This server's installation is damaged" | An npm or Claude Desktop installation whose plug-in no longer matches its server. Reinstall lightroom-agent, then restart your client. |
| "This server has no bundled Lightroom plug-in" | The installation is incomplete. Reinstall lightroom-agent. |
| A call times out | Lightroom did not answer in time. A write may have been applied or may still be running. A Lightroom dialog (an AI update prompt during export, for example) blocks until you dismiss it. Check **Last event** in the server status and the plug-in log, and read the settings or files back before retrying a write. |

## How it differs from other Lightroom MCP servers

Of the servers compared below, only lightroom-agent adds Remove, Heal or Generative Remove spots, removes distracting people or reflections, or runs Raw Details and Super Resolution. lightroom-agent does all of these, and it reports each write by what Lightroom stored: `done`, `partial`, `failed` or `unknown`, where `failed` means nothing changed.

| | lightroom-agent | [lightroom-mcp](https://github.com/Automaat/lightroom-mcp) | [LrC-AVG](https://github.com/jimjohnbeebe-jpg/LrC_Autonomous_Gateway) | [ToneRelay](https://github.com/ReefRuan/tonerelay-lightroom-mcp) |
| --- | --- | --- | --- | --- |
| Spots | List spots with stroke paths and brush radii in the preview, paint a Remove stroke or add a Remove, Generative Remove or Heal circle, change a Heal's opacity and delete a spot by its id | List, change a Heal's opacity, delete; no adding | None | None |
| Distracting People, Reflection Removal | Both | Neither | Neither | Neither |
| Denoise, Raw Details, Super Resolution | All three | Denoise | Denoise | None |
| Mask construction | AI, gradient, brush and range masks, allowed once the live test suite has passed on this machine for the Lightroom build and the photo's process version | AI, gradient, brush and range masks on Lightroom 15.6 and 16.0 only | AI, gradient, brush and range masks; two-part masks only in combinations checked in Lightroom | Subject, Sky and Background through Lightroom's own call; other masks through XMP, on masters you authorise |
| Mask edits | By mask id in the photo's saved settings, read back | Select the mask in Develop and adjust the selection | Select the mask in Develop, selecting it again if another mask takes the selection | In the saved settings, refused if they changed since the agent's last read |
| Result of a write | One envelope: `done`, `partial`, `failed`, `unknown`, decided by what was written; `failed` means nothing changed | Error text; a failed write and one with an unknown result look alike | Named error codes; `WRITE_NOT_TAKEN` when a key reads back otherwise | Per-photo before, after and read-back records |
| Develop sliders | Out-of-range values refused before the write; returns the stored values, read back | `set_develop_settings` returns `success` and the photo id, with no read-back | In a session of passes: each pass read back, slider moves capped, clipping kept within limits measured on a fresh render | Written to a virtual copy by default; read back, with mismatches named |
| Checking the result | Previews up to 2000 px, whole-frame renders up to 2048 px, 1:1 crops of a full-resolution render, per-channel clipping, colour cast and region measures of a preview or a reference picture, clipping inside the subject of an exported JPEG or PNG counted on its own pixels, optional ranking of bird and portrait bursts by eye or subject blur | Previews up to 2048 px with region crops, preview statistics | A fresh render and its measurements before each pass | Full-resolution renders, numeric measurement and comparison of renders |
| Limits on writes | Read-only mode | Read-only mode | A snapshot before each session, restored on Abort; optional approval of each pass | A safe mode bound to one registered catalog; Develop work on virtual copies |
| Tested against Lightroom on | macOS | macOS (its live kit); Windows is listed as supported | Windows 11 only | macOS; Windows partly |
| Licence | MIT | MIT | MIT | AGPL-3.0 |

Compared at lightroom-mcp `01b22d3`, LrC-AVG `9ce6a4f` and ToneRelay `9713a98`. The decisions behind the result, mask-edit and mask-construction rows are in [docs/adr](docs/adr/). A [live test kit](tests/e2e/live/README.md) builds a throwaway catalog from fixed images and checks the tools against Lightroom's renders.

## What's next

Next on the list, each tracked in its issue:

- [Publishing through Lightroom's publish services](https://github.com/fadedDexofan/lightroom-agent/issues/83)
- [Windows tested live](https://github.com/fadedDexofan/lightroom-agent/issues/23)

The [coverage tracker](https://github.com/fadedDexofan/lightroom-agent/issues/81) lists what each release covers and every known gap; the [milestones](https://github.com/fadedDexofan/lightroom-agent/milestones) group the planned work.

## Development

[CONTRIBUTING.md](CONTRIBUTING.md) covers setup, checks and pull requests. Planned work is in the [issues](https://github.com/fadedDexofan/lightroom-agent/issues), grouped by [milestone](https://github.com/fadedDexofan/lightroom-agent/milestones). [GLOSSARY.md](GLOSSARY.md) defines the terms the code and documents use, and [CLAUDE.md](CLAUDE.md) (also `AGENTS.md`) holds the instructions for coding agents.

## License

MIT. lightroom-agent is a TypeScript MCP server that talks over local sockets to a Lua plug-in inside Lightroom. It is not affiliated with or endorsed by Adobe. The optional [focus component](docs/installation.md#the-focus-component) is released separately under its own licences: its worker links rawler under LGPL-2.1, its bird models are AGPL-3.0 and its YuNet face detector is MIT licensed. The server's image codec (`dist/measure-image.wasm`) is compiled from the crates listed with their licences in `dist/measure-image-licenses.txt`; its JPEG encoder, jpeg-encoder, is based in part on the work of the Independent JPEG Group.
