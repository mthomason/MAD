---
layout: default
title: "`mad`コマンドラインツール"
description: "UIなしでデータベースにクエリし、`.mad`レポートを検査、更新、エクスポートします。"
lang: ja-JP
---

# `mad` -- MAD Designerコマンドラインインターフェース

このページでは、現在の`master`ブランチ上のステージ2およびステージ3Cの`mad`コマンドラインツールについて説明します（タグ付きリリースにはまだ含まれていません。最新リリースのv0.8.0はこれより前です）：エンジンの組み込み面であり、アプリなしでデータベースにクエリし、`.mad`ドキュメントを作成・編集し、レポートを試す最速の方法です。ステージ3Cはストアリビジョン5での現代MADQLドキュメント永続化、コンテナ機能`madql-definition`、ドキュメントの`refresh`/`export`向け型付きパラメータ、厳密な生成レシートのパラメータIDを追加します。レガシー`MADQL 1;`編集境界は残ります。コンテナとストアに初めて触れる場合は、先にフォーマット仕様をお読みください。

同じ`CLI/Source`ツリーが、ネイティブmacOSバイナリ（`./Mac/build.sh --cli`）、Linuxランタイムイメージ、Windowsの`mad.exe`をビルドします。データパス——ドキュメントを開き、クエリを実行し、キャッシュを埋め、レポートをレンダリングする——はほぼ完全にUIKitから自由であり、それがCLIを移植可能にしています。バイナリは`MAD Designer.app/Contents/MacOS/mad`にもバンドルされています。

---

**Stage 3Dの追加。** 複合クエリ（`UNION`、`UNION ALL`、`INTERSECT`、`EXCEPT`）、スカラー関数、`CAST`、`%`を使用するドキュメントは言語バージョン2を書き込み、`madql-extended`（`mad capabilities`に列挙）を宣言します。基本プログラムは`madql-definition`と言語バージョン1のままです。`mad credentials template DOC`はドキュメント更新が使う同じソース識別子（保存されたMADQLソースシンボルを含む）を導出し、`credentials add`と同様に明示的な`--transport`、`--server-name`、`--trust`、`--ca`オプションを受け付けます。`mad refresh`での呼び出しごとのトランスポートまたはエンドポイント上書きはセッション限定であり、世代を出版しません。

## 1. スコープ

**`master`上のステージ2およびステージ3C。** レジストリに裏打ちされたコマンド表面を持つ単一のバイナリ`mad`：

- ディスカバリと自動化：`help`、`version`、`capabilities`、`contract`、`completion`、`doctor`、`formats list|show`、`locales list`；
- スタンドアロンMADQL：`run`（`madql run`）、`check`（`madql check`）、`plan`（`madql plan`）、`sources list|show|test|schema`、およびオフラインの`demo`；型付きパラメータを備えた現代の候補2文法；
- 既存のレポート：`inspect`、`schema`、`describe`、`query`、`validate`、`refresh`、`result`、`export`、`write`；リビジョン5のMADQLドキュメントは保存された定義を通じて実行され、`describe`/`query`でドライバ`madql`を報告します；
- オーサリング：`create`、`madql save|emit|apply`（現代のリビジョン5永続化とレガシー`MADQL 1;`）、`layout emit|init|check|apply|verify|preview|kinds`、`labels extract|check`、`sources capture|compare|check|apply`、`diff`、`compose init|check|build`；
- 認証情報：`credentials status|add|list|check|remove|link|uses|rotate|enable|disable|delete|template`。

現代の候補2プログラムは、コンテナ機能`madql-definition`（および`query-composition`）、正規化された定義テーブル、検証済みの正規テキスト/ダイジェスト、安定したクエリ/フィールドブリッジIDを持つリビジョン5ドキュメントとして保存されます。`madql emit`は再生成された正規テキストを出力します。`madql apply`は互換性のある編集に対してレイアウトとフィールドIDを保持する新しいリビジョン5ドキュメントを書き出し、構造、ソースバインディング、またはレイアウトを孤立させる変更を書き出し前に拒否します。レガシー`MADQL 1;`プログラムは引き続き狭い既存ドキュメント編集プロファイルを使用します。

コマンドは1つのレジストリ（`MADCLICommandRegistry`）のエントリであり、`help`、`capabilities`、`contract`、`completion`はそこから生成されます。レジストリにないコマンドは実行できません。

**意図的に延期。** ジョブと配信（`job check|run|status|retry`）、対話型`shell`、および`mcp`はステージ3に属します。それらは実装されておらず、`capabilities`や`contract`で広告もされません。

**レジストリにも含まれます。** `mad serve`は改行区切りJSONプロトコルを維持します。これはWindowsシェルが使う機械契約です（§3.9参照）。通常のレジストリコマンド（エフェクト`session`）であるため、`help`、`capabilities`、`contract`、`completion`に含まれます。`contract serve`の成功スキーマは、プロトコルが標準出力を所有するため、コマンドエンベロープではなくプロトコル記述子（`x-envelope: false`）であり、`serve --json`はリクエストが読み取られる前の使用法エラーです。

---

## 2. なぜ最初にCLIか

| | CLI | Macアプリ |
|---|---|---|
| UIツールキットが必要 | いいえ | AppKit（書き換え）またはCatalyst（却下） |
| フレームワークのポータビリティが必要 | **はい** | はい |
| 行キャッシュのポータビリティが必要 | **はい** | はい |
| `.mad`の定義が必要 | **はい** | はい |
| 求めていたものを提供する | はい | はい |
| フォーマットが変わったら捨てる作業 | なし | UI |

Macアプリケーションが存在するために必要なものすべて——ポータブルなフレームワーク、定義されたファイルフォーマット、複数プラットフォーム向けにビルドされたライブラリ——を、CLIは先に必要とします。UIポートを先に行うのは、同じ問題を発見するための高価な方法です。Macアプリケーションは別の決定として後で行われ、その時点でフレームワークはすでにポータブルです。

---

## 3. コマンド表面

```
mad <command> [subcommand] [options] [operands]
```

コマンドは`MADCLICommandRegistry`に登録された最長のパスです。オプションは`--name value`と`--name=value`を受け付け、オペランドの前後どちらでも置けます。`--`はオプション解析を終了します。反復されたスカラーオプションは使用法エラーで、未知のオプションも使用法エラーです。`-o`と`-f`は`--out`と`--format`の代わりに受け付けられます。`mad <command> --help`はそのコマンドのヘルプを書いて終了0で終わります。

グローバルオプション：

| オプション | 意味 |
|---|---|
| `--json` | ちょうど1つのJSONオブジェクトと1つのLFをstdoutに書く。 |
| `--quiet` | 情報メッセージをstderrに出さない。エラーは依然として表示。 |
| `--verbose` | stderrに詳細を追加する。 |
| `--non-interactive` | プロンプトと対話入力を、何らかのI/Oの前に拒否する。 |
| `--locale TAG` | 人間の言語を選択する：en、zh-Hans、ja、pt-BR、de、es。 |
| `--color MODE` | `auto`、`always`、`never`。`NO_COLOR`が尊重される。 |
| `--no-color` | `--color never`と同じ。 |
| `--help` | このコマンドのヘルプを出力して終了0。 |

機械向けテキストは不変です：コマンド名、フラグ、MADQLキーワード、JSONキー、エラーコード、型タグ、終了コード、CSVキーは`--locale`で変わりません。人間向けのヘルプ、カタログのメッセージIDを持つ診断、プロンプト、テーブル見出しは変わります。

### 3.1 ディスカバリと自動化

```
$ mad help run
$ mad version --json
$ mad capabilities --json
$ mad contract run --json
$ mad completion zsh
$ mad doctor
$ mad formats list
$ mad formats show csv
$ mad locales list
$ mad demo --out trial
```

- `help [TOPIC...]`は一般ヘルプ、または1つのコマンドの使用法、オプション、例を出力します。
- `version`はアプリケーション識別情報、エンジンバージョンとリビジョン、コミット、コマンド契約行を出力します。`--json`は`protocolVersion`、`engineVersion`、`engineRevision`、`sourceCommit`、`sourceCommitShort`、`sourceDirty`、`appVersion`、`commandContractVersion`、`madqlVersions`、`capabilities`（コンテナ機能`query-composition`と`madql-definition`、および`madql-standalone-1`、`madql-core-1`、`inspect-json`、`result`、`generation-pin`などの機能トークンを含む）を出力します。
- `capabilities`はコマンド、ドライバトークン（およびその保存された識別子）、ドキュメントエクスポーター、行フォーマット、制限、MADQLバージョン、文法プロファイル、ロケール、エイリアスを一覧します。`--json`は機械向けの形式です。
- `contract [COMMAND...]`は各コマンドの入力、成功エンベロープ、失敗エンベロープのJSONスキーマを出力します。
- `completion bash|zsh|fish|powershell`はレジストリから生成された補完スクリプトを出力します。
- `doctor [DOC]`はビルド識別情報、キャッシュディレクトリ、リンクされたドライバ、エクスポーター、メッセージカタログをチェックします。ドキュメントを指定すると、そのドキュメントの準備状態もチェックします。
- `formats list|show`はドキュメントエクスポーターと行フォーマットを区別します。
- `locales list`は選択されたカタログとインストール済みのすべての言語を報告します。
- `demo [--out DIR]`は2つのSQLiteデータベース、バインディングファイル、実行可能なMADQLプログラムを書き出します。`--out`なしでは一時ディレクトリでプログラムを実行してそれを削除します。`--out`ありではディレクトリが存在してはなりません。

### 3.2 MADQLプログラムを実行する

`run PROGRAM`はプログラム全体を解析してチェックし、各クエリが読むソースへ接続し、ルートの行を返します。`PROGRAM`はパス、または標準入力の`-`です。ソース名は`--bindings FILE`でバインドされます。`--against DOC`は代わりにドキュメントのリーフクエリからそれらを解決し、2つのオプションは相互排他です。どちらも指定されない場合、`mad run`はプログラムの隣で`sources.json`を探します。

認証情報はバインディングとは別です。バインディングファイルはドライバとエンドポイントのフィールドだけを保持します。1つの認証情報モード（§3.4）を選択します：`--store user`、`--credential-map`と`--credential-dir`、`--prompt`、`--credentials-stdin`、または`--user`と`--password-stdin`。リダイレクトされた1回使用入力には`--expect-endpoint`も必要です。CLIは最初の接続を開く前に、パスワードを持つすべてのソースを解決します。

```
$ mad demo --out trial
Created /path/to/trial
  billing.sqlite3  ledger.sqlite3  sources.json  balance.madql
Next: cd /path/to/trial && mad run balance.madql
$ cd trial
$ mad run balance.madql
invoice_id  total  amount
----------  -----  ------
         1  40.00  10.00
         1  40.00  15.00
         2  60.00  NULL
3 rows
$ mad run balance.madql --json
{"ok":true,"command":"run","commandContractVersion":2,"columns":[{"key":"invoice_id","name":"invoice_id","type":"Integer","encoding":"number"},{"key":"total","name":"total","type":"String","encoding":"string"},{"key":"amount","name":"amount","type":"String","encoding":"string"}],"rows":[[1,"40.00","10.00"],[1,"40.00","15.00"],[2,"60.00",null]],"rowCount":3,"returned":3,"truncated":false}
$ mad run balance.madql --format csv --out balance.csv
```

`check PROGRAM`は文法、シンボル、参照、出力のチェックを実行し、バインディングまたは`--against`が供給された場合はバインディングチェックも行います。`plan PROGRAM`は実行ステージと生成されたソースSQLを、行を読まずに出力します。どちらも`--live`を受け付け、これは認可されたカタログメタデータを読んで物理フィールドと型をチェックします。`--live`が指定されない限り、どちらも接続しません。

`check`は`--for-save`と繰り返し指定可能な`--snapshot FILE`（オフラインチェック用のキャプチャ済みカタログスナップショット）も受け付けます。保存チェックまたはスナップショットチェックには明示的な`--bindings FILE`が必要で、`--snapshot`は`--live`と相互に排他的です。現代の候補2プログラムは共有パーサー、バインダー、実行器を使用します。`check --for-save`は提供されたスナップショット（オフラインモードはAUTH、`--live`、TLSオプションを拒否します）またはライブカタログに対して検証し、`checksPerformed`に`save-profile`を追加し、`saveable`と`saveDiagnostics`を報告します。バウンドされた物理ソーステーブルを持たないプログラムは`E_UNREPRESENTABLE`（`missing_source`）で拒否され、save-profileチェックの失敗は終了6で終わります。レガシー`MADQL 1;`プログラムは既存ドキュメント編集プロファイルの動作を保ち、`--param`と`--params`を`E_UNSUPPORTED`で拒否します。スタンドアロンのMADQLコマンドは、繰り返し指定可能な`--param NAME=JSON`と`--params FILE`で型付き実行時パラメータを受け付け、任意のソース接続前に検証されます。`mad refresh`と`mad export`も現代のMADQLドキュメントに対して同じオプションを受け付けます。

リソース制限は`--timeout-ms`、`--max-rows`、`--max-bytes`、`--max-temp-bytes`です。1つを超えると読み取りをキャンセルし、成功レコードを返さずに失敗します。`capabilities`はビルドのデフォルトを報告します。`--limit`と`--offset`は返される行をページングし、`--columns`は出力キーを選択して順序付けます。CSV、JSON、NDJSONデータフォーマットでは、オフセットにはルートクエリの明示的な`ORDER BY`が必要です。すべてのフォーマットで安定したページにするために、1つを使ってください。

実行器は各リーフクエリを1回読みます。プレーンなリーフの射影、結合、述語、順序付けはそのソースにプッシュされ、集計リーフは参照されたフィールドを読んでローカルで集計します。コンポジションクエリ、グループ化、集計は隔離された一時SQLiteデータベース（ディレクトリモード0700、データベースモード0600）上で実行され、すべての終了経路で削除されます。SQLiteの数値クエリは、宣言スケールとレガシーNumber比較がローカルセマンティクスと一致するようローカルパスへ下げられます。レポートキャッシュには何も書き込まれず、ソースは1つのトランザクションではなく独立した読み取りです。結果はソース間で一貫したスナップショットではありません。リビジョン5のMADQLドキュメントの更新は、保存された定義を同じ実行器で実行し、宣言されたパラメータを認証情報や接続の前に検証し、ドキュメントのステージング済み結果契約を通じて公開します。

### 3.3 レポートを扱う

```
$ mad inspect report.mad
$ mad inspect report.mad --json
$ mad describe report.mad --query 2 --json
$ mad query report.mad --query 2
$ mad validate report.mad
$ mad refresh report.mad --json
$ mad refresh report.mad --source 2 --host replica.example.com --json
$ mad result report.mad --limit 20
$ mad result report.mad --summary --json
$ mad export report.mad --format csv --cached --out rows.csv
$ mad write report.mad --out copy.mad --reproducible
```

- `inspect --json`はコンテナを読み、コンポジショングラフ、ソース、キャッシュ状態を報告します。リビジョン5のMADQLドキュメントは保存されたクエリブリッジ行を一覧します。決して接続せず、アーカイブも書き換えません。`mad inspect DOC`は同じレポートをテキストとして書き出します。
- `schema`はドキュメント内のすべてのソースの取り込み済みスキーマを、オフラインで出力します。
- `describe`は取り込み済みのテーブル、フィールド、およびクエリの出力キーを一覧します。リビジョン5のMADQLドキュメントでは、`driver: "madql"`とノードの順序付けられた公開出力を報告し、合成出力テーブルを省略します。`--query ID`または`--root`付きの`query`は、ノードが生成するSQL、コンポジションノードの上流グラフ、またはリビジョン5ドキュメントでは`driver: "madql"`付きの正規MADQLテキストを出力します。選択がない場合はメイン/ルートクエリを出力します。
- `validate`はドキュメントの整合性をチェックします。リビジョン5のMADQLドキュメントでは、マーカー、バージョン、ダイジェスト、構造、ブリッジID、正規テキストを検証し、`--live`では保存された定義をライブカタログに対してバインドします。
- ノードは第2の`NODE`オペランド、`--query ID`（10進のクエリ識別子）、または`--root`で選択します。これらの形式は相互排他です。選択がない場合、ドキュメントのメインまたはデフォルトクエリが使われます。

`refresh`はソースに接続し、更新を実行して新しい結果を公開します。現代のMADQLドキュメントでは、`--param NAME=JSON`（繰り返し指定可能）と`--params FILE`が宣言された型付きパラメータを供給します。値は認証情報や接続の前に、宣言の名前/型/精度/スケール/null許容/順序に対して検証され、欠落、未知、重複、不一致、範囲外の値は対処可能に失敗します。パラメータ値はドキュメント、キャッシュ、レシート、テレメトリ、ログに決して書き込まれません。`--json`は試行と現在利用可能な結果の両方を報告します：

```
{"ok":true,"command":"refresh","commandContractVersion":2,"attempt":{"status":"ok","rowCount":275,"elapsed":0.06},"available":{"generation":"G2","rowCount":275,"publishedAt":"2026-12-12T21:53:28Z"},"published":true}
```

**エンドポイントの上書き。** `mad refresh`はさらに`--source ID`、`--host H`、`--port N`（1〜65535）、`--database D`を1回限りの接続として受け付けます。`--source`はクエリ識別子またはリーフソース名で、エンドポイントフラグまたはトランスポートフラグと組み合わせる必要があります。リーフソースが1つのドキュメントでは省略でき、複数のリーフソースを持つドキュメントでは名前を指定する必要があります。上書きはセッション限りです。ドキュメントも資格情報のバインディングも編集せず、保存済みプロファイルまたはサービスマップのバインディングは保存されたエンドポイントに固定されたままなので、`endpoint_mismatch`でフェイルクローズします。上書きを使う更新は公開ではなくプレビューです。行を専用のセッションキャッシュにステージングし、保存済みドキュメントの世代を置き換えずに終了します（`"published": false`）。上書きは`--prompt`、`--credentials-stdin`/`--password-stdin`と`--expect-endpoint`、または新しいエンドポイント用に再プロビジョニングしたサービスマップと組み合わせてください。SQLiteソースは`--host`、`--port`、`--database`およびトランスポートフラグを`E_USAGE`で拒否します。`mad export`はライブ更新のために同じフラグを受け付け、公開せずにプレビューをレンダリングします。`--cached`と`--generation`はそれらを拒否します。

**トランスポート。** ネットワークソースは既定で`verify-full`になり、暗黙のダウングレードはありません。`--transport`は`verify-full`、`verify-ca`、`require`、`prefer`、`allow`、`disable`を受け付けます。`--server-name`は証明書の識別情報を名指し、`--trust system`が唯一受け付けられる信頼ポリシーで、`--ca PATH`はCAバンドルを供給します。MySQLとPostgreSQLは、`verify-full`にはチェーンとサーバー名の検証を、`verify-ca`にはチェーン検証を、`require`には暗号化を強制します。MySQLは認証前に必要な暗号化を確立します。TLSのないサーバーはパスワードが送られる前に拒否され、接続後の暗号チェックは検証として残ります。同梱のMariaDBクライアントはループバックホスト名を検証できないため、`localhost`、`127.0.0.1`、`::1`でのMySQLの`verify-full`は`E_UNSUPPORTED`を返します。`prefer`はTLSを要求し、提供できないサーバーを受け入れますが、`allow`と`disable`は平文のままです。FreeTDS db-libは暗号化を要求できず、チェーンや名前も検証できないため、SQL Serverの`require`、`verify-full`、`verify-ca`はパスワードが送られる前に`E_UNSUPPORTED`を返します。接続するのは明示的な非管理モード`prefer`、`allow`、`disable`だけです。非管理テストコンテナ用に選んだ`--transport`の値は、管理対象バインディングを作成するときにも使わなければなりません。それはエンドポイントダイジェストの一部であり、後で異なる値で更新すると、保存済みプロファイルを弱めるのではなく`endpoint_mismatch`で失敗します。

`--ca`で供給されたCA（またはバインディングファイルの`ca`）は、パスではなく内容によってエンドポイント同一性の一部です。`sources show`、バインディング、秘密エンベロープはすべて、CAバンドルのSHA-256を含む`MAD-ENDPOINT-V2`ダイジェストを比較します。別のパスにある同じバンドルは同じエンドポイントであり、異なるバンドルは異なるエンドポイントです。既存のシステム信頼フィンガープリントは正確な`MAD-ENDPOINT-V1`値を保つため、この変更より前に書かれたレコードは有効なままです。`--expect-endpoint`はCAも固定するため、`--ca`と組み合わせることができます。接続時に、MySQLとPostgreSQLのドライバーはバンドルを再度読み、その内容がそれを認可した同一性と一致しなくなった場合は拒否し、検証済みバイトの、所有者のみがアクセスできるプライベートなコピーをTLSレイヤーに渡します。そのため、置き換えられたファイルが別の信頼アンカーを代用することはできません。

更新は作業定義を決して保存しません。未保存の編集があるセッション、またはセッション限りのエンドポイントを使う更新は、行を専用のキャッシュにステージングし、保存済みドキュメントの公開を変更しないままにします。結果の`published`メンバーがどちらが起きたかを示します。上書きのないクリーンなドキュメントは通常どおり公開します。ネイティブの`serve`セッションも同じ規則に従います。ダーティな作業定義の更新はプレビューであり、明示的な`write`だけが保存です。

**プレビュー制限。** `--rows N`（N > 0）は更新をN行に制限します。エンドポイントの上書きと同様に、制限付きの更新はセッションプレビューです。制限された行数を`"published": false`とともに報告し、保存済みドキュメントの世代を変更しません。後続の`result`は最後の完全な公開を引き続き読み取ります。

行が0件の成功は、0行の新しい世代を公開し、終了0で終わります。失敗した更新は前の世代を変更せずに残し、それを`available`の下で報告します。

`result`は接続せずに公開済みキャッシュを読みます。`--summary`はメタデータと列を返しますが行は返しません。`--limit`、`--offset`、`--columns`、`--format`、`--out`、`--vertical`はrunと同様に動作します。更新されていないドキュメントは`E_NO_RESULT`で終了4です。パラメータ化されたMADQLドキュメントでは、`result`（および`export --cached`/`--generation`）は`--param NAME=JSON`と`--params FILE`を受け付け、宣言されたパラメータを検証し、行を返す前にレシートバージョン2のパラメータIDを検証します。省略、無効、不一致の値は、別のパラメータセット用に公開された結果を再利用せずに失敗します。

`inspect --json`、`result --summary --json`、および `serve` の `node-result`（完全な読み取りを含む）は `verification` オブジェクトを追加します。`structure` は `verified`、`legacy`、`session`、`invalid`、`unavailable`、`none` のいずれか、`rows` は `read` または `not-read`、`content` は常に `not-checked` です。スキーマまたは構造の失敗は `available: true` や使用可能な `rowCount` を報告せず、行変換の失敗は `E_OUTPUT` で拒否されます。既存の出力フィールドとコマンド契約バージョンは変更されず、コンテンツの整合性は保証されません。

**世代。** 更新は公開トランザクションです。ドキュメントごとのロックを保持し、前の安定マップとレシートをスナップショットし、ステージングされたファイルに更新し、保持された各マップをコピーし、`generation.json`を書き込んで検証し、フラッシュしてから、初めて成功を報告します。レシートはルートと各非ルートノードの世代、その公開時刻、ドキュメント定義のフィンガープリント、保持された列マップと行ファイル、列とソースのテーブルを名指します。パラメータを持たないドキュメントはレシート**バージョン1**を発行・読み取りします。パラメータを宣言するドキュメントはレシート**バージョン2**を使用し、`parameterDeclarationDigest`と`parameterValueFingerprint`をスキーム`MAD-PARAM-VALUES-V1`（正規の型付き値と宣言に対するHMAC-SHA256で、公開キャッシュごとの秘密でキー付けされ、そのSHA-256 `keyId`が記録されます。平文の実行時値はどこにも書き込まれません）の下で追加します。パラメータ値を変更するとフィンガープリントが変わり、以前の世代を再利用したり公開したりできません。キャッシュされた読み取りとエクスポートは、呼び出し元の有効な値に対して宣言ダイジェストとキー付きフィンガープリントを検証し、不一致でフェイルクローズします。パラメータ化されたセッションプレビューは、定義ダイジェスト、宣言ダイジェスト、値フィンガープリント、ソースIDがすべて意図した保存済み定義とパラメータに一致するまで、保存済みドキュメントの検証済み公開ではありません。存在するが不正、サポートされない、不完全、または不整合なレシートは`E_GENERATION`で失敗します。レシートがまったくないキャッシュは、本物のリリース時代のキャッシュである場合にのみ読めます。`publication-format.json`マーカーがなく、保持された世代マップもない場合です。現行形式の公開はコミットポイントに永続的な形式マーカーを書きます。必須レシートがない現行形式のキャッシュ、中断された最初の公開、コミットされたレシートなしに安定マップが変わったキャッシュは、すべて`E_GENERATION`でフェイルクローズします。変更されていないレガシー安定マップを名指す保留中のマーカーだけが、レガシーの最新のみ形式にフォールバックできる唯一の遷移です。 コミットされた公開の後、現在のレシートまたは直前のレシートから参照されない世代の行・マップ・テレメトリファイルは削除され、キャッシュは最大2回の公開分を保持します。削除された世代の固定読み取りは`E_GENERATION`でフェイルクローズします。

`--generation TOKEN`はその正確な公開を読み、より新しいものに置き換えるのではなく`E_GENERATION`で失敗します。トークンは選択されたノードに属していなければならず、公開後に定義が変わったドキュメントは`E_STALE`です。`--cached`は最新の互換世代を読み、何にも接続しません。`--cached`と`--generation`は相互排他です。

`--max-age-seconds N`は現在時刻をレシートの公開時刻とのみ比較し、行の取得時刻やファイルの変更時刻とは比較しません。公開がN秒より古い場合は`E_STALE`で失敗します。レシートがない場合、または公開時刻が5分以上未来の場合も失敗します。レシートが存在する前に書かれたキャッシュは最新世代として読めますが、その上での固定読み取りは失敗し、このビルドでの更新を求めます。

非ルートノードの行はプロセスの再起動を生き残りません。`result --query N`（および`export --query N --cached`）はレシートが名指すノード世代をインストールします。そのためノード結果には、このビルド（レガシーまたはステージ1）が実行した更新が必要です。レシートなしではルートの最新キャッシュだけが読めます。

### 3.4 認証情報

```
$ mad credentials status
$ mad credentials list --bindings sources.json
$ mad credentials check --bindings sources.json
$ mad credentials template --bindings sources.json --out credentials.json
$ mad run balance.madql --bindings sources.json \
    --credential-map credentials.json --credential-dir /run/secrets
$ printf '%s' "$PASSWORD" | mad run balance.madql --bindings sources.json \
    --user report_reader --password-stdin --expect-endpoint "$ENDPOINT_SHA256"
```

- `status`はストアのパス、リビジョン、プロバイダを、ロックを解除せずに報告します。
- `add`は1つのネイティブプロファイルを作成し、それをソースにバインドします。runと同じ1回使用入力モードを受け付けます。
- `list`と`check`は秘匿化されたバインディング状態を示し、接続せずにすべての必須バインディングを事前チェックします。どちらもネイティブストアまたはサービスマップを読みます。
- `remove`、`link`、`uses`、`rotate`、`enable`、`disable`、`delete`は1つの正確なプロファイルまたはバインディングを管理します。
- `rotate`はプロファイルのエンドポイント同一性を保ちます。CAバンドルにバインドされたプロファイルは、同じバンドルを`--ca PATH`で再度提示する必要があります。別のバンドルは`endpoint_mismatch`であり、新しいパスワードは保存されません。
- `template`はドキュメントまたはバインディングファイル内のソース用に、無効化されたサービスマップを書き出します。秘密は決して含まれません。

コマンドごとに1つの認証情報モードが選択され、1つだけです。`--store user`はOSのユーザーストアを選択します。`--credential-map FILE`はサービスマップを選択し、`--credential-dir DIR`またはsystemdの`CREDENTIALS_DIRECTORY`を必要とします。`--prompt`は制御端末からユーザー名と非表示のパスワードを読み、`--credentials-stdin`は1つのJSON `{user,password}`を読み、`--password-stdin`は`--user`が名前を供給する場合にパスワードだけを読みます。`--non-interactive`は何らかのI/Oの前に`--prompt`を拒否します。パスワードは決してargvで受け付けられません。

| プロバイダ | 選択方法 | ストレージ |
|---|---|---|
| Apple Keychain | macOSでの`--store user` | generic-password項目、デバイス専用、同期されない |
| Windows Credential Manager | Windowsでの`--store user` | `MAD/v2/<profile>/<version>`の下の`CRED_TYPE_GENERIC` |
| サービスマップ | `--credential-map` | 認証情報ディレクトリ内の読み取り専用の秘密エンベロープファイル |
| Secret Service (Linux) | libsecret-1付きでビルドしたLinuxでの`--store user` | ランダムなプロファイル／バージョンIDでキー付けされた`com.everydayapps.mad.credential`項目、汎用ラベル`MAD credential` |
| ネイティブストアなし | libsecret-1なしでビルドした場合の`--store user` | 利用不可。安定した理由`libsecret_absent`で報告 |

Linuxでは`libsecret-1`が利用可能なときにSecret Serviceプロバイダーがビルドされます。`-DMAD_WITH_LIBSECRET=OFF`で省略します。可用性とすべての操作はプロバイダーを自動起動せずに`org.freedesktop.secrets`をプローブし、期限を持ちます。非対話の読み取りはコレクションのロックを解除しません。`status`、`doctor`、`capabilities`はプロバイダーの可用性理由（`no_session_bus`、`provider_absent`、`timeout`、`access_denied`、`cancelled`、またはプロバイダーなしのビルドでは`libsecret_absent`）を報告します。`credentials list`／`check`と保護された操作は`store_locked`、`ambiguous_item`、`invalid_envelope`、`secret_too_large`および同じ可用性理由を報告します。一致する項目が複数ある場合は`ambiguous_item`であり、テスト、チェック、ルックアップは1つを選ばずフェイルクローズします。

ネイティブプロファイルは正規化されたエンドポイント、そのトランスポートモード、サーバー名、信頼されたCAのダイジェスト、および秘密バージョンを記録し、バインディングはストアスコープ、種別、正規パス、ソースキー、期待されるエンドポイントを記録します。認証情報は、有効なエンドポイントが依然としてバインディングとプロファイルに一致する場合にのみ解放されます。`sources show`はエンドポイントのフィンガープリントを出力し、リダイレクトされた1回使用入力での`--expect-endpoint`はそのSHA-256ダイジェストを要求します。ダイジェストは比較の補助であり、保護されたバインディングが権威です。

管理されたネットワークアクセスにはチェーンとサーバー名の検証が必要です。プロファイルのトランスポートフィールドは信頼された設定から来ており、ポータブルソースはそれらを弱めることはできません。管理対象プロファイルはCAを名指すことができます。そのSHA-256はプロファイルのエンドポイント同一性の一部であるため、プロファイルが使われるときに同じCAを提示しなければならず、そうでなければエンドポイント比較はフェイルクローズします。バインディングが許可しなかったCAを名指すポータブルソースは、信頼の拡張ではなく`endpoint_mismatch`です。要求されたモードを強制できないドライバーは`E_UNSUPPORTED`を返します。より弱いポリシーへのフォールバックはありません。サービスマップの秘密ファイルは一度だけ開かれ、シンボリックリンクは追跡されず、開いているディスクリプタで通常ファイル種別、単一のハードリンク、所有者、非公開パーミッション、境界のあるサイズが検査されます。同じハンドルが読まれます。Windowsではディレクトリとファイルはリパースポイントを追跡せずに開かれ、そのDACLは現在のユーザー、SYSTEM、Administratorsのみに読み取りを許可しなければなりません。

パスワードは決してargvで受け付けられません。`--credentials USER:PASS`はレガシーディスパッチャーとともに削除されました。`--credentials-stdin`、`--password-stdin`、`--prompt`、`--store user`、または`--credential-map`を使用してください。Windowsビルドには対話型プロンプトがありません。サービスマップか1回使用入力を使ってください。Linuxは`libsecret-1`付きでビルドした場合、セッションSecret Serviceを使用します（それなしのビルドは`libsecret_absent`を、バスのないセッションは`no_session_bus`を報告します）。サービスマップと1回使用入力はデスクトップセッションなしで動作します。

安全と精度の保証：更新はロック、スナップショット、段階的公開、永続化された検証済みレシートからなるトランザクションです。コミット前の失敗は以前の公開を復元し、読み手がメタデータと他者の行を混在させることはありません。正確な小数は38桁の有効数字をサポートし、表現できない値は`E_UNREPRESENTABLE`で失敗します。`AVG`は小数点以下6桁を返します。PostgreSQLのタイムスタンプは小数秒とオフセットを保持します。

### 3.5 ターミナルでの行

```
$ mad result report.mad --format csv --out rows.csv
$ mad run balance.madql --format ndjson
$ mad run balance.madql --columns total,amount --limit 2
$ mad result report.mad --vertical --limit 1
```

| フォーマット | 書き出すもの | 行 |
|---|---|---|
| `table` | 整列されたターミナルテーブル。数値列は右揃え | デフォルトでは最初の25行 |
| `text` | ANSIカラーなしの同じレイアウト | デフォルトでは最初の25行 |
| `csv` | RFC 4180、出力キーからのヘッダー、NULLは空 | ページ内のすべての行 |
| `json` | 型付き結果オブジェクト：columns、rows、rowCount、returned、truncated | ページ内のすべての行 |
| `ndjson` | schema、row、endレコード | ページ内のすべての行 |

tableとtextフォーマットはターミナルにサイズを尋ねません。デフォルト幅は120セルで、`--width`が別の値を設定します。セルは表示セルで測定されるため、CJK、結合文字、絵文字は整列したままです。幅が広すぎるセルは書記素境界で省略記号付きに切り詰められます。NULLはマーカー`NULL`、空文字列は`""`、ゼロとfalseは`0`と`false`です。tableまたはtextのページは、`--limit`が別の値を言わない限り25行を表示します。明示的な`--limit 0`は列のみを表示します。末尾の行は合計と、行が表示されたか利用可能かを報告します。`--vertical`はレコードごとに1つの`key: value`ブロックを書きます。

CSV、JSON、NDJSONはデータフォーマットです。それらは結果ページのすべての行を運び、その値は不変です（正確な小数と安全でない整数は文字列、バイナリはbase64、インスタントはRFC 3339、NULLはnull）。Integer列は`encoding: "number"`を宣言しますが、正確なJSON整数範囲外の値は文字列として出力されます。`--format json`は裸の結果オブジェクトを書き、`--json`はコマンドエンベロープを書きます。`run`と`result`では、`--json`とJSON以外の`--format`の組み合わせは使用法エラーです。`export --json`は、成果物が独自の`--out`を持つ場合にのみエンベロープを書きます。出力はUTF-8で、`--color always`が指定されない限り色付けされず、パイプされても同一です。

### 3.6 JSONエンベロープと終了コード

`--json`では、コマンドは1つのオブジェクトと1つのLFをstdoutに書きます。診断はstderrに留まります。成功エンベロープはコマンドの本体をマージします：

```
{"ok":true,"command":"validate","commandContractVersion":2,"valid":true,"diagnostics":[],"warnings":[]}
```

失敗は同じエンベロープを保ち、型付きエラーを追加します：

```
{"ok":false,"command":"check","commandContractVersion":2,"error":{"code":"E_SOURCE","phase":"check","message":"The source 'billing' has no binding.","retryable":false,"span":{"startByte":9,"endByte":16}}}
```

`version --json`は、JSONが`ok`エンベロープではない唯一のコマンドです。出荷済みの識別情報オブジェクトを保ち、ステージ1のメンバーを追加的に得ます。エラーオブジェクトは、コマンドがそれらを知っている場合、`reason`、`phase`、`messageId`、`arguments`、`queryId`、`source`、`field`、およびゼロベースで終端排他のUTF-8 `span`を運ぶことがあります。コマンド名、コード、キー、終了ステータスは安定しています。人間向けメッセージは変わる可能性があります。

| 終了 | 意味 |
|---|---|
| 0 | 成功。行が0件の結果を含む |
| 1 | 使用法または呼び出しエラー |
| 2 | 読めないプログラム、バインディングファイル、またはドキュメント |
| 3 | `serve`のメソッド意味論用に予約。単発プロセスでは使われない |
| 4 | ソース、認証情報、クエリ、制限、タイムアウト、結果の欠落、古い世代、または世代固定の失敗 |
| 5 | 出力、エクスポート、または書き込みの失敗 |
| 6 | 検証、サポートされない意味論、またはバインディングの競合 |
| 7 | 競合。`--no-clobber`での既存の出力先を含む |
| 8 | 拒否 |
| 9 | 内部失敗 |
| 130 | キャンセル（SIGINTを含む） |

7つの出荷済みレポート動詞を含むすべての呼び出しが、これらの終了ステータスを報告します。第2の語彙はありません。

### 3.7 エクスポートフォーマットと`write`

`mad export`は、`--cached`または`--generation`が公開済み結果を選択しない限り、ドキュメントを更新します。現代のMADQLドキュメントでは、ライブ更新パスが`--param NAME=JSON`と`--params FILE`を受け付けます。`--cached`/`--generation`の読み取りはレシートのパラメータIDを検証し、別のパラメータセットを再利用せずに不一致を拒否します。その更新の前に、フォーマットを解決し、可用性と必須オプションを確認し、ドキュメント自体、ディレクトリ、またはドキュメントへのハードリンクである出力先を拒否し、親ディレクトリを作成してファイルを受け入れられることを検証します。そのため、出力先の失敗は以前の世代を変更しません。その後、エクスポーターレジストリ（§5.3）を通じて書き出します。各フォーマットは`MADReportExporterRegistry`に登録されたクラスであり、使用法のテキストはビルドが持つものを名指します。

**直接結果エクスポートの適格性。** `mad export --cached`/`--generation`、`mad result`、`serve export`は暗黙的に更新しません。一度も成功して実行されていないレポートにはエクスポート可能な結果がありません。これらの直接エクスポートは、ペイロードを生成したり出力先を置き換えたりする前に、`E_NO_RESULT`（`reason`は`not_refreshed`。`serve`は終了コード5、`reason: "not_refreshed"`、実行可能な更新ガイダンスを返します）で拒否します。成功した実行が0行を返す場合は有効な結果であり、投影された列、ヘッダー、空の表現、適用可能なレイアウトを保持して通常どおりエクスポートされます。保持された結果のない非ルートノードは`E_NO_RESULT`（`serve`の`reason`は`node_not_refreshed`）で拒否します。特定のノードをエクスポートできない形式（`json-report`）は、結果欠落のチェックより前にノード制限（`serve`の`reason`は`node_unsupported`）を保持します。これらの直接エクスポートはソースに接続せず、認証情報も要求しません。`--cached`/`--generation`を指定しない`mad export`は引き続き最初に更新し、ネイティブビューアーのエクスポートもアプリが明示的に更新する場所では同様です。

| フォーマット | 書き出すもの | 実行場所 |
|---|---|---|
| `pdf` | レンダリングされたレポート（ページ、描画済み） | Apple: Core Graphics；LinuxとWindows: CairoとFreeType；ライターがない場合はその理由を述べる |
| `html` | レンダリングされたレポートを1つのHTMLファイルとして。ページごとに1つのページボックス、ブラウザから印刷 | すべてのプラットフォーム |
| `html-flow` | レンダリングされたレポートをリフロー可能なHTMLとして。セクションごとに1つのテーブル | すべてのプラットフォーム |
| `text` | 行を固定幅テーブルとして | すべてのプラットフォーム |
| `csv` | 行をRFC 4180 CSVとして | すべてのプラットフォーム |
| `json` | スキーマと行をJSONとして | すべてのプラットフォーム |
| `json-report` | `json`にレンダリングされたレポートのセクションを加えたもの | すべてのプラットフォーム |

`--out`はFoundation系フォーマットでは任意です——省略するか`-`を指定すると標準出力に書き出します——が、`pdf`では必須です。Foundation系フォーマットは、同じドキュメントに対してApple、Linux、Windowsで同じバイトを書き出します（`Linux/README.md`。各プラットフォームのLondonフィクスチャのエクスポートはダイジェストで一致します）。

**定義された順序。** エクスポートのグループ順はこの契約の一部であるため、プラットフォームの順序ではなく定義された順序です。テキストキーは大文字小文字を区別せずに比較し、次にUTF-8バイト上のコードポイント順で比較します。ケースフォールドはUnicode 17.0.0の単純な（1対1の）ケースフォールドで、チェックインされたテーブル（`MADFoundation/Source/NSString+Comparison.m`の`MADStringOrderingTable`、UCDの`CaseFolding.txt`のstatus-C/Sエントリから生成）として保持されています——ASCIIと、テーブルがマップするすべてのUnicodeペアはフォールドし、それ以外（発音記号を含む）はそれ自身のコードポイントとして比較されます。フォールドはすべての文字を小文字範囲に送り、それはすべてのASCII句読点バイトより後に来るため、句読点で始まるキー（`[1997] Black Light Syndrome`）は単語で始まるキー（`Core`）より前にソートされます——SQLiteの`NOCASE`が置くのと同じ位置です。UTF-8はコードポイント順を保つため、バイト比較はコードポイント比較です。1つのコンパレータ（`-[NSString mad_orderedCompare:]`とそのCコア`MADStringOrderedCompareUTF8`）が3つのサイトすべてを駆動します。キャッシュの`LSASC`照合順序、メモリ内のソート記述子（`MADDataTypeSelectorForSorting`）、およびレポートフォーマッタのグループ境界比較です。順序はプラットフォーム、OSリリース、ロケールをまたいで決定論的です。2026-10-25にローカライズされた順序から変更されたため、それ以前のエクスポートはそれ以後のエクスポートと等しく比較されません。

**`json-report`**は同じスキーマに、レンダリングされたレポートを`report`メンバーとして加えたものです。ページ、各ページの描画順のセクション（型、グループレベル、可視性）、各セクションの行、各ラインの要素種別、フレーム、解決済みテキストを含みます。テストとレンダラーが読むものであり、レンダラー自身の構造——何も描画しないページウォーク——であるため、PDFが示すものからドリフトできません。フレームはラインが**ページ上**のどこに位置するか（要素のフレームをそのセクションでオフセットしたもの）であり、レンダラーやブラウザが必要とするものです。レンダー半分は現在LinuxとWindowsでコンパイルされるため、このフォーマットは3つのプラットフォームすべてで動作します。

**`html`**はブラウザが印刷するページ形状の成果物です。ウォークされたページごとに1つのCSSページボックスを持ち、各要素はそのフレームに絶対配置され、解決済みテキストは要素自身のフォント、サイズ、ウェイト、傾き、装飾、配置で描かれます。改行ルールはレンダラーのものです（`NSLineBreakByTruncatingTail` -> `white-space: pre; overflow: hidden; text-overflow: ellipsis`）。埋め込みスタイルブロックを持ち、スクリプトを持たない1つのUTF-8ファイルです。**`html-flow`**は同じレポートからページを落としたものです。レポートセクションごとに`<section>`、セクションごとに`<table>`、要素ごとに`<td>`、ページ家具は一度だけ出力し、異なる要素スタイルごとに生成されたクラスを持ちます。これは読むためのビューであり、`json`がデータ契約です。どちらも色（ストアの色カラムは現在どのプラットフォームでも読み手がいません）や、LinuxとWindowsでの画像（Appleのパスは`UIImage`から描画しますが、ヘッドレスエクスポートは空のボックスを置きます）を持ちません。

PDFへのレンダリングはAppleでは`MADPrintPageRenderer`を通ります。共有シートのラッパー`MADActivityItemProviderPdf`がそのもう1つの呼び出し元であり、`MADActivityItemProviderDelegate.h`がそれが話すプロトコルです。3つともアプリではなく`MAD`フレームワークにあります。ヘッドレスライターは`MADReportExporterPDFCairo`で、バンドルされたLiberationフェイスからのCairoとFreeTypeで同じウォーク済みページを描画します。

**厳密な値（`--exact`）。** `mad export --format json|json-report --exact` は追加的な `mad.report/2` 契約を出力します。各列が `encoding`（`decimal-string`、`integer`、`number`、`boolean`、`base64`、`string`）を宣言し、厳密な小数は宣言されたスケールの正規不変文字列、±9007199254740991（安全な整数の連続範囲。±2^53 は個別には正確でも範囲外のため文字列になります。符号付き64ビットの両端を含む）を超える整数は正規文字列、安全な整数は JSON 数値、バイナリは base64（空ブロブは `""`、SQL NULL は `null`）、ブール値は JSON の真偽値となり、テキストが数値として再解釈されることはありません。厳密出力をサポートしない形式は書き込み前に `E_UNSUPPORTED` で拒否されます。`--exact` を付けない場合は従来の `mad.report/1` バイト列が変わらず、既存の利用者はそのまま動作します。`mad serve` は `exact-values` 能力で同じ厳密値の交渉を行い、`node-result` と `export` は任意の真偽値 `exact` を受け付け、厳密なノード結果は `valueEncoding: "exact"` と列ごとの `encoding` を追加します。

### 3.7.1 `mad write <doc.mad> --out <copy.mad>`

ドキュメントを`.mad`として書き出します——*コピー*です。ドキュメントが読み込まれたgutsディレクトリを、v1ヘッダーで再びアーカイブします。読み込んだドキュメントを編集するものではなく、CLIは依然としてドキュメントを設計しません（§1）。この動詞の目的はバイト同一性の要件——2つのプラットフォームで書かれた同じドキュメントは同じファイルでなければならない——と、スクリプトが実行できるライターを必要とする§6.1のラウンドトリップフィクスチャです。

```
$ mad write London.portable.mad --out copy.mad --reproducible
wrote /tmp/copy.mad (16261 bytes, reproducible)
```

`--reproducible`は、時計とファイルシステムがアーカイブに刻むであろうものを固定します。固定の変更時刻（2001-01-12T00:00:00Z、PDFエクスポートが日付を固定する瞬間）、所有者とグループ0、ソートされたメンバーウォーク（`MADArchiveManager.reproducible`）です。これがないと、メンバーの実際のメタデータを持つ通常の保存が書き出されます。ドキュメントは両プラットフォームでヘッドレスに開かれる（`MADHeadlessDocument`）ため、比較の両側が同じライターを実行し、同じドキュメントがそこで同じバイトを書き出します（Londonフィクスチャで16,261バイト、`Linux/README.md`）。

### 3.8 ローカリゼーション

CLIはメッセージレジストリ`CLI/Resources/Messages.json`を出荷します。カタログ化されたすべての人間向け文字列について、ID、英語テキスト、翻訳者向け注記、言語ごとの変種を持ちます。カタログ項目のない診断の詳細は英語にフォールバックします。機械は安定したエラーコードと`messageId`で識別します。`--locale`は`MAD_LOCALE`に勝り、`MAD_LOCALE`はプラットフォームの設定に勝り、次に`en`です。正確なタグはサポートされる親にのみフォールバックします。カタログは`MAD_CLI_MESSAGES`、実行ファイルの`Resources`ディレクトリ、`../share/mad/messages`、またはビルドツリーから読み込まれ、英語レジストリのテキストが最後のフォールバックです。明示的にサポートされないタグは作業の前に失敗します。`locales list`はインストール済みのものを報告します。レポートプレゼンテーションのフラグ（`--report-locale`、`--labels`、`--time-zone`）はレポート言語、検査済みラベルカタログ、表示タイムゾーンを選択します。`export`はそれらを描画する固定済み生成に適用します。

### 3.9 1つのディスパッチャーと`serve`

7つの出荷済みレポート動詞を含むすべてのコマンドは、同じレジストリによって解析され検証されます。呼び出し形状の検出、第2のパーサー、レガシー出力経路、互換性固有の認証情報またはトランスポート規則はありません。`mad refresh DOC`、`mad refresh DOC --json`、エイリアス、スクリプトの綴りはすべて同じ操作、同じ検証、同じ認証情報とトランスポートポリシーに到達します。異なるのはプレゼンテーションだけです。削除されたレガシーの綴りとその置き換えは、リポジトリの内部ステージ1.2設計記録の移行表に一覧されています。

`version --json`は出荷済みの識別情報オブジェクトを保ち、メンバーを得ます。`serve`は通常のレジストリコマンドです。1行につき1つのJSONリクエストを読み、1行につき1つのレスポンスを書き、Windows WPFシェルが使うプロセス境界です。実行全体を通じて標準出力を所有するため、`--json`は使用法エラーです。その`open`と`refresh`リクエストは任意の`transport`、`serverName`、`trust`、`ca`を受け付けます。供給された場合、ポリシーはセッションのすべてのネットワークソースに適用され、それを強制できないドキュメントは拒否されます。供給されない場合、ドライバーの文書化された既定値（prefer）が適用され、ネイティブアプリが選択を所有します。単発の`refresh`/`export`面は`verify-full`を既定とします。[Windowsビルド記録](build/windows.html)§6dに文書化されています。

### 3.10 オーサリング、編集、合成

```
$ mad create report.mad --driver sqlite3 --file data.sqlite3
$ mad create empty.mad --empty
$ mad madql save program.madql --out report.mad --bindings sources.json
$ mad madql emit report.mad
$ mad layout init report.mad --style table --out layout.json
$ mad layout check layout.json --against report.mad --json
$ mad layout apply layout.json --against report.mad --out edited.mad --if-match SHA256
$ mad layout preview report.mad --fixture rows.json --out preview.html
$ mad sources capture --bindings sources.json --source report --out catalog.json
$ mad sources compare report.mad --source report --bindings sources.json --snapshot catalog.json --out plan.json
$ mad sources check plan.json --against report.mad --bindings sources.json --snapshot catalog.json
$ mad sources apply plan.json --against report.mad --bindings sources.json --snapshot catalog.json --out migrated.mad
$ mad labels extract report.mad --report-locale de-DE --out labels.json
$ mad labels check labels.json --against report.mad --strict
$ mad compose init --input invoices=invoices.mad --input customers=customers.mad --out composition.json
$ mad compose build composition.json --out composed.mad
$ mad diff before.mad after.mad --scope all --exit-code
```

- `create` は空のドキュメント、または稼働中のソースからスキーマを取得したドキュメントを書き込みます。`--empty` は取得を省略します。
- `madql save` は検査済みの MADQL プログラムを、ソース、スキーマ、生成された表レイアウト、保存された定義を持つ新しいドキュメントに書き込みます。現代の候補2プログラムは、正規化されたリレーショナルツリー、正規テキスト/ダイジェスト、安定したクエリ/フィールドブリッジ行を持つリビジョン5ドキュメント（`madql-definition`と`query-composition`を宣言するコンテナ1.1）として永続化されます。`madql emit` はその構造から正規テキストを再生成して出力します。`madql apply` は互換性のあるプログラムを既存のリビジョン5ドキュメントに適用し、意味的IDで出力を照合するため別名や射影の並び替えがフィールド/レイアウトバインディングを保持し、述語/結合/順序の編集を適用し、ソースシンボル、構造、曖昧な一致、参照された出力の削除、または互換性のない型/スケールの変更を書き出す前に拒否します。数式要素はキャプション、メタデータ、トークンの綴りを保持します：名前が変更された出力への参照は、元の数式トークンから数式が属するクエリまたはレイアウトスコープに対して解決され、同時に置き換えられます（繰り返し、修飾付き、引用符付き/エスケープされた角括弧、中括弧、ドル中括弧の参照を含みます）。リテラルとコメントは変更されません。数式の構文、または安全にバインドできない参照は、影響を受ける数式要素IDとともに`E_UNSUPPORTED`で公開前に拒否され、参照のトークン形式で表現できない名前変更は`formula_rewrite_unrepresentable`で拒否されます。数式要素はemit専用のままで、このビルドでは評価されません。レガシー `MADQL 1;` プログラムは既存ドキュメント編集プロファイルの動作を保ちます：IDを保持しながら述語と1つの並べ替えを置き換え、表現できない形状を `E_UNREPRESENTABLE`、構造変更を `E_UNSUPPORTED`、未知の参照を `E_BINDING` で、いずれも出力を書く前に拒否します。
- `layout emit|init` はバージョン付きレイアウトモデルを書き出します。`layout check` はドキュメントに対してモデルを検証します。`layout apply` はレイアウトを置き換えます。`layout verify` は公開済みの生成を走査し、ページ外または空の要素を報告します。パラメータ化されたリビジョン5ドキュメントでは`--param NAME=JSON`と`--params FILE`を受け付け、公開ロック下でレシートのパラメータIDを検証します。`layout kinds` は要素の種類とオーサリングで編集できる種類を一覧します。`layout preview` は型付きの合成行を、ソースに接続せずマーク付き HTML プレビューに描画します。
- `sources capture` は稼働中のカタログをバージョン付きスナップショットに記録します。`sources compare` はレビュー可能な変更計画を書き出します。`sources check` は計画をオフラインで検証します。`sources apply` は名前が変わったテーブルとフィールドを新しいドキュメントで再バインドします。
- `labels extract` は翻訳可能な静的ラベルとラベルリンクのテキストを安定した要素 ID とともに収集します。`labels check` は翻訳カタログを検証します。`--strict` は翻訳の欠落をエラーとして扱います。
- `compose init` は各入力の候補結合キーを含むマニフェストを書き出します。`compose check` はインポート、結合、型、出力を検証します。`compose build` は保存済みドキュメントをオフラインでインポートし、1 つの合成ドキュメントを書き出します。
- `diff` は識別子とタイムスタンプを無視して 2 つのドキュメントを意味的に比較します。`--scope` は比較を `query`、`layout`、`sources` に限定します。`--exit-code` は差異があると 10 で終了します。

**現代の永続化はロスレスであるか拒否します。** 現代の候補2プログラムでは、`madql save` はサポートされる定義をリビジョン5として永続化し、`madql apply` は出力IDとレイアウトを保持します。リビジョン5スキーマが正確に表現できないプログラム形状は、コード付き診断（`E_UNREPRESENTABLE`/`E_UNSUPPORTED`）で拒否され、出力は書き込まれません。レガシー `MADQL 1;` プログラムはより狭い編集プロファイルを使用します：リーフは1つのテーブルを読み、取り込まれたすべてのフィールドを一度ずつ射影し、合成クエリは保存済みクエリを等値で結合し、集計/`GROUP BY`/複数の順序/複数テーブルのリーフ/リーフ出力別名は拒否され、保存済みの `NATURAL`/`CROSS` リンクは拒否され、`apply` はIDを保持しながら述語と1つの並べ替えを置き換えます。拒否されたコマンドは部分ファイルを書き出さず、無操作の `emit`/`apply` は何も変更しません。

**入力ドキュメントは決して直接編集されません。** ドキュメントを変更するすべてのオーサリングコマンドは新しいファイルを書き出します。`--if-match` は入力の期待ダイジェストを固定し、古い計画や同時に変更された入力は出力前に `E_CONFLICT` で失敗します。交換ファイルは厳密なバージョン付き JSON です。重複キー、末尾データ、BOM、未知のフィールドは拒否されます。

**レイアウトモデル バージョン 2。** `mad layout emit` はバージョン 2 を出力し、各要素は任意の `numericFormat` オブジェクト `{enabled, decimalCount (0–38), locale?}` または `null` を持ちます。`layout check` と `layout apply` はバージョン 1 と 2 を受け付け、明示的なオブジェクトは形式を設定し、`null` はリセットし、従来のバージョン1ペイロードで省略されたメンバーは既存要素の保存された形式を保持します。未知のバージョンやメンバーは出力を書き込む前に拒否されます。数値書式はレンダリング表示のみを変更し、生の結果、CSV エクスポート、並び順、グループ所属は変わりません。

### 3.11 リカバリと作業セッション

macOS アプリと `serve` プロセスは、未保存の作業を、保存済みドキュメントではなく編集セッションが所有する永続リカバリセッションに保持します。編集が 5 秒間アイドルした後、または継続編集では 60 秒ごとにチェックポイントを書き込みます。最新 2 つのチェックポイントを 64 MiB の予算内で保持します。元のファイルへの自動保存は既定でオフであり、名前付きで書き込み可能な書類に対するファイルメニューの別個のオプトイン設定です。それ以外は保存は明示的であり、リカバリが保存済みファイルを上書きすることは決してありません。予期しない終了後、アプリは「リカバリ」「破棄」「後で決定」を提示し、チェックポイントを採用すると保存ではなくドキュメントを未保存としてマークします。

セッションは所有者リース（プロセス、ホスト、更新時刻、ハンドルごとの所有者トークン）を持ち、一覧は活動中の編集者と放棄されたセッションを区別できます。このホストでは、まだ存在するプロセスがリースの古さやマシンのスリープに関係なく活動中の所有者です。終了したプロセスだけが放棄されます。チェックポイントは確定前に再オープン可能な MAD アーカイブとして検証され、そのファイル順序はプロセス内の編集カウンターではなくストアが割り当てます。チェックポイントを復元すると別の作業セッションが開始され、元のセッションは置き換えチェックポイントが永続化されるまで保持され、その後、要求可能集合からアトミックに削除されます。破損したメタデータは最新の有効なチェックポイントから再構築され、古い有効なチェックポイントは破損した最新のものがあっても残ります。要求と破棄はセッションロックで直列化されます。破棄はディレクトリを削除する前にトゥームストーンを書き込むため、競合する要求者は活動中のセッションを獲得するか拒否されるかのどちらかで、両方はありません。`serve` は `recovery-list`、`recovery-checkpoint`、`recovery-recover`、`recovery-adopt`、`recovery-discard`、`recovery-close` でライフサイクルを公開し、`document-info` はセッション、リビジョン、永続シーケンス、ソース系統、失敗を報告します。明示的な保存は、置き換えられるセッションを退役させ、新しいファイルに従うクリーンなセッションを開始します。`MAD_RECOVERY_DIR` はテストと埋め込み用にストアを分離します。既定はユーザーのアプリケーションストレージであり、パージ可能なキャッシュではありません。

### 3.12 現在の制限

- 現代のリビジョン5ドキュメントオーサリングはサポートされる候補2形状（`WITH`/ネストされたクエリ、式、結合、グループ化、集計、レポートグループキー、順序付け、型付きパラメータを含む）をカバーし、サポートされない形状を近似せず拒否します。レガシー`MADQL 1;`オーサリングは狭い編集プロファイルに限定されたままです：集計、`GROUP BY`、複数の順序、複数テーブルのリーフ、リーフ出力エイリアスは拒否されます。`madql apply`はソースシンボル、クエリブロック、`WITH`定義、派生リレーションを追加、削除、並び替え、再バインドできません。レイアウトから参照される出力の削除やその種類/スケールの変更は、依存する要素/グループ/数式IDとともに拒否し、数式のソース参照を数式が属するクエリスコープ内の元のトークンから更新します。`layout apply` はセクション、要素、スタイル、グループを編集します。数式、グラフ、ラベルリンクの要素は出力・検査されます（それらの構造は編集されず、数式のソース参照は出力別名に追従します）。数式はemit専用のままで、評価もレンダリングもされません。`sources apply` はスキーマフィールド、結合、述語、グループ、集計、ラベル、バーコード、合成プロジェクション、および型付きクエリフィールド ID によって一意に解決される数式ソーストークンを再バインドします。ラベルリンクには型付きフィールドバインディングがないため、制限の警告付きで変更されずに保持されます。古い計画、未対応の式、曖昧またはぶら下がった参照、参照されたフィールドのドロップは、出力前に拒否されます。
- SQLiteキャッシュの実体化は正確であるか失敗します：非有限の浮動小数点値、型付き浮動小数点カラムの負のゼロ（SQLiteの`REAL`/`NUMERIC`アフィニティはその符号を保持しません）、符号なしオーバーフローを含む非整数または範囲外の整数、不正または範囲外の正確な小数、UTF-8としてエンコードできないテキスト、SQLiteのバイト上限を超えるBLOBは、バインド前に`E_UNREPRESENTABLE`で拒否されます。空のテキスト、埋め込みNULを含むテキスト、0バイトのBLOB、SQL `NULL`は区別されたままです。一部の行の後に失敗した更新は`published: false`を報告し、以前の公開とそのレシートを無傷で保持します。
- ジョブ、対話型シェル、エージェントホストはありません：`job check|run|status|retry`、`shell`、`mcp`は実装されていません。
- 実行時パラメータ：スタンドアロンの`mad run|check|plan`と、現代のリビジョン5 MADQLドキュメントに対する`mad result`/`mad refresh`/`mad export`は、`--param NAME=JSON`と`--params FILE`から宣言された型付きパラメータをバインドします。値は認証情報、接続、公開、または成果物作成の前に検証され、`.mad`、キャッシュ、レシート、ログに決して保存されません。パラメータ化された世代は宣言ダイジェストとキー付き値フィンガープリントを持つレシートバージョン2を使用します。値の変更には新しい更新が必要で、キャッシュされた読み取り/エクスポートはID不一致でフェイルクローズします。レガシー`MADQL 1;`ドキュメントにはパラメータ宣言がなく、レガシー`check --for-save`は`--param`/`--params`を`E_UNSUPPORTED`で拒否します。パラメータオプションは現代のリビジョン5 MADQLドキュメントにのみ適用されます。
- SQLiteの宣言型：レガシースキーマインポートは、`MAD_DECIMAL`マーカーのない`DATE`、`DATETIME`、`TIME`、`TIMESTAMP`、`MONEY`、`NUMERIC`/`DECIMAL`を`MADDataTypeNumber`へマップします（宣言されたスケールが存在する場合は保持されます）。そのようなNumberカラム上の日付に見えるリテラルは算術として評価されず拒否されます。明示的な型付き時間/通貨セマンティクスには別のバージョン付き移行が必要です。
- iOS シミュレータ開発ビルド（`CLI/build.sh`）は `MADocument` を使用し、トランスポートポリシーも隔離されたセッションキャッシュも設定できません。ネットワーク文書の更新は `E_UNSUPPORTED` を返し、`serve`は未保存の変更を持つインメモリアプリドキュメントを保存できません。ネイティブ macOS CLI と Linux/Windows ヘッドレスエンジンは `MADHeadlessDocument` を使用してポリシーを強制します。
- SQL ServerはFreeTDSで暗号化を要求できず、証明書チェーンやサーバー名も検証できません。管理されたrequire、verify-full、verify-caはE_UNSUPPORTEDを返します。MySQLのverify-fullも、同梱クライアントがループバックでホスト名検証を省略するためループバック名を拒否します。信頼できる証明書を持つ非ループバック名を使用してください。
- 非ルートノードの結果には、このビルドが書いた世代レシートが必要です。ない場合、ルートの最新キャッシュだけが読めます。
- レポートプレゼンテーション（`--report-locale`、`--labels`、`--time-zone`）はエクスポート時に適用されます。表示タイムゾーンは現在UTCのみを受け付け、ラベルカタログはドキュメントに対して検査済みのものでなければなりません。
- CLIのヘルプ見出しとコマンド概要は翻訳済みです。個々のオプション説明とカタログにない診断は英語にフォールバックし、ネイティブスピーカーによるレビュー待ちです。
- リーフが別のリーフと同じデータベース定義を共有している場合、リフレッシュのエンドポイント上書きは拒否されます。その行をリダイレクトすると、兄弟の接続もリダイレクトされ、そのバインディングは古いエンドポイントを固定したままになるためです。MySQLには`FULL JOIN`がないため、エミュレートせず拒否します。
- すべての同一性が等しいと証明できる場合（定義ダイジェスト、パラメータ宣言ダイジェスト、キー付き値フィンガープリント、ソースID、§9 を参照）、明示的な保存は完全なプレビューを公開に昇格します。上限付き、上書き済み、または更新後に編集されたプレビューは昇格されず、保存された定義の下での次の更新が公開します。

---

## 4. CLIをビルドする前に存在しなければならないもの

データパスはすでにほぼUIKitフリーです。これは推定ではなく測定です。

| フレームワーク | UIKitをインポートするファイル | CLIが必要とするか |
|---|---|---|
| `MADDataStructures` | 0 / 37 | はい |
| `MADFileManager` | 0 / 31 | はい |
| `MADSqlite3` | 0 / 65 | はい |
| `MADMySQL` | 0 / 42 | はい |
| `MADTds` / `MADTdsClient` | 0 / 3, 0 / 9 | はい |
| `MADFoundation` | 4 / 66 | はい |
| `MADAPI` | 3 / 34 | 一部 |
| `MAD` | 28 / 464 | 一部 |

`MADFoundation`の4つのファイルが、ベースフレームワークのUIKit依存の全体を担っています。

| ファイル | UIKitの使用 | 処置 |
|---|---|---|
| `MADApplication.{h,m}` | `UIApplication`ラッパー | 含まれる。AppDelegate は nil を返し、UIKit の使用はガードされる |
| `MADURLFactory.m:32` | `UIScreen.mainScreen.scale > 1.0` | 1回の呼び出し。iOS以外では2.0を返す |
| `MADOperation.m:550-563` | `beginBackgroundTaskWithName:` | 1つの機能。`#if TARGET_OS_IPHONE`でガード |

著者はすでに最後のもの（`MADOperation.m:21`）に印を付けています。*「ここでUIApplicationをインポートしなくて済めばいいのだが、実際これが最もクリーンな方法だ。」* ヘッドレスビルドにとってそれは最もクリーンな方法ではなく、ベースフレームワーク内でそれが当てはまる唯一の場所です。

`MADAPI`の3つのUIKitファイルは接続*ビューコントローラ*であり、単にヘッドレスのターゲットの一部ではありません。

### 4.1 リフレッシュコアを移動しなければならない

唯一の実質的な作業はこれです。リフレッシュのオーケストレーションは**アプリケーションターゲットにあり、フレームワークにはありません**。

| ファイル | 行数 | UIKitシンボル | 役割 |
|---|---|---|---|
| `MADDesigner/Source/MADOperationRefresh.m` | 131 | **0** | SQLを構築し、実行し、キャッシュを書き込む |
| `MADDesigner/Source/MADOperationRefreshReload.m` | 196 | 3 | UI側のリロード |
| `MADDesigner/Source/MADRefreshOperationReload.m` | 132 | 1 | UI側のリロード |

`MADOperationRefresh.m`は`MADAPI`、`MADFoundation`、`MAD`のみをインポートし、UIKitには触れません。それはすでにCLIのrefresh動詞であり、単に間違ったターゲットにあります。`MAD`フレームワークに移動し、2つの`Reload`オペレーションはアプリに残ります。それは彼らの名前がずっと言ってきたとおりです。

### 4.2 ヘッドレスターゲット

UIKitなしでコンパイルされる`MADFoundation`、`MADAPI`、`MAD`のビルド構成、およびCLIターゲット自体です。機械的には、`SUPPORTED_PLATFORMS`を`macosx`で拡張し、`LIBRARIES.md` §6のSDKごとのライブラリ検索パスを適用し、上記の3つのファイルレベルの除外を行います。

**Linuxで完了、2026-10-16**（`MAD_LINUX.md` §9 Phase D）。そしてこの方法で行われました。ヘッドレスターゲットは`Linux/CMakeLists.txt`がGNUstepに対してコンパイルする12のフレームワークであり、CLIはそれらの隣のターゲットです。§4.1が`MAD`フレームワークに割り当てた部分——リフレッシュチェーン——はそこへ移動し、予期していなかった部分——`UIDocument`である`MADocument`、その上に`MADCLIDocument`が構築された——は`MADDocumentDataProtocol`の背後にある`MADHeadlessDocument`で解決されます。同じデータ半分であり、ドキュメントライフサイクルもレンダリングするものもありません。`inspect`、`schema`、`query`、`refresh`はすべてのプラットフォームで同じソースです。`export`はどこでもこのシーム上にあります。ネイティブmacOSターゲットはステージ1で出荷されました。`./Mac/build.sh --cli`が同じソースから`Mac/build/mad-cli/mad`を、12の`macosx`フレームワークにリンクしてビルドし、アプリバンドルは同じバイナリを`MAD Designer.app/Contents/MacOS/mad`に運びます。

---

## 5. 設計

### 5.1 1つのバイナリ、邪魔なフレームワークなし

`mad`はヘッドレスフレームワークを直接リンクします。アプリケーションバンドルを読み込まず、ビルドフェーズでCore Dataモデルが存在することを要求してはなりません。テストスイートがすでに遭遇した制約です（プロジェクトメモリの`MADTestReportFormatter`に関する注記参照）。

### 5.2 refresh動詞は測定済みのパスを再利用する

`mad refresh`はアプリケーションが呼ぶのと同じコードを呼ばなければなりません。`MADOperationRefresh` → `MADDatabase executeSQL:fieldKeys:onConnection:intoResultTable:` → `<MADDataTableWriting>`です。それを再実装してはなりません。`MADDataTableFastBenchmarkTests`で追加されたベンチマークは、まさにこのパスを200,000行で測定しており（取り込み1.16秒、一時領域2.5 MB）、それを退行させるCLIはユーザーの苦情ではなく失敗したテストとして現れます。

### 5.3 エクスポートはスイッチではなくプロトコル

`MAD_FORMAT.md`はドキュメントを記述し、ドキュメントはレポート要素を含みます。エクスポートは拡張ポイントであるべきで、開発者が「新しいドキュメントエクスポートフォーマット（例: PDFおよびJSONへのエクスポート）を作成する」というプロジェクトの明示的な目標に合致します。`<MADReportExporting>`を1つのメソッドで定義し、実装を登録します。そうすれば`--format json`はスイッチ内の新しい分岐ではなく、新しいクラスになります。

**2026-10-16に完了**。§5.1のドライバレジストリがすでに持つ形で行われました。`MADReportExporting.h`がプロトコル（フォーマットの名前、拡張子、`--out`が必要か、このビルドが生成できるか、および1つのエクスポートメソッド）、`MADReportExporterRegistry`がルックアップであり、各エクスポーターは`+load`で自身を登録します。したがって、プロセスが持つフォーマットはリンクしたものであり、CLIは名前で1つを要求します。`text`、`csv`、`json`はフレームワーク自身のもの（`MADReportExporterText/CSV/JSON`、純粋なFoundation、すべてのプラットフォーム）です。`MADReportExportSource`はドキュメントを列と行として読む唯一の場所であり、フォーマットがドキュメントとは何かについて意見を異にすることはできません。`MADReportExportWriter`はバイトがファイルまたは標準出力に到達する唯一の場所です。CLIにはローカルのエクスポート用の腕がありません。`pdf`を含むすべてのフォーマットはレジストリでルックアップされます。

### 5.4 認証情報

ステージ1のモデルは§3.4にあります。1つの選択されたモード、プラットフォームストアまたはサービスマップ内のプロファイルとバインディング、自動化のための1回使用入力、秘密が解放される前のエンドポイント固定です。CLIはパスワードを決してargvに置きません。レガシーの`--credentials`オプションはレガシーディスパッチャーとともに削除されました。それを依然として供給する呼び出し元は、オプションを名指すが値を決してエコーしない使用法エラーを受け取ります。macOSとWindowsのアプリケーションは独自の認証情報UIを保ちます。CLIのネイティブストアはKeychainまたはCredential Manager（または`libsecret-1`付きでビルドしたLinuxではセッションSecret Service）であり、アプリのキーチェーンスキーマではありません。Linuxビルドで`libsecret-1`がなければ`libsecret_absent`を報告します。

### 5.5 実行する: Linuxイメージ

`Linux/build.sh --runtime`は`mad-cli:latest`をビルドします。CLIをPATHに置き、それがリンクする共有ライブラリ、Sqlite3サンプルデータベース、`/usr/local/share/mad/messages/Messages.json`のメッセージカタログを含むランタイム専用レイヤーです——コンパイラ、ソース、テストバイナリはありません（ディスク上283 MB。内容は`Linux/README.md`）。ドキュメントは保存されず、マウントされます。

	docker run --rm -v "$PWD/CLI/Fixtures":/docs:ro mad-cli:latest \
		mad inspect /docs/London.portable.mad
	docker run --rm -v "$PWD/CLI/Fixtures":/docs:ro mad-cli:latest \
		printf '%s' "$PASSWORD" | mad refresh /docs/MySQL.employees.mad \
			--user root --password-stdin --expect-endpoint "$ENDPOINT_SHA256" --rows 50

ステージ1とステージ2のコマンドは同じイメージで実行されます。`mad demo`、`mad run --bindings`、`mad check`、`mad plan`、`sources list`、`result`、その他§3のものです。ランタイムイメージはlibsecretにリンクされたプロバイダーを含みますが、デスクトップキーリングデーモンはありません。`--store user`はセッションバスなしで`no_session_bus`を報告し、`-DMAD_WITH_LIBSECRET=OFF`でビルドした場合は`libsecret_absent`を報告します。ヘッドレス呼び出し元はバスなしで`--credential-map`/`--credential-dir`または1回使用入力で認証情報を供給します。

イメージは（2026-10-26、以前の未公開決定を覆して）`ghcr.io/mthomason/mad`として公開され、`latest`とコミットの短いSHA（先頭8桁の16進文字）でタグ付けされます。公開は、`master`へのプッシュ後に`Linux verification`の実行が成功した場合に行われます：`.github/workflows/linux.yml`は`Linux verification`ジョブが成功した後にのみ`publish-image`ジョブを実行し、そのジョブが再利用可能な`.github/workflows/publish-image.yml`を呼び出します。`master`が検証済みコミットより先に進んでいる場合、公開はスキップされ（`require_tip`）、`:latest`は検証済みの先端に対してのみ前に進みます。プルリクエストは決して公開せず、`publish-image.yml`の手動`workflow_dispatch`も利用可能で、`require_tip`は既定でfalseです。公開タグは**linux/amd64**で、CIがubuntu-24.04上でビルドします。Macのローカル`mad-cli:latest`はarm64であり、Appleシリコンでは公開タグに`--platform linux/amd64`が必要です（エミュレーション下で実行。フラグなしではプルが`no matching manifest`で失敗します）。公開イメージに対する同じ動詞:

	docker run --rm --platform linux/amd64 -v "$PWD/CLI/Fixtures":/docs:ro \
		ghcr.io/mthomason/mad mad inspect /docs/London.portable.mad

Sqlite3ドキュメントは、保存されたデータベース名をユーザーごとのApplication Supportディレクトリで解決します。イメージでは`/root/GNUstep/Library/ApplicationSupport`であり、`chinook.sqlite3`がそこにあるため、LondonとMusicのフィクスチャはセットアップなしでリフレッシュできます。行キャッシュは同じホームの下にあり、コンテナごとです。クリーンなエクスポートはドキュメントの行を更新して公開するため、キャッシュが実行間で永続化する必要はありません。公開イメージ内のLGPLコンポーネントは再リンクの申し出を義務付けます。`ThirdParty/Licenses/README.md`の書面による申し出がイメージを名指しします（`THIRD_PARTY_LICENSES.md` §9がレジスタエントリです）。

`Linux/build.sh --verify`はイメージを再ビルドし、反復可能なチェックを実行します。フィクスチャに対する6つの動詞すべて、各フォーマットの固定ダイジェスト、`pdf`の構造チェック、ライターのバイトと終了コード、そしてステージ1とステージ2のプロセススイート（`CLI/Tests/run-cli-tests.sh`と`CLI/Tests/run-authoring-tests.sh`。`--live`は3つのライブデータベースを追加します）。

---

## 6. テスト

フォーマットとCLIは散文ではなく**ラウンドトリップフィクスチャ**で固定されます。

1. **コンテナの忠実性。** `Music.mad`と`London.mad`を展開し、再パックし、メンバーリストと各メンバーのバイトが変わっていないことをアサートします。これは`MAD_FORMAT.md` §2を固定し、H4（隠しファイル）を即座に捕捉します。**2026-10-16に着地**。`Linux/Tests/MADArchiveManagerTests.m`のラウンドトリップとして——`mad write`が両プラットフォームでコンテナを書くようになり——再現可能モードのバイトはMacのものに対して固定されています。
2. **v0可読性。** 両方の出荷サンプルに対する`mad inspect`が成功し、`MAD_FORMAT.md` §2の値を報告しなければなりません。チェックポイントされていないWALを含み、これはWALの危険が無視されるのではなく報告されていることを証明するアサーションです。
3. **キャッシュなしのラウンドトリップ。** ドキュメントを開き、リフレッシュし、エクスポートし、閉じ、再度開きます。2回目のオープンはネットワークを必要としてはなりません。これはフォーマットドキュメントの§5——キャッシュは派生かつ外部である——を固定します。
4. **スケール。** ローカルSQLiteソースに対して`mad refresh --rows 200000`を実行し、ベンチマークが使うのと同じ上限に対してアサートします。CLIが静かに遅いパスになってはなりません。
5. **終了コード。** 文書化された終了クラスを、意図的に壊れた入力で駆動します。

プロセスレベルのスイートはCLIの隣にあります。`CLI/Tests/run-cli-tests.sh`はビルド済みバイナリに対してディスカバリ、オフラインデモ、run/check/plan、sources、行フォーマット、レポート検査、キャッシュ読み取りを駆動します。`run-output-tests.sh`はテーブルと行ライターを固定し、`run-localization-tests.sh`はロケール選択とメッセージレジストリを固定します。`run-authoring-tests.sh`はcreate、MADQL save/emit/apply、layout init/check/apply/verify/preview、labels、sources移行、compose、diffを、出力なしの失敗と`--if-match`競合の経路を含めて駆動します。`run-madql-document-tests.sh`と`run-modern-payroll-tests.py`は、コンテナ1.1/ストアリビジョン5の検査、正規のemit/applyラウンドトリップ、レイアウトを保持する述語/エイリアス/並び替えの編集、拒否、レポートグループ化、共有`WITH`、型付きパラメータ、秘匿化スキャンを含む、現代のリビジョン5ドキュメントのライフサイクルを駆動します。エンジンレベルの永続化は`MAD/MADTests/MADQLDocumentPersistenceTests.m`とそのLinux/Windows版でカバーされます。`run-secret-service-tests.sh`はメタデータの秘匿化、ロックされたコレクション、曖昧さ、安定した失敗理由を含めてプライベートD-BusセッションでLinux認証情報プロバイダーを試します。`run-credential-offline-tests.sh`はlibsecretあり／なしのビルドでバスなしのSQLite、サービスマップ、1回使用の経路をカバーします。`CLI/serve-protocol.py`はリカバリのライフサイクルを含むserveプロトコルを固定します。macOSではプロセススイートが`Mac/build/mad-cli/mad`に対して実行されます。Linuxイメージでは`Linux/verify-cli.sh`の内側で実行されます。

フィクスチャはテストするサンプルの隣にあります。ライブのMySQL、SQL Server、PostgreSQLサーバーを必要とするテストは、到達できない場合に**スキップ**します。`MADMySQLLiveTests.m`、`MADTdsClientLiveTests.m`、`MADPostgresLiveTests.m`の既存の慣習に従います。

---

## 7. フェーズ

| フェーズ | 成果物 | 依存 |
|---|---|---|
| 0 | `MAD_FORMAT.md`、`MAD_CLI.md`、`LIBRARIES.md` | -- |
| 1 | ライブラリビルドシステム、sqliteフラグの固定 | フェーズ0 |
| 2 | SDKごとの検索パス。macOSスライスの配線 | フェーズ1 |
| 3 | ヘッドレスサブセット。`MADOperationRefresh`を`MAD`へ移動 | フェーズ2 |
| 4 | `mad`ターゲット: `inspect`、`schema`、`query` | フェーズ3 |
| 5 | `mad refresh` | フェーズ4 |
| 6 | `mad export`（最初はPDF） | フェーズ5 |
| 7 | ラウンドトリップフィクスチャをテストマトリックスに配線 | フェーズ6 |

フェーズ4〜6は難易度ではなく依存関係で順序付けられています。`inspect`はコンテナだけを必要とし、`query`はドキュメントモデルを必要とし、`refresh`はデータベース接続を必要とします。ステージ1（レジストリ表面、MADQL、認証情報、世代、ネイティブmacOSビルド）は同じフェーズの上に重ねられ、フォーマットを変えません。

---

## 8. 未解決の問い

1. **CLIは出荷されるのか、それとも開発者ツールなのか。** macOSについては回答済みです。CLIは`Mac/build.sh --cli`でビルドされ、`--install-cli DIR`でインストールされ、`MAD Designer.app`にバンドルされます。コード署名と公証はパッケージングの決定として残ります。
2. **`mad`は外部ファイルから行キャッシュを受け入れるべきか。** パックされた`.mad`（フォーマットドキュメントの§8.3）はオフラインエクスポートをポータブルにします。ステージ1は公開済みキャッシュと保持された世代を読み、外部キャッシュファイルは読みません。
3. **JSONエクスポートの形状は何か。— 2026-10-16に回答: 両方、レポート半分は独自のフォーマットとして。** `--format json`はデータ契約であり、`--format json-report`はレンダリングされたレポートを追加メンバーとして加えます。形状は`MADReportExporterJSON.h`にあり、`MADReportExporterJSON`（データ半分、すべてのプラットフォーム）と`MADReportExporterJSONReport`（レポートメンバー、レンダー半分がある場所）で実装されています。その列はクエリ自身のもので、SELECTリストが定義する順序——列エイリアス、ソート済み（`BUGS.md`、SELECTリストのエントリ）——であり、値はJSON型を保ちます。数値は数値、NULLは`null`、日付はISO 8601、バイナリはbase64です。

## 9. Stage 2.1 の修正

すべての同一性が等しいと証明できる場合、明示的な保存は完全なプレビューを昇格できます。プレビュー後の作業定義の編集がなく、行数上限・エンドポイント上書き・トランスポート上書きがなく、「別名で保存」が相対 SQLite ソースを別ディレクトリへ移動せず、パラメータ化された MADQL ドキュメントでは定義ダイジェスト、パラメータ宣言ダイジェスト、キー付き値フィンガープリント、ソースIDが意図した保存済み定義とパラメータにすべて一致することが条件です。行と列マップは同じレシート取引で共有キャッシュへコピーされ、ソースを再度読み取りません。保存結果は `"promoted": true` を報告します。それ以外の場合、保存は成功しますが `"promoted"` は false で、プレビューはセッション結果のままで、公開には更新が必要です。上限付きまたは上書きされたプレビューは決して昇格されません。

serve セッションを開いたときに受け入れたトランスポートポリシーが信頼の最小値です。後続の更新はそれを繰り返すか強化できます。弱いモード、異なるサーバー名、異なる CA 内容は、接続や資格情報の解放の前に `E_DENIED` で拒否されます。要求がポリシーを省略した場合はセッションのポリシーが適用されます。

SQLite 列の宣言された小数位は値の一部です。`NUMERIC(12,2)` 列は、SQLite が整数として保存したか実数として保存したかに関係なく `"40.00"` と `"1234.50"` を返し、`run`、結果 JSON、CSV/テキスト出力はその正確な文字列を保ちます。非有限値は引き続き `E_UNREPRESENTABLE` で拒否されます。

**ステージ3Cの修正。** 現代の候補2ドキュメントは、コンテナ1.1の`madql-definition`（コンポジションの場合は`query-composition`も）を持つリビジョン5として永続化されます。`madql save|emit|apply`と`check --for-save`はその構造を使用し、レガシー`MADQL 1;`は狭い編集プロファイルのままです。パラメータを宣言するドキュメントは生成レシートバージョン2を使用します。`parameterDeclarationDigest`は正規の宣言行の小文字SHA-256であり、`parameterValueFingerprint`は、公開キャッシュごとのキーで宣言IDと正規の型付き値に対して計算された正確な`{"scheme":"MAD-PARAM-VALUES-V1","algorithm":"hmac-sha256","keyId":"<64 hex>","digest":"<64 hex>"}`オブジェクトです。キーはドキュメントとレシートの外に留まり、平文値は保存されません。キーの欠落/不一致、不正または誤ったバージョンのレシート、パラメータ値の不一致は`E_GENERATION`でフェイルクローズします。SQLiteの宣言された`DATE`/`DATETIME`/`MONEY`とマーカーのない`NUMERIC`/`DECIMAL`はレガシー`MADDataTypeNumber`マッピングのままで、明示的な型付き時間/通貨セマンティクスには別のバージョン付き移行が必要で、安全でない数値述語は拒否されます。

復元チェックポイントは、確定前に再オープン可能な MAD アーカイブとして検証されます。実行中のプロセスは、リースの古さやマシンのスリープ時間に関係なく、存在する限り所有者です。放棄と見なされるのは終了したプロセスだけです。復元と採用はセッションを排他的に取得し、破損したセッションメタデータは最新の有効なチェックポイントから再構築され、古い有効なチェックポイントは破損した最新のものがあっても残ります。macOS アプリのアイドルタイマーは、フラッシュ済みの `hasChanges` 状態とは独立に作業リビジョンを追跡するため、通常の編集でもチェックポイントが作成されます。スリープ時と非アクティブ時にも作成します。元のファイルへの自動保存は既定で無効のままで、ファイルメニューの別個の設定であり、名前付きで書き込み可能な書類に限定され、外部変更や保存失敗時には停止します。

