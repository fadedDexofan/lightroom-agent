<p align="center"><a href="README.md">English</a> | <a href="README.ru.md">Русский</a> | <b>繁體中文</b> | <a href="README.ja.md">日本語</a></p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/banner-dark.png">
    <img src="docs/assets/banner-light.png" alt="lightroom-agent：讓你的 AI 代理程式在 Lightroom Classic 中編修相片，並檢查成果" width="100%">
  </picture>
</p>

<p align="center">讓 AI 代理程式在 Adobe Lightroom Classic 中替你挑圖、編修相片、使用遮色片及轉存相片，並用 Lightroom 算出的影像檢查每一項變更。</p>

<div align="center">

[![npm](https://img.shields.io/npm/v/lightroom-agent?logo=npm&label=npm)](https://www.npmjs.com/package/lightroom-agent)
[![npm downloads](https://img.shields.io/npm/dm/lightroom-agent?logo=npm&label=downloads)](https://www.npmjs.com/package/lightroom-agent)
[![CI](https://img.shields.io/github/actions/workflow/status/fadedDexofan/lightroom-agent/ci.yml?branch=main&logo=github&label=CI)](https://github.com/fadedDexofan/lightroom-agent/actions/workflows/ci.yml)
[![License](https://img.shields.io/github/license/fadedDexofan/lightroom-agent)](LICENSE)
[![Lightroom Classic 15+](https://img.shields.io/badge/Lightroom_Classic-15%2B-31A8FF)](#quick-start)
[![macOS](https://img.shields.io/badge/macOS-tested-000000?logo=apple&logoColor=white)](#when-not-to-use-it)

**[快速入門](#quick-start)** · **[能做什麼](#what-your-agent-can-do)** · **[安裝](docs/installation.zh-TW.md)** · **[參考資料](docs/reference.md)** · **[疑難排解](#troubleshooting)**

</div>

lightroom-agent 包含 MCP 伺服器與 Lightroom Classic 增效模組，讓 Claude Code、Codex 或其他任何 MCP 用戶端都能使用管理編目、操作「編輯相片」模組、使用遮色片及轉存相片的工具。隨附的技能（skill）會指導代理程式用這些工具挑圖與編修，並用 Lightroom 算出的影像檢查每次編修。

<p align="center">
  <img src="docs/assets/demo-before.jpg" alt="未經編修的羅浮宮與塞納河" width="49%">
  <img src="docs/assets/demo-after.jpg" alt="同一張相片經代理程式編修後" width="49%">
</p>
<p align="center"><sub>左圖為以 CC0 釋出的 Sony 相機原始檔，保留拍攝原貌；右圖為代理程式以下列兩次呼叫編修後的結果。</sub></p>

| 代理程式的呼叫 | 變更內容 |
| --- | --- |
| `set_develop_settings` | 整張相片，共十個滑桿，包括 Highlights −45、Shadows +30、Contrast +12 與 Vibrance +18 |
| `create_mask`（`sky`） | 只調整天空：Exposure −0.35、Highlights −25、Dehaze +12、Saturation +12、Clarity +6 |

> **適用於：** Claude Code、Codex CLI、Claude Desktop，以及任何透過 stdio 連線的 MCP 用戶端。<br>
> **需求：** macOS 版 Lightroom Classic 15.0 以上（Windows 尚未實測），以及 Node.js 20 以上。

<a id="quick-start"></a>

## 快速入門

1. 在 Claude Code 中安裝外掛：

   ```text
   /plugin marketplace add fadedDexofan/lightroom-agent
   /plugin install lightroom-agent@lightroom-agent
   ```

2. 結束 Claude Code 後重新啟動。它的 lightroom-agent 伺服器會隨工作階段啟動，並安裝 Lightroom 增效模組：這時會出現 `~/Library/Application Support/Adobe/Lightroom/Modules/LightroomAgent.lrplugin` 資料夾。
3. 如果 Lightroom Classic 正在執行，請先結束，再開啟它並將視窗切到前景。在 **檔案 → 增效模組管理員**（**File → Plug-in Manager**）中選取 **Lightroom Agent**：狀態會顯示 `Running: true`。如果顯示 `false`，請按一下 **Start Server**。
4. 問 Claude：*列出我的 Lightroom 集合。* 它會列出各個集合的名稱；如果編目中沒有集合，也會告訴你。

Codex、Claude Desktop 與其他用戶端的安裝方式，以及更新與解除安裝，請見[安裝](docs/installation.zh-TW.md)。

<a id="something-not-working"></a>

### 無法正常運作？

1. 將 Lightroom 的視窗切到前景一次：Lightroom 只在這時啟動增效模組。
2. 在 **增效模組管理員**（**Plug-in Manager**）中選取 Lightroom Agent，查看其伺服器狀態（也可從 **Library → Plug-in Extras → Lightroom Agent — Show Status** 查看）。如果 `Running` 為 `false`，請按一下 **Start Server**。代理程式的伺服器連上後，`Request socket connected` 與 `Response socket connected` 都會顯示 `true`。狀態顯示的是開啟當下的情形，要查看最新狀態請重新開啟。如果任一行一直顯示 `false`，請確認用戶端已啟動它的 lightroom-agent 伺服器，且連接埠與增效模組管理員中的設定相同。
3. 在[疑難排解](#troubleshooting)中查詢代理程式的錯誤訊息。

<a id="what-your-agent-can-do"></a>

## 代理程式能做什麼

| | 工具的功能 | 可以這樣要求 |
| --- | --- | --- |
| **挑圖** | 依檔案格式（含 HEIC）等條件搜尋編目、為每組鳥類或人物連拍分別依眼睛周圍及整隻鳥或整張臉可測量的邊緣模糊程度排序，並在 RAW 顯影後的尺寸與 Lightroom 記錄的尺寸相符時標示主體和眼睛的位置，不限相機型號（選用元件，[需另外安裝](docs/installation.zh-TW.md#the-focus-component)）、在預覽圖上比較相片，在最多 20 張相片上試用同一組編修設定，或比較同一張相片的 2 至 8 種版本。能在記憶體中算圖時就直接算圖，套用描述檔、自動色調等調整時則使用暫時的虛擬副本。將算圖結果排成一張有編號的縮圖表，測量整張影像和主體等指定區域的各色版剪裁、色偏、色彩鮮豔度與對數平均明度，讀取 Lightroom 主體遮色片所找到主體的外框，並從全解析度算圖結果中裁出局部，以 1:1 檢查銳利度 | *幫我篩選昨天拍的鳥照。以 1080 px 寬檢視時，把不夠銳利的相片標為「排除」，並告訴我原因。* |
| **編修** | 用 `get_develop_settings` 讀取已儲存的設定，`unavailable` 會列出 Lightroom 尚未填入數值的項目。需要這些數值時，請在「編修」模組開啟相片後再讀取。調整滑桿、設定或複製 As Shot 或 Auto 白平衡模式，讓 Lightroom 為每張相片計算數值、調整 JPEG、TIFF、PNG、HEIC 及可辨識白平衡滑桿組合的 DNG 的白平衡、以 HDR 編修並調整其 SDR 版本、調整鏡頭描述檔校正的程度、裁切、旋轉、依參考線校正透視、繪製自由形狀的 Remove 筆觸或新增 Remove 與 Heal 圓形污點（包括 DNG 底片掃描檔），並依 ID 調整 Heal 的不透明度或刪除污點、移除干擾人物與反射、以全域點顏色在整張相片中調整單一色系、以 Raw Details 與 Super Resolution 增加細節與解析度、為 RAW 相片選擇彩色或黑白描述檔、套用與儲存預設集（可含遮色片）、比照一張相片的風格調整其他相片（每張相片保留自己的曝光、銳利化與雜色減少），並同時測量編目外的參考圖與相片，讓相片向參考圖靠近；可用快照與虛擬副本保留先前的編修。完整複製時會略過引導式 Upright 和所有 Upright 變換矩陣，只有兩張相片的鏡頭都已知且相同時，才會複製鏡頭描述檔的識別資訊。套用快照後若已儲存的設定未見變化，會顯示警告 | *先為目前的編修建立快照，再把 DSC_0412 調成寧靜、溫暖的風格。* |
| **遮色片** | 用 `get_mask_status` 一次檢查最多 200 張相片已儲存的遮色片和各 AI 元件的運算狀態。用 `get_mask` 讀取遮色片的設定值，並在 `unreadable` 中查看無法讀取的欄位。用 `create_range_mask` 在預視畫面上指定一點取樣顏色，或在有深度圖的相片上選取深度範圍。只有選取深度範圍時才會開啟「編修」模組。如果裁切或方向的變更會讓筆刷、漸層或顏色取樣點偏移，工具會在寫入前停止。建立 AI、漸層、筆刷與範圍遮色片，各有自己的滑桿、曲線與點顏色，也能反轉整個遮色片（[需要先設定](docs/reference.md#mask-construction-and-certification)） | *用天空遮色片壓暗所選相片的天空，並讓我看前後對照。* |
| **整理** | 設定評等、旗標、標籤、關鍵字、集合、中繼資料與 GPS，也能為每張相片另記私人評分與理由 | *為我的冰島相片加上地點關鍵字，並把五星相片放進一個集合。* |
| **轉存** | 轉存到資料夾或透過預設集轉存。若使用智慧型預視轉存，回覆會指出哪些相片受影響。逐張檢查轉存目的地，即使透過連結也不能覆寫編目中可存取的資料夾內的檔案。其他相片仍可轉存。即使所有相片都轉存失敗，回覆也會列出新建的資料夾。可在每次呼叫中指定銳利化、色彩空間、中繼資料與檔名，遇到同名檔案時可保留原檔，在新檔名後加上 `-v2`、`-v3` 等版本號；也能為支援 HDR 的螢幕轉存 HDR 的 JPEG、AVIF 與 JPEG XL 檔案；轉存後也能檢查 JPEG 或 PNG 檔中主體內的剪裁 | *幫我把這週評為五星的相片整理成 4:5 比例，方便我在 Instagram 動態消息中發文。* |
| **背景工作** | 透過 MCP 設定 `background: true`，即可在背景執行自動調整、去雜色或轉存。用 `get_job` 查看進度和結果，或用 `cancel_job` 要求停止。 | *開始為我挑選的相片去雜色，並告訴我哪些已處理完畢。* |
| **顯示** | 開啟 Lightroom 的模組或「圖庫」的「人物」檢視，並在你的螢幕上以幻燈片播放所選相片 | *用幻燈片播放讓我看今天的五星相片。* |

詳細說明與限制請見參考資料的 [What the tools do](docs/reference.md#what-the-tools-do)（英文）。

<a id="when-not-to-use-it"></a>

## 不適合使用的情況

- **Lightroom（雲端應用程式）或 15.0 之前的 Lightroom Classic。** 只有 Lightroom Classic 15.0 以上能執行這個增效模組。
- **需要已在 Windows 版 Lightroom 實測過的工具。** 伺服器能在 Windows 上建置並通過 CI，但還沒有人在 Windows 上搭配 Lightroom 實際執行過這個伺服器。
- **需要建立遮色片，但手邊沒有 Mac。** 認證必須執行實機測試套件，這套測試需要 macOS。
- **必須保持不變的編目。** 這些工具會寫入目前開啟的編目，所以連線前請先在 Lightroom 中開啟這個編目的副本。`LIGHTROOM_AGENT_READ_ONLY=true` 會關閉寫入工具，適合單純瀏覽；但讀取仍會提交你在「編輯相片」中尚未完成的滑桿調整（[不會提交的呼叫](docs/reference.md#read-only-mode)）。

<a id="the-bundled-skill"></a>

## 隨附的技能

[`skills/lightroom-agent`](skills/lightroom-agent/SKILL.md) 指導代理程式用這些工具處理相片。代理程式會分兩輪挑圖，先檢查技術品質，再判斷哪些相片值得入選。每種光線條件下先編修一張代表相片，再把編修設定複製到同組的其餘相片。代理程式也會檢查遮色片邊緣，並逐一檢查轉存的檔案。

Claude Code 與 Codex 外掛會載入它。對於已啟用 MCP 技能的互動式 Claude Code 工作階段（組織的預設設定可能會停用它），伺服器會直接提供這項技能，除非 `LIGHTROOM_AGENT_SERVE_SKILL` 設為 `false`；外掛會設定這個值，避免同一項技能在工作階段中出現兩次。若 Claude Code 使用者另外手動安裝了這項技能，除非在伺服器設定中也將這個變數設為 `false`，否則會看到它出現兩次。對於所有用戶端，伺服器則以 MCP 提示詞 `guide` 提供它。其他代理程式可執行 `npx skills add fadedDexofan/lightroom-agent -g` 安裝技能，並選擇要安裝到哪些代理程式；MCP 伺服器仍須另外設定，請見[其他 MCP 用戶端](docs/installation.zh-TW.md#any-other-mcp-client)。若要手動安裝，請將資料夾複製到以下位置，或在該處建立指向它的符號連結：`~/.claude/skills/`（Claude Code）或 `~/.codex/skills/`（Codex）；`agents/openai.yaml` 含有 Codex 的中繼資料。這項技能說明的是同一發行版本的伺服器工具。如果採用複製的方式安裝，每次更新伺服器時也要換掉先前複製的資料夾。

## 設定與參考資料

伺服器啟動時會讀取 `LIGHTROOM_AGENT_TOOLSETS`、`LIGHTROOM_AGENT_READ_ONLY`、`LIGHTROOM_AGENT_SERVE_SKILL`、兩個連接埠變數，以及 `LIGHTROOM_AGENT_TOKEN_PATH`。[docs/reference.md](docs/reference.md) 列出這些變數及其預設值，並說明工具集、唯讀模式、命令列與遮色片認證。

## 安全性

啟動增效模組的伺服器時，會將隨機產生的權杖寫入 `~/.config/lightroom-agent/token`。MCP 伺服器每次送出請求都會附上這個權杖，而增效模組只監聽 localhost，所以剩下的風險來自同一台電腦上的其他使用者或程序。Lightroom 的增效模組沙箱無法設定檔案權限；在共用的電腦上請執行 `chmod 700 ~/.config/lightroom-agent`。回報安全漏洞請參閱 [SECURITY.md](SECURITY.md)。

<a id="troubleshooting"></a>

## 疑難排解

伺服器將診斷訊息寫到 stderr，MCP 用戶端會把它保留在伺服器記錄中。**增效模組管理員（Plug-in Manager）** 中的伺服器狀態（或 **Library → Plug-in Extras → Lightroom Agent — Show Status**）會顯示兩個 socket、最後一個事件、已處理的請求數，以及增效模組記錄檔的路徑（預設為 `~/Documents/LrClassicLogs/LightroomAgent.log`）。

要查看呼叫把時間花在哪裡：增效模組記錄檔的每一行都帶有精確到毫秒的時間，呼叫的每個步驟不論完成或失敗都各寫一行 `Phase`，載明請求的 id 與以毫秒計的耗時（`task_wait`、`commit`、`gate_wait`、`photo_open`、`thumbnail`、`thumbnail_retry_wait`、`render`、`settle`、`ai_compute`、`view_restore`、`handler`、`reply`）。MCP 伺服器寫到 stderr 的 `[timing]` 行為每次工具呼叫編號（`call=`），列出其總時間（`tool`）、等待 Develop 佇列的時間（`queue_wait`，僅限經過該佇列的呼叫）、送給增效模組的每個請求（`plugin`，使用增效模組記錄檔中的同一請求 id），以及影像編解碼器的每次執行。Lightroom 工具的記錄寫在主導的 MCP 伺服器的 stderr，包括其他伺服器轉送給它的呼叫；不經過 Lightroom 的工具（例如 `measure_image`）則寫在收到呼叫的伺服器。心跳不記錄。

| 你看到的情況 | 原因與解決方式 |
| --- | --- |
| 工具回覆 "Lightroom plugin not connected" | 伺服器與增效模組的一個或兩個 socket 之間沒有連線。Lightroom 要等視窗切換到最前面後才會啟動增效模組，所以在背景啟動的 Lightroom 還沒有任何增效模組在執行：切換到 Lightroom，或按一下 **Start Server**。否則請依照[無法正常運作？](#something-not-working)中的步驟檢查。 |
| 伺服器記錄中出現 `ECONNREFUSED`，或按下「重新載入增效模組」（Reload Plug-in）後，增效模組記錄中出現 `failed to open localhost:58763` | 先前的增效模組工作尚未釋放連接埠。請結束 Lightroom 再重新開啟。 |
| "Lightroom Agent token file not found" / "Token file … is empty" | 按一下 **Start Server**，並檢查 `LIGHTROOM_AGENT_TOKEN_PATH`。如果檔案不存在或為空，伺服器會在下次 ping 或呼叫時重新讀取。 |
| "The Lightroom Agent token does not match the running plug-in" | 伺服器會在連線期間沿用同一個權杖。確認 `LIGHTROOM_AGENT_TOKEN_PATH` 指向最新的檔案後，依序按一下 **Stop Server** 和 **Start Server**。 |
| "Lightroom has loaded a different plug-in build" | Lightroom 載入的增效模組不是這個伺服器的組建。如果 `Modules` 和 `Plugins` 各有一份，請比對 **增效模組管理員** 中已啟用的路徑與安裝位置（`Modules`）。訊息會列出兩個組建，並根據安裝位置的副本建議處理方式。若安裝位置的副本與伺服器組建相符，請確認已啟用該副本後再重新啟動 Lightroom。已安裝的增效模組較新時，請更新這個用戶端中的 lightroom-agent；其他情況下，請結束用戶端，執行這個組建的 `install-plugin`。請依照它回報的結果處理：只有在它安裝了增效模組之後，才重新啟動 Lightroom 並重新啟動用戶端；若有它無法取代的資料夾，例如 `LightroomMCP.lrplugin`，不一致的情況會持續。 |
| "Lightroom's installed plug-in is version …, newer than this server's" | 這個用戶端的 lightroom-agent 比已安裝的增效模組舊，所以它的伺服器不會更動增效模組，也不會連線。請更新這個用戶端中的 lightroom-agent，或移除過時的伺服器設定項目，然後重新啟動用戶端。 |
| "Lightroom's installed plug-in is another build" | 已安裝的增效模組與伺服器版本相同，但組建不同。例如，伺服器是從原始碼建置的，而增效模組來自發行版。如果組建不同，而且伺服器無法比較兩者的版本，也會出現這個訊息。訊息中會列出雙方的版本和組建。若要使用伺服器的組建，請先結束 lightroom-agent 的用戶端，執行該伺服器隨附的 `install-plugin`，重新啟動 Lightroom，再重新啟動用戶端。 |
| "This server and the server that owns the Lightroom connection differ in …" | 兩個用戶端執行不同的 lightroom-agent 組建，而最先啟動的那個持有連線。請在每個用戶端中使用同一個組建，然後重新啟動它們。 |
| "This server's build does not match its plug-in folder" | 拉取或修改本機原始碼後，尚未重新建置。請在該工作目錄中執行 `npm --prefix server run build`，然後重新啟動你的用戶端。 |
| "This server's installation is damaged" | 透過 npm 或 Claude Desktop 安裝的版本中，增效模組已與伺服器不相符。請重新安裝 lightroom-agent，然後重新啟動你的用戶端。 |
| "This server has no bundled Lightroom plug-in" | 安裝不完整。請重新安裝 lightroom-agent。 |
| 呼叫逾時 | Lightroom 沒有及時回應。寫入可能已經套用，也可能仍在執行。若 Lightroom 出現對話方塊（例如轉存時的 AI 更新提示），就必須先關閉對話方塊，處理作業才會繼續。請查看伺服器狀態中的 **Last event** 與增效模組的記錄檔；重試寫入前，請先重新讀取相關設定或檔案。 |

## 與其他 Lightroom MCP 伺服器的差異

在下表比較的伺服器中，只有 lightroom-agent 能新增 Remove、Heal 或 Generative Remove 污點、移除干擾人物或反射，並執行 Raw Details 與 Super Resolution。lightroom-agent 這些都能做到，並依 Lightroom 實際儲存的內容回報每次寫入的結果：`done`、`partial`、`failed` 或 `unknown`，其中 `failed` 表示沒有任何變更。

| | lightroom-agent | [lightroom-mcp](https://github.com/Automaat/lightroom-mcp) | [LrC-AVG](https://github.com/jimjohnbeebe-jpg/LrC_Autonomous_Gateway) | [ToneRelay](https://github.com/ReefRuan/tonerelay-lightroom-mcp) |
| --- | --- | --- | --- | --- |
| 污點 | 列出污點，以預覽圖的座標顯示筆觸路徑與筆刷半徑，繪製 Remove 筆觸或新增 Remove、Generative Remove 與 Heal 圓形污點、變更 Heal 的不透明度、依 ID 刪除污點 | 列出、變更 Heal 的不透明度、刪除；無法新增 | 無 | 無 |
| Distracting People、Reflection Removal | 兩者皆有 | 兩者皆無 | 兩者皆無 | 兩者皆無 |
| Denoise、Raw Details、Super Resolution | 三者皆有 | Denoise | Denoise | 皆無 |
| 建立遮色片 | AI、漸層、筆刷與範圍遮色片；要等實機測試套件在這台電腦上針對該 Lightroom 組建與相片的處理版本通過後才允許 | AI、漸層、筆刷與範圍遮色片，僅限 Lightroom 15.6 與 16.0 | AI、漸層、筆刷與範圍遮色片；由兩部分組成的遮色片，只限已在 Lightroom 中驗證過的組合 | Subject、Sky 與 Background 透過 Lightroom 本身的呼叫建立；其他遮色片透過 XMP 建立，僅限你授權的原始相片 |
| 遮色片編修 | 依相片已儲存設定中的遮色片 ID 操作，並讀回結果 | 在「編輯相片」中選取遮色片，再調整目前的選取 | 在「編輯相片」中選取遮色片；若選取被其他遮色片取代，會重新選取 | 在已儲存設定中操作；若設定在代理程式上次讀取後有所變更，就會拒絕 |
| 寫入結果 | 統一的回應格式：`done`、`partial`、`failed`、`unknown`，依實際寫入的內容判定；`failed` 表示沒有任何變更 | 錯誤訊息文字；無法區分寫入失敗和寫入結果不明 | 具名的錯誤代碼；設定值讀回後與寫入值不符時回傳 `WRITE_NOT_TAKEN` | 每張相片各有寫入前、寫入後與讀回的記錄 |
| 編修滑桿 | 超出範圍的值在寫入前就會拒絕；回傳讀回的已儲存值 | `set_develop_settings` 回傳 `success` 與相片 ID，不會讀回 | 以多輪調整的工作階段進行：每一輪都會讀回，限制每次滑桿的調整幅度，並把亮部過曝與暗部死黑控制在依最新算圖結果測得的範圍內 | 預設寫入虛擬副本；寫入後讀回，並指出不符之處 |
| 檢查結果 | 最大 2000 px 的預覽、最大 2048 px 的整張畫面算圖、從全解析度算圖結果裁出的 1:1 局部、在預覽或參考圖片上測量各色版的剪裁、色偏與指定區域、以匯出的 JPEG 或 PNG 本身的像素計算主體內的剪裁，並可選用依眼睛或主體的模糊程度為鳥類與人物連拍排序 | 最大 2048 px 的預覽並可裁出局部，以及預覽的統計資料 | 每一輪調整前的最新算圖結果及其測量值 | 全解析度算圖、數值測量與算圖結果比較 |
| 寫入限制 | 唯讀模式 | 唯讀模式 | 每個工作階段前建立快照，按下 Abort 時還原；可選擇逐輪核准 | 綁定單一已註冊編目的安全模式；「編輯相片」的作業在虛擬副本上進行 |
| 在哪個平台上以 Lightroom 實測 | macOS | macOS（以其實機測試套件）；Windows 列為支援平台 | 僅 Windows 11 | macOS；Windows 部分驗證 |
| 授權 | MIT | MIT | MIT | AGPL-3.0 |

比較的版本為 lightroom-mcp `01b22d3`、LrC-AVG `9ce6a4f` 與 ToneRelay `9713a98`。寫入結果、遮色片編修與建立遮色片這三列背後的決策記錄在 [docs/adr](docs/adr/)。[實機測試套件](tests/e2e/live/README.md) 會用一組固定的影像建立臨時測試用的編目，並對照 Lightroom 的算圖結果檢查各項工具。

## 接下來的計畫

接下來要做的項目，各自有對應的 issue 追蹤：

- [透過 Lightroom 的發佈服務發佈相片](https://github.com/fadedDexofan/lightroom-agent/issues/83)
- [在 Windows 上以 Lightroom 實測](https://github.com/fadedDexofan/lightroom-agent/issues/23)

[涵蓋範圍追蹤](https://github.com/fadedDexofan/lightroom-agent/issues/81)列出每個版本涵蓋的內容與所有已知的缺口；[里程碑](https://github.com/fadedDexofan/lightroom-agent/milestones)則將規劃中的工作分組。

## 開發

[CONTRIBUTING.md](CONTRIBUTING.md) 說明開發環境設定、檢查與 pull request。規劃中的工作列在 [issues](https://github.com/fadedDexofan/lightroom-agent/issues) 中，依[里程碑](https://github.com/fadedDexofan/lightroom-agent/milestones)分組。[GLOSSARY.md](GLOSSARY.md) 定義程式碼與文件使用的術語，[CLAUDE.md](CLAUDE.md)（也以 `AGENTS.md` 提供）收錄給程式開發代理程式的指示。

## 授權

MIT。lightroom-agent 是一個 TypeScript MCP 伺服器，透過本機 socket 與 Lightroom 內的 Lua 增效模組溝通。本專案與 Adobe 並無組織上的關聯，也未獲 Adobe 背書。選用的[對焦元件](docs/installation.zh-TW.md#the-focus-component)另行發布，採用各自的授權：其執行檔靜態連結採 LGPL-2.1 授權的 rawler，鳥類模型採 AGPL-3.0 授權，人臉偵測模型 YuNet 採 MIT 授權。伺服器的影像編解碼器（`dist/measure-image.wasm`）由 `dist/measure-image-licenses.txt` 所列的 crate 編譯而成，該檔案也列出各自的授權；其 JPEG 編碼器 jpeg-encoder 部分基於 Independent JPEG Group 的成果。
