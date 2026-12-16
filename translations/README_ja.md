[English](../README.md) | [简体中文](README_zh.md) | **日本語** | [Português (Brasil)](README_pt-BR.md) | [Deutsch](README_de.md) | [Español](README_es.md)

# <a href="../StaticResources/Images/icons/document/Designer%20Icon@3x.png"><img src="../docs/assets/mad-designer-macos-icon-256.png" alt="MAD Designer アイコン" width="44" height="44" align="absmiddle" /></a> MAD (Mobile Analytics Document)

[![Linux verification](https://github.com/mthomason/MAD/actions/workflows/linux.yml/badge.svg)](https://github.com/mthomason/MAD/actions/workflows/linux.yml) [![Windows verification](https://github.com/mthomason/MAD/actions/workflows/windows.yml/badge.svg)](https://github.com/mthomason/MAD/actions/workflows/windows.yml) [![macOS verification](https://github.com/mthomason/MAD/actions/workflows/macos.yml/badge.svg)](https://github.com/mthomason/MAD/actions/workflows/macos.yml)

[![MITライセンス](https://img.shields.io/github/license/mthomason/MAD?label=%E3%83%A9%E3%82%A4%E3%82%BB%E3%83%B3%E3%82%B9)](../LICENSE) [![最新リリース](https://img.shields.io/github/v/release/mthomason/MAD?label=%E6%9C%80%E6%96%B0%E3%83%AA%E3%83%AA%E3%83%BC%E3%82%B9)](https://github.com/mthomason/MAD/releases/latest)

**リレーショナルレポーティングのためのオープンフォーマットおよび組み込み可能なエンジン——すべてのレポートは、ポータブルなクエリグラフ、マテリアライズドSQLiteテーブル、そしてパラメトリックレイアウトとして表現され、コンポジションレポートは異なるデータベースの複数のレポートを1つのドキュメントに統合します。**

## MADとは

`.mad`ファイルは、データベースのスキーマスナップショット、リレーショナルクエリグラフ（テーブル、結合、述語、グループ化）、およびバンド型レイアウトツリーというレポート定義全体を、表示するデータから明確に分離したまま1つのポータブルなコンテナに保持します。静的な印刷物でも行データのダンプでもありません。`.mad`を解釈できるランタイムであれば、開き、検査し、SQLへコンパイルし、更新し、描画できる**宣言的ドキュメント**です。コンテナはbzip2 tarアーカイブ内のバージョン管理されたSQLiteストアで、通常100 KBをはるかに下回り、開くのにAppleフレームワークもレポーティングサーバーも必要ありません。

更新時、エンジンはドキュメントのスキーマスナップショットに対してクエリグラフを検証し、対象データベース向けの決定論的SQLをコンパイルし、結果セットを一度だけローカルのSQLiteテーブル（`MADDataTableFast`）に読み込みます。グループ化、ソートキー、ヘッダー／フッター集計（`SUM`、`COUNT`、`AVG`、`MIN`、`MAX`）はそのテーブル上で2パスで計算されるため、再描画や再ページ分割でリモートデータベースを再クエリすることはありません——スマートフォンや小さなコンテナでも、データセットをメモリに保持せずに十万行規模のレポートをページ分割できます。

**コンポジションレポート**は、他のレポートを1つのドキュメントに統合します。各ソースは完全なレポート——クエリ、レイアウト、行——であり、自身の認証情報で自身のデータベースに対して実行されます。結果はマテリアライズ済みテーブルをローカルのSQLiteで結合します。1つのポータブルな`.mad`ファイルが、フェデレーションサーバーも共有ウェアハウスも2つ目のSQLダイアレクトもなしに、MySQL、PostgreSQL、SQL Server、SQLiteにまたがることができます。コンポジションはmacOSおよびWindows向けMAD Designerで利用できます。iOSアプリはまだコンポジションを作成できません。

## 1分で試す

* **macOS**（12.0以降、Apple Silicon）——アプリ0.8.0：`brew install --cask mthomason/tap/mad-designer`、または[DMG](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.dmg) / [ZIP](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.zip)をダウンロード。直接ダウンロードする場合は、`/Applications`にコピーした後、一度`xattr -cr "/Applications/MAD Designer.app"`を実行してください。[macOSガイド](../docs/ja/macos.md)を参照。
* **Windows**（10 1903以降、11、64ビット）——アプリ0.8.0：[ZIP](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-Windows-0.8.0.zip)をダウンロード。未署名のためSmartScreenが警告します——「詳細情報」→「実行」を選択してください。自己完結型で、.NETのインストールは不要です。[Windowsガイド](../docs/ja/windows.md)を参照。
* **サンプルレポート**——[MAD-Samples-0.8.0.zip](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Samples-0.8.0.zip)、またはリポジトリにコミットされている[`Samples/Reports/`](../Samples/README.md)。
* **Linux CLI**（amd64、Docker）——[mad-linux-amd64.tar.gz](https://github.com/mthomason/MAD/releases/download/v0.8.0/mad-linux-amd64.tar.gz)をダウンロードし、イメージをロードして実行します：

	```sh
	docker load -i mad-linux-amd64.tar.gz
	docker run --rm -v "$PWD:/docs:ro" mad-cli:0.8.0 mad inspect /docs/Samples/Reports/Chinook-Standard.mad
	```

MAD Designerで`Samples/Reports/Chinook-Standard.mad`を開き、**Refresh**を押します。SQLiteのサンプルにはデータベースサーバーも認証情報も不要です。公開されているダウンロードはアプリ0.8.0 / エンジン9.1 (r5164)です。

**プラットフォーム。** アプリはmacOS、Windows、iOSで動作します（iOSはリリース間の期間にあり、2027年初頭に復帰します）。ヘッドレスエンジンと`mad` CLIはLinuxとWindowsでサポートされています。macOSでは、`./Mac/build.sh --cli`がネイティブ`mad`（macOS 12以降、arm64）を`Mac/build/mad-cli`にビルドし、パッケージ済みアプリは同じバイナリを`MAD Designer.app/Contents/MacOS/mad`に運びます。以前のiOSシミュレータ開発者ビルド（`CLI/build.sh`）は依存関係のテスト用に残っています。

## 実際の動作を見る

MAD Designer for macOS：クエリデザイナとレポートデザイナ。サムネイルをクリックするとフルサイズの画像が表示されます。

<table>
<tr>
<td><a href="../docs/assets/macos-native-mad-query-ja.webp"><img src="../docs/assets/macos-native-mad-query-ja.webp" width="250" alt="ネイティブmacOSアプリケーションのMAD Queryクエリデザイナ"></a></td>
<td><a href="../docs/assets/macos-native-mad-designer-ja.webp"><img src="../docs/assets/macos-native-mad-designer-ja.webp" width="250" alt="ネイティブmacOSアプリケーションのMAD Designerレポートデザイナ"></a></td>
</tr>
</table>

**MAD Designer for iOS**——データソースの選択からMAD Viewerで完成したレポートを閲覧するまで（28秒）：

<a href="https://docs.everydayapps.com/assets/app-preview.mp4"><img src="../docs/assets/app-preview-poster.png" width="180" alt="MAD Designer for iOS アプリプレビュー動画"></a>

**Linux上でヘッドレス動作する同一エンジン**——レポーティングサーバーなしで、`mad` CLIから`inspect`、`schema`、`query`、`refresh`、`export`を実行：

<img src="../docs/assets/mad-cli-demo.gif" width="640" alt=".madドキュメントの検査、クエリ確認、更新、エクスポートを行うmad CLI">

モデル、ワークフロー、現在の制限については[コンポジションガイド](../docs/ja/composition.md)をお読みください。

## エンジンで構築する

エンジンは組み込み用のサーフェスです：`MAD`、データベースドライバ、`MADSqlite3`をリンクしたアプリケーションは、サーバーを介さずにリレーショナルレポーティングを利用できます。`mad` CLIはそのエンジンにコマンドラインを被せたものです——`inspect`、`schema`、`query`、`refresh`、`export`、`write`、および`serve` JSONプロトコル。ドライバとエクスポートフォーマットは自己登録方式（`MADDatabaseDriverRegistry`、`MADReportExporterRegistry`）であるため、データソースや出力フォーマットの追加はフォークではなくサブクラス化です。コンポジションドキュメントは`MADOperationRefreshComposed`を通じて更新され、これはアプリが使うのと同じ経路です。13個のフレームワークのうち12個はUIKitに依存せずヘッドレスでビルドでき、Linuxスイートは132スイート、1,414テストを実行します。

[開発者ハブ](../docs/ja/developers/)から始め、次に[CLIガイド](../docs/ja/developers/cli.md)、[ドライバ作成チュートリアル](../docs/ja/tutorials/driver-authoring.md)、[データオブジェクト設計](../docs/ja/developers/data-object.md)をお読みください。

## 参加する

MADは1人のメンテナとオープンな開発プロセスによるプロジェクトです。あらゆる規模の貢献を歓迎します。最初に取り組みやすい分野：

* **ドキュメント**——訂正、より明確な例、または翻訳の修正。
* **テスト**——実際のバグを固定するテスト。修正の前に失敗を理解してください。
* **エクスポーター**——`MADReportExporterRegistry`を通じた新しい出力フォーマット。
* **ドライバの修正**——既存のMySQL、SQL Server、PostgreSQL、またはSQLiteドライバへの改善。まったく新しいドライバはより大きな作業です。[チュートリアル](../docs/ja/tutorials/driver-authoring.md)が手順を説明します。

[`good first issue`](https://github.com/mthomason/MAD/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22)ラベルを探し、[Discussions](https://github.com/mthomason/MAD/discussions)で質問し、最初のプルリクエストの前に[CONTRIBUTING.md](CONTRIBUTING_ja.md)をお読みください。エージェントは[AGENTS.md](../AGENTS.md)とリポジトリスキルから始めます：[`mad-verify`](../.claude/skills/mad-verify/SKILL.md)は変更を、それが原因で合否が決まる最も安価な検証へ振り分け、[`mad-headless-port`](../.claude/skills/mad-headless-port/SKILL.md)はソースファイルをヘッドレスエンジンへ移植します。他のリポジトリスキル：[`mad-performance`](../.claude/skills/mad-performance/SKILL.md)、[`mad-pr-workflow`](../.claude/skills/mad-pr-workflow/SKILL.md)、[`mad-docs`](../.claude/skills/mad-docs/SKILL.md)。

## サポートとライセンス

MADはフリーソフトウェアであり、今後もフリーであり続けます。1人のメンテナが維持しています。チームの時間を節約できたなら、[作業をスポンサー](https://github.com/sponsors/mthomason)してください——どちらにしても感謝します。

MIT——[LICENSE](../LICENSE)を参照。ライセンスはソフトウェアを対象としますが、「MAD」「MAD Designer」「MAD Viewer」という名称、アプリアイコンおよびその他の製品アートワーク、アプリプレビューメディアは著作者に帰属し、対象外です（[NOTICE](../NOTICE)を参照）。

ドキュメントサイトは<https://docs.everydayapps.com>です。このページで省略した詳細については、[`.mad`仕様](../docs/ja/README.md)、[アーキテクチャ記録](../docs/ja/developers/)、[Linux](../docs/ja/developers/build/linux.md)および[Windows](../docs/ja/developers/build/windows.md)のビルドガイド、[プライバシー](https://mad.everydayapps.com/privacy.html)、[ビジョン](../docs/ja/vision.md)をお読みください。[macOS](../docs/ja/macos.md)および[Windows](../docs/ja/windows.md)のアプリガイドは上記でリンクしています。
