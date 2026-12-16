[English](../CONTRIBUTING.md) | [简体中文](CONTRIBUTING_zh.md) | **日本語** | [Português (Brasil)](CONTRIBUTING_pt-BR.md) | [Deutsch](CONTRIBUTING_de.md) | [Español](CONTRIBUTING_es.md)

# MADへのコントリビューション

ご参加いただきありがとうございます。MAD（Mobile Analytics Document）は、リレーショナルレポーティングのためのオープンフォーマットおよび組み込み可能なエンジンです：`.mad`ドキュメント、それを更新・描画するエンジン、MAD DesignerとMAD Viewerのアプリ、そして`mad` CLI。アプリはmacOS、Windows、iOSで動作します（iOSはリリース間の期間にあり、2027年初頭に復帰します）。ヘッドレスエンジンとCLIはLinuxとWindowsで動作し、macOSでは`./Mac/build.sh --cli`がネイティブ`mad`をビルドします（以前のiOSシミュレータ開発者ビルド`CLI/build.sh`は依存関係のテスト用に残っています）。リポジトリは13個のフレームワークで構成されています——12個はiOSとmacOSの両方向けにビルドされ、12個はLinuxとWindows上でヘッドレスでコンパイルされます。

1人のメンテナとオープンな開発プロセスによるプロジェクトです。あらゆる規模の貢献を歓迎し、レビューは厳密で、最善の最初の変更は小さなものです。このページは入門ガイドであり、[`AGENTS.md`](../AGENTS.md)はAIエージェント向けの地図です。

## 最初の変更の前に

リポジトリをフォークし、フォークをクローンし、何かを変更する前にビルドとテストを行って、グリーンとは何かを確認してください。共有のDerivedDataパスは任意ではありません。各フレームワークは`BUILT_PRODUCTS_DIR`を通じて互いを参照します。

| 必要なもの | 用途 | 備考 |
| --- | --- | --- |
| XcodeをインストールしたmacOS | macOSアプリとiOSアプリ、およびAppleフレームワーク | iOS 15以降とネイティブmacOS 12.0以降、Objective-C |
| Docker | ヘッドレスLinuxビルド | 初回実行時にlibobjc2／GNUstepツールチェーンをソースからビルド |
| 任意：MySQL、SQL Server、PostgreSQL | ライブドライバスイート | 到達可能なサーバーがない場合、スイートはスキップされる。[`DEVELOPER.md`](../docs/project/build/DEVELOPER.md)にコンテナがある |

```sh
# iOS — any framework's suite; pick a simulator by id from the list
xcrun simctl list devices available
xcodebuild test -workspace Reports.xcworkspace -scheme MADFoundation \
    -destination 'platform=iOS Simulator,id=<device-udid>' \
    -derivedDataPath ~/Library/Developer/Xcode/DerivedData/Reports-shared

# macOS — the app and its end-to-end smoke suite
./Mac/build.sh --smoke-test

# Linux — the headless engine: 132 suites, 1,414 tests
./Linux/build.sh
```

[`docs/project/build/DEVELOPER.md`](../docs/project/build/DEVELOPER.md)には、完全なコマンドマトリクス、ライブラリビルド、テストデータベースのセットアップがあります。

## 最初のタスクを選ぶ

ここでのすべては、グリーンなベースラインと有界な変更から始まります。次の分野は最初のプルリクエストに適しています：

* **ドキュメントの修正。** 間違ったコマンド、古い事実、壊れたリンク、またはより明確な例。修正は公開ページを追加しません。ドキュメントは6言語・45の公開ドキュメント——35のサイトページ、10のルートおよびフォルダー文書（うち4つはリポジトリルート）——であり、新しいページは他の5言語すべてに同時に翻訳する必要があります。
* **既知のバグを固定するテスト。** 欠陥を名指しするオープンなissueは、書かれるのを待つ証人です：失敗を再現可能にしてから、修正します。
* **小さなエクスポーター。** `MADReportExporterRegistry`を通じた新しい出力フォーマット。レジストリはフォークではなくサブクラスを受け取ります。
* **範囲を定めた既存ドライバの修正。** MySQL、SQL Server、PostgreSQL、またはSQLiteドライバへの修正や小さな改善。

まったく新しいデータベースドライバは高度な貢献であり、最初の貢献として想定されていません。各ドライバは独自のフレームワークで、独自のCクライアントライブラリ、ライブテストサーバー、ヘッドレスソースインベントリを持ちます。準備ができたら[ドライバ作成チュートリアル](../docs/ja/tutorials/driver-authoring.md)が手順を説明します。

[`good first issue`](https://github.com/mthomason/MAD/labels/good%20first%20issue)ラベルを探し、範囲が不明確なら[Discussions](https://github.com/mthomason/MAD/discussions)で質問してください。issueを引き受けるには、引き受ける旨をコメントしてください。そのコメントが引き受けであり、別個の割り当て手順はありません。

## テストファーストのルール

**まず失敗するテストを書く。** これはプロジェクトの文化であり、提案ではありません。テストはコードが存在する前に振る舞いを固定し、修正とはそれをグリーンにする変更です。フォーマットやデータの作業では、新しいコードで期待値を生成するのではなく、変更前のフィクスチャをスナップショットしてください。フィクスチャは、その振る舞いが実際に存在した証人です。

ループは次の順序です：

1. 意図する振る舞いを述べる失敗するテストを追加する。
2. 実行し、正しい理由で失敗するのを見る。
3. 実装し、グリーンにする。
4. 触れたもののスイート全体を実行する——影響を受けるフレームワークのiOSおよびmacOSターゲット、アプリ変更のmacOSスモークスイート、そしてヘッドレスビルドがそのファイルをコンパイルする場合は`./Linux/build.sh`（`Linux/cmake/*Sources.cmake`、`Windows/Engine/cmake/*Sources.cmake`）。すべてのコミットはすべてのスイートをグリーンに保たなければなりません。

Linuxスイートは既知のプラットフォーム差異を黙ってスキップするのではなく`NEED`行として記録します——新しい`NEED`には理由が必要で、修正も記録もされていない差異は失敗する変更です。

## スタイルとDCO

* スペースではなくタブ。コメントは必要な場所にだけ。
* 新しいファイルには1行のヘッダー、`Copyright © 2012-2026 Michael Thomason.
  SPDX-License-Identifier: MIT`を付けます（ソースは`//`、スクリプトは`#`）。
* 意図的に未使用のコードは、宣言の場所でclangの`unused`属性を付けます。未使用の警告が付いていないなら、そのコードは死んでいます。

貢献はMITライセンス（[`LICENSE`](../LICENSE)を参照）の下にあり、CLAではなくDCOのサインオフが必要です。すべてのコミットは次で終わる必要があります：

    Signed-off-by: Name <email>

`git commit -s`がそれを追加します。この行を追加することで、あなたは[developercertificate.org](https://developercertificate.org)に基づき、変更を書いたか、貢献する権利があることを証明します。DCOチェックはすべてのプルリクエストで実行されます。

## プルリクエスト

`master`から分岐したブランチで作業し、`master`に対してプルリクエストを開きます。

* 1つのPRに1つの関心事。コミットをレビュー可能に保つ。プロジェクトの履歴は記録であり、メモ帳ではありません。
* [PRテンプレート](../.github/PULL_REQUEST_TEMPLATE.md)に記入する。テストファーストのチェックリストはレビュー担当者のためのもので、真である場合は「該当なし」の回答でも構いません。
* テストの証拠を示す。失敗するテストを名指しし、それが何を示したかを述べ、スイート全体がグリーンであることを報告する。ヘッドレスビルドに触れるPRは、自身のブランチで`./Linux/build.sh`がグリーンであることを示さなければなりません。
* レビューは厳密で、メンテナはすべてのPRをレビューします。小さく焦点を絞った差分が最速でマージされます。失敗するテストと範囲についての質問を予期してください。

**マージは公開を伴います。** PRが`master`にマージされると、`Linux verification`の実行が成功した場合に、ランタイムイメージが公開で`ghcr.io/mthomason/mad`の`latest`およびコミットSHAの先頭8文字として`linux/amd64`向けに自動公開されます。`Linux verification`が失敗した場合や`master`がそのコミットより先に進んでいる場合は公開がスキップされ、プルリクエストは決して公開しません。リポジトリは公開されているため、マージの判断はその公開も含みます。[`docs/developers/cli.md`](../docs/developers/cli.md) §5.5と[`.github/workflows/linux.yml`](../.github/workflows/linux.yml)を参照してください。

## エージェントの場合

[`AGENTS.md`](../AGENTS.md)から始めてください。変更が完了したと主張する前に、[`mad-verify`](../.claude/skills/mad-verify/SKILL.md)スキルを使い、実際に失敗しうる最も安価な検証へ振り分けてください。12個のヘッドレスフレームワークのいずれかでソースファイルを追加、移動、削除する場合は、[`mad-headless-port`](../.claude/skills/mad-headless-port/SKILL.md)を使ってください。 パフォーマンスに敏感な作業には[`mad-performance`](../.claude/skills/mad-performance/SKILL.md)、コミットとPRには[`mad-pr-workflow`](../.claude/skills/mad-pr-workflow/SKILL.md)、ドキュメントとレジスタには[`mad-docs`](../.claude/skills/mad-docs/SKILL.md)を使ってください。

承認ゲートが適用されます：設計やアーキテクチャの変更、公開API、ドキュメントやストアのフォーマット、機能や依存関係の追加・削除、および書き換え・名前変更・削除は、ブランチをプッシュする前にメンテナに説明し、チャットで承認を得る必要があります。リポジトリは公開されており、プッシュされたブランチは誰でも見られます。

## ヘルプ

[Discussions](https://github.com/mthomason/MAD/discussions)は、時間を投資する前に質問、アイデア、「これは範囲内ですか？」を尋ねる場所です。バグとドライバの提案はissueで、[`.github/ISSUE_TEMPLATE/`](../.github/ISSUE_TEMPLATE/)のテンプレートを使用します。セキュリティ報告は[`SECURITY.md`](SECURITY_ja.md)の非公開経路を通じて行い、公開issueにはしないでください。

**メンテナ注記。** リリース識別子（[`Versions.yml`](../Versions.yml)、現在はアプリ0.8.0 / エンジン9.1 (r5164)）、`docs/project/registers/`のバグおよび修正レジスタ、`good first issue`リストはメンテナが管理します。コントリビューターはissueを提出し、プルリクエストを送ります。
