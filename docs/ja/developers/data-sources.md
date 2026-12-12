---
layout: default
lang: ja-JP
title: "データソース、接続、認証情報"
description: ".mad ドキュメントがデータソースを識別し、接続を保存し、更新時に認証情報を取得する方法。"
---

# データソース、接続、認証情報

このページは、レポートのソース接続に関する確定仕様です。二つの半分があります。前半は、MAD が現在保存し実行している内容を、コミット `2f77939d8161e55d711d6f6c1541f88221230db8`（2026-12-01）のソースで検証し、2026-12-03 に調査した記録です。後半は、次のバージョンで合意された契約です。これは設計であり、実装ではありません。**次のバージョン**と記されたものはまだ存在しません。

この契約は、ヘッドレスの接続リゾルバーを実装できるだけの精度で二つの問いに答えます。`.mad` ドキュメントがソースについて何を保存するか、そして各ランタイムがそれを開くための秘密をどこから取得するかです。MADQL の文法、レイアウト、一般的な権限モデルは対象外です。

## 1. 契約の概要

レポートは接続を、接続文字列としてではなく、小さな移植可能なフィールドの行と別個のドライバー識別子として保存します。MAD はそれらのフィールドからアクティブな接続を再構築し、フィールドの意味はドライバーが決めます。`RptqDatabaseCredentals.key` は以前の `connectionString` のスナップショットを含むことがありますが、接続定義ではありません。接続の秘密がドキュメントに入ることはありません。

| 問い | 答え | 存在する場所 |
| --- | --- | --- |
| 何がドライバーを選ぶか | テキスト識別子 `MySQL`、`TDS`、`PostgreSQL`、`Sqlite 3` | ストア内の `RptqDatabaseCredentals.driverID` |
| 何がソースを特定するか | `host`、`port`、`dbname`。`server` は SQL Server のインスタンス（他のサーバードライバーではホストの複製） | `RptqDatabaseCredentals` |
| 何が人向けにソースを名付けるか | コンポジションのソースは `RptqQuery.name`。通常のレポートはドキュメントのファイル名 | `RptqQuery.name` または `.mad` ファイル名 |
| 何が秘密か | `.mad` に接続の秘密はない。ユーザー名、パスワード、API キー、トークンはランタイムが提供する | キーチェーン、資格情報マネージャー、または呼び出し元 |
| 何が安定しているか | `RptqDatabase` と `RptqQuery` の行識別子 | ストアの主キー |

このページで「秘密」とは接続の認証情報を意味します。レポートのデータ、テキスト、レイアウト自体が機密である可能性があり、この契約はそれらを分類しません。

## 2. MAD が現在保存しているもの

### 2.1 一つのソースを支える二つの行

ソースは一対一で結合された二つのストア行です。`RptqDatabase`（ドライバー、インポートされたスキーマ、クエリ）と `RptqDatabaseCredentals`（接続フィールド）です。`RptqDatabaseCredentals.inDatabase_identifier` がデータベースを指します。クエリはデータベースにぶら下がるため、コンポジションのリーフは（データベース行、クエリ行）の組です。ストアスキーマは `MAD/Source/rptq/store/MADStoreSchema.m:439` と `:453` で宣言され、リーダーとライターはそれらの行の上の単純なオブジェクトです。

MAD は `driverID`、`host`、`port`、`server`、`dbname` からアクティブな接続を再構築します。`RptqDatabaseCredentals.key` は以前の `connectionString` のスナップショットを含むことがありますが、接続定義ではなく、レポートを開くために必要になることもありません。

### 2.2 フィールドごとの保存マトリクス

| ストア列 | 型 | 書き込み元 | 読み取り元 | 意味 |
| --- | --- | --- | --- | --- |
| `RptqDatabase.identifier` | INTEGER、主キー | ストア | グラフの同一性 | ドキュメント内の安定したソース同一性 |
| `RptqDatabase.databaseDriverType` | TEXT | 作成／インポートのライター | エクスポートと `document-info` の表示 | ドライバーの表示文字列。接続の構築には使われない |
| `RptqDatabase.databaseDriverTypeEnum` | INTEGER | 両方のライター | `-[RptqDatabase databaseType]` | 数値のドライバー型。一部のフィクスチャでは NULL または 0 |
| `RptqDatabaseCredentals.driverID` | TEXT | 両方のライター | `-databaseType`、次に接続ビルダー | 権威あるドライバー識別子 |
| `RptqDatabaseCredentals.host` | TEXT | 両方のライター | SQLite リゾルバー、サーバードライバーのコンストラクター | ホスト名、または SQLite ファイルパス |
| `RptqDatabaseCredentals.port` | INTEGER | 両方のライター | サーバードライバーのコンストラクター | 数値ポート。0 はドライバーの既定値 |
| `RptqDatabaseCredentals.server` | TEXT | 両方のライター | TDS コンストラクターのみ | SQL Server インスタンス。それ以外ではホストの複製。SQLite では読まれない |
| `RptqDatabaseCredentals.dbname` | TEXT | 両方のライター | すべてのドライバーコンストラクター | データベース名、または SQLite ファイルのベース名 |
| `RptqDatabaseCredentals.domain` | TEXT | サンプルとツールのライター | `document-info` の `usernameHint`、macOS の事前入力 | 秘密でないアカウントのヒント |
| `RptqDatabaseCredentals.key` | TEXT | 両方のライター | macOS の認証情報リゾルバー（レガシー） | `connectionString` のスナップショット。秘密ではない |
| `RptqDatabaseCredentals.url` | TEXT | なし | なし | 未使用のスロット |
| `RptqDatabaseCredentals.inUse` | INTEGER | なし | なし | 未使用のスロット |
| `RptqQuery.name` | TEXT、リビジョン 3 以降 | コンポジションのライター | UI、エラー、`document-info` | ソースごとのニックネーム |
| `RptqQuery.identifier` | INTEGER、主キー | ストア | コンポジションの認証情報マップ | 実行時認証情報のソース同一性 |

「両方のライター」とは `-[RptqDocument storeDatabaseConnectionDefination:forManagedObjectContext:]`（`MAD/Source/rptq/RptqDocument+Extras.m:376`）と `-[MADHeadlessDocument applyDatabaseConnection:toDatabase:]`（`MAD/Source/MADHeadlessDocument.m:462`）です。作成ライターはドライバークラスから `databaseDriverType` を設定します。再接続ライターは `driverID` と列挙型を更新しますが、テキストフィールドは古いまま残します。だからテキストフィールドは表示専用であり、`driverID` が契約です。

これらのカテゴリは交換できません。UI フィールドは接続シートのコントロールであり、ライターが上の行にコピーしたときに初めてシリアライズされます。メモリ内プロパティは、1 回の実行のために構築された `MADDatabaseConnection` 上の値です。実行時引数は、エンジンに渡されるフラグまたはソースごとのマップです（`--host`、`--credentials`、`sourceCredentials`）。オペレーティングシステムの認証情報ストアのエントリは、シリアライズされた接続でキー付けされたキーチェーンまたは資格情報マネージャーの項目であり、`.mad` の一部になることはありません。表はシリアライズされた列だけを記録し、§2.7 のランタイムが残りを記録します。

### 2.3 ドライバーの同一性

保存された三つの信号がドライバーを表します。`RptqDatabase.databaseDriverType`（テキスト）、`RptqDatabase.databaseDriverTypeEnum`（整数）、`RptqDatabaseCredentals.driverID`（テキスト）です。再オープン時、接続ビルダーは `-[RptqDatabaseCredentals databaseType]`（`MAD/Source/rptq/RptqDatabaseCredentals+MADDatabaseConnection.m:16`）で `driverID` を読み、その型に登録されたドライバーへディスパッチします（`MADAPI/Source/MADDatabaseDriverRegistry.h`）。列挙型とテキストフィールドは接続の構築には使われません。このメソッドでは、未知または欠落した `driverID` が `MADDatabaseTypeSqlite3` にマップされます。これは危険であり、有効な既定値ではありません。

### 2.4 ドライバーごとのフィールド対応

| ドライバー | `driverID` | `host` | `port` | `server` | `dbname` | `requiresCredentials` | 既定ポート |
| --- | --- | --- | --- | --- | --- | --- | --- |
| MySQL | `MySQL` | ホスト名 | 数値 | ホストの複製。リーダーは無視 | データベース名 | YES | 3306 |
| PostgreSQL | `PostgreSQL` | ホスト名 | 数値 | ホストの複製。リーダーは無視 | データベース名 | YES | 5432 |
| SQL Server（TDS） | `TDS` | ホスト名 | 数値 | インスタンス名、またはホスト | データベース名 | YES | 1433 |
| SQLite | `Sqlite 3` | 絶対ファイルパス | 0 または NULL。無視 | NULL。無視 | ファイルのベース名 | NO | なし |

各ドライバーは `connectionString` も計算します。それは別に保存されません。`RptqDatabaseCredentals.key` は古いスナップショットを保持することがあります。形式は Apple キーチェーンのキーであり、コンポジションの接続文字列マップのキーです。

- MySQL: `(MySQL)[host:port]database`
- PostgreSQL: `(PostgreSQL)[host:port]database`
- SQL Server: `(TDS)[host:server:port]database`
- SQLite: `(Sqlite 3)[<file URL description>]`

ポートは文字列ではなく数値です。保存された 0 は「ドライバーの既定値」を意味します。PostgreSQL は記述子で 5432 に解決し、MySQL はクライアントライブラリに渡し、SQL Server はサーバー文字列からポートを省略します。UI は接続の作成時に実効的な既定値（3306、5432、1433）を書き込みます。

### 2.5 SQLite: 権威ある規則

SQLite はサーバーではなくファイルです。ドライバーが消費する値はちょうど一つ、解決されたファイル URL です。リゾルバーは `+[MADDatabaseConnectionSqlite3 resolvedDatabaseURLForCredentials:documentURL:]`（`MADSqlite3/Source/MADDatabaseConnectionSqlite3.m:96`）です。次の順序を適用します。

1. `host` が絶対パスで、存在する非空のファイルを指す場合。
2. `dbname` が絶対パスで、存在する非空のファイルを指す場合。
3. `name` を `dbname` の最後のパス構成要素とする。空なら `host` のそれとする。
4. `.mad` ドキュメントの兄弟ファイルで `name` という名前のもの。存在する非空のファイルである場合。
5. `name` という名前の Application Support ディレクトリ。まずグループコンテナー、次にアプリのディレクトリ。存在する非空のファイルである場合。
6. `name` という名前のアプリバンドルリソース。存在する非空のファイルである場合。
7. エラー時のフォールバック。`host` または `dbname` の最初の絶対パス、なければドキュメントの兄弟、なければ Application Support、なければ既定の Application Support ディレクトリ。

0 バイトのファイルは削除され、存在しないものとして扱われます。SQLite では `server` は決して読まれません。`host` と `dbname` の両方が設定されていて異なる場合、最初に存在する絶対パスが勝つため、`host` が `dbname` に優先します。`host` が存在するファイルを指す場合、異なる `dbname` のベース名はそれを上書きしません。互換性のある書き込み規則は、出荷済みのライターがすでに使っているものです。`host` は絶対パス、`dbname` は最後のパス構成要素、`server` は NULL、`port` は 0 または未設定です。ライターは `host` を省略してベース名だけを書いてもかまいません。`CLI/Fixtures/London.portable.mad` はまさにそうしており、リーダーはベース名でファイルを見つけます。絶対パスだけでは移植できません。ベース名と兄弟規則によって、ドキュメントとデータベースが一緒に移動できます。

外部の SQLite ソースは、ドライバー `Sqlite 3` の `RptqDatabase` です。`.maddb` の結果キャッシュはソースではありません。それは `.mad` の外にあるコンパニオンファイルで、レポートの行のために `MADDataTableFast` が書き込み、コンポジションのリーフのマテリアライゼーションは `RptqDatabaseCredentals` ではなくクエリ識別子でアドレス指定されます。SQLite ソースを `.maddb` に向けることは明示的なファイル選択としてのみ可能で、ドキュメントはどちらのファイルも埋め込みません。

### 2.6 出荷済みファイルに含まれるもの

これらの値は、`StoreContent/store.sqlite` を展開した後、`sqlite3` で出荷済みフィクスチャから読み取ったものです。リーダーが受け入れる必要のあるフィールドの組み合わせを示します。

| フィクスチャ | ストアリビジョン | `driverID` | `host` | `port` | `server` | `dbname` | `domain` |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `Samples/Reports/Chinook-Standard.mad` | 2 | `Sqlite 3` | 絶対パス | NULL | NULL | `chinook.sqlite3` | NULL |
| `Samples/Reports/Chinook-Composition.mad` | 4 | `Sqlite 3`（2 行） | 絶対パス | NULL | NULL | `chinook.sqlite3` | NULL |
| `Samples/Reports/Composition-MySQL-PostgreSQL-SQLServer.mad` | 4 | `MySQL`、`PostgreSQL`、`TDS` | `127.0.0.1` | 13306、5432、1433 | `127.0.0.1` | `employees`、`chinook`、`AdventureWorksLT2022` | `root`、`mad`、`sa` |
| `Samples/Reports/PostgreSQL-Chinook.mad` | 2 | `PostgreSQL` | `127.0.0.1` | 5432 | `127.0.0.1` | `chinook` | `mad` |
| `CLI/Fixtures/MySQL.employees.mad` | 0 | `MySQL` | `mac` | 13306 | NULL | `employees` | NULL |
| `CLI/Fixtures/Postgres.chinook.mad` | 2 | `PostgreSQL` | `mac` | 5432 | NULL | `chinook` | NULL |
| `CLI/Fixtures/TDS.AdventureWorksLT2022.mad` | 0 | `TDS` | `mac` | 1433 | `mac` | `AdventureWorksLT2022` | NULL |
| `CLI/Fixtures/London.portable.mad` | 0 | `Sqlite 3` | NULL | 0 | NULL | `chinook.sqlite3` | NULL |

コンポジションのフィクスチャには四つのクエリがあります。`Result`（ルート）、`MySQL`、`PostgreSQL`、`SQL Server` です。各リーフソースは独自の `RptqDatabase` 行、独自の認証情報行、独自のクエリ識別子を持ちます。二つのソースが同じドライバーを使うことができ、二つの SQLite コンポジションソースは同じファイルを指しますが、行は別々のままです。ストアは `PRAGMA user_version` 0 をリビジョン 1 として扱うため（`MADStore.openWithError:`）、表の CLI フィクスチャはリビジョン 1 として読めます。

### 2.7 認証情報が存在する場所

エンジンは独自の認証情報ストアを持ちません。アプリケーションが認証情報を解決し、`MADOperationHoldsCredentialsProtocol`（`MAD/Source/MADOperationHoldsCredentialsProtocol.h`）を通じて更新操作に注入します。ランタイム固有のストアは次のとおりです。

| ランタイム | ストアと名前 | キー | 認証情報がない場合 |
| --- | --- | --- | --- |
| macOS と iOS のアプリ | Apple キーチェーンの汎用パスワード。ユーザー名は `u:<key>`、パスワードは `p:<key>` というサービス。アカウントは `Client Database Username` または `Client Database Password` | `connectionString`。macOS は保存された `key` とドライバー識別子も試す | iOS は入力を求める。macOS はエラーを報告して入力を求める |
| Windows アプリ | Windows 資格情報マネージャーの汎用資格情報。ターゲットは `MAD/<driver>:<host>:<port>/<database>` | そのターゲット。たとえば `MAD/mysql:127.0.0.1:13306/employees` | アプリはコンポジションのソースについて入力を求め、接続ウィンドウが通常のレポートの認証情報を提供する |
| `mad` CLI（ステージ1） | ネイティブ: macOSではAppleキーチェーン、WindowsではWindows資格情報マネージャー。Linuxではネイティブストアなし。サービスマップ: 読み取り専用のエンベロープファイル。 | ネイティブ: インデックスのプロファイルIDとバージョン。サービスマップ: プロファイルの`secretRef`。 | 有効なエンドポイントがバインディングとプロファイルに一致する場合のみ解放される。それ以外は接続前に更新が失敗する。 |
| `mad serve` | なし。呼び出し元がリクエストごとに秘密を提供する。 | 該当なし。 | 更新は失敗し、ソースを名指す。 |
| ドキュメント自身のセッション | メモリ内の `MADCredential`。接続文字列またはクエリ識別子でキー付け | 永続化されない | 該当なし |

ステージ1のCLIは平文のパスワードデータベースを持ちません。ネイティブプロファイルは正規化されたエンドポイントと秘密のバージョンを記録し、バインディングはストアスコープ、種類、正規パス、ソースキー、期待エンドポイントを記録します。秘密のエンベロープはキーチェーンまたは資格情報マネージャーにあり、インデックスにはありません。Linuxはネイティブプロバイダーをコンパイルしないため（`--store user`は`libsecret_absent`を報告）、ヘッドレスではサービスマップと1回使用入力を使います。保存済みの資格情報は、有効なエンドポイントがバインディングとプロファイルに一致する場合にのみ解放されます。`--credentials USER:PASS`は`refresh`と`export`のレガシー形式にのみ残り、ステージ1のコマンドは拒否します。

CLIのネイティブプロバイダーは独自の名前空間を使います。キーチェーンのサービス`com.everydayapps.mad.cli`とアカウント`<profileId>/<versionId>`、資格情報マネージャーのターゲット`MAD/v2/<profile>/<version>`です。以下に説明するアプリのストアは別です。

アプリのキーチェーン名は `MADKeyChainUsernameAccountDesc` と `MADKeyChainPasswordAccountDesc` で、そのサービスは `MADFoundation/Source/MADKeyChain.m:30` にあります（`u:` と `p:` の接頭辞）。アプリのWindowsストアは `WindowsCredentialStore`（`Windows/App/Mad.Designer.Windows/Infrastructure/WindowsCredentialStore.cs:10`）で、ターゲットが `MAD/` で始まる汎用資格情報に対して `CredRead`、`CredWrite`、`CredDelete` を呼びます。Windows のターゲットは `serve` のワイヤトークン（`mysql`、`sqlserver`、`postgres`）を使い、保存された `driverID`（`MySQL`、`TDS`、`PostgreSQL`）は使いません。現在の Windows ターゲットは SQL Server インスタンス（`server`）を省略していますが、Apple の `connectionString` はそれを含みます。二つの名前は交換できず、どちらも `.mad` 形式の一部ではありません。

`RptqDatabaseCredentals.domain` は、ドキュメントが持つことのできる唯一のアカウント情報です。秘密でないユーザー名のヒントであり、サンプルドキュメントはそこに `root`、`mad`、`sa` を保存し、`document-info` はそれを `usernameHint` として公開し、Windows の接続シートはそれを事前入力します。パスワードでも検索キーでもありません。

### 2.8 現在使われている解決順序

1. ソースの `RptqDatabase` 行と `RptqDatabaseCredentals` 行を読む。
2. `driverID` を `MADDatabaseType` にマップする。未知または欠落した値は現在 SQLite にフォールバックする。
3. 接続記述子を構築する。SQLite は §2.5 の規則でファイルパスを解決し、サーバードライバーは `host`、`port`、`server`、`dbname` をコピーする。
4. 接続が認証情報を必要とする場合、それを見つける。コンポジションの更新は `RptqQuery.identifier` でキー付けされたマップ、次に `connectionString` でキー付けされたマップ、次に依存関係が提供した単一の認証情報を優先する（`-[MADOperationRefreshComposed credentialForQueryIdentifier:connectionString:fallbackCredential:]`、`MAD/Source/MADOperationRefresh.m:593`）。通常の更新は依存関係の認証情報を使う。macOS アプリはセッションとキーチェーンから解決し（`-[MADMacDocument resolvedCredentialsForDatabaseConnection:query:allowGlobalSession:]`、`Mac/Source/MADMacDocument.m:766`）、現在の `connectionString`、次に `credRow.key`、次に裸のドライバー識別子を試す（`MADMacDocument.m:790`）。iOS アプリはキーチェーンを読んで入力を求め（`MADDesigner/Source/MADOperationGetCredentials.m`）、Windows アプリは資格情報マネージャーを読み、コンポジションの更新は欠落したソースごとに入力を求める。
5. 認証情報が必要で見つからない場合、更新は接続前にエラードメイン `com.everydayapps.operation.refresh`、コード 3 で失敗する。コンポジションの更新は `MADOperationRefreshSourceNameKey`、`MADOperationRefreshSourceConnectionStringKey`、`MADOperationRefreshSourceQueryIdentifierKey` でソースを名付ける。
6. 接続し、実行し、マテリアライズする。コンポジションドキュメントはリーフを下から上へ実行し、そのマテリアライゼーションをアタッチし、ルートで結合する。

二つの経路を最初から最後まで示します。

- 通常のレポート: `-[MADMacConnectionWindowController buildConnectionWithCredentials:error:]` が接続を作成し、`+[MADHeadlessDocument createDocumentAtURL:withDatabaseConnection:credentials:error:]` が `-[RptqDocument storeDatabaseConnectionDefination:forManagedObjectContext:]` を通じて保存し、`-[MADHeadlessDocument writeToURL:reproducible:error:]` がドキュメントを書き出す。再オープン時は `-[MADHeadlessDocument database]` が認証情報行から接続を構築し、`MADOperationRefresh` で更新する。
- コンポジションのレポート: `-[MADMacDocument addSourceQueryNamed:withConnection:credentials:error:]` がソースデータベースを追加してクエリを名付け、`-[MADMacDocument addRootQueryNamed:error:]` と `addChildQuery:error:` がグラフを構築し、`saveComposed:` がストアリビジョン 4 を書き込む。再オープン時は `MADOperationRefreshComposed` が実行され、各リーフの認証情報を解決し、リーフを実行し、結果を結合する。

### 2.9 既存の説明との相違

- ソースのニックネームは独立したフィールドではありません。ソースごとの唯一の名前は `RptqQuery.name` で、ストアリビジョン 3 以降にのみ存在し、コンポジションのフローが書き込みます。接続 UI の **Report Name** フィールドはドキュメントファイルを名付けるものであり（`MADDesigner/Source/MADDriverSelectorController.m:155`）、ソースではありません。
- SQLite はパスを `server` に置きません。出荷済みのライターは絶対パスを `host` に、ベース名を `dbname` に置きます。`server` は NULL で、決して読まれません。`London.portable` フィクスチャは `host` を省略し、`dbname` にベース名だけを保存します。
- 調査したコミットでは、`docs/developers/cli.md` は `--credentials` のキーチェーンフォールバックを説明し、`--no-cache` を記載し、到達不能なデータベースまたは拒否された認証情報に終了コード 3 を与えていました。コードはそうしていませんでした。`MADCLIRefresh.m` と `MADCLIExport.m` はフラグだけから認証情報を構築し、ヘッドレスビルドは `MADKeyChain` を除外します。`--no-keychain` は解析されますが決して読まれず、パーサーは `--no-cache` を拒否し、単発の `refresh` verb は更新の失敗すべてにコード 4 を返します（`CLI/Source/MADCLIRefresh.m:57`）。コード 3 を使うのは `mad serve` の接続メソッドだけです。改訂された CLI ガイドはこれらの事実を述べ、単発プロセスの終了コードとエンジンのエラーコードを区別しています。
- Windows の認証情報キーは SQL Server の `server` を省略しますが、Apple のキーはそれを含みます。同じホストとポート上の二つの名前付きインスタンスが、資格情報マネージャーの一つのエントリを共有する可能性があります。
- ストアスキーマのコメントは、誰も `RptqDatabaseCredentals.key` を読まないと述べています。macOS のリゾルバーはそれをレガシーのキーチェーンキーとして読みます（`Mac/Source/MADMacDocument.m:790`）。コメントは古くなっています。
- マルチソース設計の記録は、認証情報行の `username` と `password`、およびオプション列を説明しています。ストアにはどちらもありません。`domain` が唯一のアカウントフィールドで、オプション列はありません。

## 3. 次のバージョンの契約

この節では、**MUST** と **MUST NOT** は次のバージョンへの要件です。現在の状態を説明するものではありません。**SHOULD** は、違反を実装が文書化しなければならない推奨を示します。

### 3.1 移植可能なソース定義

- 各ソースは、ドライバー識別子と、ドライバーがソースを特定するために必要な非秘密フィールド（`host`、`port`、`dbname`、SQL Server インスタンス用の `server`）を保存 **MUST**。
- 各ドライバーは、自身のソース型の意味、ラベル、検証、既定値、未使用フィールドを定義 **MUST**。UI は `host` を **Host**、**File path**、**Base URL** として提示して **MAY** が、保存される列名は変わりません。
- ポートは数値のまま **MUST**。保存された 0 はドライバーの既定値を意味 **MUST**。実装は認証情報キーを比較または保存する前に、0 を実効的な既定値に正規化 **SHOULD**。
- SQLite は §2.5 の読み取り規則を使わ **MUST**。ライターは `host` を絶対パス、`dbname` をベース名として書き **SHOULD**。`host` を省略して **MAY**。SQLite に `server` や 0 以外のポートを書いては **MUST NOT**。
- 未知または欠落した `driverID` は、ドキュメント、ソース、識別子を名付けるエラーで失敗 **MUST**。黙って SQLite 接続になっては **MUST NOT**。
- 認証情報はこれらのフィールドのいずれにも保存しては **MUST NOT**。`domain` は秘密でないユーザー名のヒントを運んで **MAY**。

### 3.2 ニックネームと同一性

ニックネームはユーザー定義の参照であり、識別子ではありません。この語には二つの意味があります。この契約では `RptqQuery.name` を意味し、一つのレポート内のクエリにラベルを付けます。将来のサーバー側接続カタログは、設定されたデータソースに独自の名前（たとえば `accounting`）を与え、レポートが存在する前に人やエージェントが発見できるようにするかもしれません。そのカタログは別の設計であり、`.mad` には保存されません。以下の表示専用および非キーの規則は `RptqQuery.name` に適用され、カタログ名には適用されません。契約は次の表の概念を区別します。

| 概念 | フィールド | スコープ | 変更可能 | 検索に使うか |
| --- | --- | --- | --- | --- |
| ドライバーの同一性 | `RptqDatabaseCredentals.driverID` | ドキュメント | いいえ。変更するとドライバーが変わる | ドライバーの選択のみ |
| ソースの同一性 | `RptqDatabase.identifier` | ドキュメント | いいえ | グラフの同一性 |
| クエリの同一性 | `RptqQuery.identifier` | ドキュメント | いいえ | はい。ソースごとの認証情報に使う |
| クエリのニックネーム | `RptqQuery.name` | ドキュメント | はい | 決して使わない |
| ドキュメントの同一性 | ファイル URL またはファイル名 | ファイルシステム | はい | 永続バインディングには使う。単独では使わない |

- クエリのニックネーム（`RptqQuery.name`）はドキュメントスコープで、一意でなく、表示専用で **MUST**。認証情報のバインディングや認証情報キーの構成要素になっては **MUST NOT**。
- コンポジションのレポートは、各ソースを `RptqQuery.identifier` と `RptqQueryTable.upstreamQuery` 参照で識別 **MUST**。同じドライバーを使う二つのソースは、別々のデータベース行とクエリ行で **MUST**。同じエンドポイントは許可されます。
- 名前の変更は `RptqQuery.name` だけを変更 **MUST**。認証情報の再入力を要求しては **MUST NOT**、認証情報キーを変更しても **MUST NOT**。
- 衝突は許可 **MUST**。エディターは空でない重複名を警告 **SHOULD**、エラーは失敗したソースが曖昧でないよう、ニックネームとクエリ識別子の両方を含む **SHOULD**。
- 通常のレポートではニックネームは空で **MAY**。ドキュメント名がレポートを識別します。通常のレポートにニックネームを保存するには、リビジョン 3 の `RptqQuery.name` 列が必要で、通常のレポートには現在ありません。この契約はその変更を要求しません。

### 3.3 ドキュメントの外の認証情報

- ユーザー名、パスワード、API キー、トークンは `.mad` の外に留まら **MUST**。移植可能なソース定義は、秘密でない接続フィールドと、存在する場合は秘密でないヒントだけを含む **MUST**。
- 認証情報は正規のエンドポイント（ドライバー識別子、ホスト、実効ポート、データベース、およびドライバーが `server` を使う場合は SQL Server インスタンス）で照合され **MUST**。ランタイムはそのタプルを Apple の `connectionString` として符号化して **MAY**。Windows のターゲットは、同じホストとポート上の二つのインスタンスが衝突しないように拡張され **MUST**。
- 永続バインディングは、レポートの正規の絶対パス、ソースの `RptqQuery.identifier`、期待されるエンドポイントを記録 **MUST**。パスとクエリ識別子の両方が一致する場合にのみ選択され **MUST**。別のレポートのクエリ 2 がそれを選択しては **MUST NOT**。
- ニックネーム、ドキュメントパスだけ、または裸のドライバー識別子は認証情報を許可しては **MUST NOT**。保存された秘密を解放できるのは、正確なエンドポイントの一致だけです。
- 単発 CLI の永続バインディングは、レポートの正規の絶対パスとソースのクエリ識別子で選択され **MUST**、認証情報を解放する前に実効エンドポイントを保存済みの期待エンドポイントと照合 **MUST**。
- デスクトップクライアントは、検証済みの正規エンドポイントによって、自身のオペレーティングシステムストアから保存済み認証情報を解決して **MAY**。ニックネーム、レポートパス、または裸のドライバー識別子を一致条件に使っては **MUST NOT**。
- `mad serve` は呼び出し元からリクエストごとの認証情報を受け入れて **MAY**。エンジンはそれを永続化せず、エンドポイントも検証しません。呼び出し元が、正しい秘密を正しいエンドポイントに送る責任を負います。
- 認証情報を必要とするソースがそのメカニズムの認証情報を持たない場合、更新はソースを名付けるエラーで失敗 **MUST**。認証情報を必要とするドライバーに匿名のフォールバックはありません。
- 裸のドライバー識別子による自動検索、またはエンドポイントを検証できない保存済み `RptqDatabaseCredentals.key` による自動検索は廃止され **MUST**。検証済みの一致がない場合、対話型ランタイムは一度入力を求め、正規のエンドポイントの下に認証情報を保存 **MUST**。無人ランタイムは接続前に失敗 **MUST**。
- 同じエンドポイントで異なるアカウントを持つ二つのソースは、レポートパスとクエリ識別子でキー付けされた別々のバインディングを持た **MUST**。それぞれが同じエンドポイントと独自の認証情報を運びます。エンドポイントだけのキーでは区別できません。

### 3.4 エンドポイントの変更と秘密のローテーション

- 単発 CLI の永続バインディングでは、パスワードのローテーションは同じレポート/クエリのバインディング内の認証情報を上書き **MUST**。期待エンドポイントは変わらず、レポートは編集されません。
- 永続バインディングでは、ホスト、ポート、データベース、または SQL Server インスタンスの変更は、保存された期待エンドポイントを実効エンドポイントと異ならせ **MUST**。バインディングはフェイルクローズ **MUST**。運用者はソースを再プロビジョニングし、新しいエンドポイントを取得して新しい秘密を提供します。古い秘密は新しいエンドポイントに送っては **MUST NOT**。移行支援は古い秘密をテストのために新しいエンドポイントへ送っては **MUST NOT**。
- デスクトップクライアントのエンドポイントキー付きストアでは、パスワードのローテーションは同じ正規エンドポイントのエントリを上書き **MUST**。エンドポイントの変更は新しいキーを作成 **MUST**。古い秘密を使っては **MUST NOT**。
- 実行時のエンドポイント上書き（`mad refresh --host`、`--port`、`--database`）は、実効エンドポイントを計算する前に適用され **MUST**。永続バインディングは上書き後のエンドポイントと一致し **MUST**、デスクトップストアのキーは上書き後のエンドポイントで **MUST**、リクエストごとの呼び出し元は自身の認証情報を上書きにキー付け **MUST**。
- ソースの名前変更は、名前ではなくクエリ識別子またはエンドポイントを使うバインディングやキーに影響しては **MUST NOT**。

### 3.5 Linux での無人更新

ヘッドレスエンジンにはプロンプトも永続認証情報ストアもありません。自身のソース定義を持つレポートは、管理者にすべてのホスト、ポート、データベースを繰り返させるべきではありません。運用者は秘密だけを提供すべきです。

バインディングはクエリ識別子だけをキーにできません。クエリ識別子はレポートにローカルであり、クエリはソースが別のホストに再接続されても識別子を保ちます。したがってバインディングは、期待されるエンドポイントと、それが属するレポートを記録する必要があります。

`.mad` 形式にはドキュメント UUID がありません。`RptqDocument` は `identifier` と `papersize` だけを持ち（`MAD/Source/rptq/store/MADStoreSchema.m:588`）、`meta.plist` はジェネレーターとバージョンだけを運びます（`MAD/Source/MADDocumentStore.h:36`）。この契約は、レポートの正規の絶対パスとソースの `RptqQuery.identifier` でバインディングをスコープします。別のレポートのクエリ 2 はそれを選択できません。移動または名前変更されたレポートは別のパスを持ち、再プロビジョニングされるまでフェイルクローズします。

保証はまさにパスベースです。異なる正規パスはエントリを選択できません。同じパスに同じクエリ識別子と同じエンドポイントで書かれた置換レポートは、バインディングがドキュメント UUID を持たないため、それを選択できます。同じパスで古いレポートの上に新しいレポートを配備すると、バインディングは意図的に再利用されます。そのクエリ 2 が同じエンドポイントを指す場合、認証情報を継承します。それが望ましくない場合は、新しいレポートを別のパスでプロビジョニングするか、配備前にバインディングを削除してください。移動に対して安定したバインディングや内容同一性によるバインディングが必要な場合、`.mad` にドキュメント UUID を追加することが形式変更を検討する正確な理由です。この契約はそれを要求しません。

**次のバージョン:** 単発 CLI はプロビジョニングコマンドと認証情報ファイルを取得します。コマンドはソースの保存済みフィールドを読み、ドライバーの規則でエンドポイントを正規化し、バインディングを書き込みます。ファイルは正規化されたエンドポイントを記録し、クエリ識別子だけを保存することはありません。

```json
{
  "reports": {
    "/srv/reports/ledger.mad": {
      "2": {
        "endpoint": {
          "driver": "mysql",
          "host": "accounting-prod.example.com",
          "port": 3306,
          "database": "ledger"
        },
        "credential": "report_reader:s3cret-one"
      },
      "3": {
        "endpoint": {
          "driver": "postgres",
          "host": "warehouse.example.com",
          "port": 5432,
          "database": "analytics"
        },
        "credential": "warehouse_reader:s3cret-two"
      },
      "4": {
        "endpoint": {
          "driver": "mysql",
          "host": "accounting-prod.example.com",
          "port": 3306,
          "database": "ledger"
        },
        "credential": "auditor:s3cret-three"
      }
    }
  }
}
```

```sh
mad credentials add --file /etc/mad/credentials.json /srv/reports/ledger.mad --source 2 --credentials report_reader:s3cret-one
mad credentials add --file /etc/mad/credentials.json /srv/reports/ledger.mad --source 3 --credentials warehouse_reader:s3cret-two
mad credentials add --file /etc/mad/credentials.json /srv/reports/ledger.mad --source 4 --credentials auditor:s3cret-three
mad refresh --credentials-file /etc/mad/credentials.json /srv/reports/ledger.mad
```

ファイルは秘密を運ぶため、モード 0600 で、更新を実行するアカウントが所有 **MUST**。

更新時、認証情報を必要とする各リーフソースについて:

1. レポートの正規の絶対パスとソースのクエリ識別子を計算する。
2. バインディングを探す。存在しない場合、接続前に失敗し、ソースを名付ける。
3. 実行時の上書き（`--host`、`--port`、`--database`）をソースフィールドに適用し、ドライバーの規則で実効エンドポイントを正規化する。ホストをトリムし、DNS 名またはインスタンス名を小文字にし、ポート 0 をドライバーの既定値に解決し、データベース文字列を保持し、SQL Server インスタンスを含める。
4. 実効エンドポイントをバインディングの保存済みエンドポイントと比較する。いずれかのフィールドが異なる場合、接続前に失敗し、ソースと両方のエンドポイントを名付け、認証情報を解放しない。
5. 一致する場合、そのソースの認証情報を解放する。同じエンドポイント上の二つのソースは、それぞれ独自のレポート/クエリバインディングを持つため、異なるアカウントを持てます。

パスワードのローテーションは既存のバインディングの認証情報を編集します。期待エンドポイントは変わりません。エンドポイント変更後の再プロビジョニングは、新しいエンドポイントと新しい秘密を取得します。

`mad serve` の `sourceCredentials` は、クエリ識別子でキー付けされたリクエストごとのマップのままです。永続化されず、エンジンによってエンドポイントにバインドされません。それを使う呼び出し元は、正しい秘密を正しいエンドポイントに送る責任があります。永続認証情報ファイルは単発 CLI の機能であり、このバージョンでは `mad serve` から参照されません。デスクトップクライアントは自身のオペレーティングシステムストアを使います。ここで説明するファイルは単発 CLI のメカニズムです。

Linux の Secret Service プロバイダーは**次のバージョン**で任意です。無人更新には不要で、どちらの場合もエンジンはストアを持ちません。

### 3.6 Web API ドライバーの拡張例

将来のドライバーは、新しい保存フィールドなしで同じ列をマップできます。この対応は説明用であり、実装されていません。

| 既存フィールド | Web API での提案された意味 |
| --- | --- |
| `driverID` | ドライバーが登録する新しい識別子 |
| `host` | ベース URL。たとえば `https://api.example.com/v1` |
| `port` | 未使用。0 として保存 |
| `database`（`dbname`） | サービスにある場合のワークスペースまたはデータセット |
| `server` | 未使用。NULL として保存 |
| 認証情報 | ローカルストアからの API キーまたはトークン。ベース URL とワークスペースでキー付け |

ドライバーがラベルを所有します。`host` を **Base URL**、`database` を **Workspace** または **Dataset** として表示し、`port` と `server` を隠せます。移植可能なレポートは、ユーザー情報やクエリ文字列内の秘密を含むベース URL を拒否 **MUST**。秘密は URL ではなく認証情報ストアに存在 **MUST**。

以前のマルチソース設計（`docs/developers/multi-source.md` §9.2、項目 6）は、将来の汎用 API ドライバー向けに単一の拡張可能なオプションフィールドの可能性を記録しています。調査したストアはそのフィールドを実装していません。`RptqDatabaseCredentals` にオプション列はありません。この契約はそれを追加しません。このバージョンでは、ドライバーは既存フィールドの意味が現在のリーダーやツールと互換である場合にのみ、そのフィールドを使う **SHOULD**。`domain` にはすでにユーザー名ヒントとして提示する消費者があるため、ドライバーはそれを転用しては **MUST NOT**。具体的なドライバーが既存フィールドで互換に運べない非秘密値を必要とする場合、オプションフィールドの決定はそのドライバーに延期され、ストアリビジョンが必要になります。それはこの契約の一部ではありません。

### 3.7 互換性

選ばれた設計は、ドキュメント形式、ストアリビジョン、ケイパビリティのいずれも変更しません。表は、リポジトリの実際の規則に従ってその理由を記録します。

| 面 | 変更 | 理由 |
| --- | --- | --- |
| `.mad` コンテナー | なし | 接続はストア内にあり、メンバーの追加も削除もない |
| ストアリビジョン | この契約ではなし | フィールドはリビジョン 1 と 2 にすでに存在する。`RptqQuery.name` はコンポジション用にリビジョン 3 に存在する。コンポジションドキュメントはすでにリビジョン 4 を書く |
| ケイパビリティ | なし | コンポジションドキュメントはすでに `requirements.plist` で `query-composition` を宣言している（`MAD/Source/MADArchiveManager.m:285`） |
| 通常のレポート | なし | SQLite の読み取り規則は出荷済みリーダーの規則であり、ニックネームは要求されない |

ストアの互換性規則は、`MADStoreSchema` のバージョンはしごと、`MADStore.openWithError:` のゲートです（`MAD/Source/rptq/store/MADStore.m:112`）。リーダーはドキュメントの `user_version` までの各ステップを適用し、`MADStoreMaximumReadableVersion` より新しいストアを拒否します。通常のレポートはリビジョン 2 のまま、コンポジションレポートはリビジョン 4 のまま、`query-composition` が唯一の必須ケイパビリティのままです。将来の通常レポートのニックネームやドライバー固有の非秘密値は、リビジョン 3 以降の書き込みであり、この契約の一部ではなく、独自の互換性判断が必要です。Windows の認証情報キーは SQL Server インスタンスを含む必要があるため、既存の名前付きインスタンスのエントリは一度再入力されます。これはドキュメント形式ではなく、実行時ストアの変更です。永続バインディングは `.mad` の外の設定であり、ドキュメントフィールドを追加しません。レポートパスによるスコープは既存のファイル同一性に依存します。安定したドキュメント UUID は形式変更であり、この契約には必要ありません。

## 4. 受け入れシナリオ

| シナリオ | 期待される結果 |
| --- | --- |
| 異なるユーザー間の企業内共有 | 作成者の `.mad` にはドライバーとエンドポイントが含まれるが、秘密は含まれない。各受信者はそれを開き、入力を求められ、自分のアカウントの下に自分の認証情報を保存する。他のユーザーのパスワードは読めない。 |
| 独立に認証される二つのソースの無人更新 | 運用者が各ソースを一度 `mad credentials add` でプロビジョニングし、コマンドがレポートのエンドポイントを取得する。更新はバインディングを再利用し、実効エンドポイントが一致する場合にのみ各認証情報を解放する。同じエンドポイント上の二つのソースは異なるアカウントを使える。 |
| レガシーのフィールド値を持つ SQLite ファイル | `host` が絶対パスのファイルは、それが存在する間それを使う。`dbname` だけのファイルは、そのベース名の兄弟ファイルまたは Application Support のファイルを使う。`server` は無視され、両方が絶対で有効な場合、`host` が異なる `dbname` に優先する。 |
| パスワードのローテーション | 新しい秘密が同じレポート/クエリバインディングの認証情報を置き換える。期待エンドポイントは変わらず、次の更新は `.mad` を編集せずに成功する。 |
| 変更されたエンドポイント | 新しいホスト、ポート、データベース、または SQL Server インスタンスがバインディングの保存済みエンドポイントと一致しなくなる。更新は接続前に失敗し、再プロビジョニングが新しいエンドポイントと新しい秘密を取得する。 |
| クエリ識別子を保ったまま再接続されたソース | クエリ 2 のバインディングは `accounting-prod` を記録している。レポートは `accounting-test` に再接続される。更新は新しいエンドポイントを計算し、レポートパスとクエリ 2 の下でバインディングを見つけ、比較し、接続前に失敗する。クエリ 2 を再プロビジョニングすると `accounting-test` と新しい認証情報を取得する。クエリの名前変更だけではエンドポイントは変わらず、引き続き成功する。 |
| ニックネームの衝突と名前変更 | `Sales` という二つのソースは、バインディングがレポートパスとクエリ識別子を使うため、独立に更新され続ける。一方の名前変更は表示名だけを変え、バインディングを無効にしない。 |

## 5. 決定と未解決事項

1. **レガシー認証情報の検索（決定済み）。** macOS のリゾルバーは現在の `connectionString`、次に `RptqDatabaseCredentals.key`、次に裸のドライバー識別子を試します（`MADMacDocument.m:790`）。§2.8 はその観察された動作を記録しています。次のバージョンでは §3.3 が最後の二つを廃止します。認証情報は検証済みの正規エンドポイントに対してのみ解放され、検証済みの一致がないユーザーは一度入力を求められ、そのエンドポイントの下に保存されます。メンテナーの決定は残りません。
2. **通常のレポートのニックネーム（延期）。** `RptqQuery.name` 列はストアリビジョン 3 にのみ存在し、通常のレポートはリビジョン 2 で書かれます。単一ソースのレポートにニックネームが必要な場合、ライターはコンポジションの移行を適用するか新しいリビジョンを追加する必要があります。この契約はそれを要求しません。
3. **Linux の永続プロバイダー（延期）。** 認証情報ファイルが推奨される無人メカニズムです。対話用の Secret Service プロバイダーは次のバージョンの任意の作業であり、ヘッドレス更新の要件になってはなりません。
4. **移動に対して安定したバインディング（延期）。** パスによるバインディングは、レポートが移動するとフェイルクローズします。`.mad` のドキュメント UUID はバインディングを移動に対して安定させますが、ドキュメント形式の変更です。この契約はそれを要求しません。再検討する正確な理由は、レポートパスを安定に保てない展開です。

## 6. 根拠

上記の観察は、`master` の `2f77939d8161e55d711d6f6c1541f88221230db8` で検証されました。主なシンボルは次のとおりです。

| 主張 | 根拠 |
| --- | --- |
| ドライバーの同一性は `driverID` から読まれる | `MAD/Source/rptq/RptqDatabaseCredentals+MADDatabaseConnection.m:16`、`MADAPI/Source/MADDatabaseDriverRegistry.h` |
| 二つの接続ライター | `MAD/Source/rptq/RptqDocument+Extras.m:376`、`MAD/Source/MADHeadlessDocument.m:462` |
| SQLite の解決順序 | `MADSqlite3/Source/MADDatabaseConnectionSqlite3.m:96` |
| コンポジションの認証情報の優先順位 | `MAD/Source/MADOperationRefresh.m:593`、`CLI/Source/MADCLIServe.m:293` |
| Apple キーチェーンの命名 | `MADFoundation/Source/MADKeyChain.m:30`、`Mac/Source/MADMacDocument.m:766` |
| Windows 資格情報マネージャーの命名 | `Windows/App/Mad.Designer.Windows/Infrastructure/WindowsCredentialStore.cs:10`、`Windows/App/Mad.Designer.Windows/Models/ConnectionSpec.cs:60` |
| ストアリビジョンと互換性 | `MAD/Source/rptq/store/MADStoreSchema.m:13`、`MAD/Source/rptq/store/MADStore.m:112` |

§2.6 のフィクスチャは、16 バイトの `MADFILE` ヘッダーの後に `bzip2 -dc | tar -xf -` で展開し、`sqlite3` で照会しました。これにより SQLite のフィールドの組み合わせとコンポジションの行を確認しました。動作は `Mac/Tests/MADMacSmokeTest.m`（欠落および 0 バイトの SQLite ファイル、兄弟解決、再接続）、`Linux/Tests/RptqStoreContextTests.m`（`dbname` の往復、名前によるソースの回復）、`Linux/Tests/MADDatabaseDriverDispatchTests.m`（型によるドライバーディスパッチ）、`MAD/MADTests/MADReportExporterTests.m`（クエリごとおよび接続ごとの認証情報の優先順位）でも固定されています。

Windows アプリケーションと iOS のキーチェーンプロンプトはソース調査のみで検証しました。このページのためにビルドも実行もしていません。ライブサーバーは使用していません。ドキュメントチェックは、このページを追加した変更に記録されているとおり、別途実行しました。
