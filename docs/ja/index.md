---
title: ドキュメント
description: >-
  リレーショナルレポーティングのためのオープンフォーマットおよび組み込み可能なエンジン——ネイティブmacOS（AppKit）、Windows、およびiOS向けのMAD Designer & MAD Viewer、LinuxおよびWindows向けのヘッドレスmad CLI、およびオープンな.mad仕様。
image: /assets/og-card.png
lang: ja-JP
---

<div class="home-hero">
<h1>リレーショナルレポーティングのためのオープンフォーマットおよび組み込み可能なエンジン</h1>
<p>すべてのレポートは、ポータブルなクエリグラフ、マテリアライズドSQLiteテーブル、そしてパラメトリックレイアウトとして表現されます。</p>
</div>

MADは、アドホッククエリ、レポーティング、レポート設計のための組み込み型リレーショナルレポーティングプラットフォームです。macOS（ネイティブ`AppKit`）、Windows、iOS向けの**MAD Designer**および**MAD Viewer**アプリ、LinuxおよびWindows向けのヘッドレスエンジンと`mad` CLI、そしてオープンな`.mad`ドキュメントフォーマットで構成されています。`.mad`ファイルは、データベースのスキーマスナップショット、クエリグラフ（テーブル、結合、述語、グループ化）、および各要素のバンド型レイアウトというレポート定義全体を100 KB未満で保持し、更新時に生成されるマテリアライズドSQLiteテーブル（`.maddb` + `.mdcache`）から明確に分離しています。**コンポジションレポート**は、複数のレポート——それぞれが自身のクエリ、レイアウト、データを保持——を1つのドキュメントに統合し、フェデレーションサーバーなしでMySQL、PostgreSQL、SQL Server、SQLiteを結合できます。

ソースコードは[github.com/mthomason/MAD](https://github.com/mthomason/MAD)にてMITライセンスで公開されています。なお、名称およびアプリケーションのアートワークは同ライセンスの対象外です（[NOTICE](https://github.com/mthomason/MAD/blob/master/NOTICE)を参照）。

**プラットフォーム。** アプリはmacOS、Windows、iOSで動作します（iOSはリリース間の期間にあり、2027年初頭に復帰します）。ヘッドレスエンジンと`mad` CLIはLinuxとWindowsでサポートされています。macOSでは、`./Mac/build.sh --cli`がネイティブ`mad`（macOS 12以降、arm64）を`Mac/build/mad-cli`にビルドし、パッケージ済みアプリは同じバイナリを`MAD Designer.app/Contents/MacOS/mad`に運びます。以前のiOSシミュレータ開発者ビルド（`CLI/build.sh`）は依存関係のテスト用に残っています。

## 1分で試す

* **macOS**（12.0以降、Apple Silicon）——`brew install --cask mthomason/tap/mad-designer`、または[DMG]({{ site.data.versions.release_base_url }}/MAD-Designer-macOS.dmg) / [ZIP]({{ site.data.versions.release_base_url }}/MAD-Designer-macOS.zip)をダウンロード。直接ダウンロードする場合は、`/Applications`にコピーした後、一度`xattr -cr "/Applications/MAD Designer.app"`を実行してください。[macOSガイド](macos.html)を参照。
* **Windows**（10 1903以降、11、64ビット）——[ZIP]({{ site.data.versions.release_base_url }}/MAD-Designer-Windows-{{ site.data.versions.release_tag | remove_first: "v" }}.zip)をダウンロード。未署名のためSmartScreenが警告します：「詳細情報」→「実行」を選択してください。自己完結型で、.NETのインストールは不要です。[Windowsガイド](windows.html)を参照。
* **Linux CLI**（amd64、Docker）——[mad-linux-amd64.tar.gz]({{ site.data.versions.release_base_url }}/mad-linux-amd64.tar.gz)をダウンロードし、イメージをロードして実行します：

  ```sh
  docker load -i mad-linux-amd64.tar.gz
  docker run --rm -v "$PWD:/docs:ro" mad-cli:{{ site.data.versions.release_tag | remove_first: "v" }} mad inspect /docs/Samples/Reports/Chinook-Standard.mad
  ```

* **サンプルレポート**——[`Samples/Reports/Chinook-Standard.mad`](https://github.com/mthomason/MAD/tree/master/Samples/Reports)をMAD Designerで開き、**Refresh**を押します。SQLiteのサンプルにはデータベースサーバーも認証情報も不要です。

公開されているリリースはアプリ{{ site.data.versions.release_tag | remove_first: "v" }} / エンジン{{ site.data.versions.engine_version }} ({{ site.data.versions.engine_revision }})です。

**言語：** アプリのUIは英語、簡体字中国語、日本語、ブラジルポルトガル語、ドイツ語、ラテンアメリカスペイン語で利用できます。翻訳は機械支援によるもので、誤りを含む場合があります。問題は <https://github.com/mthomason/MAD/issues> で報告してください。

## MAD の成長を支える

<div class="cta">
<p><strong>MAD は今すぐ使えます。</strong>あなたのツールキットに加える価値があると感じたら、GitHub でのスターは他の開発者の目に留まりやすくなり、次のリリースに向けた開発を後押しします。使い慣れたデータベースで試してみてください。うまくいかないことがあれば、ぜひ知らせてください。そのフィードバックが次の開発を決めます。</p>
<p class="cta-actions"><a class="cta-primary" href="https://github.com/mthomason/MAD"><span aria-hidden="true">⭐️</span> リポジトリにスターを付ける</a><a class="cta-secondary" href="https://mad.everydayapps.com/">MAD Designer を試す</a><a class="cta-link" href="https://github.com/mthomason/MAD/issues">問題を報告する</a></p>
</div>

## 実際の動作を見る

MAD Designer for macOS：クエリデザイナとレポートデザイナ。サムネイルをクリックするとフルサイズの画像が表示されます。

<div class="shot-grid shot-grid--two">
<figure class="shot-card">
<a href="../assets/macos-native-mad-query-ja.webp"><img src="../assets/macos-native-mad-query-ja.webp" width="250" height="150" alt="ネイティブmacOSアプリケーションのMAD Queryクエリデザイナ"></a>
<figcaption>macOS — クエリデザイナ</figcaption>
</figure>
<figure class="shot-card">
<a href="../assets/macos-native-mad-designer-ja.webp"><img src="../assets/macos-native-mad-designer-ja.webp" width="250" height="150" alt="ネイティブmacOSアプリケーションのMAD Designerレポートデザイナ"></a>
<figcaption>macOS — レポートデザイナ</figcaption>
</figure>
</div>

[コンポジションガイド](composition.html)でモデル、ワークフロー、現在の制限をお読みください。

**MAD Designer for iOS**——データソースの選択からMAD Viewerで完成したレポートを閲覧するまで：

<video controls playsinline preload="metadata" width="220"
  poster="../assets/app-preview-poster.png">
  <source src="../assets/app-preview.mp4" type="video/mp4">
  お使いのブラウザはvideo要素をサポートしていません。<a href="../assets/app-preview.mp4">アプリプレビュー動画</a>は通常のMP4ファイルとしてご覧いただけます。
</video>

**Linux上でヘッドレス動作する同一エンジン**：ここでは`mad` CLIから`inspect`、`schema`、`query`、`refresh`、`export`を実行（データベースサーバーも認証情報も不要）：

<img src="../assets/mad-cli-demo.gif" width="640" alt=".madドキュメントの検査、クエリ確認、更新、エクスポートを行うmad CLI">

録画内で生成された[エクスポート済みレポート](../assets/london.html)はプレーンなHTMLであり、任意のブラウザで開くことができます。

## エンジンで構築する

エンジンは組み込み用のサーフェスです：`MAD`フレームワーク、データベースドライバ（`MADMySQL`、`MADPostgres`、`MADTdsClient`、または組み込みのSQLiteドライバ）、およびローカル行キャッシュ用の`MADSqlite3`をリンクしたアプリケーションは、サーバーを介さずにリレーショナルレポーティングを利用できます。`mad` CLIはそのエンジンにコマンドラインを被せたものです——`inspect`、`schema`、`query`、`refresh`、`export`、`write`、および`serve` JSONプロトコル。安定版v0.8.0は元の8コマンド（`inspect`、`schema`、`query`、`refresh`、`export`、`write`、`serve`、`version`）を持ちます。未リリースの現在の`master`は、ディスカバリ、現代のリビジョン5ドキュメント永続化と型付きパラメータを備えたスタンドアロンMADQL（`run`/`check`/`plan`、`madql save|emit|apply`、`check --for-save`、`refresh`/`export --param/--params`）および残るレガシー`MADQL 1;`編集境界、ならびにステージ2オーサリング（`create`、`layout`、`labels`、`sources`、`compose`、`diff`）も追加します。ドライバとエクスポートフォーマットは自己登録方式（`MADDatabaseDriverRegistry`、`MADReportExporterRegistry`）であるため、データソースや出力フォーマットの追加はフォークではなくサブクラス化です。コンポジションドキュメントは`MADOperationRefreshComposed`を通じて更新され、これはアプリが使うのと同じ経路です。13個のフレームワークのうち12個はUIKitに依存せずヘッドレスでビルドでき、LinuxスイートはDocker内でヘッドレスに実行されます。

[開発者ハブ](developers/)から始め、埋め込みサーフェスと[ビルドと検証](developers/)コマンドを確認し、次に[CLIガイド](developers/cli.html)、[ドライバ作成チュートリアル](tutorials/driver-authoring.html)、[データオブジェクト設計](developers/data-object.html)をお読みください。リポジトリの[README](https://github.com/mthomason/MAD/blob/master/translations/README_ja.md)には1分クイックスタートがあり、[`mad-action`](https://github.com/mthomason/mad-action)はGitHub Actionsでコミット済みの`.mad`を実行します。

## コントリビュート

MADは1人のメンテナとオープンな開発プロセスによるプロジェクトです。あらゆる規模の貢献を歓迎します。最初に取り組みやすい分野：

* **ドキュメント**——訂正、より明確な例、または翻訳の修正。
* **テスト**——実際のバグを固定するテスト。修正の前に失敗を理解してください。
* **エクスポーター**——`MADReportExporterRegistry`を通じた新しい出力フォーマット。
* **ドライバの修正**——既存のMySQL、SQL Server、PostgreSQL、またはSQLiteドライバへの改善。まったく新しいドライバはより大きな作業です。[チュートリアル](tutorials/driver-authoring.html)が手順を説明します。

[`good first issue`](https://github.com/mthomason/MAD/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22)ラベルを探し、[Discussions](https://github.com/mthomason/MAD/discussions)で質問し、最初のプルリクエストの前に[CONTRIBUTING.md](https://github.com/mthomason/MAD/blob/master/CONTRIBUTING.md)をお読みください。

## エージェント向け

AIエージェントは[AGENTS.md](https://github.com/mthomason/MAD/blob/master/AGENTS.md)とリポジトリのスキルから始めるべきです：[`mad-verify`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-verify/SKILL.md)は変更を、それが原因で合否が決まる最も安価な検証へ振り分け、[`mad-headless-port`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-headless-port/SKILL.md)はソースファイルをヘッドレスエンジンへ移植します。最初のタスクは上記の人間向け分野と同じです：ドキュメントの修正、バグを固定するテスト、または小さなエクスポーター。その他のリポジトリスキル：[`mad-performance`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-performance/SKILL.md)、[`mad-pr-workflow`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-pr-workflow/SKILL.md)、[`mad-docs`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-docs/SKILL.md)。

## なぜMADなのか

* **契約による相互運用性。** 1つの`.mad`ファイルがスキーマ契約、クエリAST、プレゼンテーションレイアウトを、検査可能でdiff可能な1つのアーティファクトにパッケージ化し、Apple、Windows、Linux間でバイト単位で同一のSQLとエクスポートを生成します。
* **寄せ集めではなく、一からの自社実装。** SQL生成、SQLパーサー、データテーブルエンジン、ストア、レイアウトモデル、レンダラーは、13個のフレームワークにわたるファーストパーティのObjective-Cです。サードパーティ製コードは通信層のワイヤライブラリ（MariaDB Connector/C、FreeTDS、`libpq`、SQLite）と、アーカイブ用の`libarchive`/`bzip2`およびバーコード用の`zint`のみに限定されています。
* **モバイルファーストで、組み込み可能かつポータブル。** 更新時には結果セットを一度だけSQLite行キャッシュ（`MADDataTableFast`）に読み込み、そこからグループ化と集計を計算するため、スマートフォンでもページ分割レンダリングが高速です。13個のフレームワークのうち12個はUIKitに依存せず、Linux上のスイートをDockerでヘッドレスに実行します。

## `.mad`フォーマット

まず[仕様の概要](README.html)をお読みください。または章を選んでください：

[ドキュメントとは何か](01-document.html) ·
[コンテナ](02-container.html) ·
[ストア](03-store.html) ·
[読み込みと書き込み](04-reading-writing.html) ·
[コンパニオンファイル](05-companion-files.html) ·
[注意点・ハザード](06-hazards.html) ·
[規定仕様 `v1`](07-normative.html) ·
[未解決の論点](08-open-questions.html) ·
[検証](09-verification.html)

## 方向性

[ビジョン](vision.html)——レポートからコンポーザブルなデータオブジェクト、ローカルでマテリアライズされるマルチソースクエリ、組み込みかつヘッドレスなエンジン、紙のパラダイムを超えたプレゼンテーション、そしてAIが作成する編集可能なドキュメントへ。

---

このエンジン上に構築されたレポートデザイナーアプリ**MAD Designer**の製品サイトは[mad.everydayapps.com](https://mad.everydayapps.com/)で公開されています。
