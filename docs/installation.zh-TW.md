# 安裝

請在你使用的每個代理程式中各自安裝 lightroom-agent。無論採用哪種安裝方式，最後都要[在 Lightroom 中完成設定](#finish-in-lightroom)。

## Claude Code

請依照[快速入門](../README.zh-TW.md#quick-start)安裝。這個外掛包含伺服器和隨附的[技能](../README.zh-TW.md#the-bundled-skill)，並啟用所有工具集。更新時執行 `claude plugin marketplace update lightroom-agent`，再執行 `claude plugin update lightroom-agent@lightroom-agent`；解除安裝則執行 `claude plugin uninstall lightroom-agent@lightroom-agent`。安裝或更新後，請重新啟動 Claude Code。

<a id="codex-cli"></a>

## Codex CLI

```sh
codex plugin marketplace add fadedDexofan/lightroom-agent
codex plugin add lightroom-agent@lightroom-agent
```

更新時執行 `codex plugin marketplace upgrade lightroom-agent`，開始新的工作階段，再重新啟動 Lightroom 一次；如果工作階段中沒有 Lightroom 工具，請移除外掛後重新加入。解除安裝則執行 `codex plugin remove lightroom-agent@lightroom-agent`。`codex exec` 不會等 MCP 伺服器就緒就開始第一輪，所以 Lightroom 工具可能在工作階段開始幾秒後才出現。在 Codex CLI 0.170.0 中，`approval_policy` 設為 `"never"` 時，`codex exec` 不會提供任何 MCP 工具。

如果外掛的工具沒有出現，請在 `~/.codex/config.toml` 中宣告伺服器，並把 `<version>` 換成你使用的版本（`codex plugin list` 會顯示）。這個項目會取代外掛的伺服器；更新時請讓它的版本與外掛保持一致。

```toml
[mcp_servers.lightroom]
command = "npx"
args = ["-y", "lightroom-agent@<version>"]
env = { LIGHTROOM_AGENT_TOOLSETS = "all", LIGHTROOM_AGENT_SERVE_SKILL = "false" }
env_vars = ["LIGHTROOM_AGENT_REQUEST_PORT", "LIGHTROOM_AGENT_RESPONSE_PORT", "LIGHTROOM_AGENT_READ_ONLY"]
```

<a id="claude-desktop"></a>

## Claude Desktop

從[最新發行版本](https://github.com/fadedDexofan/lightroom-agent/releases)下載 `lightroom-agent-<version>.mcpb` 並開啟；Claude Desktop 會將它安裝為擴充功能。你可以在擴充功能的設定中選擇工具集、是否啟用唯讀模式，以及設定外掛程式的請求與回應連接埠。更新時開啟較新版本的 `.mcpb`；解除安裝則在 Claude Desktop 的設定中移除該擴充功能。

<a id="any-other-mcp-client"></a>

## 其他 MCP 用戶端

在用戶端的 MCP 設定中填入下方範例的指令、引數與環境變數。這個範例適用於接受 `mcpServers` 物件的用戶端。請把 `<version>` 換成[最新發行版](https://github.com/fadedDexofan/lightroom-agent/releases)的版本號。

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

`all` 會在預設的 `core` 工具集之外加入「編輯相片」與遮色片工具。請固定版本號：伺服器拒絕與其他組建的增效模組搭配運作，所以每個用戶端都應執行同一個組建。更新時，在每個用戶端中修改版本號。對於會從 MCP 伺服器載入技能的用戶端，伺服器會直接提供這項技能；對於所有用戶端，則以 MCP 提示詞 `guide` 提供。

<a id="release-zip"></a>

## 從發行版 zip 檔安裝增效模組

MCP 用戶端啟動伺服器時，伺服器會安裝 Lightroom 增效模組。命令列的 `call` 不會安裝，所以如果你只使用 `call`，請先安裝增效模組：

1. 結束 Lightroom Classic。
2. 從與伺服器版本相符的發行版下載 `LightroomAgent.lrplugin-<version>.zip` 並解壓縮。
3. 如果 Lightroom 的 Modules 或 Plugins 資料夾中已有 `LightroomAgent.lrplugin`，請改用 `npx -y lightroom-agent@<version> install-plugin` 就地更新（參閱[在 Lightroom 中完成設定](#finish-in-lightroom)）。否則將解壓縮後的資料夾移到 Modules 資料夾：macOS 上為 `~/Library/Application Support/Adobe/Lightroom/Modules/`，Windows 上為 `%APPDATA%\Adobe\Lightroom\Modules\`。如果 `Modules` 不存在，請建立它。如果已安裝 `LightroomMCP.lrplugin`，請刪除它，因為兩個增效模組使用相同的連接埠。
4. 開啟 Lightroom，依照[在 Lightroom 中完成設定](#finish-in-lightroom)的步驟 2 和 3 檢查狀態。接著用步驟 2 的版本號執行 `npx -y lightroom-agent@<version> call list_collections`。這個指令會以 JSON 輸出結果，呼叫成功時以結束代碼 0 結束。

同一個發行版的 zip 檔與 npm 套件含有相同的增效模組組建，所以該發行版的伺服器會接受這份副本，不會更動它。

<a id="from-source"></a>

## 從原始碼安裝

建置需要 Node.js 與 [rustup](https://rustup.rs/)；第一次建置時，rustup 會為伺服器的影像編解碼器安裝固定版本的 Rust 工具鏈及其 `wasm32-wasip1` 目標；這個編解碼器會測量影像，並縮放、裁切或重新壓縮伺服器傳送的 JPEG；尺寸已符合的預覽會原樣傳送。

```sh
git clone https://github.com/fadedDexofan/lightroom-agent.git
cd lightroom-agent
npm --prefix server ci
npm --prefix server run build

# Claude Code，只在這個目錄中使用（加上 --scope user 可用於所有專案）
claude mcp add lightroom -e LIGHTROOM_AGENT_TOOLSETS=all -- node "$PWD/server/dist/index.js"
# Codex
codex mcp add lightroom --env LIGHTROOM_AGENT_TOOLSETS=all --env LIGHTROOM_AGENT_REQUEST_PORT=58763 --env LIGHTROOM_AGENT_RESPONSE_PORT=58764 --env LIGHTROOM_AGENT_READ_ONLY=false -- node "$PWD/server/dist/index.js"
```

執行 Codex 命令前，請將連接埠設成與增效模組管理員相同的值，若要使用唯讀模式，請將 `LIGHTROOM_AGENT_READ_ONLY=false` 改為 `LIGHTROOM_AGENT_READ_ONLY=true`。

更新時，先拉取最新的原始碼並執行 `npm --prefix server run build`，接著結束所有用戶端，執行 `node server/dist/index.js install-plugin`，重新啟動 Lightroom，再啟動用戶端。伺服器會自動將舊版增效模組更新到新版。如果從原始碼建置的增效模組與已安裝的增效模組版本號相同，但組建不同，就需要依照上述步驟執行 `install-plugin` 手動安裝。[CONTRIBUTING.md](../CONTRIBUTING.md) 說明如何參與程式碼開發。

<a id="finish-in-lightroom"></a>

## 在 Lightroom 中完成設定

1. 啟動代理程式。它的 lightroom-agent 伺服器會安裝 Lightroom 增效模組、更新較舊的版本，或修復自己的組建。
2. 如果 Lightroom Classic 正在執行，請先結束，再開啟它並將視窗切到前景。Lightroom 只在這時啟動增效模組。
3. 在 **檔案 → 增效模組管理員**（**File → Plug-in Manager**）中選取 **Lightroom Agent**：狀態會顯示 `Running: true`。如果顯示 `false`，請按一下 **Start Server**。
4. 問代理程式：*列出我的 Lightroom 集合。* 它會列出各個集合的名稱；如果編目中沒有集合，也會告訴你。如果沒有得到這樣的回答，請參閱[無法正常運作？](../README.zh-TW.md#something-not-working)

任何更新之後，先重新啟動所有用戶端，再重新啟動 Lightroom，讓它載入已安裝的增效模組。在那之前，工具呼叫會失敗並顯示 "Lightroom has loaded a different plug-in build"。如果用戶端拒絕使用磁碟上已安裝的增效模組，請在[疑難排解](../README.zh-TW.md#troubleshooting)中查詢它的訊息。

<a id="the-focus-component"></a>

## 對焦元件

`assess_focus` 以對焦執行檔（focus worker）與它的三個模型，依眼睛的模糊程度為鳥類與人物連拍排序。無法測量眼睛時，則依整隻鳥或整張臉的模糊程度另行排序。沒有可測量邊緣的區域不會獲得分數。只要 RAW 顯影後的影像尺寸與 Lightroom 記錄的尺寸相符，就能傳回主體與所測眼睛的位置，不限相機型號。這是 MIT 套件之外的選用元件。沒有它時，這個呼叫會失敗並指出下列指令；其他工具都不需要它。`npx -y lightroom-agent@<version> install-focus`（在原始碼目錄中則是 `node server/dist/index.js install-focus`）會從與伺服器同版本的 GitHub 發行版下載適用於這台電腦的執行檔（Apple 晶片的 macOS 或 Windows x64）、三個模型、它們的授權文字與原始碼說明檔，逐一以發行版的 `focus-SHA256SUMS` 核對，全部通過後才以它們取代 `~/.config/lightroom-agent/focus`。新元件就位之前，舊元件會保留；中斷的安裝會由下一次安裝修復。輸出的最後一行會列出授權：執行檔本身的程式碼採 MIT 授權，並連結採 LGPL-2.1 授權的 rawler；鳥類模型採 AGPL-3.0 授權，YuNet 採 MIT 授權。執行檔的版本必須與伺服器相同，因此更新 lightroom-agent 後請再執行一次這個指令。兩個發行版之間的原始碼目錄沒有同版本的發行版可供下載。

<a id="install-plugin"></a>

## install-plugin 與解除安裝

`node server/dist/index.js install-plugin`（或 `npx -y lightroom-agent@<version> install-plugin`）會檢查 Lightroom 的 Modules 或 Plugins 資料夾。若其中已有這個增效模組，就把伺服器的增效模組安裝到原來的位置；若兩處都沒有，就安裝到 Modules 資料夾。如果已安裝的 Lua 檔案與這個組建的檔案不同，無論已安裝的版本較舊或較新，安裝指令都會覆寫原有的增效模組。若這次安裝會降版，指令會在結果中說明。檔案相同時會保留原檔。如果同一組連接埠上仍有 lightroom-agent 伺服器負責這個增效模組，安裝指令會拒絕安裝，因此請先結束用戶端；若使用自訂連接埠，請參閱 [reference.md](reference.md#configuration)。如果已安裝 `LightroomMCP.lrplugin`，安裝指令也會拒絕安裝，因為兩個增效模組使用相同的連接埠。請先結束 Lightroom，再刪除該增效模組的資料夾。

解除安裝時，先移除代理程式中的外掛或伺服器設定項目，再刪除已安裝的 `LightroomAgent.lrplugin` 資料夾（增效模組管理員會顯示它的位置），以及 `~/.config/lightroom-agent`。
