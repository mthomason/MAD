---
layout: default
title: "`mad`コマンドラインの初回実行"
description: "`mad`をビルドまたはインストールし、オフラインの2ソースデモを実行し、結果を読んでエクスポートし、レポートの世代を固定し、サービスマップを使います。"
lang: ja-JP
---

# `mad`コマンドラインの初回実行

このチュートリアルは、現在の`master`ブランチの`mad`バイナリのステージ1表面を使い（ステージ2のオーサリングも`master`に実装されていますが未リリースであり、最新の安定リリースv0.8.0は両方より前です）、ビルドから実際に動くクエリ、更新されたレポート、固定されたエクスポートまで案内します。クエリの半分にはオフラインのデモを使い、レポートの半分にはチェックインされた`Chinook-Standard.mad`サンプルを使います。データベースサーバーは不要です。サービスマップの節はコマンドと運用者が用意するファイルを説明しますが、その最後の実行にはバインディングが名指すサーバーが必要です。

以下のすべてのコマンドはこのビルドで実装されています。完全な表面は[CLIガイド](../developers/cli.html)に、言語は[MADQL仕様](../developers/madql-spec.html)にあります。

---

## 1. `mad`をビルドまたはインストールする

**macOS（ネイティブ）。** CLIはアプリと同じソースから、12個の`macosx`フレームワークに対してビルドされます：

```sh
./Mac/build.sh --cli
Mac/build/mad-cli/mad version
```

`--install-cli`でプレフィックスの下にインストールします：

```sh
./Mac/build.sh --cli --install-cli "$HOME/.local"
"$HOME/.local/bin/mad" version
```

パッケージ済みアプリケーションは同じバイナリを`MAD Designer.app/Contents/MacOS/mad`に運ぶため、アプリをインストール済みのMacにはすでにツールがあります。

**Linux（ランタイムイメージ）。** `./Linux/build.sh --runtime`が`mad-cli:latest`をビルドします：

```sh
./Linux/build.sh --runtime
docker run --rm -v "$PWD":/work mad-cli:latest mad version
```

公開イメージは`ghcr.io/mthomason/mad`です。Appleシリコンではamd64タグを明示的にプルしてください：

```sh
docker run --rm --platform linux/amd64 -v "$PWD":/work \
    ghcr.io/mthomason/mad mad version
```

**Windows。** 昇格したPowerShellプロンプトから、エンジンビルドが`Windows\Engine\build\mad.exe`を生成します：

```powershell
pwsh -File .\Windows\Engine\build.ps1
$env:PATH = "$PWD\Windows\Engine\build;C:\GNUstep\x64\Release\bin;" + $env:PATH
mad version
```

インストールチェックを実行します。ビルド識別情報、キャッシュディレクトリ、リンクされたドライバ、エクスポーター、メッセージカタログを報告します：

```sh
mad doctor
```

---

## 2. オフラインのデモを実行する

`mad demo`は2つのSQLiteデータベース、バインディングファイル、MADQLプログラムを書き出します。サーバーを必要としません。

```sh
mad demo --out trial
cd trial
mad run balance.madql
```

ディレクトリには`billing.sqlite3`、`ledger.sqlite3`、`sources.json`、`balance.madql`が入っています。`mad run`はプログラムの隣で`sources.json`を見つけるため、オプションは不要です。プログラムは`billing`に対するリーフ読み取りと`ledger`に対するリーフ読み取りをローカルで結合し、結果を順序付けます：

```
invoice_id  total  amount
----------  -----  ------
         1  40.00  10.00
         1  40.00  15.00
         2  60.00  NULL
3 rows
```

`NULL`はSQL NULLのマーカーです。プログラムは[MADQL仕様](../developers/madql-spec.html)§0.1のものです。`balance.madql`を開いて、2つの`SOURCE`宣言、2つのリーフクエリ、コンポジションクエリを確認してください。

`check`は接続せずにプログラムを検証し、`plan`はそのステージと実行するソースSQLを示します：

```sh
mad check balance.madql
mad plan balance.madql
```

チェックは、結合キーが一意であると証明されていないこと、2つのソース読み取りが1つのトランザクションではないことを警告します。どちらの警告もエラーではありません。結果が何を保証し、何を保証しないかを述べています。

---

## 3. JSON、CSV、またはより狭いページを要求する

`--json`は1つのコマンドエンベロープを書き出します。結果の列、行、カウントはそのオブジェクトのメンバーです：

```sh
mad run balance.madql --json
mad run balance.madql --format csv --out balance.csv
head -2 balance.csv
```

`--format csv`は出力キーからヘッダーを書き、結果ページのすべての行を書きます。`--columns`は出力キーを選択して順序付け、`--limit`と`--offset`は行をページングします：

```sh
mad run balance.madql --columns total,amount --limit 2
mad run balance.madql --format ndjson --limit 1
```

tableとtextフォーマットはデフォルトで25行を表示します。CSV、JSON、NDJSONデータフォーマットはページ内のすべての行を運びます。`--format json`は裸の結果オブジェクトを書き、`--json`はコマンドエンベロープを書きます。`run`と`result`では、`--json`とJSON以外の`--format`の組み合わせは使用法エラーです。

---

## 4. レポートを検査して更新する

これらのコマンドの前にリポジトリのルートへ戻ってください（`trial`から`cd ..`）。以下の`/tmp`パスはPOSIXの例です。Windowsでは書き込み可能なディレクトリを使ってください。リポジトリのサンプルレポートはSqlite3ソースと1つのクエリを保存しています。これらのコマンドはオフラインです：

```sh
mad inspect Samples/Reports/Chinook-Standard.mad
mad describe Samples/Reports/Chinook-Standard.mad --json
mad query Samples/Reports/Chinook-Standard.mad
mad validate Samples/Reports/Chinook-Standard.mad
```

`inspect`はコンテナを読み（`--json`はクエリグラフとキャッシュ状態を追加します）、`describe`は取り込み済みのテーブル、フィールド、出力キーを一覧し、`query`は生成されたSQLを出力し、`validate`はサンプルについて`valid · 0 diagnostics`を報告します。

チェックインされたファイルを変更しないよう、更新の前にサンプルをコピーし、それから結果を公開してオフラインで読みます：

```sh
cp Samples/Reports/Chinook-Standard.mad /tmp/chinook.mad
mad refresh /tmp/chinook.mad --json
mad result /tmp/chinook.mad --limit 5
mad result /tmp/chinook.mad --summary --json
mad export /tmp/chinook.mad --cached --format csv --out /tmp/chinook.csv
```

`refresh`は接続し、クエリを実行して世代を公開します。`--json`は試行と利用可能な結果の両方を報告します。`result`は接続せずに公開済みキャッシュを読み、`--summary`はメタデータと列だけを返します。`export --cached`は再度更新するのではなく、公開済み結果をレンダリングします。

更新は行キャッシュの隣にレシート`generation.json`を書きます。世代トークンは不透明です。結果から1つを読み、その正確な公開を要求します：

```sh
mad result /tmp/chinook.mad --json --limit 1
# copy the "generation" member, then:
mad result /tmp/chinook.mad --generation "$GENERATION" --limit 5
mad export /tmp/chinook.mad --generation "$GENERATION" --format csv --out /tmp/pinned.csv
```

`--cached`と`--generation`は相互排他です。`--max-age-seconds`は制限より古い公開を拒否します。比較にはレシートの公開時刻だけを使い、行を取得した時刻は使いません：

```sh
mad result /tmp/chinook.mad --max-age-seconds 3600 --summary
```

失敗した更新は前の世代を変更せずに残します。非ルートノードの行もレシートを通じて読まれます。そのためノード結果には、このビルドが実行した更新が必要です。`mad write`はドキュメントを編集せずにコピーします：

```sh
mad write /tmp/chinook.mad --out /tmp/chinook-copy.mad --reproducible
```

`--reproducible`はアーカイブの時刻、所有権、メンバー順を固定するため、同じドキュメントがすべてのプラットフォームで同じバイトを書き出します。

---

## 5. サービスマップを使った認証情報

バインディングファイルは非秘密のエンドポイントフィールドだけを保持します。これを作業ディレクトリに`sources.json`として保存してください。デモのバインディングファイルではありません：

```json
{"billing":{"driver":"mysql","host":"billing.example.com","port":3306,"database":"billing"},
 "ledger":{"driver":"postgres","host":"ledger.example.com","port":5432,"database":"ledger"}}
```

デモプログラムの`Invoice`と`Payment`テーブルは、バインド先のソースに存在している必要があります。そうでない場合は独自のMADQLプログラムとテーブル名を使用してください。サービスマップはヘッドレスのファイルベース認証情報ストアです。バインディングファイル内のソース用に、無効化されたテンプレートを生成します：

```sh
mad credentials template --bindings sources.json --out credentials.json
mad credentials list --bindings sources.json --credential-map credentials.json \
    --credential-dir /run/secrets
```

テンプレートはパスワードを持つソースごとに1つのプロファイルと1つのバインディングを名指し、秘密を含みません。運用者がプロファイルを有効化し、各プロファイルの秘密エンベロープを、その`secretRef`が示すファイル名で認証情報ディレクトリに用意します。プロバイダは読み取り専用です。ディレクトリとすべてのファイル（シンボリックリンクなし、通常ファイル、最大64 KiB、プライベートなパーミッション、実効ユーザーが所有者）を検証し、それ以外のものを決して走査しません。

`credentials check`は接続せずにすべての必須バインディングを事前チェックします。エンベロープが用意されるまで失敗します。実行は同じマップとディレクトリを供給します：

```sh
mad credentials check --bindings sources.json --credential-map credentials.json \
    --credential-dir /run/secrets
mad run balance.madql --bindings sources.json --credential-map credentials.json \
    --credential-dir /run/secrets
```

systemdホストでは、`--credential-dir`が省略された場合に`CREDENTIALS_DIRECTORY`がディレクトリを供給します。macOSとWindowsではネイティブユーザーストアも利用できます。`--store user`はKeychainまたはCredential Managerを選択し、`mad credentials add ... --prompt`（macOS）がプロファイルとバインディングを作成します。

1回使用の認証情報では、パスワードは標準入力で到着し、エンドポイントはそのSHA-256ダイジェストで固定されます。ダイジェストは`sources show`で読みます：

```sh
mad sources show billing --bindings sources.json --json
printf '%s' "$PASSWORD" | mad run balance.madql --bindings sources.json \
    --user report_reader --password-stdin --expect-endpoint "$ENDPOINT_SHA256"
```

パスワードは決してargvで受け付けられません。`--credentials USER:PASS`はレガシーディスパッチャーとともに削除されました。1回使用入力、サービスマップ、またはネイティブストアを使用してください。Linuxは`libsecret-1`付きでビルドした場合、セッションSecret Serviceを使用します。それなしのビルドは`libsecret_absent`を報告し、バスのないセッションは`no_session_bus`を報告します。サービスマップと1回使用入力はデスクトップセッションなしでも動作します。

---

## 6. スクリプトに入れる

CIジョブやcronエントリも同じコマンドを使います。このスクリプトはデモを更新し、ファイルが存在しない場合にのみCSVを書き、JSONエンベロープから行数を読みます：

```sh
#!/bin/sh
set -eu
cd "$(dirname "$0")"
mad run balance.madql --bindings sources.json --format csv \
    --out reviewed.csv --no-clobber
rows=$(mad run balance.madql --json | \
    python3 -c 'import json,sys; print(json.load(sys.stdin)["rowCount"])')
printf 'balance: %s rows\n' "$rows"
```

`balance.madql`の隣に`report.sh`として保存し、実行可能にして、1回実行します。2回目の実行はレビュー済みCSVを上書きする代わりに`--no-clobber`で失敗します。これはチェック済み成果物に対する意図された動作です。

---

## 7. 次にどこへ

- [CLIガイド](../developers/cli.html)は完全な表面です：ディスカバリ、JSONエンベロープと終了コード、行とターミナル、認証情報、世代、制限。
- [MADQL仕様](../developers/madql-spec.html)は文法と、ローカルの比較および集計の意味論を示します。
- [CLIインターフェースドラフト](../developers/cli-spec.html)は、延期されたステージ3の表面——ジョブ、シェル、MCP——の前方契約です。

現在の`master`ブランチはステージ1、ステージ2、およびステージ3Cオーサリング——`madql save`、`emit`、`apply`（現代のリビジョン5 MADQLドキュメント永続化とレガシー`MADQL 1;`境界）、`check --for-save`、`layout`、`sources`移行、`labels`、`compose`、`diff`——を実装していますが、タグ付きリリースにはまだ含まれていません。最新の安定リリースv0.8.0はこれらのステージより前です。ジョブ、対話型シェル、MCPはステージ3のままです。スタンドアロンのMADQLコマンドと、現代のリビジョン5 MADQLドキュメントに対する`mad refresh`/`mad export`は、`--param NAME=JSON`と`--params FILE`で型付き実行時パラメータを受け付けます。値は接続前に検証され、ドキュメント、キャッシュ、ログに決して保存されませんが、レガシー`MADQL 1;`編集コマンドは引き続きそれらを拒否します。管理対象のネットワークソースは既定で`verify-full`を使用し、すべての更新とエクスポートが同じ管理対象ポリシーを使用します。未保存または一時的に上書きされた作業の更新はセッションプレビューです。ドキュメントを保存せず、公開済み結果も置き換えません。
