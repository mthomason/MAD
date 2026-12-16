---
layout: default
title: "`mad`コマンドインターフェース（ドラフト）"
description: "ヘッドレス `mad` コマンド契約の設計記録とマイルストーン状態：ディスカバリ、シナリオ、レイアウト、認証情報、プラットフォーム実現性。"
lang: ja-JP
---

# `mad`コマンドインターフェース（ドラフト）

**ステータス（master、2026-12-16）。** 現在のmaster（v0.8.0リリース後）はCLIステージ1、ステージ2、ステージ3Cを実装し、レジストリベースのコマンド表面、認証情報と世代固定、スタンドアロンMADQL（`run`/`check`/`plan`と`madql`エイリアス）、現代のリビジョン5 MADQLドキュメント永続化とオーサリング（`madql save`/`emit`/`apply`と`check --for-save`）、コンテナ機能`madql-definition`、`refresh`/`export`での型付きドキュメントパラメータ、レシートバージョン2のパラメータIDを含みます。レガシー`MADQL 1;`編集プロファイルは狭い既存ドキュメント境界のままです。ジョブ、シェル、MCPはステージ3のままで、iOSアダプタは提案のままです。最新の公開安定リリース**v0.8.0**（タグ`v0.8.0`、エンジン9.1 r5164）はこれらのステージ1／2／3Cの追加とMADQLより前のもので、元の8つのコマンド（`inspect`、`schema`、`query`、`refresh`、`export`、`write`、`serve`、`version`）と`serve`のコンポジションプロトコルを出荷しますが、ステージ1／2のコマンド、MADQL、単発オーサリング、ネイティブmacOS CLIは出荷しません。出荷済みのコマンド表面、オプション、出力は[`cli.md`](cli.html)に、MADQL言語、リビジョン5永続化、レガシー境界は[`madql-spec.md`](madql-spec.html)に文書化されています。以下の表がmasterのマイルストーン状態を記録し、続く提案テキストは設計記録としてインラインの取って代わられた注記付きで保持されます。

| マイルストーン | 状態 | masterで出荷されるもの |
|---|---|---|
| M1a ディスカバリと操作 | **出荷済み** | `version`の追加、`inspect`／`describe`／`query`／`refresh`／`result`のJSON、認証情報、`result`と世代固定 |
| M1b スタンドアロンMADQL | **出荷済み** | `run`／`check`／`plan`（`madql`エイリアス）、`sources list/show/test/schema`、`demo`；候補2文法と型付きパラメータ |
| M1b 既存ドキュメントのクエリテキスト | **出荷済み** | `madql emit`、`madql apply`、`madql save`、`check --for-save`；現代のリビジョン5永続化とレガシーな狭い編集プロファイル（[`cli.md`](cli.html) §3.12参照） |
| M2 テキストによるオーサリング | **出荷済み** | `create`、`madql save/emit/apply`、`layout emit/init/check/apply/verify/preview/kinds`、`labels extract/check`、`sources capture/compare/check/apply`、`diff`、`compose init/check/build` |
| M3 ネイティブmacOS CLI | **出荷済み** | `Mac/build.sh --cli`、`--install-cli DIR`、`MAD Designer.app`内のバイナリ |
| M3 iOSアダプタ | 提案 | App Intent／Shortcutsのドキュメントアクション（ステージ3以降） |
| 認証情報 | **出荷済み** | プロファイル、バインディング、Keychain、Credential Manager、Secret Service（Linux）、サービスマップ、1回使用入力、エンドポイント固定。平文`--credentials USER:PASS`はmasterで削除 |
| 世代 | **出荷済み** | `generation.json`レシートバージョン1/2、`--generation`、`--cached`、`--max-age-seconds`；パラメータ化MADQLドキュメント用のパラメータ宣言ダイジェストとキー付き値フィンガープリント |
| 更新のエンドポイント上書き | **出荷済み** | `--source`/`--host`/`--port`/`--database`は1回限りの接続を記述する。`--param`/`--params`は現代MADQLドキュメントで宣言されたパラメータをバインドする；保存済みの資格情報はエンドポイント不一致で引き続きフェイルクローズする |
| レイアウト、コンポジション、ジョブ、シェル、MCP | **一部出荷済み** | `layout`、`compose`、`labels`、`sources`、`diff`を出荷。`job`、`shell`、`mcp`はステージ3 |

**ステージ3C（masterで実装済み）。** 現代の候補2 MADQLプログラムは、正規化された`RptqMADQL*`テーブル、検証済みの正規テキスト/ダイジェスト、安定したブリッジIDを持つストアリビジョン5で永続化されます。それらを含むリポジトリはコンテナ1.1機能`madql-definition`と`query-composition`を宣言します。`madql save|emit|apply`、`check --for-save`、ドキュメントの`refresh`/`export`パラメータ、および`describe`/`query`/`validate`のMADQL分岐が実装されています。レガシー`MADQL 1;`編集プロファイルは変わらず、狭い境界のままです。パラメータ化された世代はレシートバージョン2を使用し、公開および固定/キャッシュ読み取りは平文の実行時値を保存せずに宣言ダイジェストとキー付きHMAC値フィンガープリントを検証します。

§1、§8、§12の測定値はステージ1以前の基準（`a84df882f`、その`CLI/Source`は安定`v0.8.0`タグと同一）を記述しています。ネイティブmacOS CLI、スタンドアロンMADQL実行、JSON出力、単発オーサリングが存在しないと述べている箇所では、上の状態表、インラインの取って代わられた注記、[`cli.md`](cli.html)がそれらに取って代わります。提案テキストは書き換えられていません。

以下の各主張は**出荷済み**、**提案**、**未解決**のいずれかで示します。インラインの**取って代わられた**（Superseded）注記は、現在のmasterが異なる形または予測より後に実装した元の提案テキストを示し、**基準**（Baseline）ラベルはステージ1以前の根拠を示します。

- **出荷済み**は、現在のmasterソースまたは現在のmasterバイナリの実行がそうしていることを意味します。別段の記述がない限り、ステージ1／2より前の安定`v0.8.0`リリースは記述しません。
- **提案**は、このドラフトが指定マイルストーン（§10。通常は最初の実用リリース）に課す要件です。取って代わられたと記されていない限り、現在のmasterやどのリリースでも実装されていません（例：ステージ3のジョブ、シェル、MCP、iOSアダプタ）。
- **未解決**はメンテナが下す製品または設計上の決定です。各項目は現在のmasterが決定をどこで解決したかを記録します。
- **取って代わられた**は設計記録のために残された歴史的提案テキストを示します。注記が現在のmasterが代わりに実装するもの（および該当する場合は安定`v0.8.0`がまだそうするもの）を述べます。

インターフェースは、ヘッドレス呼び出し元が完了しなければならない作業に対して評価します。つまり、アプリなしでレポートを開き、編集し、実行し、検査するスクリプトまたはビルドジョブです。この前提は出荷済みコマンドを変えません。インターフェースを評価する対象の作業を定めるものです。

---

**Stage 3Dの追加。** 複合クエリ（`UNION`、`UNION ALL`、`INTERSECT`、`EXCEPT`）、スカラー関数、`CAST`、`%`を使用するドキュメントは言語バージョン2を書き込み、`madql-extended`（`mad capabilities`に列挙）を宣言します。基本プログラムは`madql-definition`と言語バージョン1のままです。`mad credentials template DOC`はドキュメント更新が使う同じソース識別子（保存されたMADQLソースシンボルを含む）を導出し、`credentials add`と同様に明示的な`--transport`、`--server-name`、`--trust`、`--ca`オプションを受け付けます。`mad refresh`での呼び出しごとのトランスポートまたはエンドポイント上書きはセッション限定であり、世代を出版しません。

## 1. 現在存在するもの

**歴史的基準。** §1、§8、§12は`a84df882f`で測定した8コマンドCLIを記録し、そのコミットの`CLI/Source`は安定`v0.8.0`タグと一致します。現在のmasterのレジストリベース表面は[`cli.md`](cli.html)に文書化されています。JSON出力、ネイティブmacOS CLI、スタンドアロンMADQL実行、単発オーサリングが存在しないと述べる以下の記述は、上の状態表で取って代わられます。

### 1.1 単発バイナリ

基準では`mad <command> [options] <document.mad>`が8つのコマンドをディスパッチしました
（[`CLI/Source/main.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/main.m)、
`MADCLI.m`）。コマンドは最初の位置引数で、2番目はドキュメントでした。オプションはコマンドの前後どちらでも受け付け、`--name=value`の綴りも受け付けました。未知の`--`オプションはすべて使用法エラーでした（基準の`MADCLI.m:118-252`）。現在のmasterは[`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m)のレジストリを通じてコマンドを解析します。最長の登録パスがコマンドで、オプションは`--name value`または`--name=value`を取り、`--`がオプションを終了し、繰り返したスカラーオプションはエラーで、`--json`は§5.3のエンベロープを選びます。

| コマンド | **基準**の動作（`a84df882f`、`v0.8.0`と同じCLIソース） | 当時の機械出力 |
| --- | --- | --- |
| `inspect` | コンテナのみを読みます。フォーマット、メンバー、ジェネレータ、ストア、WAL、サムネイル、セクション／要素数、キャッシュの占有量。 | テキストのみ。 |
| `schema` | ドキュメント内の各`RptqDatabase`の取り込み済みスキーマをオフラインで出力します。コンポジションでは各ソースのスキーマを順に出力します。 | テキストのみ。 |
| `query` | ドキュメントの`mainQuery`が生成するSQLを出力します。コンポジションではデフォルトのソースクエリを解決し、コンポジションルートは解決しません（§1.4）。 | テキストのみ。 |
| `refresh` | ドキュメントを開き、接続し、（コンポジションまたは通常の）更新を実行し、結果をステージングして公開します。 | stderrへの要約。更新失敗時は終了4。 |
| `export` | ドキュメントを更新してから、`MADReportExporterRegistry`を通じて選択したフォーマットを書き出します。 | stdoutまたは`--out`へバイト。更新失敗時は終了4、エクスポート失敗時は5。 |
| `write` | ドキュメントをヘッドレスで再度開き、`.mad`コピーとして書き出します。編集は行いません。 | stderrへの要約。失敗時は終了5。 |
| `serve` | §1.3で説明する改行区切りJSONプロセス。基準では唯一のオーサリング表面でした。 | リクエストごとにstdoutへJSON応答を1つ。 |
| `version` | エンジン識別情報を出力します。`--json`は`protocolVersion`、`engineVersion`、`engineRevision`、`sourceCommit`、`sourceCommitShort`、`sourceDirty`、`capabilities`を出力します。 | `--json`でJSON。 |

**現在のmaster（ステージ2）：** すべてのコマンドがレジストリ項目で、§5.2のグローバルオプション、JSONエンベロープ、終了語彙を持ちます。`inspect`、`schema`、`describe`、`query`、`validate`、`refresh`、`result`、`export`、`write`がすべて`--json`をサポートします。`describe`と`inspect --json`はグラフと出力を公開します。ノード選択は2番目の`NODE`オペランドまたは`--query`/`--root`を使います。`query`は`mode`（`refresh`または`preview`）を報告します。`refresh --json`は`attempt`と`available`を報告します。`result`と`export --cached`/`--generation`は公開済みキャッシュをオフラインで読みます。`version --json`は`appVersion`、`commandContractVersion` 2、`madqlVersions` `[1]`、ステージ1／2のケイパビリティトークンを追加します。`serve`は唯一のオーサリング表面ではなくなり、単発オーサリングコマンドは[`cli.md`](cli.html) §3.10に文書化されています。

**データ順とレンダリング順。** データ結果——`node-result`、CSV、JSON、`mad result`読み取り——はクエリのコンパイル済み列エイリアス順（`MADQuerySelectExpressionActiveFields.m`）に従います。同じ順が生成SQLと行キャッシュスキーマだからです。レンダリングされたレポートは代わりにレイアウトの要素順に従います。2つは独立で一致する必要はありません。Salesフィクスチャのデータ行は`amount, id, label`で、レンダリングされたテーブルは`id, label, amount`です。これは`CLI/Tests/run-sales-first-report-tests.sh`に記録された出荷契約です。スタンドアロン`mad run`は明示的な出力順に従い、`madql save`はその順でデフォルトテーブルレイアウトを生成します。**ステージ3Cの更新：** 現代のリビジョン5ドキュメントは明示的な順序付き公開出力を永続化するため、その結果列は書かれた射影順に従います。レガシー`MADQL 1;`の保存リーフは、コンパイル済みアクティブフィールド順として`amount, id, label`のままで、生成レイアウトは`id, label, amount`です。

基準の終了コードは[`MADCLI.h:13-20`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.h)でした。0は成功、1は使用法、2はドキュメントを読めない、3はデータベースに到達できない（serveの接続メソッドのみ）、4は単発の更新／クエリ失敗、5はエクスポートまたは書き込みの失敗です。単発の`refresh`は、認証情報の欠落や到達不能なサーバーを含め、*すべての*更新失敗を4として報告しました（`v0.8.0`の`CLI/Source/MADCLIRefresh.m`）。コード3は単発経路では使われませんでした。**masterで取って代わられた：** レジストリディスパッチャは[`CLI/Source/Core/MADCLIKit.h`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIKit.h)のより広い終了語彙を使います：0〜9、`diff --exit-code`用の10、キャンセル用の130（§5.2）。コード6、7、8は割り当て済みで予約ではありません。`serve`はJSONエラーオブジェクト内で基準の0〜5エラーコードを保ちます。

基準では`mad export`が常に先に更新したため、ソースに接触せずに前回公開されたキャッシュをレンダリングする方法はありませんでした（`v0.8.0`の`CLI/Source/MADCLIExport.m`）。これは§4.4で重要でした。**masterで取って代わられた：** `mad export --cached`と`--generation`は接続せずに公開キャッシュをレンダリングし、`mad result`はオフラインで読みます。エクスポーターの検索は現在[`CLI/Source/Commands/MADCLIReportCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIReportCommands.m)にあります。

### 1.2 キャッシュは外部にあり、ステージングされ、公開される

更新はライブテーブルをその場で上書きしません。`beginRefreshResultWithError:`は新しいステージング世代を開き、`publishPendingResultWithError:`がそのコミットポイントでのみそれを公開済み結果にします（[`MADHeadlessDocument.m:565-625`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADHeadlessDocument.m)）。失敗した更新は以前の公開済み結果を使用可能なまま残します。行が0件の成功した更新は、ステージングされた結果（空でもよい）を公開し、以前の結果を置き換えます。キャッシュディレクトリはドキュメントの正規パスをキーにするため（[`MADDocumentStore.m:57-66`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentStore.m)）、新しいパスに書き出したドキュメントはキャッシュなしで始まります。

### 1.3 `mad serve`が出荷済みのオーサリングインターフェース

`mad serve`は1行につき1つのJSONリクエストを読み、1行につき1つの応答を書き出します。これはWindows WPFシェルが使う契約です。[`docs/developers/build/windows.md`](build/windows.html)§6dがワイヤ形状とメソッド表を記録し、[`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py)が端から端まで検証します。メソッドは7つのグループに分かれます（リカバリグループはmasterの追加で、基準には6つありました）。

| グループ | **出荷済み**のメソッド |
| --- | --- |
| セッション | `open`、`create`、`create-empty`、`shutdown`、`engine-info`、`document-info` |
| リカバリ | `recovery-list`、`recovery-checkpoint`、`recovery-discard`、`recovery-close`、`recovery-recover`、`recovery-adopt`（masterで追加） |
| 接続 | `test-connection`、`connection`、`apply-connection`（任意の`query`） |
| クエリ定義 | `query`、`query-model`、`add-table`、`remove-table`、`add-link`、`set-link-type`、`swap-link`、`delete-link`、`add-predicate`、`remove-predicate`、`add-group`、`remove-group`、`validate-sql`、`apply-sql` |
| レイアウト | `layout-model`、`add-element`、`remove-elements`、`duplicate-elements`、`move-elements`、`set-element-geometry`、`set-element-content`、`set-element-typography`、`set-element-box-model`、`set-section`、`set-paper-size`、`barcode-types` |
| コンポジション | `add-root`、`add-source`、`add-upstream`、`import-child`、`convert`、`set-root-outputs` |
| データと出力 | `refresh`（任意の`rows`、`credentials`、`sourceCredentials`）、`node-result`（任意の`query`、`summary`）、`export`（任意の`path`、`query`、`generation`）、`write` |

`export`は供給された`generation`をヒントではなくレビュー済みの同一性として扱います。要求されたノードの世代を名指す空でない文字列でなければならず、利用不可または別ノードのトークンはデータや出力先の変更なしに失敗します。キーを省略すれば通常のエクスポート意味論のままです。ファイルエクスポートは出力先の隣にステージングされ、成功時のみ所定の位置へ移されます。

メソッド定数は[`MADCLIServe.m:129-180`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m)にあり、ディスパッチャは`MADCLIServe.m:4386-4505`にあります。その背後の操作は、MacとWindowsのデザイナが呼ぶのと同じファクトリと`MADSQLQueryDocument`ヘルパーです。`add-table`は`-addSchemaTableToQuery:`を写し、`apply-sql`は`MADSQLParser`→`MADSQLStatementResolver`→`MADSQLQueryCompiler`を実行し、`layout-model`はDesignerが編集するクエリスコープのレイアウトを読みます。当初のドラフトは、**エージェントが`serve`のJSONを話すことで、基準の`mad`バイナリを通じてすでに実質的なオーサリングを行えた**ことを過小評価していました。**masterで取って代わられた：** 同じエンジン操作は単発オーサリングコマンド（`create`、`madql save`/`emit`/`apply`、`layout ...`、`labels ...`、`sources ...`、`compose ...`、`diff`）からも到達でき、[`cli.md`](cli.html) §3.10に文書化されています。`serve`はアプリが使う長期セッション境界のままで、リカバリライフサイクルと世代フィールドを追加します。

`mad serve`はステートフルです。`create`と`create-empty`が初期ドキュメントを書き、その後はすべての変更が開いているドキュメントを編集します。`write`まで何も再びディスクに到達しません。あるプロセスで編集し、別のプロセスで単発の動詞を実行する呼び出し元は、先に`write`しなければなりません。

**各インターフェースがどこで十分になるか。** 基準では`mad serve`がすべてのオーサリング手順に十分で、単発動詞はそうではありませんでした。M1aはオーサリングを追加せずにディスカバリ、更新／結果、認証情報、レイアウト検査をシェルから十分にしました。M1bはMADQLクエリ編集を追加しました。M2は単発の作成、レイアウト適用、コンポジションの便宜を追加しました。§4.1は同じChinookの例を各時点でたどります。マイルストーン表は§10にあります。**masterで取って代わられた：** M1a/M1b/M2の単発動詞はステージ1／2で編集プロファイル内に実装され、スタンドアロンMADQL実行は実験的に実装されています。`mad serve`はアプリと増分編集のための長期セッション境界のままです。元のマイルストーン叙述は保持されています。

### 1.4 基準のディスカバリと出力のギャップ

各項目は基準の限界（`a84df882f` / `v0.8.0`）を記録し、現在のmaster状態で閉じます。

- **基準：** `version --json`にはコマンド契約または言語のバージョンがありませんでした。**masterで取って代わられた：** `version --json`は`commandContractVersion` 2、`madqlVersions` `[1]`、`appVersion`、および`madql-standalone-1`、`madql-core-1`、`inspect-json`、`result`、`credentials-v2`、`row-output`、`localization`、`generation-pin`を含むケイパビリティトークンを報告します。
- **基準：** `--json`を尊重するのは`version`だけでした。他のコマンドはフラグを受け付けて無視しました。**masterで取って代わられた：** すべてのコマンドが§5.3のエンベロープで`--json`を尊重します。ただし`help`、`completion`、`serve`は`--json`を`E_USAGE`で拒否します（`help`はテキストを書き、`completion`はスクリプトを書き、`serve`はセッションプロトコルのためにstdoutを所有します）。また`version`も例外で、エンベロープではなく裸の識別オブジェクトを書きます（§5.3参照）。
- **基準：** `inspect`はコンテナの件数を報告しましたが、クエリグラフ、ソース一覧、出力、レイアウトは報告しませんでした。**masterで取って代わられた：** `inspect --json`はドキュメント種別、ルート、フラグ／名前／ドライバ／リーフエンドポイント／`endpointSHA256`／コンポジション入力／出力キーを持つ各クエリ、セクション／要素数、キャッシュ利用可能性を報告します。レイアウト自体は`describe`/`layout emit`で読みます。
- **基準：** `schema`はソーススキーマを出力しましたが、どのクエリがどのソースを使うかは出力しませんでした。**masterで取って代わられた：** `schema --json`は取り込み済みスキーマを報告し、`describe --json`はノードのドライバ、テーブル、フィールド、列、出力キー、クエリメタデータを報告し、`inspect --json`はクエリの所属を列挙します。
- **基準：** コンポジションに対する`query`は最初のソースクエリのSQLを出力しました（`Samples/Reports/Chinook-Composition.mad`で検証済み）。`serve`の`query`はコンポジションルートに対して`""`を返し、どちらもルートの定義を報告しませんでした。**masterで取って代わられた：** `query`はノード（`NODE`、`--query`、`--root`）を受け付け、コンポジションノードの`inputs`と`graph`を出力し（`sql`は空）、`mode`（`refresh`、または`--preview`で`preview`）を報告します。
- **基準：** `refresh`には機械可読な行数、経過時間、失敗ソースオブジェクトがありませんでした。**masterで取って代わられた：** `refresh --json`は`attempt`（`status`、`rowCount`、`elapsed`）、`available`（`generation`、`rowCount`、`publishedAt`）、`published`、失敗時はソースとフェーズを名指すエラーオブジェクトを報告します。[`cli.md`](cli.html) §3.3を参照してください。
- **基準：** `export`はノードを選択できませんでした。`serve`の`export`は選択できました。**masterで取って代わられた：** `export`はノード、`--cached`、`--generation`を受け付け、接続せずに公開済み結果をレンダリングし、`refresh`と同じセッション限定のエンドポイント上書きを取ります。
- **基準：** `write`はドキュメントをコピーし、別のプロセスによる編集を保存できませんでした。**現在のmaster：** `write`は依然として往復コピーで、別のプロセスの編集を保存しません。単発の編集は`madql apply`、`layout apply`、`sources apply`、`compose build`、`create`によって新しいドキュメントに書かれます（その場での編集は提供されません）。

公開CLIガイド[`docs/developers/cli.md`](cli.html)§1はかつて、CLIが「ドキュメントを設計しない」と述べていました。これは基準の`mad serve`についても誤りで、現在のmasterの単発オーサリングコマンドについても誤りです。出荷済みガイドはレポート動詞とオーサリングコマンドおよび`serve`を区別します。このドラフトは残りの段階のための設計記録と前方契約のままです。

---

## 2. このドラフトが変えるもの、変えないもの

**状態注記。** 現在のmasterは単一のオーサリングエンジン、追加的なディスカバリメンバー、単発表面のほとんどをステージ1／2で実装しましたが、以下のすべての互換性詳細ではありません。インライン注記が相違を述べ、安定`v0.8.0`リリースはこれらの変更より前です。

**提案、中心となる規則。** コマンドインターフェースには1つのオーサリングエンジンと3つの表面があります。

1. 出荷済みの単発動詞。動作する場所では変更しません。
2. 出荷済みの`mad serve` JSONプロトコル。安定した機械表面として文書化します。
3. 同じエンジン操作をシェルに優しい形式へ射影する新しい単発動詞。クエリグラフの`mad madql`、レイアウト交換の`mad layout`、作成の`mad create`、無人実行の`mad credentials`です。

新しい動詞は、クエリ編集、レイアウト変更、保存、更新、エクスポートの2つ目の実装を含んではなりません。それぞれが`serve`の呼ぶ同じエンジン関数を呼ばなければなりません。`serve`ハンドラが現在インラインでロジックを所有している場合、そのロジックは共有エンジンエントリポイントへ移り、両方の表面がそれを呼びます。

**masterで取って代わられた／実装済み：** 共有レジストリベースのディスパッチャと単発コマンド（`create`、`madql`、`layout`、`labels`、`sources`、`compose`、`diff`、認証情報）は実装済みです。`mad credentials`は§4.4で概説したファイルベースのバインディングではなく、ネイティブプロファイル／サービスマップ／1回使用入力として出荷されました。元の規則テキストは保持されています。

**提案、互換性——masterで取って代わられた。** ドラフトは8つの基準コマンドの寛容な旧パーサーを保ち、§5の厳格な規則を新しいコマンドにのみ適用しました。ステージ1／2は旧パーサーを単一のレジストリパーサーに置き換えました：7つの元のレポート動詞を含むすべてのコマンドが、繰り返したスカラーオプション、未知のオプション、値の欠落したオプションを使用法エラーとして拒否し、`--`によるオプション終端を受け付け、§5.2の終了語彙を報告します。`--name=value`、`--format`、`--out`は文書化された場所で依然として受け付けます（`-o`/`-f`エイリアス付き）が、平文`--credentials USER:PASS`はmasterで削除されました。安定`v0.8.0`リリースは依然として古い寛容パーサーを持ちます。

**提案、追加的なディスカバリ——masterで実装済み。** `mad version --json`は`commandContractVersion` 2（ドラフトは1を予測）、`madqlVersions` `[1]`、`appVersion`、`madql-core-1`を含むケイパビリティトークンを報告します。以下のJSONは初期のバージョン1提案で、歴史として保持されています。古いエンジンはメンバーを省略します。

```json
{
  "commandContractVersion": 1,
  "madqlVersions": [1],
  "capabilities": ["open", "describe", "query", "refresh", "export", "write",
                   "query-model", "layout-model", "sql-entry", "node-result",
                   "engine-info", "query-composition", "madql-core-1"]
}
```

`commandContractVersion`はこのファイルのコマンドと出力の契約をバージョン管理し、エンジンやドキュメントフォーマットではありません。`madqlVersions`はこのビルドが解析できるプログラムのバージョンを名指しします。`madql-core-1`は、必須のMADQLチェックと編集が`madql-spec.md`§7のコーパスに合格することを広告します。プログラム内のバージョントークンはエンジンのものではなく言語のものです。

**未解決——masterで解決済み。** `version --json`では、既存のケイパビリティ配列が`madqlVersions`と並んで言語トークン（`madql-standalone-1`、`madql-core-1`）を運びます。`grammarProfiles`は`version --json`ではなく`mad capabilities --json`が出力し、`standalone-1`と`document-1`を列挙します。そこでは`parameters`が宣言パラメータのサポートを報告します。別個の`languages`オブジェクトを導入するのではなく、配列を保ってそこへ`madql-core-1`を追加するという基準の推奨が出荷されました。**ステージ3C：** ケイパビリティ配列は、ビルドがリビジョン5ドキュメントを理解する場合、`query-composition`と並んで`madql-definition`も運びます。

**非目標。** このドラフトは、2つ目のクエリ言語（MADQLは対になるファイルにあります）、2つ目のSQLコンパイラ（既存の`MADSQLParser`経路を再利用します）、2つ目のレイアウトモデル（`layout-model`がモデルです）、エンジン内の認証情報ストア、フェデレーションエンジンを追加しません。`.mad`フォーマットやストアリビジョンも変更しません。**ステージ3Cで取って代わられた：** `.mad`フォーマットとストアリビジョンは現代MADQLドキュメント向けに変更されました——`requirements.plist`機能`madql-definition`（`query-composition`と並ぶ）を持つコンテナ1.1、正規化された`RptqMADQL*`拡張を持つストアリビジョン5、パラメータ化公開用のレシートバージョン2です。元の文はドラフトのスコープ記述として保持されます。

---

## 3. 提案する単発表面

**状態注記。** この表面のほとんどのコマンドはmasterのステージ1／2（M1a、M1b、M2）で出荷され、相違は以下に記され[`cli.md`](cli.html)に文書化されています。構文ブロックは元の提案で、出荷済みオプションセットではありません。設計記録として扱ってください。

新しいコマンドは、操作対象によってグループ化します。それぞれが`serve`メソッドまたはエンジン呼び出しの射影です。対応は§3.2にあります。

```
mad create   DOC --driver TOKEN (--file PATH | --host H --port N --database D)
             [--server INSTANCE] [--credentials USER:PASS] [--json]
mad describe DOC [--query ID] [--json]
mad inspect  DOC [--json]
mad query    DOC [--query ID] [--json]
mad refresh  DOC [--query ID] [--json]
             [--credentials USER:PASS | --credentials-file FILE]
             [--rows N] [--host H] [--port N] [--database D] [--source ID]
mad result   DOC [--query ID] [--json]
mad export   DOC --format NAME [--query ID] [--out PATH] [--deterministic]
mad write    DOC --out PATH [--reproducible]                    # unchanged
mad madql    run   PROGRAM [--bindings FILE] [--credentials-file FILE]
                   [--against DOC] [--format json|csv|text] [--out PATH] [--json]
             save  PROGRAM --out NEW.mad [--bindings FILE]          # shipped on master (experimental; editing profile)
             check PROGRAM [--against BASE | --bindings FILE] [--json]
             emit  BASE [--out PATH]
             apply PROGRAM --against BASE --out NEW [--json]
mad layout   emit  DOC [--query ID] [--out PATH]                # M1a; shipped on master
             check LAYOUT --against DOC [--query ID] [--json]   # M2; shipped on master
             apply LAYOUT --against DOC [--query ID] --out NEW  # M2; shipped on master
mad credentials add --file FILE DOC --source ID --credentials USER:PASS
                list --file FILE DOC [--json]
                remove --file FILE DOC --source ID
mad serve    [--verbose]                                        # unchanged
mad version  [--json]                                           # extended
```

`DOC`と`BASE`はパスです。`PROGRAM`は標準入力の場合は`-`です。`emit`では、`--out -`または`--out`なしが標準出力を選びます。空白を含むパスは1つのargv要素です。ツールはグロブ展開を行いません。

**masterで出荷済み：** M1a/M1b/M2コマンドは[`cli.md`](cli.html) §3.10のオプションセットとエンベロープで実装されています。上の構文は元の提案です。特に、出荷済みの`create`形式は`NEW (--empty | --driver TOKEN [connection])`で、認証情報ファミリーはネイティブプロファイル／サービスマップと1回使用入力を使い（`--credentials-file`や`--credentials USER:PASS`はなし）、`madql save`は`--bindings`に加えてスキーマスナップショットまたはライブカタログを要求します。**ステージ3C：** `madql save|emit|apply`は現代の候補2プログラムを受け付け、リビジョン5ドキュメントを永続化/読み取り/更新します。`check --for-save`は`--bindings`に加えて`--live`または`--snapshot`を要求し、レガシープログラムと同様に現代プログラムも検証します。`refresh`とライブ`export`は現代MADQLドキュメント向けに繰り返し指定可能な`--param NAME=JSON`と`--params FILE`を受け付けます。`result`とキャッシュされたエクスポートは、パラメータ化された生成レシートを呼び出し元の有効なパラメータ値に対して検証します。

`mad madql run`はスタンドアロンワークフローです。呼び出し元がバインドしたソースに対してプログラムを実行し、表形式の結果を返します。`.mad`は必要ありません。`mad madql apply`は既存ドキュメント編集ワークフローです。述語と並べ替えをベースドキュメント内で置き換え、レイアウト、フィールド同一性、周囲の状態を保持し、構造変更（テーブル、エイリアス、結合、出力バインディング）を`E_UNSUPPORTED`で拒否します（不完全なリーフ射影は`E_UNREPRESENTABLE`）。`run`の`--against DOC`は任意で、ドキュメントのソースからソース名を解決します。必須ではありません。**masterで取って代わられた：** `madql save`はスタンドアロンプログラムから新しい`.mad`ドキュメントへの橋渡しとして出荷されます。現代の候補2プログラムは明示的な公開出力、式、`WITH`リレーション、結合、グループ化、パラメータを持つリビジョン5ドキュメントとして永続化され、レガシー`MADQL 1;`プログラムは狭い編集プロファイルを保ちます。`--bindings`とスキーマスナップショット（`--snapshot`）またはライブキャプチャを要求し、表現不可能な形状を書き込み前に`E_UNREPRESENTABLE`で拒否し、既存の出力先を置き換えません（`E_CONFLICT`）。元のドラフトは`save`を将来の橋渡しとして扱っていました。[`cli.md`](cli.html) §3.10–3.12と[`madql-spec.md`](madql-spec.html)を参照してください。

### 3.1 各リリースが何を十分にするか

| インターフェース | 何に対して十分か | Chinookの例 |
| --- | --- | --- |
| 今日：`mad serve` | あらゆるオーサリングと操作の手順。単発動詞は読み取り、実行、コピーのみ | 作成し、テーブルと結合を追加し、ラベルとデータフィールドをオーサリングし、更新し、エクスポートし、保存する |
| 今日：単発 | `inspect`、`schema`、`query`、`refresh`、`export`、`write` | 保存済みドキュメントを読み、更新し、CSVをエクスポートする |
| M1a：単発のディスカバリと操作 | `inspect`／`describe`／`query`／`refresh`／`result`のJSON、`layout emit`、認証情報ファイル | 保存済みグラフを発見し、バインディングで更新し、前回の結果を読み、レイアウトをemitする |
| M1b：単発のクエリテキスト（編集） | 既存グラフに対する`mad madql check`／`emit`／`apply` | レイアウトに触れずに述語または結合を変更する |
| スタンドアロン実行（masterで出荷、実験的） | バインディングと認証情報を持つ`mad madql run`。`.mad`なし | レポートなしでbillingとledgerを結合する |
| M2：単発のオーサリング | `mad create`、`layout check`／`apply`、コンポジション動詞、`export --query` | 空のディレクトリから作成し、クエリとレイアウトを適用し、ノードをエクスポートする |

**masterの状態：** 元の`Today`基準を除くすべての行が実装済み（M1a、M1b、スタンドアロン実行、M2）か、M3で部分的に実装済みです（ネイティブmacOS CLIは出荷済み、iOSアダプタは提案）。ステージ3のジョブ、シェル、MCPは未実装のままです。表はマイルストーン計画を保持します。

**M1aはレイアウトまたはコンポジションの2つ目のオーサリング経路を追加しません。** それらの作業はすでに`mad serve`を通じて実行されます。M1aはディスカバリ、更新／結果、認証情報、レイアウト検査を追加します。M1bはMADQLクエリ編集を追加します。M2は`mad create`、`mad layout apply`、コンポジションの便宜を追加します。M3はネイティブmacOSバイナリ（masterで出荷済み）とiOSアダプタ（依然提案）を追加します。

### 3.2 出荷済みエンジンへのマッピング

| 新しいコマンド | 再利用する**出荷済み**の接点 | 新しいエンジン作業 |
| --- | --- | --- |
| `mad create` | `serve`の`create`、`MADHeadlessDocument createDocumentAtURL:withDatabaseConnection:credentials:error:` | ハンドラの抽出以外はなし |
| `mad describe` | `serve`の`describe`、`MADCLIServeColumns`／`MADCLIServeTables` | クエリスコープのdescribeはすでに存在 |
| `mad inspect --json` | `inspect`のコンテナリーダー、`serve`の`document-info`、`RptqDocument`読み取りモデル | 既存の読み取りのJSON射影 |
| `mad query --query ID` | `serve`の`query`、`MADQueryFull` | `mainQuery`ではなく選択したクエリを解決 |
| `mad refresh --json` | `serve`の`refresh`、`MADOperationRefresh`／`MADOperationRefreshComposed` | 行数とソース状態を持つ結果オブジェクト |
| `mad result` | `serve`の`node-result`、`MADDocumentDataProtocol` | 更新せずに公開済みキャッシュを読む |
| `mad export --query ID` | `serve`の`export`、`MADReportExporterRegistry` | 単発の配線のみ |
| `mad madql run` | `MADQueryFull`とデータベースドライバ。ドキュメントなし | ドキュメントなしの実行器、ソースバインディング／認可、結果オブジェクト |
| `mad madql check`／`emit`／`apply` | SELECT本体には`MADSQLParser`／`MADSQLStatementResolver`、編集プログラムには`Rptq`グラフ | プログラムパーサー、エミッタ、グラフ差分、ステージング適用（`madql-spec.md`§2と§6を参照） |
| `mad madql save`（masterで出荷、実験的） | ストア書き込みとid割り当て。編集プロファイルの下方変換 | 狭いプロファイル：リーフごとに1テーブル、すべての保存フィールドを射影、生成テーブルレイアウト。集計、`GROUP BY`、複数並べ替え、複数テーブルリーフを`E_UNREPRESENTABLE`で拒否 |
| `mad layout` | `serve`の`layout-model`と9つの変更 | 正規JSONエミッタ、ステージングされ競合を検査する適用器 |
| `mad credentials` | `docs/developers/data-sources.md`§3.3と§3.5 | バインディングファイルとエンドポイント検証器。エンジンストアなし |

**masterで取って代わられた：** 上のマッピングは注記のとおりステージ1／2で実装されています。「新しいエンジン作業」列は提案が期待したものを記録し、残りの作業ではありません。レガシー編集プロファイルは`madql save`、`madql emit`、`madql apply`、`check --for-save`で共有され、[`CLI/Source/Authoring/MADCLIEditingProfile.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLIEditingProfile.m)にあります。レガシープロファイルは意図的に狭いです：リーフは1つのテーブルを読みすべての保存フィールドを射影し（任意の述語と最大1つの並べ替え付き）、コンポジションクエリは保存クエリを等値結合し、名前付き出力キーを射影し、述語と最大1つの並べ替えを持てます。集計、`GROUP BY`、複数の並べ替え、複数テーブルリーフ、リーフ出力別名は1バイトも書かれる前に`E_UNREPRESENTABLE`で拒否されます。レガシー`madql apply`は述語と並べ替えのみを置き換え、構造変更は`E_UNSUPPORTED`、欠落フィールドバインディングは`E_BINDING`で拒否されます。**ステージ3C：** 現代の候補2プログラムは代わりに`MAD/Source/MADQL/MADQLDocumentPersistence`、`MADQLDocumentAuthoring`、`MADQLDocumentRefresh`とリビジョン5ストア拡張を使います。`save`はコンテナ1.1リビジョン5ドキュメントを作成し、`emit`は保存されたダイジェストに対して検証された正規テキストを再生成し、`apply`は互換性のある編集に対してレイアウト/フィールドIDを保持します。[`cli.md`](cli.html) §3.12と[`madql-spec.md`](madql-spec.html)を参照してください。

---

## 4. シナリオ

各シナリオは作業を名指しし、`a84df882f`/`v0.8.0`で記録した**基準の出荷済み**手順、次に**提案**の単発形式、次に基準で記録したギャップを示します。基準の手順は§12がそう述べる場所で実行しました。現在のmasterではM1a/M1b/M2の単発コマンドとスタンドアロンMADQLは実験的に（ステージ1／2）実装され、以下と[`cli.md`](cli.html)に記された編集プロファイル制限があります。元の提案手順は設計記録として保持され、未実装だという記述ではありません。ステージ3のジョブ、シェル、MCP、iOSアダプタは未実装のままです。

### 4.1 空のディレクトリから完成したレポートまで

**作業。** ソースのスキーマを発見し、レポートを作成し、そのクエリを定義し、基本レイアウトを設計し、更新し、結果を検査し、完成したレポートをエクスポートします。

**基準で出荷済み。** `mad serve`はすでにこの作業を完了します。以下の手順は`Samples/Reports/chinook.sqlite3`に対する実行から要約したものです。括弧内の結果は実際のものです。

```jsonc
{"method":"create","params":{"path":"/tmp/fresh.mad","driver":"sqlite3",
                             "file":".../chinook.sqlite3"}}
// {"handle":0,"filename":"fresh.mad","driver":"Sqlite 3"}

{"method":"describe","params":{"handle":0}}
// {"driver":"sqlite3","columns":[],"tables":[{"name":"Album",...},...]}

{"method":"add-table","params":{"handle":0,"table":"Artist"}}
{"method":"add-table","params":{"handle":0,"table":"Album"}}
{"method":"add-link","params":{"handle":0,"leftField":5,"rightField":1}}
{"method":"set-link-type","params":{"handle":0,"link":1,"type":4}}   // left outer
{"method":"layout-model","params":{"handle":0}}
// {"paperSize":0,"sections":[{"id":5,"title":"Report Detail",...}],"elements":[],...}

{"method":"add-element","params":{"handle":0,"section":1,"kind":"label"}}
{"method":"set-element-content","params":{"handle":0,"element":2,
                                          "content":{"text":"Album List"}}}
{"method":"add-element","params":{"handle":0,"section":5,"kind":"data-field","x":0,"y":0}}
{"method":"set-element-content","params":{"handle":0,"element":3,
                                          "content":{"field":4}}}    // Album.Title
{"method":"set-element-geometry","params":{"handle":0,"elements":[3],
                                            "x":0,"y":0,"w":160,"h":20}}
// Two more data fields were added and bound to Artist.Name and Album.ArtistId;
// the three fields plus the join make four active columns.
{"method":"refresh","params":{"handle":0}}
// {"elapsed":0.055,"rowCount":347,"published":true,"generation":"G2"}

{"method":"node-result","params":{"handle":0}}
// {"rowCount":347,"columns":[...],"rows":[[1,"For Those...",1,"AC/DC"],...],
//  "generation":"G2","publishedAt":"2026-12-13T22:58:40Z"}

{"method":"export","params":{"handle":0,"format":"json","path":"/tmp/out.json",
                             "deterministic":true}}
// {"path":"/tmp/out.json","format":"json","bytes":59274}
{"method":"write","params":{"handle":0,"out":"/tmp/fresh.mad"}}
```

レポートの参照がフィールドをアクティブにします。クエリテーブルはスキーマフィールドごとに1つの`RptqQueryField`を持ちますが、生成されるSELECTはレポートの要素、リンク、グループが参照するフィールドです（[`MADQueryActiveQueryFields.m:37-97`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryActiveQueryFields.m)）。上の実行では、データフィールド要素と結合が4つの列を生成しました。テーブルだけを追加した場合、レポートが選択しないクエリになっていたでしょう。

#### 4.1.1 保存されたレポートはまだ設計されたフィールドと配置を持っているか？

行数とCSVは**データ結果**を証明します。保存された**レイアウト**を証明するものではありません。レイアウトは、クエリスコープのレイアウトモデルとレンダリングされたページウォークによって、再度開く前後で比較して証明します。

- レイアウトモデル（`serve`の`layout-model`、またはmasterで出荷済みの`mad layout emit`）は、すべてのセクションと要素を、そのフィールドバインディング（`field`）、セクション（`section`）、フレーム（`x`、`y`、`w`、`h`）、タイポグラフィ、用紙サイズとともに与えます。接続は不要です。
- `export --format json-report`はページウォークを与えます。`report.pages[].sections[].rows[].lines[]`で、各ラインの`kind`、`frame`、解決済み`text`を持ちます。フィールドがページに到達してレンダリングされたことを証明します。更新するため、到達可能なソースまたは公開済みキャッシュが必要です。masterでは`export --cached`が接続せずに公開済みキャッシュをレンダリングし、`mad result`（またはインプロセスの`node-result`）がオフラインで読みます。
- 書き出したドキュメントを新しいプロセスで再度開き、両方を繰り返します。レイアウトモデルは同一であるべきで、ページウォークは同じセクション、フレーム、テキストを持つべきです。キャッシュ世代は異なってもかまいません。キャッシュではなくレイアウトとレポートを比較してください。

今日`serve`を通じたチェックは次のとおりです。

```jsonc
{"method":"open","params":{"path":"/tmp/fresh.mad"}}
{"method":"layout-model","params":{"handle":0}}
{"method":"export","params":{"handle":0,"format":"json-report","path":"/tmp/fresh.report.json"}}
```

コンポジションでは、`layout-model`に`query`を渡し、`query`とノードスコープのフォーマット（出荷済み契約では`json-report`はルート専用です）で`export`を使ってください。アサーションは具体的です。Report Detailがまだラベル「Album List」を持ち、データフィールドがまだ`Album.Title`、`Artist.Name`、`Album.ArtistId`にバインドされ、フレームがまだオーサリングされた`x`／`y`／`w`／`h`であり、ページウォークがまだアルバムタイトルとアーティスト名を解決することです。Chinookの実行では、それらのフィールドが4つの列と347行を生成しました。レイアウトチェックは、4つの列がまだ設計どおりに配置されていることを証明するものです。

**提案、M1a。** この作業に新しいオーサリング動詞は不要です。`mad serve`がオーサリングの答えのままです。ディスカバリとレイアウト検査がJSONリクエストを必要としないよう、`mad describe`と`mad layout emit`を追加します。M2が`mad create`を追加します。テキスト表面が着地するまで、クエリとレイアウトのオーサリングは`serve`に任せます。

**masterで取って代わられた：** `mad describe`、`mad layout emit`、`mad create`はステージ1／2で出荷されました。M1a/M2ラベルは元の計画を記録します。

**提案、M2。** テキストのみのパイプライン：

```sh
mad create report.mad --driver sqlite3 --file ./chinook.sqlite3
mad describe report.mad --json
mad madql apply query.madql --against report.mad --out report-query.mad
mad layout apply layout.json --against report-query.mad --out report-designed.mad
mad refresh report-designed.mad --json
mad export report-designed.mad --format pdf --out report.pdf
```

**masterで取って代わられた：** このパイプラインは編集プロファイル内で実装されています（例：`mad create`、`mad describe`、`mad madql apply`、`mad layout apply`、`mad refresh`、`mad export`）。編集プロファイル外のプログラム（集計、`GROUP BY`、複数の並べ替え、複数テーブルリーフ）は書き込み前に`E_UNREPRESENTABLE`で拒否されます。

**基準のギャップとmaster状態。** (a) **基準：** 単発表面は作成も編集もできませんでした。**masterで取って代わられた**（編集プロファイル内のオーサリング：`create`、`madql save/emit/apply`、`layout init/emit/check/apply/verify/preview/kinds`、`sources ...`、`labels ...`、`compose init/check/build`、`diff`）。入力ドキュメントのその場での編集は依然として提供されません。(b) **基準：** `add-element`は6種類——静的ラベル、データフィールド、集計、画像、線、バーコード——を扱い、ドキュメントモデルが宣言するグループキー、チャート、数式、集計関数リスト、空白、ラベルリンクの種類は扱いませんでした（[`MADDocumentObjectType.h:14-25`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentObjectType.h)）。**現在のmaster：** `layout kinds --json`は`static-label`、`line`、`data-field`、`aggregate`、`barcode`、`image`、`group-key`の作成／編集／レンダリングサポートを報告します。`formula`、`chart`、`label-link`はemit専用で（作成、編集、プレビュー、レンダリングされません）、集計関数リストと空白要素は交換モデルでサポートされません。`serve`の`add-element`は依然として6つの基準種別のみを受け付けます。(c) レイアウトモデルv1は要素の`row`番号を記録しますが、`layout apply`は要素をセクションの最初の行に付け、行配列を公開しません。バンドへの行追加は依然としてサポートされません。(d) セクション配置とレイアウト順以外にzオーダーのプリミティブは依然としてありません。(e) **masterで部分的に取って代わられた：** `layout check`はモデルをオフラインで検証し、`layout verify`は公開済み世代をたどってページ外や空の要素などのレンダリング欠陥を報告し、`mad diff --scope layout`はレイアウトを意味で比較します。レンダリングされたページウォークを証明するのは`export --format json-report`のみです（§7）。

**最初のリリースか後か。** `mad create`と`mad describe`はステージ1／2で出荷されました。欠けている要素種別と行のオーサリングは、製品が必要とする順に将来の作業のままです。チャート要素、数式要素、ラベルリンク要素はそれぞれ、serveの腕だけでなくレンダラー／編集契約とデザイナ表面を必要とします（グループキーは今やレイアウトモデルでレンダリングされます。数式、チャート、ラベルリンクはemit専用のままです）。§7の受け入れテストが合格するまで「レイアウトの同等性」を主張しないでください。

### 4.2 既存のドキュメントを開き、発見し、1つを変更し、残りが生き残ったことを証明する

**作業。** `.mad`を開き、その内容とケイパビリティを発見し、的を絞った変更を行い、保存し、無関係なレポート内容が生き残ったことを検証します。

**基準で出荷済み。** `mad inspect`はコンテナを報告し、`mad schema`は各ソースのスキーマを報告し、`mad query`は生成された1つの文を報告し、`mad serve`は定義を報告します。

```jsonc
{"method":"open","params":{"path":"Samples/Reports/Chinook-Composition.mad"}}
{"method":"document-info","params":{"handle":0}}
// {"composed":true,"rootQuery":1,"queries":[
//   {"id":1,"name":"Result","isRoot":true,"isComposing":true},
//   {"id":2,"name":"Albums","isRoot":false,"isComposing":false,
//    "connection":{"driver":"sqlite3","file":".../chinook.sqlite3",...}}, ...]}

{"method":"query-model","params":{"handle":0,"query":1}}
// {"isRoot":1,"isComposing":true,"tables":[
//   {"name":"Albums","upstreamQuery":2,"fields":[{"name":"AlbumId",
//     "outputKey":"album_id","outputIndex":0}, ...]},
//   {"name":"Artists","upstreamQuery":3, ...}],
//  "links":[{"id":1,"leftField":6,"rightField":9,"type":0}], ...}

{"method":"layout-model","params":{"handle":0,"query":2}}
// {"paperSize":0,"sections":[...],"elements":[...],"fields":[...]}
```

的を絞った変更は1つの変更です。`set-link-type`、`set-element-content`、`set-element-geometry`、`add-predicate`／`remove-predicate`などです。`write`はライブセッションを新しいパスへシリアライズします。その後、呼び出し元は新しいドキュメントを再度開き、`document-info`、`query-model`、`layout-model`を元のものと比較します。

**提案、M1a。** `mad inspect --json`と`mad describe --query ID --json`を追加し、最初の2つの発見を単発かつオフラインにします。クエリグラフ編集のために`mad madql emit`／`apply`を追加します。検証の三つ組は次のとおりです。

```sh
mad inspect base.mad --json            > before.json
mad madql emit base.mad                > before.madql
mad layout emit base.mad --query 2     > before.layout.json
mad madql apply change.madql --against base.mad --out revised.mad --json
mad madql emit revised.mad             > after.madql
mad layout emit revised.mad --query 2  > after.layout.json
diff before.layout.json after.layout.json       # must be empty
```

`mad madql apply --json`は変更を実行するだけでなく報告しなければなりません。追加、削除、編集されたノード、保持されたフィールド同一性、検査されたレイアウトバインディング、手を付けずに残したドキュメント部分です。「コマンドが成功した」ことは、無関係な内容が生き残った証拠ではありません。

**masterで取って代わられた：** `mad inspect --json`、`mad describe`、`mad query`、`mad result`、`mad madql emit`/`apply`、`mad layout emit`はステージ1／2で出荷されました。出荷済みオプションとエンベロープは[`cli.md`](cli.html) §3.3と§3.10にあります。`madql apply --json`は詳細なノード／フィールド変更レポートではなく`path`、`bytes`、`queries`を報告します。保持は`mad diff`、`madql emit`、`layout emit`の比較で証明してください。**ステージ3C：** 現代のリビジョン5ドキュメントは、フィールド/レイアウトIDを保持する別名および射影順の編集をサポートします。`madql emit`は保存された構造から正規テキストを再生成し、`describe`/`query`/`validate`は公開出力または正規テキストとともに`driver: "madql"`を報告します。

**提案、M2。** `mad layout apply`はレイアウト半分をテキストで編集可能にします。それまではレイアウト半分は`serve`の`layout-model`とその変更です。

**masterで取って代わられた：** `mad layout check`と`mad layout apply`は`layout init`、`layout verify`、`layout preview`、`layout kinds`とともにステージ2で出荷されました。

**基準のギャップとmaster状態。** 基準では出荷済みの内容ダイジェストや差分はありませんでした。`inspect`は「このドキュメントにはどのクエリと出力があるか？」に答えられませんでした。`query`はクエリスコープの単発ではありませんでした。レイアウトモデルは`serve`を通じてのみ利用できました。**masterで取って代わられた：** `mad diff`はドキュメントを意味で比較し、`--if-match`は`apply`コマンドでSHA-256ダイジェストを固定します（不整合は`E_CONFLICT`）。`inspect --json`はグラフを報告し、`describe --json`はテーブル、フィールド、列、出力キーを報告し、`query`はノードを選択して`mode`を報告します。`layout emit`はバージョン付きレイアウトモデルをオフラインで書きます。新しいパスへの移動は依然として新しいキャッシュ名前空間を作るため、改訂ドキュメントはベースにキャッシュがあってもキャッシュ行を持ちません（[`MADDocumentStore.m:57-66`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentStore.m)）。検証はキャッシュではなく定義を比較しなければなりません。

### 4.3 異なる接続上のレポートからコンポジションを構築する

**作業。** 異なるデータベース接続を使うレポートからコンポジションを構築し、そのグラフと結合キーを検査し、更新し、1つの接続が利用できない場合に失敗しているソースを識別します。

**基準で出荷済み。** コンポジションのオーサリングは`serve`の担当です。

1. `create-empty`はソースのないドキュメントを作ります。
2. `import-child`は別の`.mad`を**オフラインで**開き、そのクエリグラフ、スキーマ、レイアウトをインポートします。`add-source`はライブサーバーに接続してスキーマをインポートする代替です。
3. `add-upstream`は子クエリをコンポジションルートの入力として追加します。
4. `add-link`はルートの入力を結合し、`set-link-type`が結合を選びます。
5. `set-root-outputs`はルートの出力列を選び、順序付けます。各列はルートフィールドの`outputKey`／`outputIndex`になります。
6. `document-info`はクエリ、そのルート／コンポジションフラグ、各リーフの非秘密接続を列挙します。`query-model`は`upstreamQuery`、リンク、出力を示します。
7. `refresh`は各ノードを1回実行し、`node-result --query N`は1つのノードを読み、`export --query N`は1つをエクスポートします。

失敗しているソースはエラー内で名指されます。これは`MySQL.employees.mad`を新しいコンポジションへインポートし、認証情報なしで更新した実際の出力です。

```json
{"ok":false,"error":{"code":4,
 "message":"The source 'employees' requires credentials and none were supplied.",
 "source":{"name":"employees","queryId":1,
           "connectionString":"(MySQL)[mac:13306]employees"}}}
```

認証情報を供給し、サーバーを停止したままにすると、同じ形が生成されました。`"The source 'employees' could not connect: Can't connect to server on 'mac' (36)"`。`MADOperationRefreshComposed`は`MADOperationRefreshSourceNameKey`、`...SourceQueryIdentifierKey`、`...SourceConnectionStringKey`を埋め、`serve`がそれらを射影します（[`MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m)）。

**提案、M1a。** `mad inspect --json`は同じグラフを公開しなければなりません。ドキュメント種別、ルート、各クエリの`isRoot`／`isComposing`／名前／id、各リーフのドライバとエンドポイント（秘密は決して含めない）、各コンポジションクエリの上流入力、リンク、順序付き出力です。`mad refresh --json`は失敗時に失敗ソースオブジェクトを、成功時にルートの行数を返さなければなりません。`mad result --query N --json`は更新せずに1つのノードを読まなければなりません。

**masterで取って代わられた：** `inspect --json`はグラフ（クエリフラグ／名前、`endpointSHA256`付きリーフエンドポイント、コンポジション入力、出力キー、セクション／要素数）を報告します。`refresh --json`は`attempt`、`available`、`published`と失敗ソースを名指すエラーを報告します。`result`はノードを選択してオフラインで読みます。`describe`と`query`はノードレベルの定義を公開します。

**提案、M2——masterでは異なる形で実装。** コンポジションのオーサリングは`mad create --empty`とマニフェストファミリー`mad compose init --input NAME=DOC... --out MANIFEST`、`mad compose check MANIFEST`、`mad compose build MANIFEST --out NEW`（オフラインインポート、結合、型、出力）として出荷されました。`mad import`や`mad compose input/outputs`コマンドはありません。[`cli.md`](cli.html) §3.10を参照してください。

**基準のギャップとmaster状態。** (a) 基準では単発のコンポジションオーサリングやノードごとの読み取り／エクスポートがありませんでした。**masterで部分的に取って代わられた：** コンポジションオーサリングはマニフェストコマンド`compose init/check/build`と`create --empty`により存在し、ノードごとの`describe`、`query`、`result`、`export`がノードを選択します。増分的なグラフ編集（`add-link`、`set-link-type`、`add-upstream`、`set-root-outputs`）は`serve`メソッドのままです。単発の`mad import`や`mad compose input/outputs`はありません。(b) **masterで取って代わられた：** `inspect --json`は各クエリをリーフドライバ／エンドポイントとコンポジション入力付きで列挙し、`describe --query`はノードのテーブル、フィールド、列、出力キーを報告します。`schema`単独は依然として取り込み済みソーススキーマを出力します。(c) **masterで取って代わられた：** `mad query DOC --root`または`--query ID`はノードのSQL、またはコンポジションノードの`inputs`/`graph`と`mode`を出力します。(d) **masterで取って代わられた：** `refresh`と`export`は1回限りの接続のため`--source ID`/`--source NAME`と`--host`/`--port`/`--database`を受け付けます。複数のリーフソースを持つドキュメントは1つを名指さなければならず、兄弟と1つのデータベース定義を共有するリーフはリダイレクトされず拒否され、保存済み認証情報バインディングはエンドポイント不一致で依然としてフェイルクローズし、上書きはセッション限定のプレビューです（`published: false`）。基準の`MADCLIApplyConnectionOverrides`（`v0.8.0`の`MADCLI.m:254-301`）の曖昧さはなくなりました。[`cli.md`](cli.html) §3.3を参照してください。

### 4.4 保存したレポートを無人で実行し、0行と失敗を区別する

**作業。** 確立された認証情報バインディングを使って保存済みレポートを実行し、0行の成功と、以前のキャッシュを無傷で残した失敗した更新を区別します。

**基準で出荷済み（安定v0.8.0）。** `mad refresh report.mad --credentials user:pass`は成功時に0、任意の失敗時に4で終了し、`refreshed N rows in S s`をstderrへ書きます。したがって0行の成功は`refreshed 0 rows`を出力して0で終了し、失敗は4で終了してエラーを出力します。`--quiet`では成功要約を抑制し、終了コードだけが信号です。単発動詞にはソースごとの認証情報マップがないため、独立して認証される2つのソースを持つコンポジションは基準バイナリでは無人実行できませんでした。`serve`の`sourceCredentials`マップならできます。

**現在のmaster：** 平文argv`--credentials USER:PASS`は削除されました。パスワードは認証情報モード（Keychain／Credential Manager／Secret Service上の`--store user`、`--credential-dir`を伴う`--credential-map`、`--prompt`、`--credentials-stdin`、または`--expect-endpoint`を伴う`--password-stdin`）で供給します。プロファイルは1つの正規化エンドポイントにバインドし、完全一致でのみ秘密を解放します。`refresh --json`は`attempt`、`available`、`published`を報告し、`mad result`と`mad export --cached`/`--generation`は接続せずに公開キャッシュをオフラインで読みます。[`cli.md`](cli.html) §3.3–3.4を参照してください。

§1.2のキャッシュ保証は現実です。失敗した更新は以前の公開済み結果を無傷で残します。基準では`mad export`が常に先に更新したため、単発表面は失敗した更新後に生き残ったキャッシュをレンダリングできませんでした。`serve`の`node-result`だけが更新せずに公開済み結果を読みました。**masterで取って代わられた：** `mad result`と`mad export --cached`（または`--generation`）は公開済み結果をオフラインで読み、`refresh --json`は試行と生き残った`available`世代の両方を報告します。ドキュメントを再度開く場合も同じパスの下で公開済みキャッシュを読みます。新しいパスへのコピーは読みません。**ステージ3C：** 現代MADQLドキュメントのライブ更新は`--param NAME=JSON`と`--params FILE`を受け付け、認証情報や接続の前に値を検証します。パラメータ化された更新は、`parameterDeclarationDigest`とキー付き`parameterValueFingerprint`を持つレシートバージョン2を公開します。`result`、`export --cached`、固定読み取りはそれらのIDを呼び出し元の有効な値に対して検証し、不一致またはキー欠落時に`E_GENERATION`でフェイルクローズします。平文の実行時パラメータ値はドキュメント、キャッシュ、レシート、ログに保存されません。

**提案、M1a——masterで異なる認証情報インターフェースとして実装。** 契約の保証（ドキュメント外の認証情報、エンドポイントバインディング、不一致のフェイルクローズ、argvに秘密なし）は出荷されましたが、以下で概説した`--file FILE`認証情報ファイルや`--credentials-file`オプションは実装されませんでした。現在のmasterはネイティブ認証情報プロファイルとサービスマップ（`--store user`、`--credential-dir`を伴う`--credential-map`、1回使用入力）に加え、`mad credentials`ファミリー（`status`、`add`、`list`、`check`、`remove`、`link`、`uses`、`rotate`、`enable`、`disable`、`delete`、`template`）を使います。[`cli.md`](cli.html) §3.4と[`docs/developers/data-sources.md`](data-sources.html)を参照してください。元の提案は保持されています：

```sh
mad credentials add --file /etc/mad/credentials.json /srv/reports/ledger.mad \
    --source 2 --credentials report_reader:s3cret-one
mad refresh /srv/reports/ledger.mad --credentials-file /etc/mad/credentials.json --json
```

提案されたファイルはレポートの正規絶対パスとソースのクエリidをキーにし、各バインディングは正規化されたエンドポイント（ドライバ、ホスト、実効ポート、データベース、使用時はSQL Serverインスタンス）を記録しました。認証情報は実効エンドポイントが記録されたものと一致する場合にのみ解放されます。そうでなければ更新は接続前に失敗し、ソースを名指し、両方のエンドポイントを出力します。ファイルはモード0600で、ランナーが所有します。**masterで取って代わられた：** `--credentials USER:PASS`は互換性のために残されず削除され、サービスマップ／ネイティブプロファイルインターフェースが単一の認証情報ファイルを置き換えました。エンドポイント一致とフェイルクローズの規則は残ります。

`mad refresh --json`は、選択したクエリについて、試行と現在利用可能な結果の両方を報告します。

```json
{"ok":true,"command":"refresh","query":1,
 "attempt":{"status":"succeeded","rowCount":347,"elapsed":0.06},
 "available":{"generation":"G2","rowCount":347,"publishedAt":"2026-12-03T19:00:00Z"}}
```

**実装注記：** masterの`refresh --json`エンベロープは`attempt.status` `"ok"`または`"failed"`を使い、トップレベルの`published`と`commandContractVersion`を含み、失敗時は型付き`error`をトップレベルに置きます（失敗ソース付き）。下の提案例の`attempt.error`ネストと`"succeeded"`値は出荷されていません。`attempt`/`available`の区別と0行／失敗の振る舞いは実装済みです。正確な形状は[`cli.md`](cli.html) §3.3にあります。

#### 4.4.1 0行、失敗、生き残った結果

更新はドキュメント全体です。`--query ID`は、どのノードの`available`結果を報告するかを選択します（省略時はルート）。`attempt`はこの呼び出しのみを記述し、`available`は最後に正常に公開された結果を記述します。0行の成功と失敗した更新は、`ok`と終了ステータス、そして`available.generation`が変わったかどうかで異なります。`rowCount`だけでは曖昧です。0は有効な成功であり、失敗は以前の行を保つからです。

成功した更新、0行：

```json
{"ok":true,"command":"refresh","query":1,
 "attempt":{"status":"succeeded","rowCount":0,"elapsed":0.04},
 "available":{"generation":"G2","rowCount":0,"publishedAt":"2026-12-03T19:00:00Z"}}
```

`ok:true`で終了0。`available.generation`は新しく、`mad result --query 1 --json`は0行を読みます。

失敗した更新、以前のキャッシュが生き残る：

```json
{"ok":false,"command":"refresh","query":1,
 "attempt":{"status":"failed","error":{"code":"E_SOURCE",
   "message":"The source 'employees' could not connect: ...",
   "source":{"name":"employees","queryId":1,"connectionString":"..."}}},
 "available":{"generation":"G1","rowCount":347,"publishedAt":"2026-12-03T18:00:00Z"}}
```

終了4。`available`は以前の成功した世代です。`mad result --query 1 --json`はそれを読みます：

```json
{"ok":true,"command":"result","query":1,"rowCount":347,
 "columns":[...],"rows":[...],"generation":"G1"}
```

呼び出し元は`available.rowCount`をこの試行の結果として読んではなりません。`attempt.error.source`は失敗しているリーフを名指し、トップレベルの`query`は以前の結果が利用可能なノードを識別します。新しいパスには`available`がありません。`mad result`はエラーになり、クエリを名指します。

**基準のギャップ；masterで取って代わられた。** ネイティブ認証情報ストアとソースごとのエンドポイントバインディングが存在し（プロファイル、Keychain／Credential Manager／Secret Service、読み取り専用サービスマップ）、`mad result --query N` / `export --query N`は1つのノードをオフラインで読みます。単一の`--credentials-file`オプションや`mad credentials add --file FILE`はありません。出荷済み認証情報契約は[`cli.md`](cli.html) §3.4にあります。`mad credentials add`は依然として接続を必要としません：保存されたソースフィールドを読み、エンドポイントを正規化します。エンドポイントを変更するとバインディングは無効になり、`apply --out NEW`はバインディングのない新しいパスを生成します。

**未解決——masterで異なる形で解決。** `mad refresh`と`export`は公開もドキュメント編集も決して行わない1回限りの接続プレビューとして`--source ID`と`--host`/`--port`/`--database`を受け付けます。保存済み認証情報は依然として保存済みエンドポイントに固定され、`endpoint_mismatch`でフェイルクローズします。オペレータは1回使用の認証情報または再プロビジョニングしたサービスマップでレプリカをテストします。[`cli.md`](cli.html) §3.3を参照してください。

### 4.5 設定済みソースに対してスタンドアロンMADQLプログラムを実行する

**作業。** レポートに現れたことのない、異なるデータベースシステムの2つのテーブルを結合します。これはMADQLの目標です。`.mad`、レポートグラフ、レイアウトは必要ありません。

**masterで出荷済み（実験的）。** スタンドアロンMADQLはステージ1で実装され実験的に出荷されました。`mad run`（`madql run`）、`check`、`plan`が呼び出し元バインドのソースに対して§0.1プログラムを解析・実行し、`mad demo`がローカルの2ソース例を作成します。以下の元の呼び出し提案は保持されます。出荷済み認証情報は`--credentials-file`ではなく認証情報モードを使います。

プログラムは`madql-spec.md`の§0.1の例です。`billing`はMySQLソースに、`ledger`はPostgreSQLにバインドします。呼び出し元は非秘密のバインディングと別個の認証情報ファイルを供給します。

```sh
mad madql run balance.madql --bindings sources.json \
    --credentials-file credentials.json --format json
```

出荷済みの呼び出しは[`cli.md`](cli.html) §3.2に文書化されています。同じ`--bindings`ファイルに加え、`--credentials-file`ではなく認証情報モード（`--store user`、`--credential-dir`を伴う`--credential-map`、`--prompt`、`--credentials-stdin`、または`--expect-endpoint`を伴う`--password-stdin`）を使います。

バインディングファイルはドライバとエンドポイントのフィールドのみを保持し、認証情報はその外とプログラムの外に留まります。欠落または未検証のバインディングは検証失敗（終了6）です。接続できない、または認証情報を拒否するソースは実行失敗（終了4）です。`--against report.mad`は任意で、ドキュメントのソースから名前を解決します。プログラムテキストは変わりません。**masterで取って代わられた：** `mad madql save`は、プログラムを新しい`.mad`ドキュメントに保存する橋渡しとして出荷されます。現代の候補2プログラムは検証済みの正規テキスト/ダイジェストとブリッジIDを持つリビジョン5ドキュメントとして永続化され、レガシー`MADQL 1;`プログラムは編集プロファイルを保ちます。`--bindings`に加えてスキーマスナップショットまたはライブキャプチャを要求し、表現不可能なプログラムを`E_UNREPRESENTABLE`、既存の出力先を`E_CONFLICT`で拒否し、テーブルレイアウトを生成します。もはや将来の作業ではありません。[`cli.md`](cli.html) §3.10–3.12と[`madql-spec.md`](madql-spec.html)を参照してください。**ステージ3C：** スタンドアロンおよびドキュメントの`refresh`/`export`は、接続前に検証される宣言された型付きパラメータ（`--param NAME=JSON`、`--params FILE`）を受け付けます。パラメータ化されたドキュメントは宣言ダイジェストとキー付きHMAC値フィンガープリントを持つ生成レシートバージョン2を使用します。

**期待される結果。** 呼び出し元は、レンダリングされたレポートではなく、プログラムの順序付き列、型付き行、行数を受け取ります。

```json
{"ok":true,"command":"madql run",
 "columns":[{"name":"invoice_id","type":"Integer"},
            {"name":"customer_id","type":"Integer"},
            {"name":"total","type":"Number"},
            {"name":"amount","type":"Number"}],
 "rows":[[1,100,40,10],[1,100,40,15],[2,200,60,null]],
 "rowCount":3}
```

**実装注記：** 出荷済みエンベロープは`commandContractVersion`、`returned`、`truncated`、列の`key`/`encoding`フィールドを追加します。実際の出力は[`cli.md`](cli.html) §3.2を参照してください。上の形は設計意図（順序付き列、型付き行、行数）です。

`--format csv`と`--format text`は同じテーブルを書き、`--out`はそれをファイルへ書きます。結果は`.mad`ではなくテーブルです。`apply`は別個の編集ワークフローで、`--against BASE --out NEW`を取り、ベースのレイアウト、グループ、ソース、メタデータを保持します。

**状態。** このワークフローとドキュメントプロファイルはmasterで出荷されました：スタンドアロンプログラムはレイアウト非依存の射影とドキュメントなしの実行器を持ち、現代の候補2プログラムは正規化された定義行、正規テキスト/ダイジェスト、安定したブリッジID、型付きパラメータを持つリビジョン5ドキュメントとして永続化されます。レガシー`MADQL 1;`編集プロファイルは[`cli.md`](cli.html) §3.12と[`madql-spec.md`](madql-spec.html)で説明された狭い表現可能性サブセットのままです。依存関係の段落は元の計画記録として保持され、§10のマイルストーン順序はそれ以外は変わりません。

---

## 5. シェルと自動化の契約

### 5.1 呼び出し

**masterの状態。** 以下の呼び出し規則は、7つの元のレポート動詞を含むすべてのコマンドについて、レジストリベースのパーサー（[`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m)）によって実装されています。例外は§2の互換性注記です（古い寛容規則はmasterで保たれていません）。`help`はテキストを書き、`completion`はスクリプトを書き、`serve`はセッションプロトコルのためにstdoutを所有します。これら3つは`--json`を`E_USAGE`で拒否します。安定`v0.8.0`リリースはこのパーサーより前です。

**提案。** 文法は`mad <command> [<subcommand>] [options] [operands]`です。

- `mad help`、`mad help <command>`、`mad help <command> <subcommand>`、`mad <command> --help`は使用法をstdoutへ書き、0で終了します。使用法エラーは短いメッセージをstderrへ書き、1で終了します。
- `--`はオプション解析を終了します。それ以降はすべてオペランドです。
- 新しいコマンドで繰り返したオプションは使用法エラーです。オプションの値の欠落は黙ったデフォルトではなく使用法エラーです。未知のオプションは使用法エラーです。
- `-`は、コマンドが定義する場所では`PROGRAM`の標準入力、`--out`の標準出力を意味します。`-`という名前のファイルではありません。
- ファイルオペランドは文字どおりに扱います。ツールはグロブ展開を行いません。

**masterで取って代わられた：** 寛容な旧パーサーは保たれませんでした。単一のレジストリパーサーが上の規則（繰り返したオプション、値の欠落、未知のオプションのエラーと`--`を含む）をすべてのコマンドに適用します。安定`v0.8.0`基準は寛容な旧パーサーを保ちます。

### 5.2 ストリームと終了ステータス

**masterで出荷済み。** 結果はstdoutへ、進捗、警告、診断はstderrへ送ります。`--quiet`は情報的なstderrを抑制しますが、エラーは決して抑制しません。`--verbose`はstderrに詳細を追加し、stdoutには決して追加しません。コマンドは暗黙にプロンプトを出しません。明示的な`--prompt`認証情報オプションは端末からユーザー名と隠しパスワードを読み、`--non-interactive`はI/Oの前にプロンプトを拒否します。リダイレクトされた1回使用入力がサポートされます。この慣習と単一パーサーは[`CLI/Source/Core/MADCLIKit.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIKit.m)と[`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m)に実装されています。

| プロセス終了 | 意味 | 適用対象 |
| --- | --- | --- |
| 0 | 成功。0行の結果成功を含む | すべてのコマンド |
| 1 | 使用法または呼び出しエラー | すべてのコマンド |
| 2 | プログラム、バインディングファイル、ベース、ドキュメントを読めない。不正な`.mad`コンテナ | すべてのコマンド |
| 3 | `serve`メソッド意味論用に予約。単発プロセスでは使わない | `serve` JSONエラー |
| 4 | ソース、認証情報、クエリ、上限、タイムアウト、結果なし、古い世代、世代固定の失敗 | refresh、export、run、resultなど |
| 5 | 出力、エクスポート、書き込みが失敗した | 出力のあるすべてのコマンド |
| 6 | 検証、非対応の意味論、またはバインディング競合 | check、validate、オーサリング、apply |
| 7 | 競合（既存の出力先や古い`--if-match`を含む） | create、save、apply、`--no-clobber` |
| 8 | 拒否（`E_DENIED`） | すべてのコマンド |
| 9 | 内部失敗（`E_INTERNAL`） | すべてのコマンド |
| 10 | ドキュメントが異なる（`diff --exit-code`） | `diff` |
| 130 | キャンセル（SIGINTを含む） | すべてのコマンド |

**masterで取って代わられた：** ドラフトはコード6と7を提案の予約とし、出荷済みenumは5で終わると述べていました。ステージ1／2は[`CLI/Source/Core/MADCLIKit.h`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIKit.h)を通じて、7つの元のレポート動詞を含むすべての呼び出しに6検証、7競合、8拒否、9内部、10差異、130キャンセルを割り当てます。安定`v0.8.0`リリースは0〜5のみです。`serve`のJSON `error.code`は基準の0〜5語彙とその意味（1使用法、2不正ドキュメント、3データベース到達不能、4クエリ／更新、5エクスポート／書き込み）を保ち、プロセス終了コードとは別の語彙です。コマンド一覧はレジストリ（`mad capabilities --json`、`mad contract --json`）によって生成され、§12の基準一覧ではありません。

### 5.3 JSON出力

**masterで出荷済み。** `--json`では、コマンドは正確に1つのUTF-8 JSONオブジェクトとそれに続く単一のLFをstdoutへ書き、それ以外は書きません。診断はstderrに残ります。成功エンベロープはコマンドの本文フィールドをマージします：`{"ok":true,"command":"...","commandContractVersion":2,"..."}`。失敗は型付きエラーを追加します：`{"ok":false,"command":"...","commandContractVersion":2,"error":{"code":"E_...","message":"...","..."}}`。パーサーは`--json`が任意の`--`より前にある場合、解析失敗にもその失敗エンベロープを出力します。人間向けstderr行だけが並んで書かれます。`help`はテキストを書き、`completion`はスクリプトを書き、`serve`はセッションプロトコルのためにstdoutを所有します。これら3つは`--json`を`E_USAGE`で拒否します。エラーオブジェクトは`code`、`reason`、`phase`、`message`、`messageId`、`arguments`、`retryable`、`queryId`、`source`、`field`、`element`（単一の数式または要素の依存関係が該当する場合の、影響を受ける数値の要素ID）、`publication`、および0起点・終端排他のUTF-8 span（`startByte`/`endByte`）を含められます。秘密はどの出力にも現れません。元の提案はコマンド前の失敗がstderrのみを書くことを許しましたが、`--json`が要求された場合は常に出荷済みパーサーがJSON失敗エンベロープを提供します。

`version --json`はJSONが`ok`エンベロープでない唯一のコマンドです：出荷済みの識別オブジェクトを保ち、`appVersion`、`commandContractVersion` 2、`madqlVersions` `[1]`、`capabilities`、ステージ1／2トークンを追加します。

**`check --json`（masterで実装）。** `check`は`level`、`documentChecks`、`diagnostics`、`warnings`、`checksPerformed`、`checksPending`を持つエンベロープを書きます。`--for-save`（`--snapshot FILE`または`--live`、および明示的な`--bindings FILE`を要求）では`saveable`、`saveDiagnostics`、`checksPerformed`への`save-profile`を追加します。現代の候補2プログラムでは、共有チェッカー/バインダーが提供されたスナップショット（オフライン。AUTH/`--live`/TLSオプションを拒否）またはライブカタログに対して検証します。バウンドされた物理ソーステーブルを持たないプログラムは`E_UNREPRESENTABLE`（`missing_source`）で拒否され、無効/保存不可能なプログラムは終了6、`saveable: false`で終了します。レガシー`MADQL 1;`プログラムでは、編集プロファイルの表現可能性チェックは取得済みスキーマ（スナップショットまたはライブキャプチャ）を必要とし、以前の狭い規則が適用されます。レガシーの`--param`/`--params`は`E_UNSUPPORTED`で拒否されます。`--live`と`--snapshot`は相互排他的で、スナップショットモードはオフラインです。元の提案の例は次のとおりでした。

```json
{"ok":true,"level":"graph","documentChecks":"pending","diagnostics":[]}
```

`level`はチェックした内容に応じて`grammar`、`graph`、`document`です。`documentChecks`は`pending`、`passed`、`failed`です。診断は`code`、`message`、任意の`query`（クエリシンボル）、`span`（`startByte`/`endByte`、0起点、終端排他のUTF-8オフセット）を持ちます。ドキュメントのみの診断はspanを省略します。秘密はどの出力にも現れません。

キーの順序は契約の一部ではありません。消費者はオブジェクトを解析し、そのバイトは解析しません。

### 5.4 ファイル、上書き、中断

**出荷済み。** `export`と`write`は`--out`へ書き、既存ファイルを置き換えることがあります。masterでは`export`、`result`、`write`も`--no-clobber`を受け付け、出力先が存在すれば終了7で失敗します。

**masterで出荷済み。** 新しいコマンドは決して上書きしません。

- `mad create DOC`は`DOC`が存在すればコード7で失敗します。
- ドキュメントと交換出力（`madql save`、`madql apply`、`layout init`、`layout apply`、`labels ...`、`sources capture/compare/check/apply`、`compose init/build`、`layout preview`）は出力先が存在しないことを要求します。その場での編集は提供しません。その場での置換を望む呼び出し元は新しいファイルを書き、古いものを自身で置き換えます。`madql apply`と`layout apply`は`--out`が入力と同じであることも拒否します。読み取り専用のテキスト／モデル出力`madql emit`と`layout emit`は、`--out`がファイルを名指す場合、`export`や`write`と同じく既存の出力ファイルを置き換えます。
- 出力は出力先の隣に`<destination>.tmp-<UUID>`としてステージングされ（`madql apply`の内部ドキュメント書き込みは兄弟の`.mad-apply-<UUID>.mad`ファイルを使います）、フラッシュされ、置換なしで公開されます。POSIXは排他的な`link(2)`を使ってからステージング名をunlinkします。Windowsは`MOVEFILE_REPLACE_EXISTING`なしで`MoveFileExW`を使います。競合するライターが先に出力先を作成した場合、コマンドはコード7で失敗し、競合相手をそのまま残します。ドラフトは`renameatx_np`/`renameat2`/`MOVEFILE_FAIL_IF_EXISTS`を名指しましたが、出荷済みメカニズムは同じ置換なし保証を持ちます。
- コミットポイント前の失敗または中断では、出力先は無傷で、プロセスがまだクリーンアップを実行できる場合はステージングパスを削除します。`SIGKILL`は出力先の隣に識別可能な`<destination>.tmp-<UUID>`（または`.mad-apply-<UUID>.mad`／`.mad-export-<UUID>.part`。後者は`export`が置換ステップ前に使う）を半分のドキュメントではなく残すことがあります。
- `mad madql apply`と`mad layout apply`は更新しません。キャッシュは正規パスをキーにするため、新しいドキュメントは`mad refresh`が実行されるまでキャッシュを持ちません。現代のリビジョン5ドキュメントでは、applyは新しいアーカイブをステージングし、読み戻し（定義、正規テキスト/ダイジェスト、ブリッジ/レイアウト整合性）を検証し、コンテナ1.1ヘッダーとrequirementsレコードを保持します。レイアウトのみの保存はリビジョン5拡張と定義ダイジェストを保持します。

### 5.5 診断と安定したコード

**提案——masterでより広い語彙で実装。** ドラフトは`commandContractVersion` 1で中核集合を閉じていました：`E_SYNTAX`、`E_VERSION`、`E_DUPLICATE`、`E_REFERENCE`、`E_FIELD`、`E_TYPE`、`E_CYCLE`、`E_ROOT`、`E_BINDING`、`E_UNREPRESENTABLE`、`E_INPUT`、`E_OUTPUT`。レイアウトは`E_LAYOUT`を追加し、認証情報は`E_CREDENTIAL`と`E_SOURCE`を追加します。現在のmasterは`commandContractVersion` 2を使います。MADQL／チェッカー表面（[`MAD/Source/MADQL/MADQLError.h`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQL/MADQLError.h)）は`E_SYNTAX`、`E_VERSION`、`E_DUPLICATE`、`E_REFERENCE`、`E_FIELD`、`E_TYPE`、`E_CYCLE`、`E_ROOT`、`E_BINDING`、`E_SOURCE`、`E_CREDENTIAL`、`E_UNREPRESENTABLE`、`E_UNSUPPORTED`、`E_TIMEOUT`、`E_LIMIT`、`E_INPUT`、`E_OUTPUT`、`E_CANCELLED`、`E_INTERNAL`を定義します。CLIとオーサリングコマンドは`E_USAGE`、`E_CONFLICT`、`E_SNAPSHOT`、`E_LAYOUT`、`E_DENIED`、`E_GENERATION`、`E_STALE`、`E_NO_RESULT`、`E_DELIVERY`、`E_QUERY`も使います。診断コードの追加または再利用は契約バージョンの変更です。コードの意味の変更は破壊的変更です。人間向けメッセージは人間のためのもので、変わる可能性があります。コードはスクリプトのためのもので、変わってはなりません。秘密は出力に現れません。

**ステージ3Cの診断カテゴリ。** リビジョン5ストアの整合性失敗は`MADStoreErrorDomain`で`MADStoreErrorInvalidMADQLDefinition`を発生させ、userInfoに`reason`を持ちます（`missing_program_marker`、`missing_extension_table`、`unsupported_format_version`、`unsupported_language_version`、`invalid_definition_digest`、`invalid_root_node`、`contradictory_store_version`、`secondary_text_mismatch`、`digest_mismatch`、ぶら下がった/循環/ブリッジマッピングのエラー）。将来のストアリビジョンは`MADStoreErrorUnsupportedVersion`を発生させ、コンテナ機能の失敗は`MADFileFormatErrorDomain`を使います（必須機能の欠落/不正/未知）。CLI表面はパラメータ失敗を`E_BINDING`（`missing_parameter`、`unknown_parameter`、`duplicate_parameter`、`invalid_parameter_binding`）、`E_TYPE`（`type_mismatch`、`null_not_allowed`）、または`E_UNREPRESENTABLE`（`numeric_loss`、`integer_overflow`）として報告します。現代のapplyのレイアウト拒否は、依存する要素/グループ/数式IDと、単一の数式依存関係が該当する場合の任意の数値`element`を伴う`E_UNREPRESENTABLE`（`removed_field_referenced`、`incompatible_type_change`、`ambiguous_output_mapping`）です。数式のバインド/構文/書き換えの拒否は、影響を受ける数式の`element`を伴う`E_UNSUPPORTED`（`formula_syntax`、`formula_unresolved_reference`、`formula_scope_unknown`、`formula_rewrite_unrepresentable`、`formula_rewrite_conflict`、`formula_object_missing`）です。構造/ソースの拒否は`E_UNSUPPORTED`（`source_binding_change`、`structural_change`、`not_madql_document`）です。レシート/パラメータIDの失敗は`E_GENERATION`、古い定義/経過時間の失敗は`E_STALE`です。現代の`apply`は、名前が変更された出力への参照を、各数式が属するクエリスコープ内の元のトークンから同時に書き換え、トークンの綴り、リテラル、コメント、キャプション、影響を受けないメタデータを保持します。数式要素はemit専用で、このビルドでは評価もレンダリングもされません。SQLiteキャッシュのバインドは正確であるか拒否します：非有限の浮動小数点値、型付き浮動小数点カラムの負のゼロ（`REAL`/`NUMERIC`アフィニティはその符号を正規化します）、符号なしオーバーフローを含む非整数または範囲外の整数、不正または範囲外の正確な小数、エンコードできないテキスト、サイズが上限を超えるBLOBは、バインド前に`E_UNREPRESENTABLE`で失敗します。一方、埋め込みNULを含むテキスト、空のテキスト、0バイトのBLOB、SQL `NULL`は区別されたままです。一部の行の後に失敗した更新は何も公開せず（`published: false`）、前の世代を保持します。これらのカテゴリは既存のコードの意味を変えません。

---

## 6. ディスカバリと機械可読出力

**masterで出荷済み（ステージ1／2／3C）。** ディスカバリ表面は次のとおりです。

- `mad inspect [--json]`：コンテナの事実（フォーマット、メンバー、ストア、WAL、サムネイル）、ドキュメント種別（`standard`／`composed`）、ルートid、`isRoot`／`isComposing`／名前／idを持つ各クエリ、ドライバ、非秘密エンドポイント、`endpointSHA256`を持つ各リーフ、各コンポジションクエリの`inputs`と`outputKeys`、セクション／要素数、キャッシュ利用可能性。リビジョン5のMADQLドキュメントでは保存されたクエリブリッジ行を一覧します。決して接続せず、アーカイブも書き換えません。レイアウト自体は`describe`/`layout emit`で読みます。
- `mad describe [NODE] [--query ID|--root] [--json]`：ドライバトークン、`columns`（`key`、`name`、`table`、`type`）、`tables`（名前とフィールド）、`outputKeys`、クエリメタデータ。選択がなければドキュメントのデフォルト／主クエリを記述し、リーフは自身のスキーマテーブルを報告します。リビジョン5のMADQLドキュメントでは`driver: "madql"`とノードの順序付けられた公開出力を報告し、合成出力テーブルを省略します。`--query`/`--root`形式はノードを明示的に選択します。
- `mad query [NODE] [--query ID|--root] [--json]`：リーフ用の生成SQL（既定では更新用のアクティブフィールド、`mode: "refresh"`。`--preview`でデザイナの50行プレビュー、`mode: "preview"`）、または`sql`が空のコンポジションノードの`inputs`、`outputKeys`、`graph`。リビジョン5のMADQLドキュメントでは正規MADQLテキストと`driver: "madql"`をブリッジグラフとともに報告します。選択したノードは`query`で報告されます。
- `mad result [NODE] [--query ID|--root] [--json]`：接続なしの公開済み結果（`query`、`name`、`rowCount`、`columns`、`rows`、`generation`）。`--summary`はメタデータと列のみを返します。`--limit`、`--offset`、`--columns`、`--format`、`--out`、`--vertical`、`--width`、`--no-clobber`、`--generation`、`--max-age-seconds`をサポートします。更新されていないノードは`E_NO_RESULT`（終了4）です。パラメータ化されたドキュメントのキャッシュ読み取りは、生成レシートの宣言ダイジェストとキー付き値フィンガープリントを呼び出し元の有効な値に対して検証し、不一致でフェイルクローズします。
- `mad validate [DOC] [--live] [--json]`：ドキュメントの整合性をチェックします。リビジョン5のMADQLドキュメントでは保存された定義（マーカー、バージョン、ダイジェスト、ツリー、ブリッジID、正規テキスト）を検証し、`--live`ではカタログに対してバインドします。

これは、エージェントが散文を解析せずに「このドキュメントには何があり、何ができ、最後の実行は何を生成したか？」に答えるのに十分です。出荷済みエンベロープとオプションは[`cli.md`](cli.html) §3.3と§3.5にあります。M1aラベルはマイルストーン名で、コマンドは実装済みです。

---

## 7. レイアウトのオーサリングと検証

エクスポートされたデータテーブルは完成したレポートではありません。`mad export --format json`はデータ契約です。`json-report`はレンダリングされた構造（ページ、描画順のセクション、行、種別／フレーム／テキストを持つ線）を追加します。レイアウトは、ページウォークが意図したセクション、行、解決済みテキストを生成する場合にのみ正しいです。

**masterの状態。** `serve`のレイアウトグループは残ります。単発レイアウト交換はステージ1／2で`mad layout emit|init|check|apply|verify|preview|kinds`として出荷されました。レイアウトモデルは正確で、詳細とオプションは[`cli.md`](cli.html) §3.10にあり、レイアウトモデルは[`CLI/Source/Authoring/MADCLILayoutInterchange.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLILayoutInterchange.m)に実装されています。

**出荷済み。** `serve`のレイアウトグループがオーサリング表面です。クエリの`{paperSize, sections[], elements[], fields[]}`を読み、次のもので変更します。

| 変更 | 変えるもの |
| --- | --- |
| `add-element` | `label`、`data-field`、`aggregate`、`image`、`line`、`barcode`のいずれかを挿入 |
| `set-element-content` | ラベルテキスト、データフィールドバインディング、集計関数／スコープ／フィールド、画像PNG、バーコード種別／フィールド／テキスト |
| `set-element-typography` | フォント、サイズ、太字、斜体、下線、取り消し線、配置 |
| `set-element-geometry` | `x`、`y`、`w`、`h`（パラメータは`elements`という配列） |
| `set-element-box-model` | 境界線、パディング、マージン |
| `move-elements`／`duplicate-elements`／`remove-elements` | セクションの移動、コピー、削除 |
| `set-section` | 高さ、ページ区切り、可視性 |
| `set-paper-size` | ドキュメントレベルの用紙 |

レイアウトはクエリスコープです。標準レポートのドキュメントレイアウトでは`query`を省略し、ノードではクエリidを渡します。別のクエリのセクションまたは要素idは拒否されます。ノード単位のモデルは[コンポジションレポート](../composition.html)で説明されています。クエリスコープのserve契約は内部記録`docs/project/design/MAD_COMPOSITION_NODE_VIEW.md`§3.3-3.4bにあり、変更は[`MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m)で実装されています。masterでは`layout kinds --json`が各kindのケイパビリティを報告します。`serve`の`add-element`は依然として6つの基準kind（`label`、`data-field`、`aggregate`、`image`、`line`、`barcode`）のみを受け付け、`group-key`は受け付けません。

**masterで出荷済み（M1a）：** `mad layout emit DOC [--query ID|--root] [--out PATH]`はバージョン付きレイアウトモデルをJSONとして書きます。`--out`がないか`--out -`ではモデルをstdoutへ書きます。`--json`は`--out PATH`を要求します。モデルはエンベロープとstdoutを共有できないからです。読み取り専用かつオフラインで、すべてのレイアウト差分の「前」側と`layout check`/`apply`への入力です。

**masterで出荷済み（M2）：** `mad layout init DOC --style table --out PATH`はテーブルモデルを生成します。`mad layout check LAYOUT --against DOC [NODE]`はモデルをオフラインで検証します。`mad layout apply LAYOUT --against DOC [NODE] --out NEW [--if-match SHA256]`は選択したクエリのレイアウトを置き換えます。`mad layout verify DOC [NODE] [--generation TOKEN]`は公開済み世代をたどってレンダリング欠陥を報告します。`mad layout preview`は型付き合成行をマーク付きHTMLプレビューにレンダリングします。出荷済みモデルは正規化されたバージョン付きレイアウトモデルv1で、`serve`の生`layout-model` JSONではなく、元の提案と意味が異なります：

- 構造セクションは`type`で照合され（idは安定）、グループセクションは再作成されます。要素は全体として置き換えられます：`layout apply`は新しいストア要素idを割り当て、非ゼロ要素idがベースに存在することを要求せず、割り当てたidを返しません（`--json`は`path`、`bytes`、`query`を返す）。要素のフィールド参照はストアidではなく安定したフィールドキー（`alias.field`または出力キー）を使います。
- モデルにない要素やグループは削除され、グループバンドとグループはモデルから置き換えられます。
- 選択したクエリに対して解決しないフィールドキーは`E_LAYOUT`で診断`unknown-field`（終了6）となり、`E_BINDING`ではありません。編集全体が拒否され、出力先は書かれません（`E_BINDING`は`madql apply`がプログラムバインディングに使います）。未宣言のセクションやグループを参照するセクションや要素も同様に`E_LAYOUT`です。モデルは要素の`row`番号を記録しますが、`layout apply`は要素をセクションの最初の行に付け、行配列を公開しないため、バンドへの行追加は依然としてサポートされません。
- 編集は新しいドキュメントへステージングされ、再度開かれ、置換なしで公開されます。`--if-match`はベースSHA-256を固定し、不整合は`E_CONFLICT`（終了7）です。無関係なクエリ、ドキュメントメタデータ、取り込み済みスキーマ、接続、選択したクエリ外のドキュメントレイアウトは変更されません。`layout apply`は更新しません。新しいドキュメントは更新されるまでキャッシュを持ちません。リビジョン5のMADQLドキュメントでは、レイアウトフィールドはルートの公開出力IDにのみバインドされます。レイアウトのみの保存はリビジョン5拡張、定義ダイジェスト、`madql-definition`機能を保持し、`madql apply`はレイアウトから参照される出力の削除やその種類/スケールの変更を、依存する要素/グループIDとともに拒否します。

これは意図的に1組のコマンドであり、デザイナコントロールごとに1つのコマンドではありません。9つの`serve`変更は対話的で増分的なAPIのままです。`mad layout apply`は宣言的で差分可能な形式です。

**masterの受け入れ。** `mad layout apply`でレイアウトをドキュメントに適用し、再度開き、`mad export --format json-report`を実行し、ページウォークが意図したセクション、行、フレーム、テキストを持ち、他のすべてのクエリの`layout-model`がその前イメージとバイト同一であることをアサートします。`layout verify`は公開済み世代のレンダリング欠陥を検査し、`mad diff --scope layout`はレイアウトを意味で比較します。`export --format json-report`は完全なページウォーク証明のままです。

**未解決——masterで解決済み。** 出荷済みレイアウトモデルは正規化されたバージョン付きJSON（`version: 1`）で、フィールド参照は安定したキー（`alias.field`または出力キー）を使い、要素／セクションidとクエリidはストアidです。`document`ブロックはソースSHA-256を記録します。`serve`の生`layout-model` JSONではありません。クロスドキュメントのレイアウト可搬性は依然として提供されません。

---

## 8. プラットフォーム実現性

問題は「バイナリが実行できるか？」だけでなく、「同じエンジン操作が実行できるか？」です。エンジンは共有部分であり、アダプタはプラットフォーム作業です。

**基準の根拠（ステージ1以前）。** 元のレビューで実行したAppleランタイムは**iOSシミュレータ**の実行（iPhone 17、iOS 26.0）であり、物理デバイスでもネイティブmacOSバイナリでもありません。LinuxとWindowsの所見はチェックインされたソースとビルド記録（[`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md)、[`docs/developers/build/windows.md`](build/windows.html)§6b、§6d、およびワークフロー）から得たもので、ここでは実行していません。**現在のmaster：** ステージ1（M3）は`MADHeadlessDocument`上で同じ`CLI/Source`ツリーから構築されるネイティブmacOS CLI（`./Mac/build.sh --cli`、`--install-cli DIR`でインストール、`MAD Designer.app`に同梱）を出荷します。LinuxランタイムイメージとWindows `mad.exe`もステージ2 CLIをビルドします。安定`v0.8.0`リリースはネイティブmacOS CLIとすべてのステージ1／2 CLI追加およびMADQLより前です。

| プラットフォーム | 単発実行ファイル | `serve` | エンジンを通じたオーサリング | 認証情報 | 根拠と状態 |
| --- | --- | --- | --- | --- | --- |
| Linux | あり：ランタイムイメージのPATHにあるネイティブ`mad`（[`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md)、`Linux/verify-cli.sh`） | あり | あり：同じ`MADCLIServe`とステージ2ソースがコンパイルされる | Secret Service（libsecret-1付き`--store user`）、サービスマップ、1回使用入力。ドキュメント内にストアなし | masterで出荷済み。`Linux/verify-cli.sh`がステージ2プロセススイートを実行。見て[`cli.md`](cli.html)§4.2 |
| Windows | あり：ネイティブ`mad.exe`（[`docs/developers/build/windows.md`](build/windows.html)§6b、§6d） | あり。WPFシェルが使う | あり。パッケージ済みアプリは`mad.exe`を同梱し、ステージ2 CLIもビルドされる | Windows Credential Manager（`--store user`）、サービスマップ、1回使用入力 | masterで出荷済み。見て[`cli.md`](cli.html)§3.4と[`docs/developers/build/windows.md`](build/windows.html)§6b、§6d |
| macOS | あり：macOS上のネイティブ`mad`（`./Mac/build.sh --cli`、`--install-cli DIR`、`MAD Designer.app`に同梱。`MADHeadlessDocument`を使う） | あり | あり：Linux／Windowsと同じ`MADHeadlessDocument`経路 | Keychain（`--store user`）、サービスマップ、1回使用入力 | masterで出荷済み（M3）。安定`v0.8.0`はそれより前。見て[`cli.md`](cli.html)§4.2 |
| iOS | プロセスなし。サンドボックスに`exec`はない | 長時間実行プロセスとしては意味がない | インプロセスエンジンのみ | Keychainプロンプト／アプリ内 | 物理デバイスのテストなし。提案の製品作業（App Intent／Shortcutsアダプタ、ステージ3以降） |

### 8.1 macOS

**masterの状態：出荷済み（M3）。** 12のフレームワークは`macosx`向けにビルドし、ネイティブCLIターゲットはLinuxやWindowsのビルドと同様に`MADHeadlessDocument`上でそれらをリンクします。`./Mac/build.sh --cli`は`Mac/build/mad-cli/mad`をビルドし、`--install-cli DIR`はバイナリ、フレームワーク、モデル、メッセージカタログをインストールし、`MAD Designer.app`はバイナリを同梱します。安定`v0.8.0`リリースはこの移植より前です。原ドラフトの提案選択——ネイティブターゲットをビルドするか、macOSオーサリングをアプリ専用機能と述べるか——はビルドすることで解決されました。実装と現在の検証は[`docs/developers/cli.md`](cli.html)§4.2と`Mac/build.sh`に文書化されています。

**原移植前チェックリスト（歴史的）。** 移植を見積もる前に、ドラフトは検証すべき事項を列挙しました。移植はその後これらに対応したため、この一覧は実装が満たした要件であり、現在のギャップではありません：

1. 12のフレームワークすべてが、Simulator、Xcode、Dockerを実行時に使わずに、それぞれの`macosx`スライスから`macosx` CLIターゲットへリンクすること。
2. Apple CLIが`MADocument`から`MADHeadlessDocument`へ切り替わり、クエリスコープの`apply-connection`、`node-result`、`layout-model`操作がLinux／Windowsと同じように機能すること。
3. Chinookの作成からエクスポートまでのシナリオと2ソースのコンポジションシナリオが、クリーンなマシンから端から端まで実行されること。
4. コード署名、公証、パッケージング（zip／インストーラ）、バイナリのサイズと起動が、インストールされるツールとして許容できること。
5. 同じMADQLコーパス、バイト同一のエクスポート、レイアウトチェックが`macosx`で合格すること。

**masterで取って代わられた：** 移植は実装済みです。この作業は未解決のままではなく、チェックイン済みのビルドとプロセススイートで検証済みとして扱ってください。

### 8.2 iOS

**masterの状態：提案、未実装。** アプリはサンドボックス化され、長時間実行プロセスを持たず、別のバイナリを実行できません。このレビューでは物理デバイス上のiOS動作はテストしていません。以下は設計であり、本ファイルの他の箇所のAppleの根拠はSimulatorのみです。したがって有用なiOSアダプタはシェルではなく、ドキュメントスコープのアクションです。

- **呼び出し。** App Intent／ショートカットアクション、またはアプリ内の「実行」パネルが、argv配列と、ユーザーが選択したセキュリティスコープ付きファイルハンドルを受け取ります。同じエンジン操作をインプロセスで実行し、stdoutバイト、stderrバイト、終了コード、任意の出力ドキュメントを返します。
- **意味のあるケイパビリティ。** 選択したドキュメントに対する`inspect`、`describe`、`query`、`refresh`（Keychainで解決した認証情報またはプロンプト付き）、`export`、`madql check/emit/apply`、`layout emit/apply`。`serve`はなく、任意パスもなく、永続的な認証情報ファイルもなく、システムの予算を超えるバックグラウンド更新もありません。
- **必要な作業。** App Intents／ショートカット統合、セキュリティスコープ付きブックマーク付きドキュメントピッカー、Keychain認証情報リゾルバとプロンプト、更新用のバックグラウンドタスク処理、出力ドキュメント用の共有／エクスポート経路。これはビルドフラグではなく製品作業です。

**未解決。** iOSのエントリポイント、および別ブランドのビューアが新しいドキュメントを生成してよいか。推奨：オーサリングはMAD Designerに残し、ビューアはドキュメントを実行およびエクスポートできるが、新しいものは書けないようにします。**masterの状態：** 未実装の提案製品作業です。iOSアプリはリリース間で、2027年初頭に戻ります。このアダプタはM3以降です。

### 8.3 適合性

**masterの状態。** `CLI/Tests/contract-conformance.py`がライブJSONエンベロープを生成スキーマとパーサー要件に対して検証し、macOS／Linux／WindowsプロセススイートがCLIテストを実行します。下の完全なクロスプラットフォームマトリックスは依然として将来の適合性目標（ステージ3／iOS）です。ステージ3Cはエンジン永続化カバレッジ（Apple/Linux/Windows上の`MADQLDocumentPersistenceTests`）とCLIの現代ドキュメントライフサイクルフィクスチャ（`run-madql-document-tests.sh`、`run-modern-payroll-tests.py`）を追加します。ライブドライバパリティと物理iOSパフォーマンスは依然として検証待ちです。§5.2の数値終了コードはmasterですでに固定されています。

**提案。** プラットフォームは、参照ビルドと同じエンジンリビジョンを実行し、同じ正規バイト、診断、終了ステータスを生成する場合にのみコマンドを主張できます。

1. Linux、Windows、ネイティブmacOS、iOSアクション上のMADQLコーパス（`madql-spec.md`§7）：正規バイト、診断、スキーマ、行バッグ、生き残ったレイアウトバインディング。
2. ドライバ呼び出しの計装：emit、両方のチェックモード、applyはソース接続をゼロにする。ソース、解析、ステージング保存、公開の失敗を注入し、前後のベースと出力先のバイトを比較する。
3. インストール済みバイナリのテスト。空白を含むパスとUTF-8識別子を含む：作成、発見、編集、適用、再オープン、更新、エクスポート、認証情報バインディング。
4. チェックイン済みの通常、コンポジション、レガシー、SQLエントリドキュメント。生成フィクスチャに依存しない。忠実なエクスポートまたは指定された`E_UNREPRESENTABLE`。各ホスト上のGUIからテキスト、テキストからGUIへの編集。
5. コマンド／serve一覧はレジストリから生成される（`mad capabilities --json`と`mad contract --json`）。§5.2の数値終了コードはmasterで割り当て済み。

---

## 9. 出荷済みJSON契約との互換性

**masterの状態。** `mad serve`は改行区切りJSONセッション境界のままで、基準メソッドと応答形状は保たれ、追加フィールドが加わりました（refreshと`node-result`が`generation`/`publishedAt`を報告し、`export`はレビュー済み`generation`を受け付け、リカバリメソッドと`document-info`セッション状態が存在します）。提案された`engine-info`追加は**masterで未実装**です：`engine-info`は`protocolVersion`、エンジン識別情報、ケイパビリティ（リカバリメソッドを含む）を返しますが、`commandContractVersion`や`madqlVersions`は返しません。単発呼び出し元は`mad version --json`からそれらを読みます。

**提案。** `mad serve`は置き換えません。そのメソッド、パラメータ、応答は後方互換のままです。新しいメンバーは追加的です。新しい任意パラメータは古い呼び出し元に無視され、古いサーバーには文書化されたデフォルトがあります。ドラフトは`engine-info`が`version --json`と同じ`commandContractVersion`と`madqlVersions`メンバーを得ることを提案しました。masterではその追加が依然として欠けています（上の状態を参照）。

保たなければならない既存の意味が1つあります。`serve`の`error.code`はCLIの0〜5の語彙で、コンポジション更新の失敗は`source`オブジェクトを運びます。新しいプロセス終了コードへ振り直さないでください。2つの語彙は設計上異なります（§5.2）。これはmasterでも当てはまります。

**未解決（masterでも未解決）。** `mad serve`が単一行のMADQLプログラムをメソッド（`madql-check`、`madql-apply`）としても受け付け、長時間実行クライアントが単発プロセスを起動せずにテキストを使えるようにすべきか。推奨：はい。ただし単発動詞と共有エンジンエントリポイントが存在した後に限ります。薄い射影であり、2つ目のパーサーではありません。masterはそのようなserveメソッドを公開しません。MADQLテキストは単発コマンドのみで扱われます。**ステージ3C：** リビジョン5 MADQL永続化、現代オーサリング、ドキュメントパラメータIDは新しいserveメソッドとして公開されません。serveは既存のプロトコルを通じてドキュメントを開き、単発/ネイティブパスが現代MADQL実行を所有します。

---

## 10. マイルストーン

**masterの状態。** M1a、M1b、M2、ステージ3C、およびM3のmacOS半分が実装されています。スタンドアロンMADQLと現代のリビジョン5ドキュメント永続化/パラメータはmasterで出荷され、レガシー`MADQL 1;`編集プロファイルは狭い境界のままです（[`cli.md`](cli.html) §3.12参照）。iOSアダプタ（M3）は提案のままです。ジョブ、シェル、MCPはステージ3のままです。安定`v0.8.0`リリースはM1a、M1b、M2、ステージ3C、ネイティブmacOS CLIより前です。表は元の計画です。

| マイルストーン | 成果物 | 解き放つもの |
| --- | --- | --- |
| **M1a — ディスカバリと操作** | `version --json`の追加、`inspect --json`、`describe --json`、`query --query/--json`、試行／利用可能と0行／失敗の区別を持つ`refresh --json`、`result --json`、`mad credentials add/list/remove`と`--credentials-file`、`mad layout emit`（読み取り専用）、射影された`serve`ハンドラの共有エンジンエントリポイント | シナリオ1（`serve`を通じたオーサリング）、3（`inspect --json`経由のグラフ、`refresh --json`経由のソースごとの失敗）、4（無人実行とキャッシュ読み取り） |
| **M1b — クエリテキスト** | 既存ドキュメント用の`mad madql check/emit/apply`（クエリグラフのみ） | シナリオ2（テキストクエリ編集とレイアウトemit）とレイアウトを失わない的を絞ったクエリ変更 |
| **M2 — テキストによるオーサリング** | `mad create`、`mad layout check/apply`、コンポジション動詞（`create --empty`、`import`、`compose input/outputs`）、`export --query`、必要なら可搬なレイアウトid | §4.1のテキストのみのパイプラインと完全な単発コンポジションオーサリング |
| **M3 — プラットフォーム同等性** | `MADHeadlessDocument`上のネイティブmacOS CLIターゲット、iOS App Intent／ショートカットアダプタ、§8.3の適合性マトリックス | すべてのプラットフォームで同じ作業を、仮定ではなく測定で |

M1a／M1bは意図的にレイアウトとコンポジションのオーサリングを`serve`に残します。それは作業のギャップではなく、出荷済みのオーサリングエンジンであり、テキスト形式を設計する前に2つ目のレイアウト表面を構築するのを避けます。M1を分割することで、低リスクのディスカバリ／操作作業が、MADQLが必要とするグラフ差分を待たないようにします。

**masterでの計画との相違：** 認証情報ファミリーは`--credentials-file`なしで出荷されました（代わりにネイティブプロファイルとサービスマップ）。`madql save`と`check --for-save`はM2オーサリング表面とともに出荷され、ステージ3Cでは現代の候補2プログラムをコンテナ機能`madql-definition`を持つリビジョン5ドキュメントとして永続化します。`layout init/verify/preview/kinds`、`labels`、`sources`移行、`compose init/check/build`、`diff`も追加されました。現代のドキュメントの`refresh`/`export`は型付きパラメータを受け付け、厳密なレシートv2 IDを公開します。

**歴史的計画注記（masterで取って代わられた）。** 明確化されたMADQL目標はレイアウト非依存の射影、ソースバインディング／認可契約、ドキュメントなしの実行器を必要としました。これらは実装されています：スタンドアロンプログラムは明示的な出力、バインディングファイル、認証情報モード、ドキュメントなしの実行器を使い、現代のドキュメントは明示的な公開出力とパラメータをリビジョン5で永続化し、レガシー`MADQL 1;`編集プロファイルは狭い表現可能サブセットのままです。M1a／M1b／M2／M3の順序はそれ以外は変わりません。

---

## 11. 未解決の決定

1. **ネイティブmacOS CLI。** `macosx`ターゲットをビルドするか、CLI同等性をLinux／Windowsのみと宣言するか。推奨：M3で`MADHeadlessDocument`上にビルドし、`serve`のヘッドレス専用操作が動くようにします。**masterで解決済み：** ビルド済みで出荷済み（M3）。安定`v0.8.0`リリースはそれより前です。
2. **iOSエントリポイント。** App Intent、ショートカットアクション、アプリ内ランナー、またはなし？ビューアはドキュメントを書くか？推奨：オーサリングはDesignerのみ、ビューアは読み取り／実行／エクスポート。**masterでも未解決：** 提案のみで、アダプタは未実装です。
3. **レイアウト交換。** 交換形式は`layout-model` JSONか、名前を持つ正規化ドキュメントか。推奨：M2ではモデルJSON。名前はクロスドキュメント可搬性のみに。**masterで解決済み：** 安定フィールドキーとソースSHA-256を持つ正規化されたバージョン付きレイアウトモデルv1。クロスドキュメント可搬性は依然として提供されません。
4. **MADQLによる作成。** プログラムは何もないところからドキュメントを作成できるか、作成はCLI／`serve`操作に留まるか。推奨：作成はMADQLコア1の外。CLIがidを割り当て、MADQLは既存グラフを編集します。`madql-spec.md`§8はこれを未解決のままにしています。**masterの状態：** 言語には依然としてドキュメント作成文がありません。`mad madql save`は、バインディングとスキーマスナップショットまたはライブカタログが供給されると、スタンドアロンプログラムから新しい`.mad`を構築します。**ステージ3C：** 現代の候補2プログラムは正規化された定義行と生成されたテーブルレイアウトを持つリビジョン5ドキュメントとして永続化されます。レガシー`MADQL 1;`プログラムは狭いレガシープロファイルのままです。
5. **ノードごとの更新状態。** `refresh --json`はノードごとの件数を報告するか、ルート件数と失敗ソースのみか。推奨：M1aではルート件数と失敗ソース。エンジンが部分成功を報告できるまでは`result --query`からノードごとの件数を得ます。**masterの状態：** `refresh --json`は選択したノードの試行と`available`結果を報告します。ノードごとの試行件数は報告されず、`result --query`は1つのノードをオフラインで読みます。[`cli.md`](cli.html) §3.3を参照してください。
6. **`--credentials`のargv秘密。** 互換性のために残すか、散文で非推奨にするか、削除するか。推奨：残し、警告し、ファイルを文書化された経路にします。**masterで解決済み：** `--credentials USER:PASS`は削除されました。1回使用のstdin、プロンプト、OSストア、またはサービスマップを使ってください。安定`v0.8.0`リリースは依然としてそれを受け付けました。
7. **終了コード6と7。** ディスパッチャ一覧（§12）の後に凍結します。将来のコマンドが別個のエラークラスを必要とする場合は、振り直しではなく8を得ます。**masterで解決済み：** コード6、7、8、9、10、130は`MADCLIKit.h`で割り当て済みです（§5.2参照）。新しいクラスを必要とする将来のコマンドは新しいコードを得て、振り直しはしません。
8. **クエリスコープのエンドポイント上書き。** コンポジション上の`--source`と`--host`／`--port`／`--database`か、上書きなしとするか。推奨：`--source`形式を認証情報のエンドポイント比較前に適用します。**masterで解決済み：** `refresh`/`export`上の`--source`（クエリidまたはリーフ名）と`--host`/`--port`/`--database`は1回限りの接続です。複数リーフのドキュメントはソースを名指さなければならず、保存済み認証情報はエンドポイント不一致でフェイルクローズし、上書きは決して公開しません。[`cli.md`](cli.html) §3.3を参照してください。
9. **スタンドアロンMADQL実行。** ソースバインディング形式と認可、ドキュメントなしの実行器と結果マテリアライズ、`.mad`への保存は、[`madql-spec.md`](madql-spec.html)§8の決定13〜15における未解決の選択肢です。このドラフトは呼び出し、結果エンベロープ、終了コードを担い、バインディングやストレージの設計は選びません。**masterの状態：** スタンドアロン`run`/`check`/`plan`、バインディングファイル、別個の認証情報モード、ドキュメントなしの実行器、`madql save`は実装されています。**ステージ3Cの解決：** 現代の候補は明示的な出力、型付きパラメータ、安定したブリッジIDを持つリビジョン5で永続化されます。レガシー`MADQL 1;`プロファイルは狭い境界のままです。レイアウトフリーのレポートとレガシーの退場は将来の決定のままです。

---

## 12. 検証ログ

**歴史的基準ログ。** このログは2026-12-03に、`a84df882f`からビルドしたバイナリ（エンジン9.1、`MADBuildInfo` `r5260`。当時このドラフトディレクトリが未追跡だったため`sourceDirty`は`true`）を**iOSシミュレータ**（iPhone 17、iOS 26.0）で実行しました。そのコミットの`CLI/Source`は安定`v0.8.0`タグと同一です。このレビューでは物理iOSデバイス、ネイティブmacOSバイナリ、Linux／Windowsバイナリは実行していません。これは現在のmasterやステージ1／2コマンドの検証ではありません。

現在のmasterの検証はチェックイン済みのプロセススイートにあります：`CLI/Tests/run-cli-tests.sh`、`run-authoring-tests.sh`、`run-sales-first-report-tests.sh`、`run-grouped-rendering-tests.sh`、`run-credential-offline-tests.sh`、`run-secret-service-tests.sh`、`run-output-tests.sh`、`run-localization-tests.sh`、`CLI/Tests/contract-conformance.py`、`CLI/serve-protocol.py`。このページはそれらの結果を繰り返しません。

| チェック（ステージ1以前の基準） | 結果 |
| --- | --- |
| `mad help`、`mad version --json` | ヘルプは8つのコマンドとフォーマットを列挙する。バージョンJSONには`commandContractVersion`も`madqlVersions`もない |
| `CLI/Fixtures/London.portable.mad`に対する`mad inspect` | v1コンテナ、4メンバー、41セクション、25要素 |
| `Samples/Reports/Chinook-Composition.mad`に対する`mad schema` | 2つの`Sqlite 3`スキーマ、各11テーブル |
| 同じコンポジションに対する`mad query` | ルートではなく最初のソースクエリのSQLを出力 |
| `Samples/Reports/chinook.sqlite3`に対する`mad serve`の`create` | ドキュメントを作成し、11テーブルをインポート |
| `mad serve`の`add-table`×2、`add-link`、`set-link-type` | 要素追加後のクエリモデルは4つのアクティブ列を持つ |
| `mad serve`の`layout-model`、`add-element`、`set-element-content` | ラベルと3つのデータフィールドを追加。レイアウトモデルがそれらを報告 |
| `mad serve`の`refresh` | `rowCount` 347、`elapsed` 0.055秒 |
| `mad serve`の`node-result` | 347行、4列 |
| `mad serve`の`export` `json`、`json-report`、`csv` | 59,274／183,691／17,605バイトを書き出し |
| `mad serve`の`write`後に単発`inspect`／`query` | 保存したドキュメントが再度開く。クエリは結合を示す |
| `mad serve`の`create-empty`＋`MySQL.employees.mad`の`import-child`、認証情報なし | 更新はコード4と`source {name, queryId, connectionString}`で失敗 |
| 同じ操作で`sourceCredentials`あり、サーバーなし | 更新はコード4、「could not connect」、同じソースオブジェクトで失敗 |
| 保存したインポート済みコンポジションに対する単発`mad refresh` | テキストエラーが`'employees'`を名指す。終了は更新失敗4 |
| `Samples/Reports/Chinook-Composition.mad`に対する`mad refresh` | 347行、終了0 |
| ここでの`CLI/Fixtures/London.portable.mad`に対する`mad refresh` | 終了4：SQLiteファイルがこのシミュレータにインストールされていないため、これはクエリ結果ではなく環境失敗 |

ソースとビルド記録から読んだもの（実行せず）：Linuxランタイムイメージと`verify-cli.sh`、Windowsの`mad.exe`ビルドとWPFシェルによる`serve`の使用、`docs/developers/data-sources.md`の認証情報ソースとストア、`MADHeadlessDocument.m`と`MADDocumentStore.m`のステージング更新とキャッシュ名前空間、`MADQueryFull.m`と`MADQueryActiveQueryFields.m`のクエリグラフ射影規則、`MADSQLQueryCompiler.m`のSQLエントリコンパイラとその`sqlSourceText`書き込み、`MADCLIServe.m`のレイアウトとコンポジションハンドラ。

ここで検証していないもの：物理iOSデバイス（App Intents、セキュリティスコープ付きブックマーク、Keychain、バックグラウンド制限）、ネイティブmacOS CLI、LinuxとWindowsのバイナリ、ライブのMySQL、PostgreSQL、SQL Serverサーバー、同じ出力先で競合する並行ライター、347行のChinook実行を超えるスケール。ネイティブmacOS移植の作業量は§8.1のチェックが行われるまで未見積もりでした。これらはすべて歴史的基準の記述で、現在のプラットフォームビルドとテストは[`cli.md`](cli.html) §4とプラットフォームビルドページに記述されています。

### 参照

- [`docs/developers/cli.md`](cli.html) — 出荷済みCLIガイド（ステージ2およびステージ3C）。
- [`docs/developers/data-sources.md`](data-sources.html) — ソース、接続、認証情報の契約。masterの出荷済み認証情報コマンドは[`cli.md`](cli.html) §3.4にあります。
- [`docs/developers/build/windows.md`](build/windows.html)§6d — `serve`メソッド表とWindowsプロセス境界。
- [`docs/developers/sql-entry.md`](sql-entry.html) — 既存のSQLパーサー、リゾルバ、コンパイラ、アトミック適用。MADQLのSELECT本体はこれを再利用する。
- [コンポジションレポート](../composition.html) — ノード単位のモデル。クエリスコープのレイアウト、describe、node-result、エクスポート契約は内部記録`docs/project/design/MAD_COMPOSITION_NODE_VIEW.md`§3.3-3.4bにあります。
- [`CLI/Source/MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m) — 出荷済みserveメソッド。[`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py) — 端から端までのチェック。
- [`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m)、[`CLI/Source/Commands/MADCLIReportCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIReportCommands.m)、[`CLI/Source/Commands/MADCLIAuthoringCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIAuthoringCommands.m)、[`CLI/Source/Authoring/MADCLIEditingProfile.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLIEditingProfile.m)、[`CLI/Source/Authoring/MADCLILayoutInterchange.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLILayoutInterchange.m) — 現在のレジストリパーサー、レポートコマンド、オーサリングコマンド、編集プロファイル、レイアウト交換。[`CLI/Tests/run-authoring-tests.sh`](https://github.com/mthomason/MAD/blob/master/CLI/Tests/run-authoring-tests.sh) — オーサリングプロセステスト。
- [`madql-spec.md`](madql-spec.html) — 実装済みの候補2スタンドアロン言語、その文法、リビジョン5ドキュメント永続化、型付きパラメータ、および往復コーパスを持つレガシー`MADQL 1;`編集境界。

## Stage 2.1 の修正（master）

これらの修正は現在のmasterの振る舞いを記録します。安定`v0.8.0`リリースはそれらより前です。保存プロモーション、トランスポート最小要件、小数位、リカバリの完全な修正は[`cli.md`](cli.html) §9を参照してください。

完全なプレビューの明示的な保存は、更新後に定義が編集されておらず、プレビューに上限や上書きがなく、「別名で保存」が相対 SQLite ソースの解決先を変えず、（パラメータ化された MADQL ドキュメントについては）定義ダイジェスト、パラメータ宣言ダイジェスト、キー付き値フィンガープリント、ソースIDが意図した保存済み定義とパラメータに一致する場合、世代レシート取引を通じてプレビューを昇格します。保存の応答には `"promoted": true|false` が加わり、公開に失敗した場合はプレビューを保持して `promotionError` を報告します。serve の更新は、セッションを開いたときのトランスポートポリシーを繰り返すか強化できますが、弱いモード、異なるサーバー名、異なる CA 内容は接続前に `E_DENIED` で失敗します。宣言された SQLite の小数位は実行と CSV/テキスト出力を通じて保持されます。

## Stage 3Cの修正（master）

これらの修正は現在のmasterの振る舞いを記録します。安定`v0.8.0`リリースはそれらより前です。出荷済みインターフェースは[`cli.md`](cli.html)と[`madql-spec.md`](madql-spec.html)を参照してください。

現代の候補2 MADQLドキュメントは、正規化された`RptqMADQL*`テーブル、`sha256:`ダイジェストで検証された正規テキスト、安定したクエリ/フィールドブリッジ行、コンテナ1.1機能`madql-definition`と`query-composition`を持つストアリビジョン5（`MADStoreMADQLVersion = 5`、`MADStoreMaximumReadableVersion = 5`、`MADQLDocumentFormatVersion = 1`、`MADQLDocumentLanguageVersion = 1`）で永続化されます。リビジョン2–4は読み取り可能で不変のままです。リビジョン5の移行/書き込みはトランザクション型でリーダーファーストであり、未知の機能や欠落/不正なrequirementsレコードはストアを開く前に拒否され、破損した定義はフォールバックせずに`MADStoreErrorInvalidMADQLDefinition`で失敗します。`madql save|emit|apply`、`check --for-save`、`describe`/`query`/`validate`はこの構造を使用します。レガシー`MADQL 1;`編集プロファイルは狭い境界のままです。

型付きパラメータは、スタンドアロンの`run`/`check`/`plan`と現代のドキュメントの`refresh`/`export`（`--param NAME=JSON`、`--params FILE`）で受け付けられ、認証情報、接続、公開、成果物作成の前に検証され、`.mad`、キャッシュ、レシート、テレメトリ、ログに決して保存されません。パラメータ化された世代はレシートバージョン2を使用し、`parameterDeclarationDigest`と、ドキュメントとレシートの外に保存される公開キャッシュごとのキーで計算された正確な`parameterValueFingerprint`オブジェクト`{"scheme":"MAD-PARAM-VALUES-V1","algorithm":"hmac-sha256","keyId":"<64 hex>","digest":"<64 hex>"}`を持ちます。キーの欠落/不一致、誤ったレシートバージョン、不正なフィンガープリント、変更されたパラメータ値は`E_GENERATION`でフェイルクローズし、以前の世代を再利用できません。キャッシュ読み取り、固定読み取り、セッションプレビューの昇格は、定義ダイジェスト、宣言ダイジェスト、値フィンガープリント、ソースIDを検証します。SQLiteの宣言された`DATE`/`DATETIME`/`MONEY`とマーカーのない`NUMERIC`/`DECIMAL`はレガシー`MADDataTypeNumber`マッピングを保ちます。型付き時間/通貨セマンティクスには別のバージョン付き移行が必要で、安全でない数値述語は拒否されます。

