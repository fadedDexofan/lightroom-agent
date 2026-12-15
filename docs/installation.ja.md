# インストール

lightroom-agent は、使うエージェントごとにインストールします。どの方法を選んでも、最後に [Lightroom での仕上げ](#finish-in-lightroom)の手順を実行してください。

## Claude Code

[クイックスタート](../README.ja.md#quick-start)のとおりにインストールします。エージェントのプラグインには、すべてのツールセットを有効にしたサーバーと、同梱の[スキル](../README.ja.md#the-bundled-skill)が含まれます。アップデートするには `claude plugin marketplace update lightroom-agent` を実行してから `claude plugin update lightroom-agent@lightroom-agent` を実行します。アンインストールするには `claude plugin uninstall lightroom-agent@lightroom-agent` を実行します。インストールやアップデートの後は Claude Code を再起動してください。

<a id="codex-cli"></a>

## Codex CLI

```sh
codex plugin marketplace add fadedDexofan/lightroom-agent
codex plugin add lightroom-agent@lightroom-agent
```

アップデートするには `codex plugin marketplace upgrade lightroom-agent` を実行し、新しいセッションを始めてから、Lightroom を一度再起動します。セッションに Lightroom のツールが表示されない場合は、プラグインを削除してもう一度追加してください。アンインストールするには `codex plugin remove lightroom-agent@lightroom-agent` を実行します。`codex exec` は MCP サーバーを待たずに最初のターンを始めるため、Lightroom のツールはセッション開始から数秒後に現れることがあります。Codex CLI 0.170.0 では、`approval_policy` が `"never"` のとき、`codex exec` は MCP ツールを提供しませんでした。

プラグインのツールが表示されない場合は、`~/.codex/config.toml` でサーバーの設定を追加し、`<version>` を使用中のプラグインのバージョン番号に置き換えてください（`codex plugin list` で確認できます）。この設定はプラグインのサーバーの代わりに使われます。アップデートするときは、バージョンをプラグインと同じにしておいてください。

```toml
[mcp_servers.lightroom]
command = "npx"
args = ["-y", "lightroom-agent@<version>"]
env = { LIGHTROOM_AGENT_TOOLSETS = "all", LIGHTROOM_AGENT_SERVE_SKILL = "false" }
env_vars = ["LIGHTROOM_AGENT_REQUEST_PORT", "LIGHTROOM_AGENT_RESPONSE_PORT", "LIGHTROOM_AGENT_READ_ONLY"]
```

<a id="claude-desktop"></a>

## Claude Desktop

[最新リリース](https://github.com/fadedDexofan/lightroom-agent/releases)から `lightroom-agent-<version>.mcpb` をダウンロードして開くと、Claude Desktop が拡張機能としてインストールします。拡張機能の設定で、ツールセット、読み取り専用モード、プラグインのリクエストポートとレスポンスポートを指定できます。アップデートするには新しいリリースの `.mcpb` を開きます。アンインストールするには Claude Desktop の設定で拡張機能を削除します。

<a id="any-other-mcp-client"></a>

## その他の MCP クライアント

クライアントの MCP 設定に、下のコマンド、引数、環境変数を設定します。この例は `mcpServers` オブジェクトを受け付けるクライアント向けです。`<version>` は[最新リリース](https://github.com/fadedDexofan/lightroom-agent/releases)のバージョンに置き換えてください。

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

`all` を指定すると、既定の `core` セットに「現像」モジュールのツールとマスクのツールが加わります。バージョンは固定しておいてください。サーバーは別のビルドのプラグインとは連携しないため、すべてのクライアントで同じビルドを実行する必要があります。アップデートするときは、すべてのクライアントでバージョンを変更します。サーバーは、MCP サーバーからスキルを読み込むクライアントにはスキルとして、すべてのクライアントには MCP プロンプト `guide` としてスキルを提供します。

<a id="release-zip"></a>

## リリースの zip からプラグインをインストールする

サーバーは、MCP クライアントに起動されたときに Lightroom プラグインをインストールします。コマンドラインで `call` を実行しても、プラグインはインストールされません。`call` だけを使う場合は、先に次の手順でプラグインをインストールしてください。

1. Lightroom Classic を終了します。
2. サーバーと同じバージョンのリリースから `LightroomAgent.lrplugin-<version>.zip` をダウンロードして展開します。
3. Lightroom の Modules フォルダーまたは Plugins フォルダーにすでに `LightroomAgent.lrplugin` がある場合は、代わりに `npx -y lightroom-agent@<version> install-plugin` でその場所のまま更新します（[Lightroom での仕上げ](#finish-in-lightroom)を参照）。ない場合は、展開したフォルダーを Modules フォルダーに移動します。macOS では `~/Library/Application Support/Adobe/Lightroom/Modules/`、Windows では `%APPDATA%\Adobe\Lightroom\Modules\` です。`Modules` がなければ作成してください。`LightroomMCP.lrplugin` がインストールされている場合は削除してください。2 つのプラグインは同じポートを使います。
4. Lightroom を開き、[Lightroom での仕上げ](#finish-in-lightroom)の手順 2 と 3 のとおりにステータスを確認します。次に、この節の手順 2 でダウンロードしたリリースのバージョン番号を指定して `npx -y lightroom-agent@<version> call list_collections` を実行します。結果が JSON で出力され、呼び出しが成功すると終了コード 0 で終了します。

同じリリースの zip と npm パッケージには同じビルドのプラグインが入っているので、そのリリースのサーバーはこのコピーを受け入れ、手を付けずにそのまま使います。

<a id="from-source"></a>

## ソースからインストールする

ビルドには Node.js と [rustup](https://rustup.rs/) が必要です。rustup は最初のビルドで、サーバーの画像コーデック用に固定版の Rust ツールチェーンと `wasm32-wasip1` ターゲットをインストールします。このコーデックは画像を測定し、サーバーが送信する JPEG の縮小、切り抜き、再圧縮を行います。すでにサイズに収まっているプレビューは、そのまま渡されます。

```sh
git clone https://github.com/fadedDexofan/lightroom-agent.git
cd lightroom-agent
npm --prefix server ci
npm --prefix server run build

# Claude Code、このディレクトリでのみ有効（すべてのプロジェクトで使うには --scope user を追加）
claude mcp add lightroom -e LIGHTROOM_AGENT_TOOLSETS=all -- node "$PWD/server/dist/index.js"
# Codex
codex mcp add lightroom --env LIGHTROOM_AGENT_TOOLSETS=all --env LIGHTROOM_AGENT_REQUEST_PORT=58763 --env LIGHTROOM_AGENT_RESPONSE_PORT=58764 --env LIGHTROOM_AGENT_READ_ONLY=false -- node "$PWD/server/dist/index.js"
```

Codex のコマンドを実行する前に、ポート番号をプラグインマネージャーの設定に合わせ、読み取り専用にする場合は `LIGHTROOM_AGENT_READ_ONLY=false` を `LIGHTROOM_AGENT_READ_ONLY=true` に変更してください。

アップデートするには、pull して `npm --prefix server run build` を実行し、すべてのクライアントを終了して `node server/dist/index.js install-plugin` を実行し、Lightroom を再起動してからクライアントを起動します。サーバーは古いプラグインを自動で更新しますが、バージョンはインストール済みのものと同じでビルドが異なるチェックアウトの場合は、このように明示的にインストールする必要があります。コードの開発については [CONTRIBUTING.md](../CONTRIBUTING.md) を参照してください。

<a id="finish-in-lightroom"></a>

## Lightroom での仕上げ

1. エージェントを起動します。エージェントの lightroom-agent サーバーが Lightroom プラグインをインストールするか、古いプラグインを更新するか、サーバーと同じビルドのプラグインを修復します。
2. Lightroom Classic が起動していれば終了し、もう一度開いてウィンドウを最前面に出します。Lightroom がプラグインを起動するのはそのときだけです。
3. **ファイル → プラグインマネージャー**（**File → Plug-in Manager**）で **Lightroom Agent** を選択すると、ステータスに `Running: true` と表示されます。`false` と表示される場合は **Start Server** をクリックします。
4. エージェントに頼んでみましょう：*Lightroom のコレクションを一覧にして。* コレクションがあればエージェントがその名前を返し、なければその旨を伝えます。そうならない場合は、[うまく動かないときは](../README.ja.md#something-not-working)を参照してください。

アップデートの後は、まずすべてのクライアントを再起動し、次に Lightroom を再起動して、インストールされたプラグインを読み込ませてください。それまでは、ツールの呼び出しが "Lightroom has loaded a different plug-in build" で失敗します。クライアントがディスク上にインストールされたプラグインを拒否する場合は、そのメッセージを[トラブルシューティング](../README.ja.md#troubleshooting)で探してください。

<a id="the-focus-component"></a>

## ピント判定コンポーネント

`assess_focus` は、フォーカスワーカー（focus worker）と 3 つのモデルを使って、鳥や人物の連写を瞳のぼけ具合で順位付けします。瞳を測定できない写真は鳥全体または顔全体のぼけ具合で別に順位付けします。測定できる輪郭がない領域にはスコアが付きません。現像した画像の寸法が Lightroom に記録された寸法と一致すれば、カメラの機種を問わず被写体と測定した瞳の位置も返します。これは MIT パッケージに含まれないオプションのコンポーネントです。インストールしていないと、`assess_focus` はエラーを返し、そのメッセージにインストール用コマンドが表示されますが、ほかのツールはこのコンポーネントなしで動作します。`npx -y lightroom-agent@<version> install-focus`（チェックアウトでは `node server/dist/index.js install-focus`）は、サーバー自身と同じバージョンの GitHub リリースから、このコンピューター用にビルドされたワーカー（Apple シリコンの macOS または Windows x64）、3 つのモデル、それらのライセンス文、ソースに関する説明ファイルをダウンロードし、各ファイルのチェックサムをリリースの `focus-SHA256SUMS` と照合します。すべて一致した場合に限り、`~/.config/lightroom-agent/focus` の内容をダウンロードしたファイルに置き換えます。新しいコンポーネントが配置されるまで以前のものは残り、中断されたインストールは次回のインストールで修復されます。出力の最後の行にはライセンスが示されます。ワーカー本体のコードは MIT ライセンスで、LGPL-2.1 の rawler とリンクしています。鳥用のモデルは AGPL-3.0、YuNet は MIT ライセンスです。ワーカーはサーバーと同じバージョンでなければならないので、lightroom-agent をアップデートした後はこのコマンドをもう一度実行してください。リリースとリリースの間のチェックアウトには、ダウンロード元となる同じバージョンのリリースがありません。

<a id="install-plugin"></a>

## install-plugin とアンインストール

`node server/dist/index.js install-plugin`（または `npx -y lightroom-agent@<version> install-plugin`）は、Lightroom の Modules フォルダーまたは Plugins フォルダーにある既存のコピーをサーバーのプラグインで上書きし、既存のコピーがなければ Modules フォルダーにコピーします。インストール済みのコピーの Lua ファイルがそのビルドのものと異なれば、古くても新しくても置き換え、それがダウングレードであればその旨を表示します。同一のコピーはそのまま残します。同じポートで動いている lightroom-agent サーバーがプラグインを使っている間はインストールを拒否するので、先にクライアントを終了してください。独自のポートを使っている場合は[リファレンス](reference.md#configuration)（英語）を参照してください。`LightroomMCP.lrplugin` がインストールされている場合も、2 つのプラグインが同じポートを使うためインストールを拒否します。Lightroom を終了し、先にそのフォルダーを削除してください。

アンインストールするには、エージェントのプラグインまたはサーバーの設定を削除してから、インストールされた `LightroomAgent.lrplugin` フォルダー（場所はプラグインマネージャーに表示されます）と `~/.config/lightroom-agent` を削除します。
