---
layout: default
title: "`mad`コマンドインターフェース（ドラフト）"
description: "提案中のヘッドレスコマンド契約の作業ドラフト：ディスカバリ、シナリオ、レイアウト、認証情報、プラットフォーム実現性。"
lang: ja-JP
---

# `mad`コマンドインターフェース（ドラフト）

**ステータス（2026-12-13）。** ステージ2はこのドラフトが提案するオーサリング表面を出荷します。ジョブ、シェル、MCPはステージ3のままです。以下の表がマイルストーンの状態を記録し、続く提案テキストは設計記録として保持されます。出荷済みのコマンド表面、オプション、出力は[`cli.md`](cli.html)に文書化されています。

| マイルストーン | 状態 | 出荷されるもの |
|---|---|---|
| M1a ディスカバリと操作 | **出荷済み** | `version`の追加、`inspect`／`describe`／`query`／`refresh`／`result`のJSON、認証情報、`result`と世代固定 |
| M1b スタンドアロンMADQL | **出荷済み** | `run`／`check`／`plan`（`madql`エイリアス）、`sources list/show/test/schema`、`demo` |
| M1b 既存ドキュメントのクエリテキスト | **出荷済み** | `madql emit`、`madql apply`、`madql save` |
| M2 テキストによるオーサリング | **出荷済み** | `create`、`layout check/apply`、コンポジション動詞 |
| M3 ネイティブmacOS CLI | **出荷済み** | `Mac/build.sh --cli`、`--install-cli DIR`、`MAD Designer.app`内のバイナリ |
| M3 iOSアダプタ | 提案 | App Intent／Shortcutsのドキュメントアクション |
| 認証情報 | **出荷済み** | プロファイル、バインディング、Keychain、Credential Manager、サービスマップ、1回使用入力、エンドポイント固定 |
| 世代 | **出荷済み** | `generation.json`レシート、`--generation`、`--cached`、`--max-age-seconds` |
| 更新のエンドポイント上書き | **出荷済み** | `--source`/`--host`/`--port`/`--database`は1回限りの接続を記述する。保存済みの資格情報はエンドポイント不一致で引き続きフェイルクローズする |
| レイアウト、コンポジション、ジョブ、シェル、MCP | **一部出荷済み** | `layout`、`compose`、`labels`、`sources`、`diff`を出荷。`job`、`shell`、`mcp`はステージ3 |

§1、§8、§12の測定値はステージ1以前の基準（`a84df882f`）を記述しています。ネイティブmacOS CLIやスタンドアロンMADQL実行が存在しないと述べている箇所では、上の状態表と[`cli.md`](cli.html)がそれらに取って代わります。提案テキストは書き換えられていません。

以下の各主張は**出荷済み**、**提案**、**未解決**のいずれかで示します。

- **出荷済み**は、現在のソースまたは現在のバイナリの実行がそうしていることを意味します。
- **提案**は、このドラフトが指定マイルストーン（§10。通常は最初の実用リリース）に課す要件です。意図的に断定調で書いていますが、リリース済みバイナリは実装していません。
- **未解決**はメンテナが下す製品または設計上の決定です。このドラフトは選択肢を挙げ、1つを推奨します。

インターフェースは、ヘッドレス呼び出し元が完了しなければならない作業に対して評価します。つまり、アプリなしでレポートを開き、編集し、実行し、検査するスクリプトまたはビルドジョブです。この前提は出荷済みコマンドを変えません。インターフェースを評価する対象の作業を定めるものです。

---

## 1. 現在存在するもの

### 1.1 単発バイナリ

`mad <command> [options] <document.mad>`は8つのコマンドをディスパッチします
（[`CLI/Source/main.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/main.m)、
[`CLI/Source/MADCLI.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.m)）。コマンドは最初の位置引数で、2番目はドキュメントです。オプションはコマンドの前後どちらでも受け付け、`--name=value`の綴りも受け付けます。未知の`--`オプションはすべて使用法エラーです（`MADCLI.m:118-252`）。

| コマンド | **出荷済み**の動作 | 機械出力 |
| --- | --- | --- |
| `inspect` | コンテナのみを読みます。フォーマット、メンバー、ジェネレータ、ストア、WAL、サムネイル、セクション／要素数、キャッシュの占有量。 | テキストのみ。 |
| `schema` | ドキュメント内の各`RptqDatabase`の取り込み済みスキーマをオフラインで出力します。コンポジションでは各ソースのスキーマを順に出力します。 | テキストのみ。 |
| `query` | ドキュメントの`mainQuery`が生成するSQLを出力します。コンポジションではデフォルトのソースクエリを解決し、コンポジションルートは解決しません（§1.4）。 | テキストのみ。 |
| `refresh` | ドキュメントを開き、接続し、（コンポジションまたは通常の）更新を実行し、結果をステージングして公開します。 | stderrへの要約。更新失敗時は終了4。 |
| `export` | ドキュメントを更新してから、`MADReportExporterRegistry`を通じて選択したフォーマットを書き出します。 | stdoutまたは`--out`へバイト。更新失敗時は終了4、エクスポート失敗時は5。 |
| `write` | ドキュメントをヘッドレスで再度開き、`.mad`コピーとして書き出します。編集は行いません。 | stderrへの要約。失敗時は終了5。 |
| `serve` | §1.3で説明する改行区切りJSONプロセス。出荷済みの唯一のオーサリング表面です。 | リクエストごとにstdoutへJSON応答を1つ。 |
| `version` | エンジン識別情報を出力します。`--json`は`protocolVersion`、`engineVersion`、`engineRevision`、`sourceCommit`、`sourceCommitShort`、`sourceDirty`、`capabilities`を出力します。 | `--json`でJSON。 |

既存の終了コードは[`MADCLI.h:13-20`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.h)です。0は成功、1は使用法、2はドキュメントを読めない、3はデータベースに到達できない（serveの接続メソッドのみ）、4は単発の更新／クエリ失敗、5はエクスポートまたは書き込みの失敗です。単発の`refresh`は、認証情報の欠落や到達不能なサーバーを含め、*すべての*更新失敗を4として報告します（[`MADCLIRefresh.m:55-58`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIRefresh.m)）。コード3は単発経路では使われません。

`mad export`は常に先に更新するため、ソースに接触せずに前回公開されたキャッシュをレンダリングする出荷済みの方法はありません（[`MADCLIExport.m:24-66`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIExport.m)）。これは§4.4で重要になります。

### 1.2 キャッシュは外部にあり、ステージングされ、公開される

更新はライブテーブルをその場で上書きしません。`beginRefreshResultWithError:`は新しいステージング世代を開き、`publishPendingResultWithError:`がそのコミットポイントでのみそれを公開済み結果にします（[`MADHeadlessDocument.m:565-625`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADHeadlessDocument.m)）。失敗した更新は以前の公開済み結果を使用可能なまま残します。行が0件の成功した更新は、ステージングされた結果（空でもよい）を公開し、以前の結果を置き換えます。キャッシュディレクトリはドキュメントの正規パスをキーにするため（[`MADDocumentStore.m:57-66`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentStore.m)）、新しいパスに書き出したドキュメントはキャッシュなしで始まります。

### 1.3 `mad serve`が出荷済みのオーサリングインターフェース

`mad serve`は1行につき1つのJSONリクエストを読み、1行につき1つの応答を書き出します。これはWindows WPFシェルが使う契約です。[`docs/developers/build/windows.md`](build/windows.html)§6dがワイヤ形状とメソッド表を記録し、[`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py)が端から端まで検証します。メソッドは5つのグループに分かれます。

| グループ | **出荷済み**のメソッド |
| --- | --- |
| セッション | `open`、`create`、`create-empty`、`shutdown`、`engine-info`、`document-info` |
| 接続 | `test-connection`、`connection`、`apply-connection`（任意の`query`） |
| クエリ定義 | `query`、`query-model`、`add-table`、`remove-table`、`add-link`、`set-link-type`、`swap-link`、`delete-link`、`add-predicate`、`remove-predicate`、`add-group`、`remove-group`、`validate-sql`、`apply-sql` |
| レイアウト | `layout-model`、`add-element`、`remove-elements`、`duplicate-elements`、`move-elements`、`set-element-geometry`、`set-element-content`、`set-element-typography`、`set-element-box-model`、`set-section`、`set-paper-size`、`barcode-types` |
| コンポジション | `add-root`、`add-source`、`add-upstream`、`import-child`、`convert`、`set-root-outputs` |
| データと出力 | `refresh`（任意の`rows`、`credentials`、`sourceCredentials`）、`node-result`（任意の`query`）、`export`（任意の`path`、`query`）、`write` |

メソッド定数は[`MADCLIServe.m:119-164`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m)にあり、ディスパッチャは`MADCLIServe.m:3084-3180`にあります。その背後の操作は、MacとWindowsのデザイナが呼ぶのと同じファクトリと`MADSQLQueryDocument`ヘルパーです。`add-table`は`-addSchemaTableToQuery:`を写し、`apply-sql`は`MADSQLParser`→`MADSQLStatementResolver`→`MADSQLQueryCompiler`を実行し、`layout-model`はDesignerが編集するクエリスコープのレイアウトを読みます。これが当初のドラフトが過小評価していた事実です。**エージェントは`serve`のJSONを話すことで、出荷済みの`mad`バイナリを通じてすでに実質的なオーサリングを行えます。** 単発の動詞はその上に載る読み取り／実行／コピーの便宜です。

`mad serve`はステートフルです。`create`と`create-empty`が初期ドキュメントを書き、その後はすべての変更が開いているドキュメントを編集します。`write`まで何も再びディスクに到達しません。あるプロセスで編集し、別のプロセスで単発の動詞を実行する呼び出し元は、先に`write`しなければなりません。

**各インターフェースがどこで十分になるか。** `mad serve`は今日、あらゆるオーサリング手順に十分です。単発動詞はそうではありません。M1aは、オーサリングを追加せずに、ディスカバリ、更新／結果、認証情報、レイアウト検査をシェルから十分にします。M1bはMADQLクエリ編集を追加します。M2は単発の作成、レイアウト適用、コンポジションの便宜を追加します。§4.1は同じChinookの例を各時点でたどります。マイルストーン表は§10にあります。

### 1.4 出荷済み表面におけるディスカバリと出力のギャップ

これらは、今日ヘッドレス呼び出し元が遭遇する具体的な限界です。

- `version --json`にはコマンド契約または言語のバージョンがありません。呼び出し元は、試して失敗することなく「このビルドはMADQLを理解するか？」と尋ねられません。
- `--json`を尊重するのは`version`だけです。`inspect`、`schema`、`query`、`refresh`はこのフラグを受け付けます（パーサーは任意の場所で任意の`--`オプションを受け取る）が、無視します。それらの出力は散文です。
- `inspect`はコンテナの件数を報告しますが、クエリグラフ、ソース一覧、出力、レイアウトは報告しません。
- `schema`はソーススキーマを出力しますが、どのクエリがどのソースを使うかは出力しません。
- コンポジションに対する`query`は最初のソースクエリのSQLを出力します（`Samples/Reports/Chinook-Composition.mad`で検証済み）。`serve`の`query`はコンポジションルートに対して`""`を返します。どちらもルートの定義を報告しません。
- `refresh`には機械可読な行数、経過時間、失敗ソースオブジェクトがありません。エンジンがソースを名指す場合、テキストメッセージはソースを名指します。
- `export`はノードを選択できません。`serve`の`export`は選択できます。
- `write`はドキュメントをコピーしますが、別のプロセスによる編集を保存することはできません。

公開CLIガイド[`docs/developers/cli.md`](cli.html)§1はかつて、CLIが「ドキュメントを設計しない」と述べていました。これは`mad serve`については誤りです。`mad serve`はドキュメントを作成し、クエリグラフとレイアウトを編集し、コンポジションをオーサリングします。出荷済みガイドは今、単発動詞と`serve`のオーサリングモードを区別します。このドラフトは前方の契約のままです。

---

## 2. このドラフトが変えるもの、変えないもの

**提案、中心となる規則。** コマンドインターフェースには1つのオーサリングエンジンと3つの表面があります。

1. 出荷済みの単発動詞。動作する場所では変更しません。
2. 出荷済みの`mad serve` JSONプロトコル。安定した機械表面として文書化します。
3. 同じエンジン操作をシェルに優しい形式へ射影する新しい単発動詞。クエリグラフの`mad madql`、レイアウト交換の`mad layout`、作成の`mad create`、無人実行の`mad credentials`です。

新しい動詞は、クエリ編集、レイアウト変更、保存、更新、エクスポートの2つ目の実装を含んではなりません。それぞれが`serve`の呼ぶ同じエンジン関数を呼ばなければなりません。`serve`ハンドラが現在インラインでロジックを所有している場合、そのロジックは共有エンジンエントリポイントへ移り、両方の表面がそれを呼びます。

**提案、互換性。** 8つの出荷済みコマンドは、名前、引数、デフォルト、出力テキスト、終了コードを保ちます。オプションは寛容なままです。繰り返したオプションは最後が勝ち、`--format`と`--out`は今日受け付ける場所ならどこでも受け付けます。§5の新しい規則（繰り返したオプションの拒否、`--`によるオプション終端、置換なし出力）は新しいコマンドにのみ適用するため、既存のスクリプトがこのドラフトで壊れることはありません。

**提案、追加的なディスカバリ。** `mad version --json`は2つのメンバーと1つのケイパビリティトークンを得ます。古いエンジンはそれらを省略します。存在しないことは「このビルドは契約を実装していない」を意味します。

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

**未解決。** 既存のケイパビリティ配列がそもそも言語トークンを運ぶべきか。配列はすでにドキュメントのケイパビリティ（`query-composition`）とエンジン表面（`node-result`）を混在させています。代替は別個の`languages`オブジェクトです。推奨：配列を出荷済みのまま保ち、そこへ`madql-core-1`を追加します。1つのトークンのために2つ目のディスカバリ機構を導入しないでください。

**非目標。** このドラフトは、2つ目のクエリ言語（MADQLは対になるファイルにあります）、2つ目のSQLコンパイラ（既存の`MADSQLParser`経路を再利用します）、2つ目のレイアウトモデル（`layout-model`がモデルです）、エンジン内の認証情報ストア、フェデレーションエンジンを追加しません。`.mad`フォーマットやストアリビジョンも変更しません。

---

## 3. 提案する単発表面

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
             save  PROGRAM --out NEW.mad [--bindings FILE]          # future
             check PROGRAM [--against BASE | --bindings FILE] [--json]
             emit  BASE [--out PATH]
             apply PROGRAM --against BASE --out NEW [--json]
mad layout   emit  DOC [--query ID] [--out PATH]                # M1a
             check LAYOUT --against DOC [--query ID] [--json]   # M2
             apply LAYOUT --against DOC [--query ID] --out NEW  # M2
mad credentials add --file FILE DOC --source ID --credentials USER:PASS
                list --file FILE DOC [--json]
                remove --file FILE DOC --source ID
mad serve    [--verbose]                                        # unchanged
mad version  [--json]                                           # extended
```

`DOC`と`BASE`はパスです。`PROGRAM`は標準入力の場合は`-`です。`emit`では、`--out -`または`--out`なしが標準出力を選びます。空白を含むパスは1つのargv要素です。ツールはグロブ展開を行いません。

`mad madql run`は目標のスタンドアロンワークフローです。呼び出し元がバインドしたソースに対してプログラムを実行し、表形式の結果を返します。`.mad`は必要ありません。`mad madql apply`は既存ドキュメント編集ワークフローです。ベースドキュメントを編集し、そのレイアウトと周囲の状態を保持します。`run`の`--against DOC`は任意で、ドキュメントのソースからソース名を解決します。必須ではありません。`save`はスタンドアロンプログラムから`.mad`への将来の橋渡しで、最初の成果物の一部ではありません。

### 3.1 各リリースが何を十分にするか

| インターフェース | 何に対して十分か | Chinookの例 |
| --- | --- | --- |
| 今日：`mad serve` | あらゆるオーサリングと操作の手順。単発動詞は読み取り、実行、コピーのみ | 作成し、テーブルと結合を追加し、ラベルとデータフィールドをオーサリングし、更新し、エクスポートし、保存する |
| 今日：単発 | `inspect`、`schema`、`query`、`refresh`、`export`、`write` | 保存済みドキュメントを読み、更新し、CSVをエクスポートする |
| M1a：単発のディスカバリと操作 | `inspect`／`describe`／`query`／`refresh`／`result`のJSON、`layout emit`、認証情報ファイル | 保存済みグラフを発見し、バインディングで更新し、前回の結果を読み、レイアウトをemitする |
| M1b：単発のクエリテキスト | 既存グラフに対する`mad madql check`／`emit`／`apply` | レイアウトに触れずに述語または結合を変更する |
| 目標：スタンドアロン実行 | バインディングと認証情報を持つ`mad madql run`。`.mad`なし | レポートなしでbillingとledgerを結合する |
| M2：単発のオーサリング | `mad create`、`layout check`／`apply`、コンポジション動詞、`export --query` | 空のディレクトリから作成し、クエリとレイアウトを適用し、ノードをエクスポートする |

**M1aはレイアウトまたはコンポジションの2つ目のオーサリング経路を追加しません。** それらの作業はすでに`mad serve`を通じて実行されます。M1aはディスカバリ、更新／結果、認証情報、レイアウト検査を追加します。M1bはMADQLクエリ編集を追加します。M2は`mad create`、`mad layout apply`、コンポジションの便宜を追加します。M3はネイティブmacOSバイナリとiOSアダプタを追加します。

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
| `mad madql save`（将来） | ストア書き込みとid割り当て | スタンドアロン定義の保存ブリッジ |
| `mad layout` | `serve`の`layout-model`と9つの変更 | 正規JSONエミッタ、ステージングされ競合を検査する適用器 |
| `mad credentials` | `docs/developers/data-sources.md`§3.3と§3.5 | バインディングファイルとエンドポイント検証器。エンジンストアなし |

クエリテキストとレイアウトテキストの作業だけが実質的な新しいエンジン表面です。それ以外はすべて射影です。

---

## 4. シナリオ

各シナリオは作業を名指しし、**出荷済み**の手順（今日実行されるもの）、次に**提案**の単発形式、次にギャップを示します。出荷済みの手順は、§12がそう述べる場合は現在のビルドに対して実行しました。提案の手順は実装されていません。

### 4.1 空のディレクトリから完成したレポートまで

**作業。** ソースのスキーマを発見し、レポートを作成し、そのクエリを定義し、基本レイアウトを設計し、更新し、結果を検査し、完成したレポートをエクスポートします。

**出荷済み。** `mad serve`はすでにこの作業を完了します。以下の手順は`Samples/Reports/chinook.sqlite3`に対する実行から要約したものです。括弧内の結果は実際のものです。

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

- レイアウトモデル（`serve`の`layout-model`、またはM1aの`mad layout emit`）は、すべてのセクションと要素を、そのフィールドバインディング（`field`）、セクション（`section`）、フレーム（`x`、`y`、`w`、`h`）、タイポグラフィ、用紙サイズとともに与えます。接続は不要です。
- `export --format json-report`はページウォークを与えます。`report.pages[].sections[].rows[].lines[]`で、各ラインの`kind`、`frame`、解決済み`text`を持ちます。フィールドがページに到達してレンダリングされたことを証明します。更新するため、到達可能なソースまたは公開済みキャッシュ（同じプロセスでは`node-result`、単発ではM1aの`mad result`）が必要です。
- 書き出したドキュメントを新しいプロセスで再度開き、両方を繰り返します。レイアウトモデルは同一であるべきで、ページウォークは同じセクション、フレーム、テキストを持つべきです。キャッシュ世代は異なってもかまいません。キャッシュではなくレイアウトとレポートを比較してください。

今日`serve`を通じたチェックは次のとおりです。

```jsonc
{"method":"open","params":{"path":"/tmp/fresh.mad"}}
{"method":"layout-model","params":{"handle":0}}
{"method":"export","params":{"handle":0,"format":"json-report","path":"/tmp/fresh.report.json"}}
```

コンポジションでは、`layout-model`に`query`を渡し、`query`とノードスコープのフォーマット（出荷済み契約では`json-report`はルート専用です）で`export`を使ってください。アサーションは具体的です。Report Detailがまだラベル「Album List」を持ち、データフィールドがまだ`Album.Title`、`Artist.Name`、`Album.ArtistId`にバインドされ、フレームがまだオーサリングされた`x`／`y`／`w`／`h`であり、ページウォークがまだアルバムタイトルとアーティスト名を解決することです。Chinookの実行では、それらのフィールドが4つの列と347行を生成しました。レイアウトチェックは、4つの列がまだ設計どおりに配置されていることを証明するものです。

**提案、M1a。** この作業に新しいオーサリング動詞は不要です。`mad serve`がオーサリングの答えのままです。ディスカバリとレイアウト検査がJSONリクエストを必要としないよう、`mad describe`と`mad layout emit`を追加します。M2が`mad create`を追加します。テキスト表面が着地するまで、クエリとレイアウトのオーサリングは`serve`に任せます。

**提案、M2。** テキストのみのパイプライン：

```sh
mad create report.mad --driver sqlite3 --file ./chinook.sqlite3
mad describe report.mad --json
mad madql apply query.madql --against report.mad --out report-query.mad
mad layout apply layout.json --against report-query.mad --out report-designed.mad
mad refresh report-designed.mad --json
mad export report-designed.mad --format pdf --out report.pdf
```

**ギャップ。** (a) 単発表面は作成も編集もできません。(b) `add-element`は6種類——静的ラベル、データフィールド、集計、画像、線、バーコード——を扱い、ドキュメントモデルが宣言するチャート、数式、グループキー、集計関数リスト、空白、ラベルリンクの種類は扱いません（[`MADDocumentObjectType.h:14-25`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentObjectType.h)）。(c) レイアウトモデルはセクションと要素を公開しますが、行は公開しません。エージェントは複数の要素を1つの行の異なる`y`オフセットに配置できますが、バンドに行を追加することはできません。(d) セクション配置以外にzオーダーのプリミティブはありません。(e) 成功したレイアウトはレンダリングによってのみ検証されます。§7を参照してください。

**最初のリリースか後か。** `mad create`と`mad describe`はM1a／M2に属します。欠けている要素種別と行のオーサリングは、製品が必要とする順に後から続けられます。チャート要素、数式要素、グループキー要素はそれぞれ、serveの腕だけでなくレンダラー契約とデザイナ表面を必要とします。§7の受け入れテストが合格するまで「レイアウトの同等性」を主張しないでください。

### 4.2 既存のドキュメントを開き、発見し、1つを変更し、残りが生き残ったことを証明する

**作業。** `.mad`を開き、その内容とケイパビリティを発見し、的を絞った変更を行い、保存し、無関係なレポート内容が生き残ったことを検証します。

**出荷済み。** `mad inspect`はコンテナを報告し、`mad schema`は各ソースのスキーマを報告し、`mad query`は生成された1つの文を報告し、`mad serve`は定義を報告します。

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

**提案、M2。** `mad layout apply`はレイアウト半分をテキストで編集可能にします。それまではレイアウト半分は`serve`の`layout-model`とその変更です。

**ギャップ。** 出荷済みの内容ダイジェストや差分はありません。`inspect`は「このドキュメントにはどのクエリと出力があるか？」に答えられません。`query`はクエリスコープの単発ではありません。レイアウトモデルは`serve`を通じてのみ利用できます。新しいパスへの移動は新しいキャッシュ名前空間を作るため、改訂ドキュメントはベースにキャッシュがあってもキャッシュ行を持ちません（[`MADDocumentStore.m:57-66`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentStore.m)）。検証はキャッシュではなく定義を比較しなければなりません。

### 4.3 異なる接続上のレポートからコンポジションを構築する

**作業。** 異なるデータベース接続を使うレポートからコンポジションを構築し、そのグラフと結合キーを検査し、更新し、1つの接続が利用できない場合に失敗しているソースを識別します。

**出荷済み。** コンポジションのオーサリングは`serve`の担当です。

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

認証情報を供給し、サーバーを停止したままにすると、同じ形が生成されました。`"The source 'employees' could not connect: Can't connect to server on 'mac' (36)"`。`MADOperationRefreshComposed`は`MADOperationRefreshSourceNameKey`、`...SourceQueryIdentifierKey`、`...SourceConnectionStringKey`を埋め、`serve`がそれらを射影します（[`MADCLIServe.m:817-878`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m)）。

**提案、M1a。** `mad inspect --json`は同じグラフを公開しなければなりません。ドキュメント種別、ルート、各クエリの`isRoot`／`isComposing`／名前／id、各リーフのドライバとエンドポイント（秘密は決して含めない）、各コンポジションクエリの上流入力、リンク、順序付き出力です。`mad refresh --json`は失敗時に失敗ソースオブジェクトを、成功時にルートの行数を返さなければなりません。`mad result --query N --json`は更新せずに1つのノードを読まなければなりません。

**提案、M2。** シェルスクリプトがJSON-RPCを話す必要のない小さなコンポジション用の一群：`mad create --empty`、`mad import DOC --report CHILD.mad [--name N]`、`mad compose input DOC --query ID`、`mad compose outputs DOC --query ID ...`。これらは`create-empty`、`import-child`、`add-upstream`、`set-root-outputs`の射影です。

**ギャップ。** (a) 単発のコンポジションオーサリングやノードごとの読み取り／エクスポートがありません。(b) `mad schema`はスキーマを出力しますが、どのクエリがどれを使うかは出力しません。(c) 単発の`query`はルートではなくソースを解決します。(d) コンポジション上のエンドポイント上書きは曖昧です。`MADCLIApplyConnectionOverrides`は`model.hasDatabaseSchemas.anyObject`——順序のない集合——から新しい接続を導出し、それを`updateDatabaseWithConnection:`でドキュメントレベルのデータベースに適用し、名前付きリーフには適用しません。ソースごとの更新はそれを確実に受け取らないため、上書きは1つのソースから導出され、どのソースにも使われない可能性があります（[`MADCLI.m:254-301`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.m)）。**提案：** これらの上書きは単一ソースレポート用に定義します。コンポジション上では、`--source ID`がリーフを選択しない限り使用法エラーとし、`--source`はそのリーフにのみ適用します。これは曖昧なケースにのみ影響する動作変更であり、正しいスクリプトはそれに依存できません。

### 4.4 保存したレポートを無人で実行し、0行と失敗を区別する

**作業。** 確立された認証情報バインディングを使って保存済みレポートを実行し、0行の成功と、以前のキャッシュを無傷で残した失敗した更新を区別します。

**出荷済み。** `mad refresh report.mad --credentials user:pass`は成功時に0、任意の失敗時に4で終了し、`refreshed N rows in S s`をstderrへ書きます。したがって0行の成功は`refreshed 0 rows`を出力して0で終了し、失敗は4で終了してエラーを出力します。`--quiet`では成功要約を抑制し、終了コードだけが信号です。単発動詞にはソースごとの認証情報マップがないため、独立して認証される2つのソースを持つコンポジションは、出荷済みバイナリでは無人実行できません。`serve`の`sourceCredentials`マップならできます。

§1.2のキャッシュ保証は現実です。失敗した更新は以前の公開済み結果を無傷で残します。しかし`mad export`は常に先に更新するため、出荷済みの単発表面は失敗した更新後に生き残ったキャッシュをレンダリングできません。`serve`の`node-result`だけが更新せずに公開済み結果を読みます。ドキュメントを再度開く場合も同じパスの下で公開済みキャッシュを読みます。新しいパスへのコピーは読みません。

**提案、M1a。** 新しい契約を発明するのではなく、[`docs/developers/data-sources.md`](data-sources.html)§3.3と§3.5にすでに書かれている認証情報契約を採用します。

```sh
mad credentials add --file /etc/mad/credentials.json /srv/reports/ledger.mad \
    --source 2 --credentials report_reader:s3cret-one
mad refresh /srv/reports/ledger.mad --credentials-file /etc/mad/credentials.json --json
```

ファイルはレポートの正規絶対パスとソースのクエリidをキーにし、各バインディングは正規化されたエンドポイント（ドライバ、ホスト、実効ポート、データベース、使用時はSQL Serverインスタンス）を記録します。認証情報は実効エンドポイントが記録されたものと一致する場合にのみ解放されます。そうでなければ更新は接続前に失敗し、ソースを名指し、両方のエンドポイントを出力します。ファイルはモード0600で、ランナーが所有します。`--credentials`は互換性のために残しますが、argvの秘密はプロセス一覧に見えるため、このドラフトはファイルを推奨します。

`mad refresh --json`は、選択したクエリについて、試行と現在利用可能な結果の両方を報告します。

```json
{"ok":true,"command":"refresh","query":1,
 "attempt":{"status":"succeeded","rowCount":347,"elapsed":0.06},
 "available":{"generation":"G2","rowCount":347,"publishedAt":"2026-12-03T19:00:00Z"}}
```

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

**ギャップ。** 認証情報ファイル、ソースごとのバインディング、単発のノードごとの読み取りは存在しません。`mad credentials add`は接続を必要としてはなりません。保存されたソースフィールドを読み、エンドポイントを正規化します。エンドポイントを変更するとバインディングは無効になります。`apply --out NEW`は新しいパスを生成し、設計上バインディングを継承しません。

**未解決。** `mad refresh --credentials-file`がコマンドライン上のエンドポイントのソースごとの上書きも受け付けるべきか（現在の`--host`などはコンポジション上で曖昧です）。推奨：`--source ID`と`--host/--port/--database`を、エンドポイント比較の前に対象リーフへ適用し、オペレータがドキュメントを編集せずにレプリカをテストできるようにします。

### 4.5 設定済みソースに対してスタンドアロンMADQLプログラムを実行する

**作業。** レポートに現れたことのない、異なるデータベースシステムの2つのテーブルを結合します。これはMADQLの目標です。`.mad`、レポートグラフ、レイアウトは必要ありません。

**提案の呼び出し。** プログラムは`madql-spec.md`の§0.1の例です。`billing`はMySQLソースに、`ledger`はPostgreSQLにバインドします。呼び出し元は非秘密のバインディングと別個の認証情報ファイルを供給します。

```sh
mad madql run balance.madql --bindings sources.json \
    --credentials-file credentials.json --format json
```

バインディングファイルはドライバとエンドポイントのフィールドのみを保持し、認証情報はその外とプログラムの外に留まります。欠落または未検証のバインディングは`E_SOURCE`（終了6）です。接続できない、または認証情報を拒否するソースはクエリ失敗（終了4）です。`--against report.mad`は任意で、ドキュメントのソースから名前を解決します。プログラムテキストは変わりません。`mad madql save balance.madql --out balance.mad`は定義をドキュメントへ保存する将来の橋渡しで、最初の成果物の一部ではありません。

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

`--format csv`と`--format text`は同じテーブルを書き、`--out`はそれをファイルへ書きます。結果は`.mad`ではなくテーブルです。`apply`は別個の編集ワークフローで、`--against BASE --out NEW`を取り、ベースのレイアウト、グループ、ソース、メタデータを保持します。

**依存。** このワークフローは明確化された目標で、目標のレイアウト非依存の射影、ソースバインディング／認可契約、ドキュメントなしの実行器を必要とします。M1bは既存ドキュメント編集のままで、スタンドアロン実行はその後に続きます。§10のマイルストーン順序はそれ以外は変わりません。

---

## 5. シェルと自動化の契約

### 5.1 呼び出し

**提案。** 文法は`mad <command> [<subcommand>] [options] [operands]`です。

- `mad help`、`mad help <command>`、`mad help <command> <subcommand>`、`mad <command> --help`は使用法をstdoutへ書き、0で終了します。使用法エラーは短いメッセージをstderrへ書き、1で終了します。
- `--`はオプション解析を終了します。それ以降はすべてオペランドです。
- 新しいコマンドで繰り返したオプションは使用法エラーです。オプションの値の欠落は黙ったデフォルトではなく使用法エラーです。未知のオプションは使用法エラーです。
- `-`は、コマンドが定義する場所では`PROGRAM`の標準入力、`--out`の標準出力を意味します。`-`という名前のファイルではありません。
- ファイルオペランドは文字どおりに扱います。ツールはグロブ展開を行いません。

出荷済みパーサーの寛容な規則は出荷済みコマンドに残ります（§2）。

### 5.2 ストリームと終了ステータス

**提案。** 結果はstdoutへ、進捗、警告、診断はstderrへ送ります。これはすでに出荷済みの慣習です（[`MADCLI.m:352-376`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.m)）。`--quiet`は情報的なstderrを抑制しますが、エラーは決して抑制しません。`--verbose`はstderrに詳細を追加し、stdoutには決して追加しません。どのコマンドも端末から読み取らず、プロンプトを出しません。

| プロセス終了 | 意味 | 適用対象 |
| --- | --- | --- |
| 0 | 成功。0行の更新成功を含む | すべてのコマンド |
| 1 | 使用法または呼び出しエラー | すべてのコマンド |
| 2 | プログラム、ベース、ドキュメントを読めない。不正な`.mad`コンテナ | すべてのコマンド |
| 3 | データベースに到達できない（予約。`serve`はJSONエラーコードで使う） | `serve`メソッド |
| 4 | 更新またはクエリが失敗した | `refresh`、`export` |
| 5 | エクスポートまたは書き込みが失敗した | `export`、`write` |
| 6 | 無効なMADQL、非対応の意味論、またはバインディング競合 | `madql`、`layout` |
| 7 | 出力先が存在する、またはステージング公開が失敗した | `create`、`madql apply`、`layout apply` |

コード6と7は**提案**の予約です。出荷済みenumは5で終わり、6や7を使うディスパッチャはありません（[`MADCLI.h:13-20`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.h)で検証済み）。`serve`の`error.code`は同じ0〜5の語彙で、その意味を保ちます。これらの数値を凍結するのは、§12のディスパッチャ一覧を取得してそれらに対して検査した後、かつどちらかのコードが`commandContractVersion`1で広告される前だけにしてください。

### 5.3 JSON出力

**提案。** `--json`は正確に1つのUTF-8 JSONオブジェクトとそれに続く単一のLFをstdoutへ書き、それ以外は書きません。診断はstderrに残ります。整形された呼び出しでは、失敗してもオブジェクトを書きます。コマンドが認識される前に失敗する呼び出し（例：未知のオプション）は、stderrメッセージのみで1で終了してもかまいません。これは`serve`の形であり、新しい形ではありません：`{"ok":true,"command":"...","..."}`または`{"ok":false,"error":{"code":"E_...","message":"...","..."}}`です。

`version --json`は出荷済みの形を保ち、§2のメンバーだけを得ます。JSONが`ok`エンベロープでない唯一のコマンドです。

`check --json`は次を書きます。

```json
{"ok":true,"level":"graph","documentChecks":"pending","diagnostics":[]}
```

`level`はベースが供給されたかどうかに応じて`graph`または`document`です。`documentChecks`は`pending`、`passed`、`failed`です。失敗には少なくとも1つの診断があり、`code`、`message`、nullableな`queryId`、nullableな`span`を持ちます。テキストspanは`startByte`／`endByte`で、0起点、終端排他のUTF-8オフセットです。ドキュメントのみの診断はspanに`null`を使います。秘密はどの出力にも現れません。

キーの順序は契約の一部ではありません。消費者はオブジェクトを解析し、そのバイトは解析しません。

### 5.4 ファイル、上書き、中断

**出荷済み。** `export`と`write`は`--out`へ書き、既存ファイルを置き換えることがあります。その動作は保たれます。

**提案。** 新しいコマンドは決して上書きしません。

- `mad create DOC`は`DOC`が存在すればコード7で失敗します。
- `mad madql apply`と`mad layout apply`は`--out NEW`が存在しないことを要求します。その場での編集は提供しません。それを望む呼び出し元は新しいファイルを書き、古いものを自身で置き換えます。
- `mad layout`と`mad madql`の出力は出力先のファイルシステム上でステージングし、再度開いて検証し、置換なしのアトミックリネーム（macOSでは`renameatx_np(RENAME_EXCL)`、Linuxでは`renameat2(RENAME_NOREPLACE)`、Windowsでは`MoveFileEx(MOVEFILE_FAIL_IF_EXISTS)`）で公開します。競合するライターが先に出力先を作成した場合、コマンドはコード7で失敗し、競合相手をそのまま残します。
- コミットポイント前の失敗または中断では、出力先は無傷で、プロセスがまだクリーンアップを実行できる場合はステージングパスを削除します。ステージング名は文書化するため、`SIGKILL`は半分のドキュメントではなく識別可能な一時ファイルを残します。
- `mad madql apply`と`mad layout apply`は更新しません。キャッシュは正規パスをキーにするため、新しいドキュメントは`mad refresh`が実行されるまでキャッシュを持ちません。

### 5.5 診断と安定したコード

**提案。** 中核となるMADQLコードは`commandContractVersion`1で閉じています。`E_SYNTAX`、`E_VERSION`、`E_DUPLICATE`、`E_REFERENCE`、`E_FIELD`、`E_TYPE`、`E_CYCLE`、`E_ROOT`、`E_BINDING`、`E_UNREPRESENTABLE`、`E_INPUT`、`E_OUTPUT`です。レイアウトは不正なレイアウトドキュメント用に`E_LAYOUT`を追加し、もはや解決しないフィールドまたはセクション参照には`E_BINDING`を再利用します。認証情報は、欠落または不一致のバインディング用に`E_CREDENTIAL`、名前のないまたは未知のソース用に`E_SOURCE`を追加します。コードの追加は契約バージョンの変更です。コードの意味の変更は破壊的変更です。

人間向けメッセージは人間のためのもので、変わる可能性があります。コードはスクリプトのためのもので、変わってはなりません。

---

## 6. ディスカバリと機械可読出力

**提案。** M1aのディスカバリ表面は小さく安定した集合です。

- `mad inspect --json`：コンテナの事実（フォーマット、メンバー、ジェネレータ、ストアリビジョン、WAL、サムネイル）、ドキュメント種別（`standard`／`composed`）、ルートid、各クエリの`isRoot`／`isComposing`／名前、各リーフのドライバと非秘密エンドポイント、各コンポジションクエリの上流idと出力列、セクション／要素数。決して接続しません。
- `mad describe [--query ID] --json`：ドライバトークン、`columns`（`key`、`name`、`table`、`type`）、`tables`（名前とフィールド）。`--query`なしでは出荷済みの全データベース動作を保ちます。`--query`ありでは、リーフは自身のスキーマテーブルを報告し、コンポジションノードは`[]`を報告します。
- `mad query [--query ID] [--json]`：リーフ用の生成SQL。コンポジションルートでは`sql`は`""`で、JSONは上流グラフと出力を運び、`serve`と一致します。単発と`serve`のプレビューは今日異なります。単発は更新が使うアクティブフィールドSQLを出力し（アクティブフィールドを持たないリーフは失敗します）、`serve`は全フィールドプレビューを先に試し、アクティブへフォールバックします。提案する`--json`オブジェクトは、どちらの形式を報告するかを述べなければなりません（`mode: "refresh"`または`"preview"`）。また、`--preview`オプションは全フィールド形式を要求すべきです（SHOULD）。これはこのレビューが見つけた唯一のCLI／MADQL横断ドキュメントの不整合です。
- `mad result [--query ID] [--json]`：接続なしの公開済み結果（`query`、`name`、`rowCount`、`columns`、`rows`）。更新されていないノードはそれを名指すエラーです。

これは、エージェントが散文を解析せずに「このドキュメントには何があり、何ができ、最後の実行は何を生成したか？」に答えるのに十分です。

---

## 7. レイアウトのオーサリングと検証

エクスポートされたデータテーブルは完成したレポートではありません。`mad export --format json`はデータ契約です。`json-report`はレンダリングされた構造（ページ、描画順のセクション、行、種別／フレーム／テキストを持つ線）を追加します。レイアウトは、ページウォークが意図したセクション、行、解決済みテキストを生成する場合にのみ正しいです。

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

レイアウトはクエリスコープです。標準レポートのドキュメントレイアウトでは`query`を省略し、ノードではクエリidを渡します。別のクエリのセクションまたは要素idは拒否されます。ノード単位のモデルは[コンポジションレポート](../composition.html)で説明されています。クエリスコープのserve契約は内部記録`docs/project/design/MAD_COMPOSITION_NODE_VIEW.md`§3.3-3.4bにあり、変更は[`MADCLIServe.m:2407-2900`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m)で実装されています。

**提案、M1a。** `mad layout emit DOC [--query ID] [--out PATH]`はクエリスコープのレイアウトモデルを正規JSONとして書きます。読み取り専用かつオフラインです。すべてのレイアウト差分の「前」側であり、将来の適用への入力です。

**提案、M2。** `mad layout check`と`mad layout apply`はそのドキュメントを再び受け付けます。適用は選択したクエリのレイアウトの完全な置き換えであり、コントロールごとのRPCではありません。

- 非ゼロidのセクションまたは要素はベースに存在し、選択したクエリに属していなければなりません。その同一性は保持されます。
- ゼロidは新しいセクションまたは要素を作成します。結果は割り当てられたidを返します。
- ドキュメントに存在しない要素は削除されます。セクションを削除するとその要素も削除されます。
- フィールドバインディングは選択したクエリに対して解決されます。フィールドの欠落は`E_BINDING`で、編集全体が拒否されます。
- 編集はステージングされ、再度開かれ、アトミックに公開されます。無関係なクエリ、ドキュメントメタデータ、取り込み済みスキーマ、接続、ドキュメント全体のレイアウトは変更されません。

これは意図的に1組のコマンドであり、デザイナコントロールごとに1つのコマンドではありません。9つの`serve`変更は対話的で増分的なAPIのままです。`mad layout apply`は宣言的で差分可能な形式です。

**受け入れ。** `mad layout apply`でレイアウトをドキュメントに適用し、再度開き、`mad export --format json-report`を実行し、ページウォークが意図したセクション、行、フレーム、テキストを持ち、他のすべてのクエリの`layout-model`がその前イメージとバイト同一であることをアサートします。

**未解決。** レイアウトドキュメントが`layout-model` JSONそのものか、ストアidの代わりに安定した名前を持つ正規化形式か。推奨：モデルそのものから始め（idはドキュメント内で安定です）、クロスドキュメントのレイアウト可搬性が必要になった場合にのみ名前ベースの形式を追加します。クロスドキュメントのレイアウト可搬性はこのドラフトに含まれません。

---

## 8. プラットフォーム実現性

問題は「バイナリが実行できるか？」だけでなく、「同じエンジン操作が実行できるか？」です。エンジンは共有部分であり、アダプタはプラットフォーム作業です。

**根拠。** このレビューで実行したAppleランタイムは**iOSシミュレータ**の実行（iPhone 17、iOS 26.0）であり、物理デバイスでもネイティブmacOSバイナリでもありません。LinuxとWindowsの所見はチェックインされたソースとビルド記録（[`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md)、[`docs/developers/build/windows.md`](build/windows.html)§6b、§6d、およびワークフロー）から得たもので、ここでは実行していません。ネイティブmacOS CLIは既存の成果物ではなく、提案された移植です。

| プラットフォーム | 単発実行ファイル | `serve` | エンジンを通じたオーサリング | 認証情報 | 根拠と状態 |
| --- | --- | --- | --- | --- | --- |
| Linux | あり：ランタイムイメージのPATHにあるネイティブ`mad`（[`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md)、`Linux/verify-cli.sh`） | あり | あり：同じ`MADCLIServe`ソースがコンパイルされる | 呼び出し元が供給。ストアなし | ソースとビルド記録。M1aとして完全 |
| Windows | あり：ネイティブ`mad.exe`（[`docs/developers/build/windows.md`](build/windows.html)§6b、§6d） | あり。WPFシェルが使う | あり。パッケージ済みアプリは`mad.exe`を同梱する | アプリはWindows Credential Manager。`mad`は呼び出し元が供給 | ソースとビルド記録。M1aとして完全 |
| macOS | **ネイティブバイナリなし。** `CLI/build.sh`はiOSシミュレータ向けにビルドし、`xcrun simctl spawn`で実行する（[`docs/developers/cli.md`](cli.html)§4.2）。 | あり。シミュレータ開発者ビルド経由 | あり。ただしAppleでは`MADocument`（`UIDocument`）経由。ヘッドレス専用のクエリスコープ`apply-connection`は拒否される（「requires a headless document」） | 呼び出し元が供給 | シミュレータ実行のみ。ネイティブ移植を提案 |
| iOS | プロセスなし。サンドボックスに`exec`はない | 長時間実行プロセスとしては意味がない | インプロセスエンジンのみ | Keychainプロンプト／アプリ内 | 物理デバイスのテストなし。製品作業 |

### 8.1 macOS

12のフレームワークはすでに`macosx`向けにビルドし、ネイティブアプリもビルドします。欠けているのは、LinuxとWindowsのビルドがするようにそれらをリンクし、アプリの`MADocument`ではなく`MADHeadlessDocument`を使うCLIターゲットです。出荷済みのmacOS開発者ビルドはインストール可能なコマンドではなく、当初のドラフトの「すべてのインストールが出荷するネイティブ実行ファイル」という要件は事実の記述ではなく製品決定です。

**提案。** ネイティブターゲットをビルドするか、macOSのオーサリングはアプリ機能であると述べてCLI同等性を主張しないかです。推奨：M3でビルドします。それまではシミュレータビルドは開発者ツールです。

**移植を見積もる前に検証しなければならないこと。** 機械的な経路は、CLIソースの`macosx`構成、Apple上の`MADHeadlessDocument`、コード署名済み成果物、`Mac/build.sh`の`--smoke-test`です。見積もりは、これらが確認されるまで正直ではありません。

1. 12のフレームワークすべてが、Simulator、Xcode、Dockerを実行時に使わずに、それぞれの`macosx`スライスから`macosx` CLIターゲットへリンクすること。
2. Apple CLIが`MADocument`から`MADHeadlessDocument`へ切り替わり、クエリスコープの`apply-connection`、`node-result`、`layout-model`操作がLinux／Windowsと同じように機能すること。
3. Chinookの作成からエクスポートまでのシナリオと2ソースのコンポジションシナリオが、クリーンなマシンから端から端まで実行されること。
4. コード署名、公証、パッケージング（zip／インストーラ）、バイナリのサイズと起動が、インストールされるツールとして許容できること。
5. 同じMADQLコーパス、バイト同一のエクスポート、レイアウトチェックが`macosx`で合格すること。

これらの測定が存在するまで、作業量は未見積もりとして扱ってください。

### 8.2 iOS

アプリはサンドボックス化され、長時間実行プロセスを持たず、別のバイナリを実行できません。このレビューでは物理デバイス上のiOS動作はテストしていません。以下は設計であり、本ファイルの他の箇所のAppleの根拠はSimulatorのみです。したがって有用なiOSアダプタはシェルではなく、ドキュメントスコープのアクションです。

- **呼び出し。** App Intent／ショートカットアクション、またはアプリ内の「実行」パネルが、argv配列と、ユーザーが選択したセキュリティスコープ付きファイルハンドルを受け取ります。同じエンジン操作をインプロセスで実行し、stdoutバイト、stderrバイト、終了コード、任意の出力ドキュメントを返します。
- **意味のあるケイパビリティ。** 選択したドキュメントに対する`inspect`、`describe`、`query`、`refresh`（Keychainで解決した認証情報またはプロンプト付き）、`export`、`madql check/emit/apply`、`layout emit/apply`。`serve`はなく、任意パスもなく、永続的な認証情報ファイルもなく、システムの予算を超えるバックグラウンド更新もありません。
- **必要な作業。** App Intents／ショートカット統合、セキュリティスコープ付きブックマーク付きドキュメントピッカー、Keychain認証情報リゾルバとプロンプト、更新用のバックグラウンドタスク処理、出力ドキュメント用の共有／エクスポート経路。これはビルドフラグではなく製品作業です。

**未解決。** iOSのエントリポイント、および別ブランドのビューアが新しいドキュメントを生成してよいか。推奨：オーサリングはMAD Designerに残し、ビューアはドキュメントを実行およびエクスポートできるが、新しいものは書けないようにします。iOSアプリはリリース間で、2027年初頭に戻ります。このアダプタはM3以降です。

### 8.3 適合性

**提案。** プラットフォームは、参照ビルドと同じエンジンリビジョンを実行し、同じ正規バイト、診断、終了ステータスを生成する場合にのみコマンドを主張できます。

1. Linux、Windows、ネイティブmacOS、iOSアクション上のMADQLコーパス（`madql-spec.md`§7）：正規バイト、診断、スキーマ、行バッグ、生き残ったレイアウトバインディング。
2. ドライバ呼び出しの計装：emit、両方のチェックモード、applyはソース接続をゼロにする。ソース、解析、ステージング保存、公開の失敗を注入し、前後のベースと出力先のバイトを比較する。
3. インストール済みバイナリのテスト。空白を含むパスとUTF-8識別子を含む：作成、発見、編集、適用、再オープン、更新、エクスポート、認証情報バインディング。
4. チェックイン済みの通常、コンポジション、レガシー、SQLエントリドキュメント。生成フィクスチャに依存しない。忠実なエクスポートまたは指定された`E_UNREPRESENTABLE`。各ホスト上のGUIからテキスト、テキストからGUIへの編集。
5. コンパイル済みディスパッチャから取得したコマンド／serve一覧。どちらかの数値予約（§5.2）を凍結する前に、フィクスチャのアサーションと一致させる。

---

## 9. 出荷済みJSON契約との互換性

**提案。** `mad serve`は置き換えません。そのメソッド、パラメータ、応答は後方互換のままです。新しいメンバーは追加的です。新しい任意パラメータは古い呼び出し元に無視され、古いサーバーには文書化されたデフォルトがあります。`engine-info`は`version --json`と同じ`commandContractVersion`と`madqlVersions`メンバーを得るため、長時間実行クライアントは一度だけそれらを発見できます。

保たなければならない既存の意味が1つあります。`serve`の`error.code`はCLIの0〜5の語彙で、コンポジション更新の失敗は`source`オブジェクトを運びます。新しいプロセス終了コードへ振り直さないでください。2つの語彙は設計上異なります（§5.2）。

**未解決。** `mad serve`が単一行のMADQLプログラムをメソッド（`madql-check`、`madql-apply`）としても受け付け、長時間実行クライアントが単発プロセスを起動せずにテキストを使えるようにすべきか。推奨：はい。ただし単発動詞と共有エンジンエントリポイントが存在した後に限ります。薄い射影であり、2つ目のパーサーではありません。

---

## 10. マイルストーン

| マイルストーン | 成果物 | 解き放つもの |
| --- | --- | --- |
| **M1a — ディスカバリと操作** | `version --json`の追加、`inspect --json`、`describe --json`、`query --query/--json`、試行／利用可能と0行／失敗の区別を持つ`refresh --json`、`result --json`、`mad credentials add/list/remove`と`--credentials-file`、`mad layout emit`（読み取り専用）、射影された`serve`ハンドラの共有エンジンエントリポイント | シナリオ1（`serve`を通じたオーサリング）、3（`inspect --json`経由のグラフ、`refresh --json`経由のソースごとの失敗）、4（無人実行とキャッシュ読み取り） |
| **M1b — クエリテキスト** | 既存ドキュメント用の`mad madql check/emit/apply`（クエリグラフのみ） | シナリオ2（テキストクエリ編集とレイアウトemit）とレイアウトを失わない的を絞ったクエリ変更 |
| **M2 — テキストによるオーサリング** | `mad create`、`mad layout check/apply`、コンポジション動詞（`create --empty`、`import`、`compose input/outputs`）、`export --query`、必要なら可搬なレイアウトid | §4.1のテキストのみのパイプラインと完全な単発コンポジションオーサリング |
| **M3 — プラットフォーム同等性** | `MADHeadlessDocument`上のネイティブmacOS CLIターゲット、iOS App Intent／ショートカットアダプタ、§8.3の適合性マトリックス | すべてのプラットフォームで同じ作業を、仮定ではなく測定で |

M1a／M1bは意図的にレイアウトとコンポジションのオーサリングを`serve`に残します。それは作業のギャップではなく、出荷済みのオーサリングエンジンであり、テキスト形式を設計する前に2つ目のレイアウト表面を構築するのを避けます。M1を分割することで、低リスクのディスカバリ／操作作業が、MADQLが必要とするグラフ差分を待たないようにします。

明確化されたMADQL目標は実際の依存を追加します。`mad madql run`はレイアウト非依存の射影、ソースバインディング／認可契約、ドキュメントなしの実行器を必要とします。それはM1bではなく、M1bは既存ドキュメント編集のままです。スタンドアロン実行はM1bの後に続き、M1a／M1b／M2／M3の順序はそれ以外は変わりません。

---

## 11. 未解決の決定

1. **ネイティブmacOS CLI。** `macosx`ターゲットをビルドするか、CLI同等性をLinux／Windowsのみと宣言するか。推奨：M3で`MADHeadlessDocument`上にビルドし、`serve`のヘッドレス専用操作が動くようにします。
2. **iOSエントリポイント。** App Intent、ショートカットアクション、アプリ内ランナー、またはなし？ビューアはドキュメントを書くか？推奨：オーサリングはDesignerのみ、ビューアは読み取り／実行／エクスポート。
3. **レイアウト交換。** 交換形式は`layout-model` JSONか、名前を持つ正規化ドキュメントか。推奨：M2ではモデルJSON。名前はクロスドキュメント可搬性のみに。
4. **MADQLによる作成。** プログラムは何もないところからドキュメントを作成できるか、作成はCLI／`serve`操作に留まるか。推奨：作成はMADQLコア1の外。CLIがidを割り当て、MADQLは既存グラフを編集します。`madql-spec.md`§8はこれを未解決のままにしています。
5. **ノードごとの更新状態。** `refresh --json`はノードごとの件数を報告するか、ルート件数と失敗ソースのみか。推奨：M1aではルート件数と失敗ソース。エンジンが部分成功を報告できるまでは`result --query`からノードごとの件数を得ます。
6. **`--credentials`のargv秘密。** 互換性のために残すか、散文で非推奨にするか、削除するか。推奨：残し、警告し、ファイルを文書化された経路にします。
7. **終了コード6と7。** ディスパッチャ一覧（§12）の後に凍結します。将来のコマンドが別個のエラークラスを必要とする場合は、振り直しではなく8を得ます。
8. **クエリスコープのエンドポイント上書き。** コンポジション上の`--source`と`--host`／`--port`／`--database`か、上書きなしとするか。推奨：`--source`形式を認証情報のエンドポイント比較前に適用します。
9. **スタンドアロンMADQL実行。** ソースバインディング形式と認可、ドキュメントなしの実行器と結果マテリアライズ、`.mad`への保存は、[`madql-spec.md`](madql-spec.html)§8の決定13〜15における未解決の選択肢です。このドラフトは呼び出し、結果エンベロープ、終了コードを担い、バインディングやストレージの設計は選びません。

---

## 12. 検証ログ

2026-12-03に、`a84df882f`からビルドしたバイナリ（エンジン9.1、`MADBuildInfo` `r5260`。このドラフトディレクトリが未追跡だったため`sourceDirty`は`true`）を**iOSシミュレータ**（iPhone 17、iOS 26.0）で実行しました。このレビューでは物理iOSデバイス、ネイティブmacOSバイナリ、Linux／Windowsバイナリは実行していません。

| チェック | 結果 |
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

実行せずソースから読んだもの：Linuxランタイムイメージと`verify-cli.sh`、Windowsの`mad.exe`ビルドとWPFシェルによる`serve`の使用、`docs/developers/data-sources.md`の認証情報ソースとストア、`MADHeadlessDocument.m`と`MADDocumentStore.m`のステージング更新とキャッシュ名前空間、`MADQueryFull.m`と`MADQueryActiveQueryFields.m`のクエリグラフ射影規則、`MADSQLQueryCompiler.m`のSQLエントリコンパイラとその`sqlSourceText`書き込み、`MADCLIServe.m`のレイアウトとコンポジションハンドラ。

ここで検証していないもの：物理iOSデバイス（App Intents、セキュリティスコープ付きブックマーク、Keychain、バックグラウンド制限）、ネイティブmacOS CLI、LinuxとWindowsのバイナリ、ライブのMySQL、PostgreSQL、SQL Serverサーバー、同じ出力先で競合する並行ライター、347行のChinook実行を超えるスケール。ネイティブmacOS移植の作業量は、§8.1のチェックが行われるまで未見積もりです。

### 参照

- [`docs/developers/cli.md`](cli.html) — 出荷済みCLIガイド。
- [`docs/developers/data-sources.md`](data-sources.html) — ソース、接続、認証情報の契約。§3.5はこのドラフトが採用する無人バインディング。
- [`docs/developers/build/windows.md`](build/windows.html)§6d — `serve`メソッド表とWindowsプロセス境界。
- [`docs/developers/sql-entry.md`](sql-entry.html) — 既存のSQLパーサー、リゾルバ、コンパイラ、アトミック適用。MADQLのSELECT本体はこれを再利用する。
- [コンポジションレポート](../composition.html) — ノード単位のモデル。クエリスコープのレイアウト、describe、node-result、エクスポート契約は内部記録`docs/project/design/MAD_COMPOSITION_NODE_VIEW.md`§3.3-3.4bにあります。
- [`CLI/Source/MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m) — 出荷済みオーサリングメソッド。[`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py) — 端から端までのチェック。
- [`madql-spec.md`](madql-spec.html) — クエリ定義言語とその表現可能性規則。

## Stage 2.1 の修正

完全なプレビューの明示的な保存は、更新後に定義が編集されておらず、プレビューに上限や上書きがなく、「別名で保存」が相対 SQLite ソースの解決先を変えない場合、世代レシート取引を通じてプレビューを昇格します。保存の応答には `"promoted": true|false` が加わり、公開に失敗した場合はプレビューを保持して `promotionError` を報告します。serve の更新は、セッションを開いたときのトランスポートポリシーを繰り返すか強化できますが、弱いモード、異なるサーバー名、異なる CA 内容は接続前に `E_DENIED` で失敗します。宣言された SQLite の小数位は実行と CSV/テキスト出力を通じて保持されます。

