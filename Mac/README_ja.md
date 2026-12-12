[English](README.md) | [简体中文](README_zh.md) | **日本語** | [Português (Brasil)](README_pt-BR.md) | [Deutsch](README_de.md) | [Español](README_es.md)

# <a href="../StaticResources/Images/icons/document/Designer%20Icon@3x.png"><img src="../docs/assets/mad-designer-macos-icon-256.png" alt="MAD Designer アイコン" width="44" height="44" align="absmiddle" /></a> Mac — ネイティブmacOS（`AppKit`）アプリケーション

`Mac/`には、12個のマルチプラットフォームMADフレームワーク（`MADFoundation`、`MADDataStructures`、`MADCocoaExtensions`、`MADFileManager`、`MADAPI`、`MADSqlite3`、`MADTds`、`MADTdsClient`、`MADMySQL`、`MADPostgres`、`MADBarcodes`、および`MAD`）と`Compressor`がビルドする10個のユニバーサル（`arm64` + `x86_64`）静的Cライブラリの上に構築された、**MAD Designer**のネイティブmacOS（`AppKit`、`macosx` SDK、`MACOSX_DEPLOYMENT_TARGET = 12.0`）フロントエンドが格納されています。

ユーザー向けのワークスペース概要およびスクリーンショットについては[`docs/macos.md`](../docs/ja/macos.md)を参照してください。フレームワークごとのマルチプラットフォーム移植監査およびアーキテクチャ記録については[`docs/developers/build/macos.md`](../docs/developers/build/macos.md)を参照してください。

## ビルド済みリリースのインストール

```sh
brew install --cask mthomason/tap/mad-designer
```

または、[`v0.8.0`リリース](https://github.com/mthomason/MAD/releases/tag/v0.8.0)から[**MAD-Designer-macOS.dmg**](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.dmg) / [**MAD-Designer-macOS.zip**](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.zip)を直接ダウンロードできます。
このリリース：**アプリ 0.8.0 / エンジン 9.1 (r5164)**。

## ソースからのビルドと実行

```sh
./Mac/build.sh                     # build 12 macOS frameworks + Mac/build/MAD Designer.app
./Mac/build.sh --no-frameworks     # rebuild only MAD Designer.app (fast iteration)
./Mac/build.sh --smoke-test        # build and run the end-to-end macOS smoke suite
./Mac/build.sh --package           # create Mac/build/MAD-Designer-macOS.zip and .dmg
```

また、Xcodeで`Reports.xcworkspace`を開き、共有スキーム**`MAD Designer Mac`**とデスティネーション**My Mac**を選択して、直接アプリケーションをビルド・実行・デバッグすることもできます。

## コマンドラインツール

`./Mac/build.sh --cli`は、LinuxとWindowsのビルドがコンパイルするのと同じ`CLI/Source`ツリーから、12個の`macosx`フレームワークにリンクし、`MADHeadlessDocument`を使ってネイティブ`mad`をビルドします。デフォルトのビルドは先にフレームワークもビルドします。派生データのプロダクトにすでにあるものを使い回すには`--no-frameworks`を追加してください。

出力は`Mac/build/mad-cli/`です：

* `mad` — 実行ファイル。`-rpath @executable_path/Frameworks`付き；
* `Frameworks/` — バイナリがリンクする12個のフレームワークバンドル；
* `MADBuildInfo.plist` — `mad version`が報告する生成された識別情報；
* `Resources/Messages.json` — 英語のメッセージレジストリと5つの翻訳。

`--install-cli DIR`でプレフィックスの下にインストールします：

```sh
./Mac/build.sh --cli --install-cli "$HOME/.local"
"$HOME/.local/bin/mad" version
```

インストールは`DIR/bin/mad`と`DIR/bin/MADBuildInfo.plist`、`DIR/lib/mad/Frameworks`、`DIR/share/mad/messages/Messages.json`を書き出します。`DIR/bin/Frameworks`はライブラリディレクトリへの相対シンボリックリンクであるため、バイナリは環境変数なしでプレフィックスから実行されます。

`--smoke-test`または`--package`がビルドするアプリケーションバンドルも、コマンドラインツールを`MAD Designer.app/Contents/MacOS/mad`に運び、メッセージカタログを`Contents/Resources/Messages.json`に、識別情報を`Contents/MacOS/MADBuildInfo.plist`に持ちます。アプリとターミナルインストールは同じCLIソースと同じバンドル済みフレームワークです。

3つのテストスクリプトがCLIをカバーします。シミュレータもデータベースサーバーも不要です：

```sh
CLI/Tests/run-cli-tests.sh            # Stage 1 process checks against Mac/build/mad-cli/mad
CLI/Tests/run-output-tests.sh         # table and row-writer tests
CLI/Tests/run-localization-tests.sh   # locale selection and the message registry
```

`run-cli-tests.sh`は`mad`への任意のパス、または`MAD_BIN`を取ります。変数がまだ設定されていなければ`MAD_CLI_MESSAGES`を`CLI/Resources/Messages.json`に設定し、`MAD_TEST_DOC`がコピーして更新するドキュメントを選択します（デフォルトはチェックインされた`Samples/Reports/Chinook-Standard.mad`）。

## ディレクトリ構成

* `Mac/Source/` — `AppKit`アプリケーション、`NSDocument`アーキテクチャ、および3つのワークスペース：
  * `MADMacAppDelegate.{h,m}` — アプリケーションライフサイクル、ドライバ／コンバータ登録、およびメインメニューバー（`MAD Designer`、`File`、`Edit`、`View`、`Report`、`Window`、`Help`）。
  * `MADMacAboutWindowController.{h,m}` — ネイティブの**About MAD Designer**ウィンドウ。エンジンバージョン（`MADMeta.plist`）と macOS アプリケーションバージョン（`CFBundleShortVersionString`）を別々の値として表示し、`Overview`、`License & Notice`、およびコンポーネントサイドバーとバンドル済みサードパーティライセンス本文を備えた`Acknowledgements` を提供します。
  * `MADMacDocumentController.{h,m}` — 標準のオープンパネルに`.mad` `UTType`フィルタ（`com.everydayapps.productivity.mad`および`com.thomason.report.mad`）とプライマリの**New Document**ボタンを構成する`NSDocumentController`サブクラス。
  * `MADMacDocument.{h,m}` — `MADHeadlessDocument`、`MADDesignerLayout`（`NSUndoManager`）、`MADSectionsLayout`、非同期更新（`MADOperationQueue`）、およびエクスポートをラップする`NSDocument`サブクラス。
  * `MADMacWindowController.{h,m}` — 中央に**Workspace**セグメントコントロール（`MAD Query`、`MAD Designer`、`MAD Viewer`）を備えたメインドキュメントウィンドウ。
  * `MADMacConnectionWindowController.{h,m}` — SQLite、MySQL、Microsoft SQL Server、およびPostgreSQLをサポートし、`MADKeyChain`による認証情報保存を備えたデータベース接続・スキーマインポートアシスタント。
  * `MADMacQueryViewController.{h,m}` — ビジュアルなテーブル／結合キャンバス（`MADMacQueryCanvasView`、`MADMacQueryTableCardView`、`MADMacQueryLinksOverlayView`）、フィルタ／グループ化ポップオーバー、および全幅のSQL Queryエディタ（`MADSQLParser` / `MADSQLQueryCompiler`）を備えた**MAD Query**ワークスペース。
  * `MADMacDesignerViewController.{h,m}` & `MADMacDesignerCanvasView.{h,m}` — エレメントパレット、インタラクティブなPage & Section Minimap（`MADMacDesignerMinimapView`）、Report Bandsアウトライン、Query Fieldsドラッグソース、ズーム・ルーラー付きデザインキャンバス、および2カード構成の右インスペクタを備えた**MAD Designer**ワークスペース。
  * `MADMacViewerViewController.{h,m}` — 用紙サイズ選択（`MTPaper`）、更新、ズーム／ページナビゲーション、フレーム付き`PDFView`描画、ステータスバー、`NSPrintOperation`印刷、および7フォーマットのエクスポート（`PDF`、`HTML`、`HTML Flow`、`CSV`、`JSON`、`JSON Report`、`Plain Text`）を備えた**MAD Viewer**ワークスペース。
* `Mac/Resources/Info.plist` — バンドルメタデータおよび`.mad`ドキュメントタイプ／UTI宣言。
* `Mac/Tests/MADMacSmokeTest.m` — バンドル構造、スキーマインポート、ビジュアルクエリ設計、SQL入力、デザイナキャンバス／ミニマップ／インスペクタ変更、Undo/Redo、データ更新、および全7種類のエクスポートフォーマットを検証するエンドツーエンド検証実行ファイル。
