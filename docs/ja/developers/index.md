---
layout: default
title: 開発者
description: "MADエンジンの埋め込み、mad CLIの使用、ドライバやエクスポートフォーマットの追加、ヘッドレスエンジンのビルド、.madフォーマットの理解。"
lang: ja-JP
---

# 開発者

MADは組み込み型のリレーショナルレポーティングエンジンです。ポータブルな`.mad`ドキュメント、ファーストパーティのObjective-Cエンジン、そしてLinuxとWindowsでヘッドレスに、macOSではネイティブに同じエンジンを実行する`mad`コマンドラインツールから構成されます。このページ群は、やりたいこと別に整理されています。

**コントリビュートしますか？** 前提条件、グリーンなベースライン、最初のタスク分野については
[`CONTRIBUTING.md`](https://github.com/mthomason/MAD/blob/master/CONTRIBUTING.md)
をお読みください。**AIエージェントですか？**
[`AGENTS.md`](https://github.com/mthomason/MAD/blob/master/AGENTS.md)と
[`.claude/skills/`](https://github.com/mthomason/MAD/tree/master/.claude/skills)にあるリポジトリのスキル——
[`mad-verify`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-verify/SKILL.md)、
[`mad-headless-port`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-headless-port/SKILL.md)、
[`mad-performance`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-performance/SKILL.md)、
[`mad-pr-workflow`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-pr-workflow/SKILL.md)、
[`mad-docs`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-docs/SKILL.md)——から始めてください。

## エンジンを組み込む

`MAD`フレームワーク、データベースドライバ（`MADMySQL`、`MADPostgres`、
`MADTdsClient`、または`MADSqlite3`のSQLiteドライバ）、およびローカル行
キャッシュ用の`MADSqlite3`をリンクしたアプリケーションは、サーバーを介さずに
リレーショナルレポーティングを利用できます。ドキュメントを開き、共有の操作チェーンを通じて
更新し、フォーマットレジストリを通じてエクスポートします：

```objc
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADOperationRefreshInitalizeMainDataTable.h>
#import <MAD/MADOperationRefreshInitialize.h>
#import <MAD/MADOperationRefresh.h>
#import <MAD/MADReportExporterRegistry.h>
#import <MAD/MADReportExporting.h>
#import <MADFoundation/MADOperationQueue.h>

NSError *error = nil;
id <MADDocumentDataProtocol> document =
	[MADHeadlessDocument documentWithContentsOfURL: url error: &error];
if (document == nil) { /* report error */ }

MADOperationQueue *queue = [[MADOperationQueue alloc] init];
queue.maxConcurrentOperationCount = 1;

MADOperationRefreshInitializeMainDataTable *initializeTable =
	[[MADOperationRefreshInitializeMainDataTable alloc] initWithDocument: document];
MADOperationRefreshInitialize *initialize =
	[[MADOperationRefreshInitialize alloc] initWithDocument: document];
MADOperationRefresh *refresh = [[MADOperationRefresh alloc] initWithDocument: document];

[initialize addDependency: initializeTable];
[refresh addDependency: initializeTable];
[refresh addDependency: initialize];

[queue addOperation: initializeTable];
[queue addOperation: initialize];
[queue addOperation: refresh];

// The operations are asynchronous; turn the run loop until they finish, as the CLI does.
while (queue.operationCount > 0) {
	@autoreleasepool {
		[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode
								 beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
	}
}
if (refresh.errors.count > 0) { /* report refresh.errors.firstObject */ }

Class <MADReportExporting> exporterClass =
	[MADReportExporterRegistry exporterClassForFormat: @"html"];
id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
[exporter exportDocument: document
				   toURL: outURL
				 options: MADReportExportOptionsNone
				   error: &error];
```

これがCLI自身の経路です：
[`CLI/Source/MADCLIDocument.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIDocument.m)
がまったく同じチェーンを構築し、
[`CLI/Source/Commands/MADCLIReportCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIReportCommands.m)
は特定のクラスを指定する代わりに名前でエクスポーターを検索します（`MADCLIExportCommand`）。ソースが認証情報を
必要とするドキュメントは、`MADOperationHoldsCredentialsProtocol`を採用する操作を
更新操作の依存関係として追加します。CLIの`MADCLICredentialsOperation`がそうしているのと
同じです。コンポジションドキュメントは
`MADOperationRefreshComposed`を取ります。`+[MADOperationRefresh documentUsesComposedRefresh:]`
が判定です。

## CLIを操作する

[`mad`コマンドラインツール](cli.html)は、動詞を備えた同じエンジンです。現在の
masterはステージ2とステージ3Cを出荷しています：ディスカバリと自動化（`help`、`version`、
`capabilities`、`contract`、`completion`、`doctor`、`formats`、`locales`）、
MADQL（`run`/`check`/`plan`と`madql`エイリアス、`madql save`/`emit`/`apply`と
`check --for-save`によるリビジョン5の現代候補2ドキュメント永続化、スタンドアロンおよび
ドキュメントの`refresh`/`export`における型付きパラメータ、ならびに残るレガシー`MADQL 1;`
編集境界）、レポートコマンド（`inspect`、`schema`、`describe`、`query`、`validate`、`refresh`、
`result`、`export`、`write`）、`credentials`ファミリ、オーサリング（`create`、
`layout ...`、`labels ...`、`sources ...`、`compose ...`、`diff`）、`demo`、および
`serve` JSONプロトコル。CLIはmacOS（`./Mac/build.sh --cli`）、Linux（ランタイム
イメージ）、Windows（`mad.exe`）でネイティブにビルドします。[初回実行チュートリアル](../tutorials/cli-first-run.html)が
`mad demo`から2ソースの結合、レポートの更新、固定エクスポート、サービスマップまで
案内します。

最新の安定リリース`v0.8.0`は、これらのステージ1/2/3CのCLI追加とMADQLより前のものです。
同リリースは元の8コマンドのCLIと`serve`のコンポジションプロトコルを出荷しています。
設計記録、マイルストーンの状態、残りのステージ3作業（`job`、`shell`、`mcp`）、および
提案中のプラットフォームアダプタは[`mad`コマンドインターフェース（設計記録）](cli-spec.html)にあります。

## ドライバを追加する

データベースドライバは2つのクラスです：スキーマと行を返す`MADDatabase`サブクラスと、
`MADDatabaseDriver`に準拠し`+load`で`MADDatabaseDriverRegistry`に登録する
`MADDatabaseConnection`サブクラス。これにより、エンジンはフォークなしで
型によってドライバを構築します。[ドライバ作成チュートリアル](../tutorials/driver-authoring.html)
が最初のドライバを端から端まで説明します。ライブスイート（`MADMySQLLiveTests`、
`MADTdsClientLiveTests`、`MADPostgresLiveTests`）は到達可能なサーバーがない場合に
スキップされるため、サーバーなしでもフレームワークスイートはグリーンのままです。

## エクスポートフォーマットを追加する

エクスポートフォーマットは`MADReportExporting`を採用し、`+load`で
`MADReportExporterRegistry`に自身を登録します。CLIは`--format`
名でそれを要求し、他は何も変わりません。プロトコルはフォーマット名、
説明、ファイル拡張子、出力パスの要件、およびビルドが持たない可能性のある機構のための
`+isAvailable`ゲートを提供します。[CLIガイド](cli.html)がエクスポートの接点
（`MADReportExporterRegistry`）を記録しています。

## 要素を追加する

ドキュメント要素は、ポータブルストアに保存され、`RptqDocumentElementFactory`を通じて
生成される`RptqDocumentElement`サブクラスです。描画側はそれを
`MADPrintPageElement`として描き、デザイナにはそのためのビューが必要です。要素の追加は
ドキュメントモデル、デザイナ、レンダラーに触れるため、最初の貢献ではなく
高度なタスクです。レイアウトが契約のどこにあるかは
[データオブジェクト設計](data-object.html)を、行がどのように
そこへ到達するかは[MADDataTableアーキテクチャ](architecture/data-table.html)を
お読みください。

## ビルドと検証

Appleスイートは1つの共有派生データパスに対して実行されます（各フレームワークは
`BUILT_PRODUCTS_DIR`を通じて互いを参照します）。デバイスIDでシミュレータを選択します：

```sh
xcrun simctl list devices available
xcodebuild test -workspace Reports.xcworkspace -scheme MADFoundation \
	-destination 'platform=iOS Simulator,id=<device-udid>' \
	-derivedDataPath ~/Library/Developer/Xcode/DerivedData/Reports-shared
```

ヘッドレスエンジンには独自のビルドがあります：

* [Linuxでのエンジンビルド](build/linux.html)——`./Linux/build.sh`、Docker
  イメージ、12のヘッドレスフレームワーク、およびそれらのスイート。
* [Windowsでのエンジンビルド](build/windows.html)——固定されたClangと
  GNUstepのツールチェーン、および`Windows/Engine/build.ps1`。
* [ポータビリティとネイティブmacOSアプリケーション](build/macos.html)——フレームワーク監査と
  `AppKit`アーキテクチャ。`./Mac/build.sh --smoke-test`がアプリをビルドしてスモークテストします。
* [Compressor静的ライブラリビルド](build/libraries.html)——サードパーティ
  Cライブラリと、Xcodeがそれらに到達する方法。
* [ヘッドレスPDFライター](build/pdf.html)——Cairo、FreeType、および決定論的エクスポート。
* アプリケーション：[MAD Designer for macOS](../macos.html)と
  [MAD Designer for Windows](../windows.html)。リポジトリのREADMEには
  [Linux](https://github.com/mthomason/MAD/blob/master/Linux/README.md)、
  [macOS](https://github.com/mthomason/MAD/blob/master/Mac/README.md)、
  [Windows](https://github.com/mthomason/MAD/blob/master/Windows/README.md)のビルドとレイアウトの詳細があります。

## フォーマットを理解する

* [`.mad`フォーマット仕様](../README.html)——ドキュメントとは何か、コンテナ、
  ストア、ハザード、および規範的な`v1`ターゲット。
* [データオブジェクト](data-object.html)——レポートの定義、スキーマ、結果セットを
  1つの契約として扱い、コンポジションがそれをどう実現するか。
* [マルチソースレポート](multi-source.html)——テーブルとしてのレポート、
  テーブルを返すあらゆるもののためのドライバ、同一ドキュメントのコンポジション。
* [データソース、接続、認証情報](data-sources.html)——ソースが何を保存し、
  各ドライバーがそれをどう読み、認証情報がどこから来るか。
* [クエリデザイナへのSQL貼り付け](sql-entry.html)——サポートされるサブセット、
  パーサ、適用パス。
* [MADQL](madql-spec.html)——実装済みのスタンドアロンおよびリビジョン5ドキュメントのクエリプロファイル：文法、型付きパラメータ、永続化、正規出力、レイアウトを保持するapply、および残るレガシー`MADQL 1;`境界。安定リリース`v0.8.0`はMADQLより前です。
* [MADDataTableアーキテクチャ](architecture/data-table.html)——フレームワーク横断の
  データテーブルクラスクラスタ。
* [MADModelレイヤー](architecture/model-layer.html)——`Rptq`エンティティ上の
  ドキュメント読み取りモデル。
* [MADArrayCaching](architecture/array-caching.html)——レンダーキャッシュを支える
  ディスクベースの配列。
* [コンポジションレポート](../composition.html)と[ビジョン](../vision.html)——
  構成可能なデータソースとしてのレポート、ローカルでのマテリアライズ。

## コントリビュート

MADは1人のメンテナとオープンな開発プロセスによるプロジェクトです。最初に取り組みやすい分野は、
ドキュメントの修正、実際のバグを固定するテスト、小さなエクスポーター、または既存ドライバへの
範囲を定めた修正です。新しいドライバや要素は高度なタスクです。
[`CONTRIBUTING.md`](https://github.com/mthomason/MAD/blob/master/CONTRIBUTING.md)
を読み、前提条件、テストファーストのルール、DCOサインオフ、
ヘッドレスソースが変わるときのLinuxゲートを確認し、
[`good first issue`](https://github.com/mthomason/MAD/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22)
ラベルを探し、[Discussions](https://github.com/mthomason/MAD/discussions)で質問してください。
[サテライトリポジトリ](satellites.html)は、`mad-action`とコンテナイメージが
このリポジトリからどのように公開されるかを記録しています。

## エージェント向け

AIエージェントは
[`AGENTS.md`](https://github.com/mthomason/MAD/blob/master/AGENTS.md)（リポジトリの地図と承認ゲート）から始めるべきです。そのスキルは、
変更を、それが原因で合否が決まる最も安価な検証へ振り分ける
[`mad-verify`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-verify/SKILL.md)、
ソースファイルをヘッドレスエンジンへ移植する
[`mad-headless-port`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-headless-port/SKILL.md)、
計測されたパフォーマンスを保護する
[`mad-performance`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-performance/SKILL.md)、
PRライフサイクルとエビデンスを扱う
[`mad-pr-workflow`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-pr-workflow/SKILL.md)、
およびドキュメント、ローカライズ、レジスタを維持する
[`mad-docs`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-docs/SKILL.md)です。
最初のタスクは人間向け分野と同じです：ドキュメントの修正、
バグを固定するテスト、または小さなエクスポーター。
