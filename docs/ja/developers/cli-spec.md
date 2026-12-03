---
layout: default
title: "`mad`コマンドインターフェース（ドラフト）"
description: "提案中のヘッドレスコマンド契約の作業ドラフト：ディスカバリ、シナリオ、レイアウト、認証情報、プラットフォーム実現性。"
lang: ja-JP
---

# `mad`コマンドインターフェース（ドラフト）

**ドラフト — 未出荷。** これは作業中の設計ドラフトであり、リリース済みバイナリの説明ではありません。これは[`madql-spec.md`](madql-spec.html)の対になる文書です。本ファイルはコマンド表面、プロセス契約、認証情報、出力エンベロープ、プラットフォームアダプタを扱い、MADQLはクエリ定義テキストを扱います。基準は`master`の`a84df882f`（エンジン9.1、ビルド`r5260`）です。§1の出荷済み動作は、そのコミットからCLIをビルドして実行することで再確認しました。§12は実行した内容とソースから読んだ内容を記録しています。LinuxとWindowsに関する結論は、レビュー時点の実行ではなく、チェックインされたビルド記録とソースから得ています。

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

公開CLIガイド[`docs/developers/cli.md`](cli.html)§1は、CLIが「ドキュメントを設計しない」とまだ述べています。この文は`mad serve`については今や誤りです。`mad serve`はドキュメントを作成し、クエリグラフとレイアウトを編集し、コンポジションをオーサリングします。公開ページの修正は別の公開変更です。このドラフトは前方の契約です。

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
mad refresh  DOC [--json] [--credentials USER:PASS | --credentials-file FILE]
             [--rows N] [--host H] [--port N] [--database D] [--source ID]
mad result   DOC [--query ID] [--json]
mad export   DOC --format NAME [--query ID] [--out PATH] [--deterministic]
mad write    DOC --out PATH [--reproducible]                    # unchanged
mad madql    check PROGRAM [--against BASE] [--json]
             emit  BASE [--out PATH]
             apply PROGRAM --against BASE --out NEW [--json]
mad layout   emit  DOC [--query ID] [--out PATH]                # M1
             check LAYOUT --against DOC [--query ID] [--json]   # M2
             apply LAYOUT --against DOC [--query ID] --out NEW  # M2
mad credentials add --file FILE DOC --source ID --credentials USER:PASS
                list --file FILE DOC [--json]
                remove --file FILE DOC --source ID
mad serve    [--verbose]                                        # unchanged
mad version  [--json]                                           # extended
```

`DOC`と`BASE`はパスです。`PROGRAM`は標準入力の場合は`-`です。`emit`では、`--out -`または`--out`なしが標準出力を選びます。空白を含むパスは1つのargv要素です。ツールはグロブ展開を行いません。

### 3.1 最初の実用リリースに含まれるもの

マイルストーンは§10にあります。短く言えば、**M1はレイアウトまたはコンポジションの2つ目のオーサリング経路を追加しません。** それらの作業はすでに`mad serve`を通じて実行されます。M1はディスカバリ、クエリテキスト編集、認証情報、機械可読結果を追加します。M2は`mad create`、`mad layout apply`、コンポジションの便宜を追加します。M3はネイティブmacOSバイナリとiOSアダプタを追加します。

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
| `mad madql` | SELECT本体には`MADSQLParser`／`MADSQLStatementResolver`、プログラムには`Rptq`グラフ | プログラムパーサー、エミッタ、グラフ差分、ステージング適用（`madql-spec.md`§2と§6を参照） |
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
// {"elapsed":0.055,"rowCount":347}

{"method":"node-result","params":{"handle":0}}
// {"rowCount":347,"columns":[...],"rows":[[1,"For Those...",1,"AC/DC"],...]}

{"method":"export","params":{"handle":0,"format":"json","path":"/tmp/out.json",
                             "deterministic":true}}
// {"path":"/tmp/out.json","format":"json","bytes":59274}
{"method":"write","params":{"handle":0,"out":"/tmp/fresh.mad"}}
```

レポートの参照がフィールドをアクティブにします。クエリテーブルはスキーマフィールドごとに1つの`RptqQueryField`を持ちますが、生成されるSELECTはレポートの要素、リンク、グループが参照するフィールドです（[`MADQueryActiveQueryFields.m:37-97`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryActiveQueryFields.m)）。上の実行では、データフィールド要素と結合が4つの列を生成しました。テーブルだけを追加した場合、レポートが選択しないクエリになっていたでしょう。

**提案、M1。** この作業に新しいオーサリング動詞は不要です。`mad serve`が答えです。`mad create`（M2）と`mad describe`（M1）を追加し、1番目と2番目の手順がJSONリクエストを必要としないようにします。テキスト表面が着地するまで、クエリとレイアウトのオーサリングは`serve`に任せます。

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

**最初のリリースか後か。** `mad create`と`mad describe`はM1／M2に属します。欠けている要素種別と行のオーサリングは、製品が必要とする順に後から続けられます。チャート要素、数式要素、グループキー要素はそれぞれ、serveの腕だけでなくレンダラー契約とデザイナ表面を必要とします。§7の受け入れテストが合格するまで「レイアウトの同等性」を主張しないでください。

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

**提案、M1。** `mad inspect --json`と`mad describe --query ID --json`を追加し、最初の2つの発見を単発かつオフラインにします。クエリグラフ編集のために`mad madql emit`／`apply`を追加します。検証の三つ組は次のとおりです。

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

**提案、M1。** `mad inspect --json`は同じグラフを公開しなければなりません。ドキュメント種別、ルート、各クエリの`isRoot`／`isComposing`／名前／id、各リーフのドライバとエンドポイント（秘密は決して含めない）、各コンポジションクエリの上流入力、リンク、順序付き出力です。`mad refresh --json`は失敗時に失敗ソースオブジェクトを、成功時にルートの行数を返さなければなりません。`mad result --query N --json`は更新せずに1つのノードを読まなければなりません。

**提案、M2。** シェルスクリプトがJSON-RPCを話す必要のない小さなコンポジション用の一群：`mad create --empty`、`mad import DOC --report CHILD.mad [--name N]`、`mad compose input DOC --query ID`、`mad compose outputs DOC --query ID ...`。これらは`create-empty`、`import-child`、`add-upstream`、`set-root-outputs`の射影です。

**ギャップ。** (a) 単発のコンポジションオーサリングやノードごとの読み取り／エクスポートがありません。(b) `mad schema`はスキーマを出力しますが、どのクエリがどれを使うかは出力しません。(c) 単発の`query`はルートではなくソースを解決します。(d) コンポジション上のエンドポイント上書きは曖昧です。`MADCLIApplyConnectionOverrides`は`model.hasDatabaseSchemas.anyObject`——順序のない集合——から新しい接続を導出し、それを`updateDatabaseWithConnection:`でドキュメントレベルのデータベースに適用し、名前付きリーフには適用しません。ソースごとの更新はそれを確実に受け取らないため、上書きは1つのソースから導出され、どのソースにも使われない可能性があります（[`MADCLI.m:254-301`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.m)）。**提案：** これらの上書きは単一ソースレポート用に定義します。コンポジション上では、`--source ID`がリーフを選択しない限り使用法エラーとし、`--source`はそのリーフにのみ適用します。これは曖昧なケースにのみ影響する動作変更であり、正しいスクリプトはそれに依存できません。

### 4.4 保存したレポートを無人で実行し、0行と失敗を区別する

**作業。** 確立された認証情報バインディングを使って保存済みレポートを実行し、0行の成功と、以前のキャッシュを無傷で残した失敗した更新を区別します。

**出荷済み。** `mad refresh report.mad --credentials user:pass`は成功時に0、任意の失敗時に4で終了し、`refreshed N rows in S s`をstderrへ書きます。したがって0行の成功は`refreshed 0 rows`を出力して0で終了し、失敗は4で終了してエラーを出力します。`--quiet`では成功要約を抑制し、終了コードだけが信号です。単発動詞にはソースごとの認証情報マップがないため、独立して認証される2つのソースを持つコンポジションは、出荷済みバイナリでは無人実行できません。`serve`の`sourceCredentials`マップならできます。

§1.2のキャッシュ保証は現実です。失敗した更新は以前の公開済み結果を無傷で残します。しかし`mad export`は常に先に更新するため、出荷済みの単発表面は失敗した更新後に生き残ったキャッシュをレンダリングできません。`serve`の`node-result`だけが更新せずに公開済み結果を読みます。ドキュメントを再度開く場合も同じパスの下で公開済みキャッシュを読みます。新しいパスへのコピーは読みません。

**提案、M1。** 新しい契約を発明するのではなく、[`docs/developers/data-sources.md`](data-sources.html)§3.3と§3.5にすでに書かれている認証情報契約を採用します。

```sh
mad credentials add --file /etc/mad/credentials.json /srv/reports/ledger.mad \
    --source 2 --credentials report_reader:s3cret-one
mad refresh /srv/reports/ledger.mad --credentials-file /etc/mad/credentials.json --json
```

ファイルはレポートの正規絶対パスとソースのクエリidをキーにし、各バインディングは正規化されたエンドポイント（ドライバ、ホスト、実効ポート、データベース、使用時はSQL Serverインスタンス）を記録します。認証情報は実効エンドポイントが記録されたものと一致する場合にのみ解放されます。そうでなければ更新は接続前に失敗し、ソースを名指し、両方のエンドポイントを出力します。ファイルはモード0600で、ランナーが所有します。`--credentials`は互換性のために残しますが、argvの秘密はプロセス一覧に見えるため、このドラフトはファイルを推奨します。

`mad refresh --json`は次を出力しなければなりません。

```json
{"ok":true,"command":"refresh","rowCount":0,"elapsed":0.06,
 "cache":{"generation":"...","published":true}}
```

失敗時は、安定した`code`、メッセージ、§4.3の`source`オブジェクトを持つJSONオブジェクトです。0行の成功は`ok:true`と`rowCount:0`です。失敗した更新は`ok:false`と終了4で、以前のキャッシュは無傷です。`mad result --json`は接続せずに公開済みキャッシュ（ルートまたは`--query N`）を読まなければならず、オペレータは何が生き残ったか検査できます。

**ギャップ。** 認証情報ファイル、ソースごとのバインディング、単発のノードごとの読み取りは存在しません。`mad credentials add`は接続を必要としてはなりません。保存されたソースフィールドを読み、エンドポイントを正規化します。エンドポイントを変更するとバインディングは無効になります。`apply --out NEW`は新しいパスを生成し、設計上バインディングを継承しません。

**未解決。** `mad refresh --credentials-file`がコマンドライン上のエンドポイントのソースごとの上書きも受け付けるべきか（現在の`--host`などはコンポジション上で曖昧です）。推奨：`--source ID`と`--host/--port/--database`を、エンドポイント比較の前に対象リーフへ適用し、オペレータがドキュメントを編集せずにレプリカをテストできるようにします。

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

**提案。** M1のディスカバリ表面は小さく安定した集合です。

- `mad inspect --json`：コンテナの事実（フォーマット、メンバー、ジェネレータ、ストアリビジョン、WAL、サムネイル）、ドキュメント種別（`standard`／`composed`）、ルートid、各クエリの`isRoot`／`isComposing`／名前、各リーフのドライバと非秘密エンドポイント、各コンポジションクエリの上流idと出力列、セクション／要素数。決して接続しません。
- `mad describe [--query ID] --json`：ドライバトークン、`columns`（`key`、`name`、`table`、`type`）、`tables`（名前とフィールド）。`--query`なしでは出荷済みの全データベース動作を保ちます。`--query`ありでは、リーフは自身のスキーマテーブルを報告し、コンポジションノードは`[]`を報告します。
- `mad query [--query ID] [--json]`：リーフ用の生成SQL。コンポジションルートでは`sql`は`""`で、JSONは上流グラフと出力を運び、`serve`と一致します。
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

**提案、M1。** `mad layout emit DOC [--query ID] [--out PATH]`はクエリスコープのレイアウトモデルを正規JSONとして書きます。読み取り専用かつオフラインです。すべてのレイアウト差分の「前」側であり、将来の適用への入力です。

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

| プラットフォーム | 単発実行ファイル | `serve` | エンジンを通じたオーサリング | 認証情報 | 状態 |
| --- | --- | --- | --- | --- | --- |
| Linux | あり：ランタイムイメージのPATHにあるネイティブ`mad`（[`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md)、`Linux/verify-cli.sh`） | あり | あり：同じ`MADCLIServe`ソースがコンパイルされる | 呼び出し元が供給。ストアなし | M1として完全 |
| Windows | あり：ネイティブ`mad.exe`（[`docs/developers/build/windows.md`](build/windows.html)§6b、§6d） | あり。WPFシェルが使う | あり。パッケージ済みアプリは`mad.exe`を同梱する | アプリはWindows Credential Manager。`mad`は呼び出し元が供給 | M1として完全 |
| macOS | **ネイティブバイナリなし。** `CLI/build.sh`はiOSシミュレータ向けにビルドし、`xcrun simctl spawn`で実行する（[`docs/developers/cli.md`](cli.html)§4.2）。 | あり。シミュレータ開発者ビルド経由 | あり。ただしAppleでは`MADocument`（`UIDocument`）経由。ヘッドレス専用のクエリスコープ`apply-connection`は拒否される（「requires a headless document」） | 呼び出し元が供給 | **ギャップ** |
| iOS | プロセスなし。サンドボックスに`exec`はない | 長時間実行プロセスとしては意味がない | インプロセスエンジンのみ | Keychainプロンプト／アプリ内 | **ギャップ。製品作業** |

### 8.1 macOS

12のフレームワークはすでに`macosx`向けにビルドし、ネイティブアプリもビルドします。欠けているのは、LinuxとWindowsのビルドがするようにそれらをリンクし、アプリの`MADocument`ではなく`MADHeadlessDocument`を使うCLIターゲットです。出荷済みのmacOS開発者ビルドはインストール可能なコマンドではなく、当初のドラフトの「すべてのインストールが出荷するネイティブ実行ファイル」という要件は事実の記述ではなく製品決定です。

**提案。** ネイティブターゲットをビルドするか（機械的な経路：CLIソースの`macosx`構成、Apple上の`MADHeadlessDocument`、コード署名済み成果物、`Mac/build.sh`の`--smoke-test`）、macOSのオーサリングはアプリ機能であると述べてCLI同等性を主張しないかです。推奨：M3でビルドします。それまではシミュレータビルドは開発者ツールです。

### 8.2 iOS

アプリはサンドボックス化され、長時間実行プロセスを持たず、別のバイナリを実行できません。したがって有用なiOSアダプタはシェルではなく、ドキュメントスコープのアクションです。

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
| **M1 — 最初の実用リリース** | `version --json`の追加、`inspect --json`、`describe --json`、`query --query/--json`、0行／失敗を区別する`refresh --json`、`result --json`、`mad credentials add/list/remove`と`--credentials-file`、既存ドキュメント用の`mad madql check/emit/apply`（クエリグラフのみ）、`mad layout emit`（読み取り専用）、射影された`serve`ハンドラの共有エンジンエントリポイント | シナリオ1（`serve`を通じたオーサリング）、2（テキストクエリ編集とレイアウトemit）、3（`inspect --json`経由のグラフ、`refresh --json`経由のソースごとの失敗）、4（無人実行とキャッシュ読み取り） |
| **M2 — テキストによるオーサリング** | `mad create`、`mad layout check/apply`、コンポジション動詞（`create --empty`、`import`、`compose input/outputs`）、`export --query`、必要なら可搬なレイアウトid | §4.1のテキストのみのパイプラインと完全な単発コンポジションオーサリング |
| **M3 — プラットフォーム同等性** | `MADHeadlessDocument`上のネイティブmacOS CLIターゲット、iOS App Intent／ショートカットアダプタ、§8.3の適合性マトリックス | すべてのプラットフォームで同じ作業を、仮定ではなく測定で |

M1は意図的にレイアウトとコンポジションのオーサリングを`serve`に残します。それは作業のギャップではなく、出荷済みのオーサリングエンジンであり、テキスト形式を設計する前に2つ目のレイアウト表面を構築するのを避けます。

---

## 11. 未解決の決定

1. **ネイティブmacOS CLI。** `macosx`ターゲットをビルドするか、CLI同等性をLinux／Windowsのみと宣言するか。推奨：M3で`MADHeadlessDocument`上にビルドし、`serve`のヘッドレス専用操作が動くようにします。
2. **iOSエントリポイント。** App Intent、ショートカットアクション、アプリ内ランナー、またはなし？ビューアはドキュメントを書くか？推奨：オーサリングはDesignerのみ、ビューアは読み取り／実行／エクスポート。
3. **レイアウト交換。** 交換形式は`layout-model` JSONか、名前を持つ正規化ドキュメントか。推奨：M2ではモデルJSON。名前はクロスドキュメント可搬性のみに。
4. **MADQLによる作成。** プログラムは何もないところからドキュメントを作成できるか、作成はCLI／`serve`操作に留まるか。推奨：作成はMADQLコア1の外。CLIがidを割り当て、MADQLは既存グラフを編集します。`madql-spec.md`§8はこれを未解決のままにしています。
5. **ノードごとの更新状態。** `refresh --json`はノードごとの件数を報告するか、ルート件数と失敗ソースのみか。推奨：M1ではルート件数と失敗ソース。エンジンが部分成功を報告できるまでは`result --query`からノードごとの件数を得ます。
6. **`--credentials`のargv秘密。** 互換性のために残すか、散文で非推奨にするか、削除するか。推奨：残し、警告し、ファイルを文書化された経路にします。
7. **終了コード6と7。** ディスパッチャ一覧（§12）の後に凍結します。将来のコマンドが別個のエラークラスを必要とする場合は、振り直しではなく8を得ます。
8. **クエリスコープのエンドポイント上書き。** コンポジション上の`--source`と`--host`／`--port`／`--database`か、上書きなしとするか。推奨：`--source`形式を認証情報のエンドポイント比較前に適用します。

---

## 12. 検証ログ

2026-12-03に、iPhone 17シミュレータ、iOS 26.0上で、`a84df882f`からビルドしたバイナリ（エンジン9.1、`MADBuildInfo` `r5260`。このドラフトディレクトリが未追跡だったため`sourceDirty`は`true`）で実行しました。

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

### 参照

- [`docs/developers/cli.md`](cli.html) — 出荷済みCLIガイド。
- [`docs/developers/data-sources.md`](data-sources.html) — ソース、接続、認証情報の契約。§3.5はこのドラフトが採用する無人バインディング。
- [`docs/developers/build/windows.md`](build/windows.html)§6d — `serve`メソッド表とWindowsプロセス境界。
- [`docs/developers/sql-entry.md`](sql-entry.html) — 既存のSQLパーサー、リゾルバ、コンパイラ、アトミック適用。MADQLのSELECT本体はこれを再利用する。
- [コンポジションレポート](../composition.html) — ノード単位のモデル。クエリスコープのレイアウト、describe、node-result、エクスポート契約は内部記録`docs/project/design/MAD_COMPOSITION_NODE_VIEW.md`§3.3-3.4bにあります。
- [`CLI/Source/MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m) — 出荷済みオーサリングメソッド。[`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py) — 端から端までのチェック。
- [`madql-spec.md`](madql-spec.html) — クエリ定義言語とその表現可能性規則。
