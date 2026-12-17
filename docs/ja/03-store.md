---
layout: default
lang: ja-JP
---

## 3. ストア

`StoreContent/analyitics`は通常のSQLiteデータベースです：

```
StoreContent/analyitics: SQLite 3.x database, last written using SQLite version 3043002,
  writer version 2, read version 2, file counter 52, database pages 126, cookie 0x6e,
  schema 4, largest root page 113, UTF-8, vacuum mode 1, version-valid-for 52
```

ここには**ドキュメント定義**——クエリ、そのテーブルと結合、レポートのセクションと要素、およびデータベースのスキーマスナップショット——が格納されます。Core Dataモデルは`MAD/MAD.xcdatamodel`であり、そのエンティティにはすべて`Rptq`プレフィックスが付いています（`RptqDocument`、`RptqQuery`、`RptqDocumentElement`、`RptqDocumentSection`など）。

以下に挙げる最初の2つの性質は、移行前の歴史的なCore Dataストアを記述したものです。現在のドキュメントは§3.1のポータブルストアを使用します（`docs/project/design/MAD_STORE_MIGRATION.md`）。

このストアには、ポータビリティ上極めて重要な2つの性質があります：

1. **WALモードで書き込まれていること。** メインのデータベースと並んで`-wal`および`-shm`ファイルがアーカイブ内に同梱されています。`analyitics`のみを展開してWALを無視するリーダーは、最大で1チェックポイント分古いデータベースを読むことになります。`Music`サンプルでは、**516 KBのメインファイルに対してWALが313 KB**を占めており、これは理論上のリスクではなく現実の問題です。
2. **レガシーサンプルではCore Dataストアであること。** そのため、スキーマは独自のものではなくCore Dataのものになっていました。Core Dataを使わずに読み取るにはCore Data自身のテーブルを読む必要があります。SQLiteでありマッピングも安定しているため読み取り自体は可能ですが、この部分がリーダーをCore Dataに縛り付けていた要因であり、Core Dataからの移行が他のどこよりもここで重要となった理由です。

### 3.1 ポータブルストア（ストア移行後）

ストア移行（`docs/project/design/MAD_STORE_MIGRATION.md`）以降、ドキュメントの定義は独自設計のポータブルSQLiteストアに格納されています。そのスキーマは手動管理される`MADStoreSchema`ディスクリプタ（`MAD/Source/rptq/store/`）によって記述され、`-createSchemaSQL`によって生成され、`MADStoreTests`によってコンパイル済みモデルと照合検証されます。ストアは`PRAGMA user_version`にスキーマリビジョンを記録します。その階梯は次のとおりです：

| リビジョン | 意味 |
|---|---|
| 1（未設定または0） | 初期出荷時のスキーマ |
| 2（`MADStoreCurrentVersion`） | ユーザーが貼り付けたSQLをそのまま保持する`RptqQuery.sqlSourceText`（`docs/developers/sql-entry.md` §8）を追加します。通常のレポートはこのリビジョンで書き込まれます |
| 3 | コンポジションのフィールド（`name`、`rootQuery`、`upstreamQuery`、`outputIndex`/`outputKey`）を追加します |
| 4（`MADStoreCompositionVersion`） | ノードごとのレイアウト所有権（`RptqDocumentSection.ownerQuery`）を追加します。コンポジションドキュメントはこのリビジョンで書き込まれます |
| 5（`MADStoreMADQLVersion`） | 構造化されたMADQL定義拡張を追加します。現代のMADQLプログラムを保持するドキュメントはこのリビジョンで書き込まれます |

`MADStoreMaximumReadableVersion`は5です。`MADStore`は`PRAGMA user_version`を読み取り、5より大きい値をジャーナルモード、スキーマ作成、展開、または移行書き込みの前に`MADStoreErrorUnsupportedVersion`で拒否します。リビジョン2–4は以前とまったく同じようにオープンし、リビジョン5のテーブルを持ちません。レガシードキュメントを開く、保存する、検証する、または更新することは、そのリビジョンと拡張テーブルの非存在を変えないままにします。リビジョン5は、明示的なトランザクション型MADQL移行/書き込み（2→3→4→5または4→5）によってのみ作成されます。書き込みの失敗または読み取り専用接続は、拡張テーブルとバージョンスタンプをロールバックします。コンポジションの書き込みはリビジョン4を明示的に刻印し、レガシーストアを5に引き上げたり、既存のリビジョン5を下げたりすることは決してありません。各ディスクリプタは、それを導入したリビジョンを`MAD/Source/rptq/store/MADStoreSchema.m`の`introducedInVersion`で示します。

コンポジションはリビジョン3で以下を追加しました：

| 追加 | 目的 |
|---|---|
| `RptqQuery.name` | グラフ内のレポートの人間が読める名前。 |
| `RptqDocument.rootQuery` | ドキュメントの既定レポート（結果）。 |
| `RptqQueryTable.upstreamQuery` | ソースがリモートのスキーマテーブルではなく別のクエリであるテーブル。 |
| `RptqQueryField.outputIndex`、`RptqQueryField.outputKey` | 合成レポートの出力列の安定した名前と順序。 |

リビジョン4は`RptqDocumentSection.ownerQuery`を追加します。各クエリは自身のレイアウトセクションと要素を所有できるため、コンポジション内のすべてのレポートが自身のバンドとフィールドバインディングを持ちます。リーダーはドキュメントの`user_version`までのすべてのステップを適用しなければなりません。古いリーダーは、部分的に読むのではなく、新しいドキュメントを拒否します。リビジョン4のストアは、保持していないリビジョン5のMADQL拡張を決して主張しません。

**リビジョン5：構造化されたMADQL定義。** 現代の候補2 MADQLプログラム（`madql save`）から保存されたドキュメントはリビジョン5で書き込まれます。この拡張は`RptqMADQL`プレフィックス付きの正規化テーブルを追加します：`RptqMADQLProgram`（`formatVersion`、`languageVersion`、`definitionDigest`、`rootNodeID`、正規テキストを運ぶ1つのマーカー行）、順序付きの`Source`、`Parameter`、`QueryNode`、`SelectItem`、`Relation`、`OrderKey`、`Output`の各行、および`Expression`/`ExpressionArgument`と`NamePath`参照行です。構造化された行が権威であり、正規MADQLは再生成可能な二次テキストとして保持され、その`sha256:`ダイジェストは毎回の読み取りで検証されます。リビジョン5の読み取りは、単一のプログラムマーカー、フォーマット/言語バージョンの組（いずれも1）、ダイジェスト、ツリー整合性、参照、ブリッジID、正規テキストを検証します。欠落、重複、部分的な、未知のバージョン、または不一致の定義は`MADStoreErrorInvalidMADQLDefinition`で失敗し、レガシークエリグラフへフォールバックすることは決してありません。認証情報、秘密素材、実行時パラメータ値、既定値、結果行は拡張に格納されません。各クエリノードは安定したブリッジ`RptqQuery`行を持ち、各公開出力はその`outputKey`/`outputIndex`を持つブリッジ`RptqQueryField`行を持ちます。レイアウトの要素、グループ、並び替えはそれらの安定したフィールドIDに結び付いたままです。レイアウトのみの保存は既存の拡張行、定義ダイジェスト、`madql-definition`機能を保持し、互換性のある編集は検証済みの拡張行と正規テキストのダイジェストをアトミックに書き換えつつ、存続するブリッジ/レイアウトIDと機能を保持します。

`RptqQuery`テーブルのフィールドは以下の通りです：

| カラム | 型 | 備考 |
|---|---|---|
| `identifier` | INTEGER | 行キー（主キー） |
| `cachedText` | TEXT | |
| `override` | INTEGER | |
| `overrideText` | TEXT | |
| `sqlSourceText` | TEXT | 最後に正常適用された貼り付けSQL文（原文のまま）。それ以外はNULL |
| `inDatabase_identifier` | INTEGER | `RptqDatabase`への外部キー |

これらのカラムはリビジョン5で変わりません。ブリッジ行はこれまでどおりにこれらを使用します。`sqlSourceText`は貼り付けられたSQL入力文の来歴であり、格納されたMADQL定義とは無関係です。

**Stage 3Dの言語バージョン。** リビジョン5は`languageVersion` 1または2を受け入れます。バージョン2は`RptqMADQLQueryExtension`（集合演算子とオペランド辺）および`RptqMADQLExpressionExtension`（スカラー関数と`CAST`メタデータ）を追加し、バージョン2ドキュメントのみで必要とされ、機能`madql-extended`で宣言されます。バージョン1ドキュメントには拡張行がありません。リビジョン5ライターは両方の新しい拡張テーブルをバージョン1では空で作成し（古いリーダーはこれらの空テーブルを許容します）、正規テキストの期待を維持します。バージョン2構造がバージョン1を主張したり必須拡張テーブルを欠いたりする場合は、部分的なオープンではなく`MADStoreErrorInvalidMADQLDefinition`で失敗します。複合ノードはクエリ拡張にオペランドを保存し、アームノードをスコープ子として保持します。
