<p align="center"><a href="README.md">English</a> | <a href="README.ru.md">Русский</a> | <a href="README.zh-TW.md">繁體中文</a> | <b>日本語</b></p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/banner-dark.png">
    <img src="docs/assets/banner-light.png" alt="lightroom-agent：AI エージェントが Lightroom Classic で写真を編集し、その結果を自ら確認します" width="100%">
  </picture>
</p>

<p align="center">Adobe Lightroom Classic での写真のセレクト、現像、マスク、書き出しを AI エージェントに任せられます。エージェントは変更のたびに、Lightroom が生成した画像で結果を確かめます。</p>

<div align="center">

[![npm](https://img.shields.io/npm/v/lightroom-agent?logo=npm&label=npm)](https://www.npmjs.com/package/lightroom-agent)
[![npm downloads](https://img.shields.io/npm/dm/lightroom-agent?logo=npm&label=downloads)](https://www.npmjs.com/package/lightroom-agent)
[![CI](https://img.shields.io/github/actions/workflow/status/fadedDexofan/lightroom-agent/ci.yml?branch=main&logo=github&label=CI)](https://github.com/fadedDexofan/lightroom-agent/actions/workflows/ci.yml)
[![License](https://img.shields.io/github/license/fadedDexofan/lightroom-agent)](LICENSE)
[![Lightroom Classic 15+](https://img.shields.io/badge/Lightroom_Classic-15%2B-31A8FF)](#quick-start)
[![macOS](https://img.shields.io/badge/macOS-tested-000000?logo=apple&logoColor=white)](#when-not-to-use-it)

**[クイックスタート](#quick-start)** · **[できること](#what-your-agent-can-do)** · **[インストール](docs/installation.ja.md)** · **[リファレンス](docs/reference.md)** · **[トラブルシューティング](#troubleshooting)**

</div>

lightroom-agent は MCP サーバーと Lightroom Classic プラグインです。Claude Code、Codex をはじめとするあらゆる MCP クライアントに、カタログ、「現像」モジュール（Develop）、マスク、書き出しを扱うツールを提供します。同梱のスキルを通じて、エージェントはこれらのツールで写真をセレクト・現像し、編集のたびに Lightroom が生成した画像で結果を確認する方法を学びます。

<p align="center">
  <img src="docs/assets/demo-before.jpg" alt="撮影したままのルーヴル美術館とセーヌ川" width="49%">
  <img src="docs/assets/demo-after.jpg" alt="エージェントが編集した後の同じ写真" width="49%">
</p>
<p align="center"><sub>左：CC0 で公開されている Sony の RAW を撮影時のまま表示。右：下の 2 回の呼び出しでエージェントが編集した後。</sub></p>

| エージェントの呼び出し | 変わったところ |
| --- | --- |
| `set_develop_settings` | 写真全体。10 本のスライダーを調整し、そのうちハイライト（Highlights）−45、シャドウ（Shadows）+30、コントラスト（Contrast）+12、自然な彩度（Vibrance）+18 |
| `create_mask`（`sky`） | 空だけ：露光量（Exposure）−0.35、ハイライト −25、かすみの除去（Dehaze）+12、彩度（Saturation）+12、明瞭度（Clarity）+6 |

> このドキュメントでは、Lightroom Classic の中で動くプラグインを「Lightroom プラグイン」、lightroom-agent をエージェントに追加する Claude Code や Codex の拡張機能を「エージェントのプラグイン」と呼び分けます。

> **対応クライアント：** Claude Code、Codex CLI、Claude Desktop、そのほか stdio で接続するあらゆる MCP クライアント。<br>
> **動作環境：** macOS 上の Lightroom Classic 15.0 以降（Windows は未検証）と Node.js 20 以降。

<a id="quick-start"></a>

## クイックスタート

1. Claude Code で、エージェントのプラグインをインストールします：

   ```text
   /plugin marketplace add fadedDexofan/lightroom-agent
   /plugin install lightroom-agent@lightroom-agent
   ```

2. Claude Code を終了して、もう一度起動します。セッションと一緒に lightroom-agent サーバーが起動し、Lightroom プラグインをインストールします。`~/Library/Application Support/Adobe/Lightroom/Modules/LightroomAgent.lrplugin` フォルダーができていれば成功です。
3. Lightroom Classic が起動していれば終了し、もう一度開いてウィンドウを最前面に出します。**ファイル → プラグインマネージャー**（**File → Plug-in Manager**）で **Lightroom Agent** を選択すると、ステータスに `Running: true` と表示されます。`false` と表示される場合は **Start Server** をクリックします。
4. Claude に頼んでみましょう：*Lightroom のコレクションを一覧にして。* コレクションがあれば Claude がその名前を返し、なければその旨を伝えます。

Codex、Claude Desktop などのクライアントでの使い方や、アップデートとアンインストールの方法は[インストール](docs/installation.ja.md)を参照してください。

<a id="something-not-working"></a>

### うまく動かないときは

1. Lightroom のウィンドウを一度最前面に出してください。Lightroom がプラグインを起動するのはそのときだけです。
2. **プラグインマネージャー**（**Plug-in Manager**）で Lightroom Agent を選び、サーバーの状態を確認します（**Library → Plug-in Extras → Lightroom Agent — Show Status** でも表示できます）。`Running` が `false` なら、**Start Server** をクリックします。エージェントのサーバーが接続すると、`Request socket connected` と `Response socket connected` がどちらも `true` になります。表示されるのは開いた時点の状態なので、最新の状態を見るには開き直してください。どちらかが `false` のままなら、クライアントが lightroom-agent サーバーを起動しているか、そのポートがプラグインマネージャーの設定と一致しているかを確認してください。
3. エージェントのエラーメッセージを[トラブルシューティング](#troubleshooting)で探してください。

<a id="what-your-agent-can-do"></a>

## エージェントにできること

| | 使うツール | 頼み方の例 |
| --- | --- | --- |
| **セレクト** | ファイル形式（HEIC を含む）などの条件でカタログを検索し、鳥や人物の連写を瞳の周辺と被写体全体（鳥または顔）でそれぞれ測定できる輪郭のぼけに基づいて順位付けし、現像した画像の寸法が Lightroom に記録された寸法と一致すれば、カメラの機種を問わず被写体と瞳の位置も示し（オプションのコンポーネントで、[別途インストール](docs/installation.ja.md#the-focus-component)が必要です）、プレビューでコマを比べ、最大 20 枚に同じ現像設定を試したり、1 枚の現像を 2～8 通り比較したりします。可能ならメモリ上で処理し、プロファイルや自動階調補正などには一時的な仮想コピーを使います。現像結果を番号付きの一覧画像にまとめ、画面全体と被写体などの指定領域で色チャンネルごとのクリッピング、色かぶり、色の鮮やかさ、対数平均明度を測り、Lightroom の被写体マスクが見つけた被写体を囲む枠を読み取り、フル解像度でレンダリングした画像の一部を等倍（1:1）で確認し、シャープネスを判断します | *昨日撮った鳥の写真をセレクトして。横幅 1080 px で見てピントが甘い写真には除外フラグを付けて、理由も教えて。* |
| **現像** | `get_develop_settings` で保存済みの設定を読み取り、Lightroom がまだ値を確定していない項目を `unavailable` に表示。値が必要な場合は写真を現像モジュールで開いて再度読み取ります。スライダーの調整、写真ごとに値を決めるホワイトバランスの「撮影時の設定」や「自動」の適用とコピー、JPEG、TIFF、PNG、HEIC と、使用するスライダーの組み合わせが判別できる DNG のホワイトバランス調整、HDR 編集とその SDR 版の調整、レンズプロファイルによる歪曲収差と周辺光量の補正の強さの調整、切り抜き、回転、「ガイド付き Upright」での遠近補正、Remove の自由なストロークや Remove と Heal の円形スポットの追加（DNG のフィルムスキャンにも対応）と ID を指定した Heal の不透明度の変更やスポットの削除、不要な人物や反射の除去ができます。グローバルなポイントカラーで、ひとつの色域を写真全体で動かせます。「Raw ディテール」と「スーパー解像度」で細部の描写や解像度を高められます。RAW 写真にカラーや白黒のプロファイルを適用したり、マスクを含むプリセットを適用・保存したりできます。見本にした 1 枚に合わせて、ほかの写真を仕上げることもできます（露光量、シャープ、ノイズ軽減は各写真のまま残ります）。カタログ外の参考画像と写真の両方を測って、写真を参考画像に近づけることもできます。元の編集内容はスナップショットや仮想コピーに残せます。全設定のコピーでは「ガイド付き Upright」とすべての Upright 変換行列を除き、レンズプロファイルの識別情報は両方のレンズが判明し一致する場合のみ転送します。スナップショットを適用しても保存済みの設定に変化が見られない場合は警告します。 | *DSC_0412 を静かで温かみのある雰囲気に現像して。でも先に今の編集をスナップショットにしておいて。* |
| **マスク** | `get_mask_status` で最大 200 枚の写真の保存済みマスクと各 AI コンポーネントの計算状況を一度に確認できます。`get_mask` でマスクの値を取得し、読み取れなかった項目を `unreadable` で確認できます。`create_range_mask` ではプレビュー上の点から色をサンプリングしたり、深度マップのある写真で深度範囲を選択したりできます。現像モジュールを開くのは深度範囲を指定したときだけです。切り抜きや向きの変更でブラシ、グラデーション、色のサンプル点の位置がずれる場合は、書き込む前に停止します。AI、グラデーション、ブラシ、範囲の各マスクを作成し、それぞれに個別のスライダー、カーブ、ポイントカラーを設定し、マスク全体を反転します（[事前の設定が必要](docs/reference.md#mask-construction-and-certification)） | *選択中の写真すべてに「空を選択」でマスクを作って空を暗くして、編集前と編集後を見せて。* |
| **整理** | レーティング、フラグ、カラーラベル、キーワード、コレクション、メタデータ、GPS を設定し、写真ごとに非公開のスコアと理由も記録できます | *アイスランドの写真に地名のキーワードを付けて、星 5 つの写真をコレクションにまとめて。* |
| **書き出し** | フォルダーを指定して書き出すことも、プリセットを使って書き出すこともできます。スマートプレビューから書き出した写真には警告が付きます。写真ごとに書き出し先を確認し、アクセスできるカタログ内のフォルダーにはリンク経由でも上書きしません。他の写真は書き出せます。シャープ出力、カラースペース、メタデータ、ファイル名は書き出しのたびに指定できます。すべての写真の書き出しに失敗した場合も、新しく作成されたフォルダーを確認できます。同名のファイルを残し、新しいファイル名に `-v2`、`-v3` のように番号を付けられます。HDR 表示に対応した画面向けに、HDR の JPEG、AVIF、JPEG XL ファイルも書き出せます。書き出した JPEG や PNG で、被写体の内側のクリッピングを確かめることもできます。 | *今週の星 5 つの写真を、Instagram のフィード用に 4:5 で用意して。* |
| **バックグラウンド処理** | MCP 経由で `background: true` を指定すると、自動補正、ノイズ除去、書き出しをバックグラウンドで実行できます。`get_job` で進捗と結果を確認し、`cancel_job` で停止を要求できます。 | *採用した写真のノイズ除去を開始して、どの写真の処理が終わったか教えて。* |
| **表示** | Lightroom のモジュールや「ライブラリ」の「人物」表示を開き、選んだ写真のスライドショーを画面に流します | *今日の星 5 つの写真をスライドショーで見せて。* |

詳しい説明と制限は、リファレンスの [What the tools do](docs/reference.md#what-the-tools-do)（英語）にあります。

<a id="when-not-to-use-it"></a>

## 使わないほうがよい場合

- **Lightroom（クラウド版のアプリ）や 15.0 より前の Lightroom Classic。** このプラグインを実行できるのは Lightroom Classic 15.0 以降だけです。
- **Windows での動作の実証が必要な場合。** サーバーは Windows でもビルドでき CI も通りますが、Windows 上の Lightroom と組み合わせて実際に動かした人はまだいません。
- **Mac なしでのマスク作成。** マスク作成に必要な動作確認（certification）には、macOS 上で Lightroom を使うテストキットが必要です。
- **変更してはならないカタログ。** ツールは開いているカタログに書き込むので、接続する前に Lightroom でカタログのコピーを開いてください。`LIGHTROOM_AGENT_READ_ONLY=true` にすると閲覧用に書き込みツールがオフになります。ただし、読み取りでも「現像」モジュールで確定していないスライダーの変更は確定されます（[確定させない呼び出し](docs/reference.md#read-only-mode)）。

<a id="the-bundled-skill"></a>

## 同梱のスキル

[`skills/lightroom-agent`](skills/lightroom-agent/SKILL.md) は、これらのツールで写真を扱う方法をエージェントに教えます。セレクトは 2 段階（まず技術面、次に作品としての判断）で行い、光の条件ごとに代表の 1 枚を現像し、その現像設定を残りの写真にコピーして、マスクの境界を確認し、書き出したファイルを 1 つずつ確認します。

Claude Code と Codex のプラグインはこのスキルを読み込みます。サーバーは、MCP スキルが有効になっている対話型の Claude Code セッション（組織の既定設定で無効になっている場合があります）にスキルとして提供します。ただし `LIGHTROOM_AGENT_SERVE_SKILL` が `false` のときは提供しません。プラグインは、同じスキルが二重に表示されないようにこの値を設定します。スキルを手動でもインストールした Claude Code ユーザーには、サーバーの設定でもこの変数を `false` にしない限り、スキルが二重に表示されます。また、サーバーはすべてのクライアントに MCP プロンプト `guide` としてスキルを提供します。ほかのエージェントでは、`npx skills add fadedDexofan/lightroom-agent -g` でインストールでき、どのエージェントに入れるかを尋ねられます。サーバーには別途 MCP の設定が必要です。[その他の MCP クライアント](docs/installation.ja.md#any-other-mcp-client)を参照してください。手動でインストールするには、フォルダーを Claude Code なら `~/.claude/skills/`、Codex なら `~/.codex/skills/` にコピーするか、そこにシンボリックリンクを作成します。`agents/openai.yaml` には Codex 用のメタデータが入っています。スキルは同じリリースのサーバーのツールについて書かれているので、サーバーをアップデートするたびにスキルもインストールし直してください。

## 設定とリファレンス

サーバーは起動時に `LIGHTROOM_AGENT_TOOLSETS`、`LIGHTROOM_AGENT_READ_ONLY`、`LIGHTROOM_AGENT_SERVE_SKILL`、2 つのポート変数、`LIGHTROOM_AGENT_TOKEN_PATH` を読み込みます。[docs/reference.md](docs/reference.md)（英語）には、これらの変数と既定値に加え、ツールセット、読み取り専用モード、コマンドライン、マスク作成の動作確認（certification）について書かれています。

## セキュリティ

プラグインのサーバーを起動すると、ランダムなトークンが `~/.config/lightroom-agent/token` に書き込まれます。MCP サーバーはリクエストのたびにこのトークンを送り、プラグインは localhost でのみ待ち受けるため、残るリスクは同じマシン上のほかのユーザーやプロセスです。Lightroom のプラグインのサンドボックスはファイルのパーミッションを設定できないので、共有のマシンでは `chmod 700 ~/.config/lightroom-agent` を実行してください。脆弱性の報告については [SECURITY.md](SECURITY.md) を参照してください。

<a id="troubleshooting"></a>

## トラブルシューティング

サーバーは診断情報を stderr に出力し、MCP クライアントはそれをサーバーログに残します。**プラグインマネージャー（Plug-in Manager）** のサーバーの状態（または **Library → Plug-in Extras → Lightroom Agent — Show Status**）には、2 つのソケット、最後のイベント、処理したリクエスト数、プラグインログのパス（既定では `~/Documents/LrClassicLogs/LightroomAgent.log`）が表示されます。

呼び出しがどこで時間を使うかを見るには、プラグインログを使います。各行にはミリ秒までの時刻が付き、呼び出しの各段階について、完了しても失敗しても、リクエストの id とミリ秒単位の所要時間を記した `Phase` 行が 1 行ずつ書かれます（`task_wait`、`commit`、`gate_wait`、`photo_open`、`thumbnail`、`thumbnail_retry_wait`、`render`、`settle`、`ai_compute`、`view_restore`、`handler`、`reply`）。MCP サーバーが stderr に書く `[timing]` 行は、ツール呼び出しごとに番号（`call=`）を付け、全体の時間（`tool`）、Develop キューの待ち時間（`queue_wait`、そのキューを通る呼び出しのみ）、送ったプラグインへの各リクエスト（`plugin`、プラグインログと同じリクエスト id）、画像コーデックの各実行を示します。Lightroom のツールの行は、別のサーバーから転送された呼び出しも含めて、リーダーの MCP サーバーの stderr に出ます。`measure_image` のように Lightroom を使わないツールは、呼び出しを受けたサーバーに出ます。ハートビートは記録されません。

| 表示される内容 | 原因と対処 |
| --- | --- |
| ツールが "Lightroom plugin not connected" と返す | サーバーがプラグインのソケットの一方または両方に接続できていません。Lightroom はウィンドウが最前面に出るまでプラグインを起動しないので、バックグラウンドで起動した Lightroom ではまだ接続先がありません。Lightroom に切り替えるか、**Start Server** をクリックしてください。それ以外の場合は[うまく動かないときは](#something-not-working)の手順に従ってください。 |
| サーバーログに `ECONNREFUSED`、または 「プラグインを再読み込み」（Reload Plug-in）の後にプラグインログに `failed to open localhost:58763` | 古いプラグインのタスクがまだポートを使っています。Lightroom を終了して開き直してください。 |
| "Lightroom Agent token file not found" / "Token file … is empty" | **Start Server** をクリックし、`LIGHTROOM_AGENT_TOKEN_PATH` を確認してください。ファイルが見つからない場合や空の場合、サーバーは次の ping または呼び出しで読み取りを再試行します。 |
| "The Lightroom Agent token does not match the running plug-in" | サーバーは接続中、同じトークンを使います。`LIGHTROOM_AGENT_TOKEN_PATH` が最新のファイルを指していることを確認し、**Stop Server**、**Start Server** の順にクリックしてください。 |
| "Lightroom has loaded a different plug-in build" | Lightroom が読み込んだプラグインが、このサーバーのビルドではありません。`Modules` と `Plugins` の両方にコピーがある場合は、**プラグインマネージャー** で有効になっているパスをインストール先（`Modules`）と照合してください。メッセージには両方のビルドと、インストール先のコピーに応じた対処が示されます。インストール先のコピーがこのサーバーのビルドなら、そのコピーが有効になっていることを確認してから Lightroom を再起動してください。インストール済みのプラグインのほうが新しければ、このクライアントの lightroom-agent を更新してください。それ以外の場合は、クライアントを終了し、このビルドの `install-plugin` を実行してください。その結果に従い、プラグインがインストールされたときにだけ Lightroom を再起動してクライアントを再び起動してください。`LightroomMCP.lrplugin` のように置き換えられないフォルダーがあると、不一致は残ります。 |
| "Lightroom's installed plug-in is version …, newer than this server's" | このクライアントの lightroom-agent がインストール済みのプラグインより古いため、サーバーはプラグインに手を付けず、接続もしません。このクライアントの lightroom-agent をアップデートするか、古くなったサーバーの設定を削除してから、クライアントを再起動してください。 |
| "Lightroom's installed plug-in is another build" | インストール済みのプラグインは、このサーバーと同じバージョンですがビルドが異なります。たとえば、サーバーをソースからビルドし、プラグインをリリースからインストールした場合です。ビルドが異なり、バージョンを比較できない場合にも同じエラーが出ます。メッセージには双方のバージョンとビルドが示されます。サーバーのビルドを使うには、lightroom-agent のクライアントを終了し、そのサーバーのビルドの `install-plugin` を実行して Lightroom を再起動し、それからクライアントを再び起動してください。 |
| "This server and the server that owns the Lightroom connection differ in …" | 2 つのクライアントが異なるビルドの lightroom-agent を実行していて、先に起動した方が接続を持っています。すべてのクライアントで同じビルドを使い、再起動してください。 |
| "This server's build does not match its plug-in folder" | チェックアウトを pull または編集した後、ビルドし直していません。チェックアウトで `npm --prefix server run build` を実行し、クライアントを再起動してください。 |
| "This server's installation is damaged" | npm または Claude Desktop でインストールしたもので、プラグインがサーバーと一致しなくなっています。lightroom-agent をインストールし直し、クライアントを再起動してください。 |
| "This server has no bundled Lightroom plug-in" | インストールが不完全です。lightroom-agent をインストールし直してください。 |
| 呼び出しがタイムアウトする | Lightroom が時間内に応答しませんでした。書き込みはすでに適用されたかもしれませんし、まだ実行中かもしれません。Lightroom のダイアログ（たとえば書き出し時の AI 更新の確認）は、閉じるまで処理を止めます。サーバーの状態の **Last event** とプラグインログを確認し、書き込みを再試行する前に、設定値を取得し直すか、対象のファイルを確認してください。 |

## ほかの Lightroom 用 MCP サーバーとの違い

下の表で比較したサーバーのうち、Remove、Heal、Generative Remove のスポットの追加、不要な人物や反射の除去、「Raw ディテール」と「スーパー解像度」の実行ができるのは lightroom-agent だけです。lightroom-agent はこれらをすべて行い、書き込みごとに Lightroom が保存した内容に基づいて結果を `done`、`partial`、`failed`、`unknown` のいずれかで報告します。`failed` は何も変わっていないことを意味します。

| | lightroom-agent | [lightroom-mcp](https://github.com/Automaat/lightroom-mcp) | [LrC-AVG](https://github.com/jimjohnbeebe-jpg/LrC_Autonomous_Gateway) | [ToneRelay](https://github.com/ReefRuan/tonerelay-lightroom-mcp) |
| --- | --- | --- | --- | --- |
| スポット | スポットの一覧表示（ブラシの軌跡と半径をプレビューの座標系で表示）、Remove のストロークや Remove、Generative Remove、Heal の円形スポットの追加、Heal の不透明度の変更、ID を指定したスポットの削除 | 一覧、Heal の不透明度の変更、削除。追加はできない | なし | なし |
| Distracting People、Reflection Removal | 両方 | どちらもなし | どちらもなし | どちらもなし |
| ノイズ除去、Raw ディテール、スーパー解像度 | 3 つすべて | ノイズ除去 | ノイズ除去 | なし |
| マスクの作成 | AI、グラデーション、ブラシ、範囲マスク。その Lightroom ビルドと写真の処理バージョンの組み合わせで、このマシン上の実機テストに合格すると作成可能 | AI、グラデーション、ブラシ、範囲マスク。Lightroom 15.6 と 16.0 のみ | AI、グラデーション、ブラシ、範囲マスク。2 つの要素からなるマスクは Lightroom で確認済みの組み合わせのみ | Subject、Sky、Background は Lightroom 自身の呼び出しで作成。ほかのマスクは XMP 経由で、許可したマスター写真に対してのみ |
| マスクの編集 | 写真の保存済み設定の中のマスク ID で指定し、読み戻して確認する | 「現像」モジュールでマスクを選択し、選択中のマスクを調整する | 「現像」モジュールでマスクを選択し、別のマスクに選択が移ったら選択し直す | 保存済み設定の中で編集。エージェントが最後に読み取ってから設定が変わっていれば拒否 |
| 書き込みの結果 | 1 つの共通形式：`done`、`partial`、`failed`、`unknown`。実際に書き込まれた内容で決まり、`failed` は何も変わっていないことを意味する | エラーの文字列。失敗した書き込みと結果の分からない書き込みが同じように見える | 名前付きのエラーコード。読み戻したキーの値が異なる場合は `WRITE_NOT_TAKEN` | 写真ごとに書き込み前・書き込み後・読み戻しの記録 |
| 現像のスライダー | 範囲外の値は書き込み前に拒否。読み戻した保存済みの値を返す | `set_develop_settings` は `success` と写真 ID を返し、読み戻しはしない | 複数のパスからなるセッションで調整。パスごとに読み戻し、スライダーの変化量に上限を設け、白飛びと黒つぶれを新しいレンダリングで測った範囲内に保つ | 既定では仮想コピーに書き込み、読み戻して不一致を示す |
| 結果の確認 | 最大 2000 px のプレビュー、最大 2048 px の画面全体のレンダリング、フル解像度でレンダリングした画像の等倍（1:1）の切り出し、プレビューや参考画像の色チャンネルごとのクリッピング、色かぶり、領域ごとの測定、書き出した JPEG や PNG の被写体内のクリッピングをそのファイル自体のピクセルで数える測定。オプションで鳥や人物の連写を瞳または被写体のぼけ具合で順位付け | 最大 2048 px のプレビューと領域の切り出し、プレビューの統計情報 | 各パスの前に新しいレンダリングとその測定値 | フル解像度のレンダリング、数値による測定とレンダリングの比較 |
| 書き込みの制限 | 読み取り専用モード | 読み取り専用モード | セッションごとにスナップショットを作成し、Abort で復元。オプションでパスごとの承認 | 登録した 1 つのカタログに限定するセーフモード。現像の作業は仮想コピー上で行う |
| Lightroom で動作を確認した OS | macOS | macOS（独自の実機テストキット）。Windows も対応と記載 | Windows 11 のみ | macOS。Windows は一部のみ |
| ライセンス | MIT | MIT | MIT | AGPL-3.0 |

比較に用いたのは lightroom-mcp `01b22d3`、LrC-AVG `9ce6a4f`、ToneRelay `9713a98` です。書き込みの結果、マスクの編集、マスクの作成の各行の背景にある決定は [docs/adr](docs/adr/)（英語）にあります。[ライブテストキット](tests/e2e/live/README.md)は、固定の画像から使い捨てのカタログを作り、Lightroom のレンダリングと照らし合わせてツールを検証します。

## 今後の予定

次に取り組む項目です。それぞれ issue で追跡しています。

- [Lightroom の公開サービスを使った公開](https://github.com/fadedDexofan/lightroom-agent/issues/83)
- [Windows での実機テスト](https://github.com/fadedDexofan/lightroom-agent/issues/23)

[対応状況のトラッカー](https://github.com/fadedDexofan/lightroom-agent/issues/81)には、各リリースが対応する範囲と既知の不足点がすべて載っています。予定している作業は[マイルストーン](https://github.com/fadedDexofan/lightroom-agent/milestones)ごとにまとめられています。

## 開発

[CONTRIBUTING.md](CONTRIBUTING.md) には、セットアップ、チェック、プルリクエストについて書かれています。予定している作業は [issues](https://github.com/fadedDexofan/lightroom-agent/issues) にあり、[マイルストーン](https://github.com/fadedDexofan/lightroom-agent/milestones)ごとにまとめられています。[GLOSSARY.md](GLOSSARY.md) はコードとドキュメントで使う用語を定義し、[CLAUDE.md](CLAUDE.md)（`AGENTS.md` としても参照できます）にはコーディングエージェント向けの指示があります。

## ライセンス

MIT。lightroom-agent は TypeScript 製の MCP サーバーで、Lightroom 内の Lua プラグインとローカルのソケットで通信します。Adobe との提携関係はなく、Adobe の承認も受けていません。オプションの[ピント判定コンポーネント](docs/installation.ja.md#the-focus-component)は、構成要素ごとのライセンスに基づいて別途配布されます。ワーカーは LGPL-2.1 の rawler とリンクしており、鳥用のモデルは AGPL-3.0、顔検出モデル YuNet は MIT ライセンスです。サーバーの画像コーデック（`dist/measure-image.wasm`）は、`dist/measure-image-licenses.txt` にライセンスとともに記載されたクレートからビルドされています。その JPEG エンコーダーである jpeg-encoder の一部は、Independent JPEG Group の成果に基づいています。
