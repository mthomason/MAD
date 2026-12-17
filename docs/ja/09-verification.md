---
layout: default
lang: ja-JP
---

## 9. 検証

§§2–5の記述は以下のコマンドで再現・検証できます（リポジトリルートから実行してください）：

```sh
tar tjf MADDesigner/Resources/Assets/Samples.xcassets/Reports/Music.dataset/Music.mad
mkdir -p /tmp/mad && tar xjf … -C /tmp/mad
plutil -p /tmp/mad/meta.plist
file /tmp/mad/StoreContent/analyitics
```

§5の記述はデバイスまたはシミュレータのコンテナから再現できます：

```sh
ls -la ~/Library/Developer/CoreSimulator/Devices/<UDID>/data/Library/Caches/<dataTableIdHash>/
```

フォーマットに変更を加える場合は、本ファイルの定義が文章だけでなくテストによって固定（ピン留め）されるよう、`docs/developers/cli.md` §6に記載されているラウンドトリップフィクスチャを必ず拡張しなければなりません。コンテナのフィクスチャは2026-10-16時点で存在しており（`../Linux/Tests/MADArchiveManagerTests.m`：展開、再パック、再展開を行い、メンバ一覧とバイト列が不変であることを検証）、§7.2のチェックポイントビットもそれを設定するライター（`mad write`）によって固定されています。ライターの*再現可能モード（reproducible mode）*——固定のメンバ時刻、所有者ID 0、ソート済み探索——によって2つのプラットフォーム間で生成されるドキュメントが完全に一致します。これはオプトイン機能であるため、通常のアーカイブ書き込みではファイルシステムのメタデータがそのまま記録され、フォーマットバージョン自体は変わりません（いずれの場合もファイルはv1です）。

リビジョン5とコンテナ1.1のフィクスチャは、`MAD/MADTests/MADQLDocumentPersistenceTests.m`とその同一のLinux版およびWindows版によって固定されています。これらはリビジョン2/3/4のオープンおよび保存の保持（拡張テーブルなし、`user_version`不変、アーカイブの書き換えなし）、トランザクション型のリビジョン5移行/書き込みとロールバック（読み取り専用拒否を含む）、欠落/重複マーカー、拡張テーブルの欠落、未知のフォーマット/言語バージョン、不正なダイジェスト/ルート、矛盾するバージョンの拒否、読み取り可能な最大値より上のリビジョンのサポート外としての拒否、コンテナ1.1の`requirements.plist`機能（`query-composition`と`madql-definition`）、requirementsメンバのない通常の1.0アーカイブ、未知の機能の拒否、正規のラウンドトリップ、構造の権威性、ダイジェスト検証、正確な小数、`WITH`/共有ノードの再利用、結合とパラメータ、オーサリングのエイリアス/並び替え/述語/レイアウト保持、更新の公開/パラメータ検証の失敗をカバーします。プロセスレベルのライフサイクルフィクスチャ`CLI/Tests/run-madql-document-tests.sh`と`CLI/Tests/run-modern-payroll-tests.py`は、コンテナ/ストアの検査、正規のemit/applyの安定性、パラメータ/秘匿化のチェックを追加します。

現時点でそのようなフィクスチャが存在しないのは§5の部分です。コンパニオンファイルは実測に基づいてここに記述されており、将来その実測値と異なる挙動になっても自動的に失敗するテストはまだありません。

Stage 3Dは、直接跨源結合、複合クエリ（`UNION ALL`、`UNION`、`INTERSECT`、`EXCEPT`）、スカラー関数、`CAST`、剰余の共有MADQLチェック、リビジョン5言語バージョン2拡張行と旧リーダーによる機能拒否の永続化テスト、ポータブルSQLiteフィクスチャ上のプロセス受け入れ`CLI/Tests/run-madql-stage3d-tests.py`、およびA/B/C1シナリオのSQL Server 2022、PostgreSQL 17、MySQL 8.4ライブ受け入れ証拠（使い捨てのテスト所有データベースとロールは事後に削除）を追加します。
