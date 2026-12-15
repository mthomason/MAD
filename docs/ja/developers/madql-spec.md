---
layout: default
title: "MADQL 1（実験的実装）"
description: "実験的なMADQL 1のスタンドアロンおよび既存ドキュメント編集プロファイル: 文法、意味論、表現可能性の制限、正規テキスト、save/emit/applyの動作。"
lang: ja-JP
---

# MADQL 1（実験的実装）

**Stage 3A 実装ノート。** スタンドアロンの `mad run`、`mad check`、`mad plan` および `madql` エイリアスコマンドは、このページで定義された候補2の文法（ネストされた SELECT 関係、スコープ付きエイリアス、独立してバインドされたソース間のローカル結合を含む）を受け入れるようになりました。以下の節で説明する実験的な `MADQL 1;` テキストは、これらのスタンドアロンコマンドでは受け入れられなくなりました。ポータブルストアが正確な関係表現を持つまでの間、既存ドキュメント編集コマンド `madql save|emit|apply` と `check --for-save` によってのみ一時的に受け入れられます。実行時のパラメータ値バインドはこのビルドでは明確に拒否されます。

**現在のマスター上の実験的実装。** この文書は、現在2つのプロファイルで実装されている
MADQL 1の構文を説明します。**スタンドアロンプロファイル**（§0）は`mad run`、`mad check`、
`mad plan`、`madql run|check|plan`エイリアス、`mad sources list|show|test|schema`、
`mad demo`が実行します。**既存ドキュメント編集プロファイル**（§1〜§6）は
`check --for-save`、`madql save`、`madql emit`、`madql apply`が実装します。どちらの
プロファイルも実験的です。今後の言語はMADQLと呼ばれ、ここで説明する実験的なクエリテキスト
を受け入れる必要はありません。このファイルはそのテキストとの後方互換性を約束しません。

**最新の公開安定リリース。** タグ付きリリース`v0.8.0`（MAD Designer 0.8.0、エンジン
9.1 r5164）にはMADQLもオーサリングCLIも含まれていません。その`mad`ツールは既存の`.mad`
ドキュメントを検査し、SQLを出力し、更新し、エクスポートし、書き込むだけです。ここで
説明する実装は`v0.8.0`以降の現在のマスターに存在し、タグ付き安定リリースでは出荷されて
いません。

対になる[`cli.md`](cli.html)と[`cli-spec.md`](cli-spec.html)はコマンド、プロセス契約、
認証情報、出力エンベロープ、プラットフォームアダプタを扱います。本ファイルはプログラム、
文法、静的意味論、正規テキスト、ドキュメントのクエリグラフへのマッピング、編集プロファイル
の表現可能性と保持規則を扱います。`MUST`と`MUST NOT`は実装済みプロファイルに要求される
動作を表します。§8は将来の設計方向のみを記録し、現在の不足の一覧ではありません。

---

## 0. 実装済みのスタンドアロンプロファイル

MADQLは、名前付きで設定されたデータソースに対するスタンドアロンの関係クエリ言語です。
ソースバインディングと認可が与えられれば、作者はアクセス可能なリレーションを参照し、
結合と中間クエリを定義し、プログラムを実行して表形式の結果を得られます。`.mad`ドキュメント、
既存のレポートグラフ、レポートレイアウトはすべて任意です。スタンドアロンプログラムを
書いたり実行したりするために、それらのどれも必要ありません。

プログラムはソースを名前で指定します。呼び出し元が各名前を設定済みデータソースへバインドし、
認可を供給します。認証情報はプログラムに決して現れません。結果の列を決めるのは
レポートレイアウトではなく、プログラムの明示的な出力です。`.mad`は`mad run --against DOC`
を通じてソースバインディングを任意に供給できますが、実行には必須ではありません。

### 0.1 実例：2つのソース、レポートなし

以下のプログラムは`mad demo`が書き、ステージ1のプロセステストが実行するものです。
ここでは`billing`と`ledger`がSQLiteファイルなので、例はオフラインで実行されます。同じ
プログラムは`sources.json`を変更することでMySQL、PostgreSQL、SQL Serverにバインドできます：

```
MADQL 1;
SOURCE billing;
SOURCE ledger;

QUERY invoices ON billing AS
  SELECT Invoice.InvoiceId AS invoice_id, Invoice.Total AS total
  FROM Invoice;

QUERY payments ON ledger AS
  SELECT Payment.InvoiceId AS invoice_id, Payment.Amount AS amount
  FROM Payment;

QUERY balance AS
  SELECT i.invoice_id, i.total, p.amount
  FROM invoices AS i
  LEFT JOIN payments AS p ON i.invoice_id = p.invoice_id
  ORDER BY i.invoice_id;

ROOT balance;
```

各リーフは明示的な出力リストを持ち、コンポジションクエリはリーフの出力キーを読みます。
呼び出し元は名前をバインドします：

```json
{"billing":{"driver":"sqlite3","file":"billing.sqlite3"},
 "ledger":{"driver":"sqlite3","file":"ledger.sqlite3"}}
```

そしてオフラインデモを作成して実行します：

```sh
mad demo --out trial
cd trial
mad run balance.madql --bindings sources.json --json
```

Invoice行`(1, 40)`、`(2, 60)`とPayment行`(1, 10)`、`(1, 15)`があるとき、順序付きの列は
`invoice_id`、`total`、`amount`で、行は`(1, "40.00", "10.00")`、`(1, "40.00", "15.00")`、
`(2, "60.00", NULL)`です：

```json
{"ok":true,"columns":[{"key":"invoice_id","encoding":"number","name":"invoice_id","type":"Integer"},{"key":"total","encoding":"string","name":"total","type":"String"},{"key":"amount","encoding":"string","name":"amount","type":"String"}],"truncated":false,"commandContractVersion":2,"rows":[[1,"40.00","10.00"],[1,"40.00","15.00"],[2,"60.00",null]],"returned":3,"command":"run","rowCount":3}
```

結果エンベロープとコマンド契約はCLIが所有します（[`cli-spec.md`](cli-spec.html)）。言語が
固定するのは契約です。ソース名はテキストの外でバインドされ、認証情報はテキストの外にあり、
プログラムの出力が列を決めます。`mad run`はプログラムのパスまたは`-`、`--bindings FILE`
または`--against DOC`（相互排他、どちらもない場合はプログラム隣の`sources.json`を探す）、
および別個の認証情報モードを受け付けます。出力形式は`table`、`text`、`csv`、`json`、
`ndjson`で、`--json`はコマンドエンベロープを書きます。`--param`と`--params`は
`E_UNSUPPORTED`で拒否され、`--offset`はルートクエリに明示的な`ORDER BY`を要求し、なければ
`E_UNSUPPORTED`で失敗します。`mad run`はドキュメントの結果キャッシュを読み書きしません。

### 0.1.1 実装済みの文法

MADQL 1は両プロファイルで1つの文法を使います。その外側の構文要素は黙った近似ではなく
診断です。

```ebnf
program    = "MADQL", version, ";", {source}, query, {query}, "ROOT", name, ";" ;
version    = "1" ;
source     = "SOURCE", name, ";" ;
query      = "QUERY", name, ["ON", name], "AS", "SELECT", output, {",", output},
             "FROM", input, {join}, ["WHERE", predicate, {"AND", predicate}],
             ["GROUP", "BY", field, {",", field}],
             ["ORDER", "BY", ordering, {",", ordering}], ";" ;
output     = (field | aggregate), ["AS", name] ;
aggregate  = "COUNT", "(", ("*" | field), ")"
           | ("SUM" | "MIN" | "MAX" | "AVG"), "(", field, ")" ;
input      = name, ["AS", name] ;
join       = ("INNER" | "LEFT" | "RIGHT" | "FULL"), ["OUTER"], "JOIN", input, "ON", field, "=", field ;
predicate  = field, ("=" | "<>" | ">" | ">=" | "<" | "<="), (field | string | number) ;
ordering   = field, ["ASC" | "DESC"] ;
field      = name, ".", name ;
name       = bare | quoted ;
```

規則：

- UTF-8、BOMなし。空白、タブ、CR、LF、および`--`から行末までの行コメントがトークンを
  区切ります。BOMまたは不正なUTF-8は`E_SYNTAX`です。
- キーワードはASCII、大文字小文字を区別せず、予約語です：`MADQL`、`SOURCE`、`QUERY`、
  `ON`、`AS`、`SELECT`、`FROM`、`INNER`、`LEFT`、`RIGHT`、`FULL`、`OUTER`、`JOIN`、
  `WHERE`、`AND`、`GROUP`、`BY`、`ORDER`、`ASC`、`DESC`、`ROOT`、`COUNT`、`SUM`、
  `MIN`、`MAX`、`AVG`。予約語を名前に使う場合は二重引用符で囲みます。
- `bare`は`[A-Za-z_][A-Za-z_0-9]*`に一致します。二重引用符で囲まれた名前は埋め込まれた
  引用符を二重化し、デコードされた正確なスカラー列を表します。空であってはならず、NUL、
  CR、LFを含められません。比較は大文字小文字を区別します。
- `string`は単一引用符で囲み、埋め込まれた引用符を二重化します。NULを含められません。
  `number`は任意の`-`とASCII数字で、指数なし、`0`以外の先頭ゼロなしです。先頭ゼロは
  `E_SYNTAX`です。
- `MADQL`の後にはバージョン`1`と`;`が必要です。別のバージョンまたはバージョン番号の
  欠落は`E_VERSION`です。
- `SELECT *`は`E_UNSUPPORTED`で拒否されます。すべての出力はフィールド（または集約）を
  名指しし、明示的なキーを持つかフィールド名を取ります。
- `ON`を持つクエリはリーフです。その入力はそのソースの物理テーブルで、`field`は
  テーブルエイリアスとスキーマフィールドを名指しします。`ON`を持たないクエリは
  コンポジションで、入力はクエリシンボル、`field`は子の出力キーを名指しします。
- 入力は任意の`AS`エイリアスを受け付けます。リーフはそのソースの複数テーブルを結合
  できます。コンポジションクエリはマテリアライズされた子出力を結合します。各結合は
  1つの等値を持ち、左から右に評価されます。
- 述語はANDで結合され、フィールドをフィールド、文字列、数値と比較します。
- 集約出力と非集約出力を混在させるクエリは、すべての非集約出力をグループ化する必要が
  あります。集約なしの`GROUP BY`はエラーです。`ORDER BY`はスコープ内のフィールドを
  名指しします。集約クエリではグループ化されているか出力である必要があります。
- `ROOT`は返すクエリを名指しします。宣言されたすべてのクエリが、ルートの閉包外の
  ノードも含めて検査されます。
- `SELECT *`、任意の式、`OR`、`IN`、`LIKE`、`BETWEEN`、`DISTINCT`、`LIMIT`、パラメータ、
  サブクエリは文法にありません。

`COUNT(*)`は行を数え、`COUNT(field)`は非NULL入力を数えます。`SUM`と`AVG`は正確な小数を
返し、`MIN`と`MAX`はオペランドの種類を保ち、`COUNT`は整数を返します。集約はNULL入力を
無視し、すべてNULLのグループはNULLを返します。`AVG`は6桁の小数に丸めます。集約と
グループ化は入力のマテリアライズ後に、正確な小数演算でローカルに評価されます。38桁を
超える有効数字の入力、数値集約の非数値、表現不可能な結果やオーバーフロー、非有限値、
出力の種類に収まらない値は`E_UNREPRESENTABLE`で失敗します。SQLiteカラムの宣言された
小数スケールは値の一部です（`NUMERIC(12,2)`は`"40.00"`を返します）。小数の順序は数値
比較を使うため、`10`は`9`の後に並びます。

**ローカル比較の意味論。** コンポジションの結合や述語はマテリアライズされたSQLite値を
比較します。テキスト等値は正確なUnicodeコードポイント等値（SQLite `BINARY`）で、ソースの
照合順序に依存しません。両オペランドは整数/真偽値、または両方がテキスト/日付/時刻/
タイムスタンプである必要があります。正確な小数、浮動小数点、バイナリのオペランドは
SQLiteが損失なく比較できないため`E_TYPE`で、互換性のない種類も`E_TYPE`です。リーフの
結合や述語は代わりにソースドライバの比較に従います。MySQLには`FULL JOIN`がなく、実行は
`E_UNSUPPORTED`で拒否します。チェッカーは結合キーに証明された一意性がないことと、
複数ソースの読み取りが独立していて1つのトランザクションではないことを警告します。

言語の診断は`E_SYNTAX`、`E_VERSION`、`E_DUPLICATE`、`E_REFERENCE`、`E_FIELD`、`E_TYPE`、
`E_CYCLE`、`E_ROOT`、`E_BINDING`、`E_SOURCE`、`E_CREDENTIAL`、`E_UNREPRESENTABLE`、
`E_UNSUPPORTED`、`E_TIMEOUT`、`E_LIMIT`、`E_INPUT`、`E_OUTPUT`、`E_CANCELLED`を使います。
構文または意味論の診断は、既知である場合に0ベース、終端排他のUTF-8バイト`span`を持ち
ます。CLIのオーサリング面は`E_SNAPSHOT`、`E_CONFLICT`、`E_USAGE`、`E_LAYOUT`、
`E_INTERNAL`を追加します。終了コードは[`cli-spec.md`](cli-spec.html)が所有します。本
ファイルでは、検証またはプロファイルの失敗は6、宛先または`--if-match`の競合は7、使用法
エラーは1、emitの自己解析失敗は9で終了します。

### 0.2 レイアウト非依存の射影（スタンドアロン）

スタンドアロンプロファイルはレイアウト非依存の射影を実装します。クエリの明示的な出力
リストが、レポートレイアウトではなく公開内容を決めます。リーフはリストされたフィールド
だけを出力キーの下でその順に公開し、コンポジションクエリは順序付き出力を公開します。
結合、フィルタ、グループ化だけに必要なフィールドは内部で読まれますが、公開結果には
含まれません。`SELECT *`は受け付けられません。`check`/`run`は文法、シンボル、参照、
出力、バインディング（物理フィールド/型は`--live`またはスナップショットがある場合のみ）
を検査します。

既存ドキュメント編集プロファイルは、リーフのプログラムテキストをレイアウトから導き
ません。捕捉されたすべてのスキーマフィールドを明示的にリストすることを要求し、それら
をすべてドキュメントのリーフクエリフィールドとして保存します。ドキュメントの実行時
カラムは依然として§2.2のアクティブ+必須フィールドです。明示的なリーフ出力の保存の
長期設計は未決です（§2.2.5、§8）。

### 0.3 状況と履歴

最初の提案はリーフが保存された`SELECT`リストを持つと仮定していました。出荷された
ストアにはありません。リーフの生成`SELECT`はアクティブフィールド駆動です。スタンド
アロンプロファイルはプログラムの結果スキーマの問題を解決しました。編集プロファイルは
リーフプログラムに保存されたすべてのフィールドを名指しさせ、ドキュメントのアクティブ
フィールド実行を保ちます。ステージ2は同じプログラムパーサーとクエリグラフの上に
`madql save`、`madql emit`、`madql apply`、`check --for-save`を追加しました。

| 機能 | 現在のマスター | 備考 |
| --- | --- | --- |
| スタンドアロンの解析/検査/実行 | **実装済み** | `run`/`check`/`plan`、`madql`エイリアス、`demo` |
| スタンドアロンのソースバインドと認可 | **実装済み** | バインドファイルまたは`--against`；別個の認証情報モード |
| スタンドアロンの明示的な順序付き出力 | **実装済み** | 結果スキーマはレイアウトではなくプログラムから |
| スタンドアロンの`GROUP BY`、集約、`ORDER BY` | **実装済み** | 正確な小数；ローカルマテリアライズ |
| 既存ドキュメントの保存 | **実装済み** | `madql save`が生成テーブルレイアウト付きドキュメントを作成 |
| 既存ドキュメントのemit | **実装済み、制限あり** | 正規テキスト；§6.4の拒否；述語のemitは`E_INTERNAL`（§6.1） |
| 既存ドキュメントのapply | **実装済み、制限あり** | 述語と1つのソートを置換；構造変更は`E_UNSUPPORTED`（§6.2） |
| 公開安定リリース`v0.8.0` | **含まれない** | タグ付きリリースにMADQLやオーサリングコマンドなし |
| 将来のMADQL言語 | **設計のみ** | 名前は保持；実験的構文に互換性約束なし（§8） |

長期的な目標は変わりません。レポートレイアウトなしで理解・使用できる複数ソースのクエリを
定義することです。スタンドアロンプロファイルは今日それを提供し、編集プロファイルは
レイアウトを表現せずに既存ドキュメントを編集します。

---

## 1. MADQLとは何か、何でないか

MADQLには2つの動作プロファイルがあり、どちらも現在のマスターで実装され、どちらも
実験的です。**スタンドアロンプロファイル**（§0）は独自のクエリを定義し、呼び出し元が
ソース名を設定済みデータソースにバインドし、明示的出力が結果を決めます。`.mad`、
レポートグラフ、レイアウトは不要です。**既存ドキュメント編集プロファイル**（§1.1、§2〜§6）
は、`.mad`がすでに保存しているクエリグラフのテキスト射影です。プログラムから新しい
ドキュメントを保存し、既存ドキュメントのグラフを正規テキストとしてemitし、レイアウト、
グループ、ソース行、エンドポイント、認証情報、メタデータを保持しながら述語と1つのソートを
置換する既存ドキュメント編集を適用します。現在の編集コマンドは`madql save`、`madql emit`、
`madql apply`、`check --for-save`です。

| 関心事 | 担当 |
| --- | --- |
| 対象文法、ソース参照、射影、静的意味論、正規テキスト、結果形状 | 本ファイル |
| スタンドアロン実行、ソースバインディング、認可、認証情報、出力エンベロープ、レイアウト交換 | [`cli.md`](cli.html)と[`cli-spec.md`](cli-spec.html) |
| 既存ドキュメントプロファイルのクエリグラフマッピングと保持規則 | 本ファイル |
| 貼り付けた1つの`SELECT`を1つのクエリへ変換 | [`sql-entry.md`](sql-entry.html) |
| ドキュメントとストアの形式、クエリ行の同一性、レイアウト行 | [`.mad`形式仕様](../README.html)と`MAD/Source/rptq/store/MADStoreSchema.m` |

3つの規則は両プロファイルで成り立ちます：

1. **プログラムに秘密もエンドポイントもない。** スタンドアロンプロファイルでは呼び出し元が
   論理ソース名を設定済みソースにバインドし認可を供給します。編集プロファイルではソース
   宣言がドキュメントにすでに保存されたソース（`apply`用）またはバインドファイルが供給する
   ソース（`save`用）を名指しします。ドキュメントはエンドポイントを記録し、認証情報は決して
   記録しません。プログラムはホスト、ポート、データベース、ユーザー名、パスワード、接続
   文字列を持ちません。
2. **プログラムにレイアウトがない。** スタンドアロンプロファイルにはありません。編集
   プロファイルはドキュメントのレイアウトを保持し、それを表現しません。`save`はテーブル
   レイアウトを生成し、レイアウト交換は別のCLIサーフェスです。
3. **出力はプログラムの関心事。** スタンドアロンプロファイルは明示的出力を要求し、それら
   が列を決めます。編集プロファイルも明示的出力を要求します。リーフは捕捉されたすべての
   スキーマフィールドをリストし、コンポジションクエリは出力キーを順にリストします。将来の
   言語はリーフの公開射影の保存方法を変えるかもしれませんが、それは設計判断（§8）であり、
   現在の編集機能ではありません。

編集プロファイルはさらにクエリの同一性、レイアウト、グループ、ソース、メタデータを保持し、
プログラム内のストアIDではなくドキュメント由来のソース名とクエリ名を使います。`save`は
新しいドキュメントを作成し、`apply`は新しいファイルを書き、入力をその場で編集しません。

### 1.1 2つのプロファイル

| 機能 | スタンドアロンプロファイル | 既存ドキュメント編集プロファイル |
| --- | --- | --- |
| ベースドキュメント | 任意；不要 | `emit`/`apply`には必須；`save`が作成 |
| ソースバインド | 呼び出し元が論理名を設定済みソースへバインド | プログラムのソースシンボルがドキュメントのソース名（`apply`）またはバインディング/スナップショット（`save`）と一致する必要 |
| 認可 | 呼び出し元がテキスト外で認証情報を供給 | 呼び出し元はライブ捕捉時のみ認証情報を供給；`emit`/`apply`はオフラインで秘密を保存しない |
| 識別子 | ストアIDなし；シンボルはプログラムローカル名 | テキストにストアIDなし；`apply`は保存クエリ名（または無名リーフ1つ）で一致；emitはシンボルを導出 |
| リーフ射影 | 明示的な順序付き出力；キーは`AS`またはフィールド名 | 捕捉されたすべてのスキーマフィールドの明示リスト；キーは既定でフィールド名 |
| コンポジション出力 | 明示的な順序付き出力 | 書かれた順の明示的`field AS key`出力 |
| グループと集約 | `GROUP BY`、集約、`ORDER BY` | プログラムでは拒否（`E_UNREPRESENTABLE`）；ドキュメントのレイアウトグループは保持 |
| レイアウト | 不要 | `apply`が保持；`madql emit`は出力/無視；`save`が生成 |
| 結果スキーマ | プログラムが定義 | ドキュメントの実行時アクティブフィールド；`result`/`node-result`が権威 |
| 公開スキーマ | 出力のみ；プライベートフィールドは参照不可 | ドキュメント全体のアクティブ+必須結果；公開スキーマ設計は将来（§2.2.5） |
| 結合キー | 出力、または将来の隠しキー設計 | 親が要求する任意の捕捉スキーマフィールド；コンポジション結合は子出力を使用 |
| 永続化 | テキスト；`madql save`が`.mad`を書ける | `emit`は読み取り；`apply`はベースを保持して新しい`.mad`を書く |

既存のSQL入力コンパイラは`madql save`/`emit`/`apply`では使われません。SQL入力は
クエリを削除・再作成で置換し、レイアウト参照を孤立させ得ます。編集プロファイルはクエリ
グラフのファクトリを使い、既存のフィールド同一性を保持し、クエリを再作成せずに構造変更を
`E_UNSUPPORTED`で拒否します。

---

## 2. 既存ドキュメントプロファイルが表現できるもの

この節は編集プロファイルが保持するドキュメントストアとコンパイラの動作を記録します。
スタンドアロンプロファイルはエンジンのプリミティブを共有しますが、このドキュメントモデル
は使いません。ここでの内容はスタンドアロン言語を制約しません。

### 2.1 クエリグラフ

ドキュメントは`RptqQuery`行のグラフを保存します。各クエリは以下を持ちます：

- 0個以上の`RptqQueryTable`行。それぞれエイリアスと、`RptqDatabaseSchemaTable`
  （そのクエリの`inDatabase`内の物理テーブル）または`upstreamQuery`（別のレポート
  ノード）を持ちます；
- 含まれる各テーブルの各スキーマフィールドにつき1つの`RptqQueryField`；
- 0個以上の`RptqQueryLinks`（各1つの結合条件：左フィールド、右フィールド、
  `MADLinkType`）；
- 0個以上の`RptqQueryPredicate`行（左辺、比較演算子、右辺はフィールドまたは保存された
  値文字列；述語はANDで結合）；
- 0個以上の`RptqQueryGroup`行（フィールド、ソート方向、重み、レポートのグループ
  ヘッダー/フッターセクション）；
- `sqlSourceText`（最後に適用されたSQL入力テキストの来歴）、`override`と`overrideText`、
  および`cachedText`スロット。

エンティティとカラムは`MAD/Source/rptq/store/MADStoreSchema.m`で宣言されています。
結合型は`MAD/Source/MADQueryLinkType.h`、述語演算子は
`MAD/Source/MADPredicateOperator.h`にあります。

**ソースクエリ**（リーフ）は`inDatabase`、0個以上の物理テーブル、そして（編集プロファイル
では）ちょうど1つのテーブルを持ちます。**コンポジションクエリ**は`upstreamQuery`が他の
クエリを指すクエリテーブル、0個以上のリンク、出力フィールドを持ちます。ソースと上流入力の
両方を持つクエリ、またはどちらも持たないクエリは`madql save`が作成せず編集プロファイル外
です。`emit`はテーブルなし・複数テーブル・リンクありのリーフ、および入力なし・出力なし・
還元不可能な結合ツリーのコンポジションクエリを拒否します（§6.1）。グラフは非巡回でなければ
なりません。標準の単一クエリレポートには`RptqDocument.rootQuery`がなく、既定のリーフクエリが
レポートのルートです。コンポジションには保存されたルートクエリがあります。

### 2.2 リーフ出力、アクティブフィールド、保存射影

リーフクエリには保存された`SELECT`リストがありません。生成される`SELECT`は、レポートの
データ要素、集約要素、バーコード要素、リンク、グループ、下流の消費者が要求するフィールドの
集合 — `MADQueryActiveQueryFields` — で、カラム名は生成された
`"<queryAlias>"."<schemaField>"`エイリアスをエイリアス順に並べたものです
（`MADQuerySelectExpressionActiveFields`）。全フィールド形式はデザイナープレビューで、
更新はアクティブ集合を使います。`outputKey`/`outputIndex`カラムはすべてのフィールド行に
存在しますが、リーフコンパイラはそれらを無視します。従うリーフ出力リストはありません。

コンポジションクエリには出力リストがあります。その`SELECT`は
`orderedOutputFieldsWithError:`で、空でない`outputKey`を持つフィールドを`outputIndex`順に
並べ、それぞれをそのキーの下に出力します（`MAD/Source/MADQueryFull.m`）。

したがって、アクティブフィールドのないリーフ（レイアウト、リンク、グループ、親要件なし）は
空のSELECTをコンパイルし、更新はコード5774（"Empty query while using only active fields"）
で失敗します。すべてのスキーマカラムを返すわけではありません。リーフの述語はそれだけでは
結果カラムを追加しません。コンポジションの述語は子がオペランドを射影することを要求するため、
更新の走査はそれを必須フィールドに追加します。

#### 2.2.1 MADQL 1のリーフ射影

MADQL 1は`SELECT *`を受け付けません。パーサーは`E_UNSUPPORTED`で拒否します。編集
プロファイルはリーフプログラムが捕捉されたすべてのスキーマフィールドを順不同でちょうど
1回ずつリストすることを要求します。`save`はスキーマフィールドごとに1つの
`RptqQueryField`を保存し、`emit`は正規のフィールド名順に書きます。保存済みドキュメントの
実行時カラムはやはり§2.2のアクティブ+必須フィールドで、書かれたプログラム順ではありません。
生成されたテーブルレイアウトは出力フィールドをプログラムの出力順に左から右へバインドし、
更新はレイアウト、リンク、グループ、親が要求するフィールドを選びます。

SQL読者を誤解させる表記：

| 表記 | 意味 | 誤解させる理由 |
| --- | --- | --- |
| `SELECT *` | `E_UNSUPPORTED`で拒否 | SQL読者は全カラムを期待するが、MADQLは明示的出力を要求する |
| `FROM q21` | 上流クエリ入力で、テーブルではない | テーブル名に見える |
| `field AS key` | 出力キーバインド（コンポジション；リーフのエイリアスは保持されない） | SQL式エイリアスに見える |
| `WHERE n = 1` | 保存された値文字列で、数値に見える場合は引用符なしでemit | SQL読者は数値型を期待する |
| `JOIN ... ON a = b` | グラフエッジの1つの等値 | SQL読者は任意の結合述語を期待する |
| `GROUP BY`なし | グループはクエリテキストではなくレイアウト状態 | SQL読者は文内のグループ化を期待する |

#### 2.2.2 レイアウト、グループ、親要件を持つリーフ

`CustomerID`、`CompanyName`、`City`、`Phone`、`Country`を持つ`Customer`テーブルを考え
ます。リーフのレイアウトはReport Detailに`CompanyName`を表示し、クエリは`City`で
グループ化し、コンポジションの親は`CustomerID`で結合します。

エンジンはデータラベルが参照するため`CompanyName`を、グループが参照するため`City`を、
親の結合フィールドが必須フィールドであるため`CustomerID`を選択します。`Phone`と`Country`は
アクティブでなく、どの消費者も要求しません。リーフSQLは生成されたエイリアス
`"Customer0"."City"`、`"Customer0"."CompanyName"`、`"Customer0"."CustomerID"`を完全な
エイリアス順に並べたものです。結果はその3カラムをそのキーで公開します。

`Phone`のデータラベルを追加すると、アクティブ集合と結果に加わり、この単一テーブルの例では
`CustomerID`の後に追加されます。`CompanyName`ラベルを外すと、どの要素、リンク、グループ、
親も要求しない場合にのみ`CompanyName`が外れます。`City`グループを外すと、他に参照がなければ
`City`が外れます。親の結合から`CustomerID`を外すと、リーフは選択を止められ、親参照も
一緒に外れる必要があります。レイアウトが一切なくてもグループが`City`を、親要件が
`CustomerID`をアクティブにします。レイアウト、グループ、リンク、親要件がなければアクティブ
集合は空で、更新はコード5774で失敗します。

#### 2.2.3 フィールド選択モード

| モード | 選択されるもの | 使用場所 | 消費者が参照可能か |
| --- | --- | --- | --- |
| アクティブ+必須（更新） | 要素、リンク、グループ、下流の必須フィールド | `onlyActiveFields:YES`の`MADQueryFull`；更新 | リーフ結果のすべての選択カラム |
| 全フィールド | 各クエリテーブルのすべてのフィールド | デザイナープレビュー；`serve`の`query`フォールバック；`SQLOnlyActiveFields:NO` | いいえ；更新結果ではない |
| 明示的な順序付き出力（スタンドアロン） | 公開出力；プライベートフィールドは内部に留まる | スタンドアロン実行者 | 出力のみ |

#### 2.2.4 実効スキーマを見つける

リーフの実効カラムはドキュメントの文脈に依存します。レイアウト要素、リンク、グループ、
親の必須フィールドです。プログラムテキストはスキーマではありません。

| サーフェス | 報告内容 | 実効スキーマか |
| --- | --- | --- |
| 一括`mad describe --query N` | `MADQueryFull`からコンパイルされたリーフのアクティブフィールド列/出力キー（`"Customer0"."City"`のような生成クエリアリアスキー；`table`は保存スキーマテーブル名を持ち、捕捉スキーマテーブルも含む）；コンポジションノードの順序付き出力 | いいえ；コンパイル済み/アクティブ射影（リーフ）または宣言出力（コンポジション）であり、中立な候補集合や保持結果スキーマではない |
| `query`付き`serve` `describe` | 保存エイリアスキー（`<alias>.<field>`；`table`は保存エイリアスを持つ）の下のリーフの各テーブルフィールド、またはコンポジションノードの順序付き出力；更新前でも動作 | リーフにはいいえ；候補フィールドリストであり、アクティブな更新選択や結果カラムではない |
| `layout-model --query N` | セクション、要素、フィールドバインド | いいえ；レイアウトが選ぶフィールドを示すが結果カラムではない |
| `node-result --query N` | 保持結果の実際の`columns`と`rows` | はい、更新後；リーフとノードの権威 |
| `export --query N --format json` | ノードの実際のカラムと行 | はい；`json-report`はルート専用 |
| 一括`mad query --query N` | リーフのアクティブフィールドSQL | SQLでありスキーマではない；空になり得る |
| `serve`の`query` | まず全フィールドSQL、次にアクティブSQLフォールバック | いいえ；フォールバックはプレビューで更新クエリではない |

一括`mad describe --query N`はリーフのカラムをコンパイル済みアクティブフィールドクエリ
（`MADQueryFull -copySQLWithManagedObjectContext:`）から導き、`"Customer0"."City"`のような
生成クエリアリアスキーを報告します。カラムの`table`フィールドはそのキーではなく保存
スキーマテーブル名を持ちます。`query`付き`serve` `describe`は代わりに、保存エイリアス
キー`Customer.City`のような形でリーフのクエリテーブルの全フィールドを報告し、その
`table`フィールドは保存エイリアスを持ちます。コンポジションノードは両サーフェスで順序付き
出力を報告します（`serve`では`table`フィールドは上流クエリ名です）。どちらのサーフェスも
実効または保持結果スキーマではありません。実際の結果カラムキーと順序を返す読み取りは
`node-result`またはノードエクスポートです。

#### 2.2.5 公開スキーマの目標（将来の設計）

現在、リーフに公開/プライベートの区別はありません。マテリアライズされたテーブルはアクティブ
と必須フィールドを含み、親はフィールドを必須にすることで任意のフィールドを参照できます。
以下の3つの設計は現在の動作ではなく将来の設計方向として記録されています：

| 設計 | 公開スキーマ | 結合キー | コスト |
| --- | --- | --- | --- |
| A. 出力のみ | `outputIndex`順の`outputKey`フィールド | 親の結合キーは出力である必要 | コンパイラ、リゾルバ、`describe`/`node-result`の変更；隠しフラグなし |
| B. 出力+隠しキー | 出力+宣言されたプライベートキー | プライベートキーは親が参照できるが外部には公開しない | 隠し/射影フラグとリゾルバ規則が必要；おそらくストア改訂 |
| C. 現在のアクティブ+必須 | アクティブ+必須結果全体 | 任意のスキーマフィールド | 変更なし；安定した公開スキーマなし |

スタンドアロンプロファイルはすでに明示的出力のみを公開します。将来の編集プロファイルには
一意の出力キーと、総合的で重複のない`outputIndex`順序が必要です。
`orderedOutputFieldsWithError:`は現在、空でないキーが存在することだけを検査します。
既存ドキュメントは作者が意図的にオプトインしない限り現在の動作を保つ必要があり、その移行と
モードフラグは将来の作業です（§8）。

### 2.3 テーブルエイリアスと入力名

`RptqQueryTable`は保存エイリアスを持ちます。SQL入力はエイリアス（`Invoice`、`Invoice0`、…）
を計算し、自由なエイリアスを拒否します。生成SQLはインデックス付きの別の`queryAlias`を
使います。MADQLの編集プロファイルは各入力に任意の`AS`エイリアスを受け付け、クエリ
テーブルに保存してemitします。リーフの入力エイリアスは既定でテーブル名です。`apply`は
リーフプログラムのテーブル名とエイリアスが保存値と一致することを要求し、どちらかの変更は
`E_UNSUPPORTED`です。コンポジション入力は子クエリシンボルで識別され、エイリアスを持て
ます。入力エイリアスはクエリ内で一意でなければならず、重複するコンポジション入力
エイリアスは`E_UNREPRESENTABLE`です。

コンポジション入力のプログラムシンボルは子クエリのシンボルで、フィールド参照は
`<childSymbol>.<childOutputKey>`です。エイリアスがある場合は
`<alias>.<childOutputKey>`を使い、エイリアスは保存されてemitされます。

### 2.4 結合と述語

保存リンクはちょうど1つのフィールド対で、生成器は各リンク型に対して`ON left = right`を
追加します（`MAD/Source/MADQueryFull.m`）。ストアは`INNER`、`EQUI`、`NATURAL`、`CROSS`、
`LEFT OUTER`、`RIGHT OUTER`、`FULL OUTER`を保持できます。編集プログラムは`INNER`、
`LEFT`、`RIGHT`、`FULL`のみを受け付け、それぞれ1つの`ON`と任意の`OUTER`を持ちます。
他の結合語は構文エラーです。編集プロファイルのリーフはちょうど1つのテーブルを読むため
結合を持ちません。コンポジションクエリは各入力を1つの等値で接続します。他の保存リンク型
（`EQUI`、`NATURAL`、`CROSS`）は意図されたプロファイル外で、現在の`emit`は拒否せず
LEFT/RIGHT/FULL以外を`INNER JOIN`に下げます（§6.4）。

述語は`=`、`<>`、`>`、`>=`、`<`、`<=`の1演算子と、フィールドである左辺を持ちます。
右辺はフィールドまたは保存された値文字列です。すべての述語はANDで結合されます。`OR`、
`IN`、`LIKE`、`BETWEEN`、関数、サブクエリ、`NOT`、`IS NULL`、`NULL`リテラルはありません。
値は文字列として保存され、プログラムは文字列または数値を書けます。バックスラッシュを
含む文字列リテラルは編集プロファイルで`E_UNREPRESENTABLE`です。正規の`emit`は数値に
見える保存値を引用符なしで、それ以外を単一引用符で書きます。

### 2.5 グループは定義であるとともにプレゼンテーションでもある

`RptqQueryGroup`はクエリレベルのソートキーであると同時に、レポートのグループヘッダー/
フッターセクションの所有者です。SQL生成器は`GROUP BY`を決してemitせず、グループ化と
集約はマテリアライズされたSQLiteテーブル上で計算されます。編集プロファイルはプログラム内の
`GROUP BY`と集約出力を`E_UNREPRESENTABLE`で拒否します（"use layout group bands"）。
`emit`はグループを省略し、`apply`はクエリのテーブル、フィールド、レイアウトを変更しない
ためすべてのグループとセクションを保持します。将来のプロファイルは`GROUP BY`/`ORDER BY`を
保存されたグループとセクションにマッピングできます（§8、決定3）。

### 2.6 コンポジションとノードごとのレポート

コンポジションのすべてのノードは独自のクエリとレイアウトを持つ完全なレポートです。ルートは
ドキュメントの既定ノードで、唯一のレポートではありません
（[Composition Reports](../composition.html)）。ルートの上流入力でない非ルートノードも
正当で閲覧可能なレポートです。`emit`はルートの閉包外のノードも含め、ドキュメントのすべての
クエリを宣言します。`apply`はプログラムが名指しした保存クエリの任意の部分集合を対象にし、
残りをそのままにします。ノードは複数のクエリから、任意の有限の深さで消費されます。グラフは
非巡回でなければなりません。

---

## 3. 既存ドキュメント編集プロファイル

編集プロファイルは現在のマスターで`check --for-save`、`madql save`、`madql emit`、
`madql apply`によって実装されています。プログラムテキストにはストアIDも`ID`キーワードも
含まれません。ソースとクエリはプログラムローカルのシンボルで名指しされます。`save`は
ストアIDを割り当てて新しいドキュメントを書き、`emit`は既存ドキュメントを読み、`apply`は
ベースから新しいドキュメントを書きます。

### 3.1 プログラム例

`sales.mad`として保存された単一リーフプログラム（SQLiteソース`sales`に対応）は次の通り
です：

```
MADQL 1;
SOURCE sales;
QUERY sales ON sales AS
  SELECT s.id, s.region, s.amount FROM sales AS s ORDER BY s.id ASC;
ROOT sales;
```

`madql emit sales.mad`は以下の正規テキストを書きます。標準の単一クエリレポートには保存
クエリ名がないため、エミッターはクエリシンボル`main`を合成します。保存された論理ソース名も
ないため、エミッターはドキュメントのファイル名ステム（`sales`）からソースシンボルを導き
ます。リーフフィールドはプログラム順ではなく正規のフィールド名順（`amount`、`id`、
`region`）でemitされます。生成レイアウトと`save`のJSON `outputs`リストはレイアウトに
ついて依然としてプログラムの出力順を反映します。

```
MADQL 1;
SOURCE sales;

QUERY main ON sales AS
  SELECT s.amount, s.id, s.region
  FROM sales AS s
  ORDER BY s.id ASC;

ROOT main;
```

コンポジションはリーフとコンポジションルートを宣言します：

```
MADQL 1;
SOURCE invoices;
SOURCE payments;
QUERY invoices ON invoices AS
  SELECT i.id, i.label, i.total FROM invoices AS i ORDER BY i.id ASC;
QUERY payments ON payments AS
  SELECT p.invoice_id, p.amount FROM payments AS p;
QUERY joined AS
  SELECT i.id, i.label, i.total, p.invoice_id, p.amount
  FROM invoices AS i
  LEFT JOIN payments AS p ON i.id = p.invoice_id
  ORDER BY i.id ASC;
ROOT joined;
```

`madql emit`はこう書きます：

```
MADQL 1;
SOURCE invoices;
SOURCE payments;

QUERY invoices ON invoices AS
  SELECT i.id, i.label, i.total
  FROM invoices AS i
  ORDER BY i.id ASC;

QUERY payments ON payments AS
  SELECT p.amount, p.invoice_id
  FROM payments AS p;

QUERY joined AS
  SELECT i.id AS id, i.label AS label, i.total AS total, p.invoice_id AS invoice_id, p.amount AS amount
  FROM invoices AS i
  LEFT JOIN payments AS p ON i.id = p.invoice_id

  ORDER BY i.id ASC;

ROOT joined;
```

ここで保存済みドキュメントはリーフクエリ名（`invoices`、`payments`）とルート名
（`joined`）を保存するため、emitされたソースシンボルはリーフクエリ名から来ます。コンポジ
ション出力は書かれた順に留まり、各リーフのフィールドは正規の名前順です。`ORDER BY`の前の
空行は現在のエミッターの整形です。

### 3.2 スコープと表現可能性の制限

編集プロファイルのスコープ：

- ソース宣言、シンボル、ルート、リーフ、コンポジションクエリ；
- 捕捉された1つのテーブルとすべての捕捉フィールドを読み、任意の述語と最大1つの順序を持つ
  リーフ；
- 宣言されたクエリシンボルを読み、各入力を1つの等値で結合し、名前付き出力を射影し、述語と
  最大1つの順序を持つコンポジションクエリ；
- `check --for-save`、`save`（生成テーブルレイアウト付きドキュメントを作成）、`emit`、
  既存ドキュメントに対する`apply`。

プロファイル外または拒否されるもの：

| 構造 | 結果 | 備考 |
| --- | --- | --- |
| リーフがちょうど1つのテーブルを読まない | `E_UNREPRESENTABLE` | テーブルごとに1クエリへ分割しコンポジションクエリで結合 |
| リーフが捕捉フィールドを省略または重複 | `E_UNREPRESENTABLE` | 欠落フィールドはソート済みで名指しされる |
| クエリに集約出力または`GROUP BY` | `E_UNREPRESENTABLE` | ドキュメントはレイアウト要素とグループバンドで集約 |
| 2つ以上の順序 | `E_UNREPRESENTABLE` | 保存クエリは1つのソートフィールドを持つ |
| 重複する出力キー | `E_SYNTAX` | 編集プロファイルの診断 |
| `SELECT *` | `E_UNSUPPORTED` | パーサー拒否；終了6 |
| バックスラッシュを含む文字列リテラル | `E_UNREPRESENTABLE` | ポータブルな述語値は安全に保存できない |
| コンポジション入力エイリアスの重複 | `E_UNREPRESENTABLE` | ドキュメントクエリは同じ入力を自己結合できない |
| コンポジション結合が入力数-1でない | `E_UNREPRESENTABLE` | 結合入力ごとに1つの等値 |
| 複数クエリのリーフルート、または単一のコンポジションクエリ | `E_UNREPRESENTABLE` | 複数クエリにはコンポジションルートが必要 |
| 構造変更の適用 | `E_UNSUPPORTED` | テーブル、エイリアス、フィールド、結合、入力、出力バインドの変更 |
| 新規または削除クエリの適用 | `E_BINDING` | `apply`は既存クエリの同一性を保つ |
| 結合語`NATURAL`、`CROSS`、`EQUI` | `E_SYNTAX` | 編集プログラムの文法にない |

プログラムを保存すると、ソース行、スキーマ、クエリグラフ、非ルートノードの構造セクション、
ルート用の生成済み編集可能テーブルレイアウト（report-headerのタイトルラベル、page-headerの
列見出し、ルートプログラムの出力順のdetailデータフィールド）が作成されます。`save`は常に
`"layout": true`を書き、レイアウトのないレポートは作成しません。

---

## 4. 編集プロファイルの具象構文

編集プロファイルは§0.1.1の文法をそのまま使います。`ID`キーワード、ストア識別子生成、
`SELECT *`形式、新しいリテラルまたは結合構文は追加しません。以下の意味規則が、解析された
プログラムが表現可能かどうかを決めます。

- `1`以外のバージョンは`E_VERSION`です。不正なトークンや`AS`、`SELECT`、`FROM`、`;`、
  `ROOT`の欠落は`E_SYNTAX`です。`SELECT *`は`E_UNSUPPORTED`です。
- `quoted`名は二重引用符で囲み、二重化された引用符は1つの引用符を表します。デコードされた
  名前は空でなく、NUL、CR、LFを含められません。裸名と引用名は正確なUnicodeスカラー列を
  表し、比較は大文字小文字を区別します。
- `string`リテラルは単一引用符で囲み、二重化された引用符は1つの引用符を表します。NULは
  禁止です。`number`は任意の`-`とASCII数字で、指数なし、`0`以外の先頭ゼロなしです。
- クエリが`ON <source>`を宣言している場合、`input`は物理テーブル名で、それ以外はクエリ
  シンボルです。任意の`AS <name>`がエイリアスを名指しし、省略時は入力名がエイリアスです。
  2つの名前空間は1つのクエリ内で重なりません。
- `projection`は常に非空の出力リストです。リーフの出力は捕捉されたすべてのフィールドを
  1回ずつカバーし、コンポジションクエリの出力は子の出力キーを名指しします。パーサーは
  集約を構文的に受け入れ、編集プロファイルはそれらを`E_UNREPRESENTABLE`で拒否します。
- `GROUP BY`と複数の`ORDER BY`項は解析され、編集プロファイルは`E_UNREPRESENTABLE`で
  拒否します。`WHERE`述語はANDで結合されます。`NATURAL`、`CROSS`、`EQUI`、`OR`、`IN`、
  `LIKE`、`BETWEEN`、関数、サブクエリ、`NOT`、`IS NULL`、`NULL`は受け付けられません。

---

## 5. 編集プロファイルの静的意味論

編集プロファイルの診断は`MADCLIEditingProfile`から来ます。`E_UNREPRESENTABLE`、
`E_BINDING`、`E_SYNTAX`、`E_SNAPSHOT`を使い、`code`、`message`、任意の`query`、任意の
`field`、`span`（`startByte`/`endByte`、UTF-8バイトまたは`null`）を持つ診断オブジェクト
を持ちます。スタンドアロンの`check`/`run`/`plan`は`MADQLChecker`と、該当する場合は
`E_DUPLICATE`、`E_REFERENCE`、`E_FIELD`、`E_TYPE`、`E_CYCLE`、`E_ROOT`を使います。
`check --for-save`はスタンドアロンチェッカーを実行します。その保存プロファイルの編集
プロファイル診断は`--snapshot`が供給された場合にのみ評価されます。`--live`でスナップ
ショットなしの場合、表現可能性は評価されず、結果は`saveable: true`と空の
`saveDiagnostics`を報告します。

### 5.1 名前空間、同一性、メンバーシップ

1. ソースシンボルとクエリシンボルはプログラムローカル名です。各クエリシンボルは一意で
   なければなりません（編集プロファイルでは`E_SYNTAX`、スタンドアロンチェッカーでは
   `E_DUPLICATE`）。ソースシンボルとクエリシンボルは別の名前空間です。正規のemitクエリ
   シンボルは、保存クエリ名、単一の無名レポートクエリなら`main`、複数クエリドキュメントで
   無名なら`q<queryID>`です。重複名には`_2`、`_3`、…の接尾辞が付きます。正規のemitソース
   シンボルは、コンポジションではリーフクエリ名、単一リーフレポートではドキュメントの
   ファイル名ステム、または`s<queryID>`フォールバックで、必要なら接尾辞が付きます。
2. プログラムにストアIDはありません。`apply`は各プログラムクエリを保存された
   `RptqQuery.name`で既存ドキュメントクエリと一致させます。唯一のリーフクエリが無名の
   標準レポートは位置で一致させます。既存クエリに一致しないプログラムクエリは
   `E_BINDING`です。`apply`はクエリを作成も削除もしません。コンポジションのクエリの
   部分集合を名指しでき、名指しされないクエリは保持されます。`ROOT`はプログラムで宣言
   されたクエリを名指しする必要があります。
3. 宣言のソースシンボルは、コマンドが解決できるソースを名指しする必要があります。
   `save`は各宣言ソースにバインディングと捕捉スキーマ（`--snapshot`ファイルまたは
   ライブ捕捉から）を要求します。`check --for-save`は`--bindings`と`--live`または
   `--snapshot`を要求しますが、編集プロファイルの表現可能性診断は`--snapshot`がある
   場合のみ評価します（`--live`はスタンドアロン/カタログ経路を検査し、表現可能性を
   評価しません）。`apply`はドキュメントがその名前のソースを持つことを要求します
   （単一リーフレポートではファイル名ステム、コンポジションではリーフクエリ名から
   導出）。不明なソースは`E_BINDING`、欠落・不完全・不一致のスナップショットは
   `E_SNAPSHOT`（読めないスナップショットファイルは`E_INPUT`）です。
4. シンボルはドキュメント名ではありません。`QUERY q21`は`RptqQuery.name`を読み書き
   しません。`save`は複数クエリドキュメントではプログラムクエリシンボルを保存名として
   書き、単一レポートのリーフクエリは無名のままにします。
5. クエリ間の前方参照は正当で、クエリは依存順に処理されます。循環は編集プロファイルで
   `E_SYNTAX`、スタンドアロンチェッカーで`E_CYCLE`です。

### 5.2 入力とエイリアス

1. リーフでは、唯一の入力はクエリの宣言ソースの物理テーブルで、そのソースの捕捉スキーマに
   対して解決されます。テーブル名は捕捉された綴りと一致する必要があり、引用名は正確に比較
   されます。
2. コンポジションクエリでは、各入力は宣言されたクエリシンボルで、クエリ自身ではなく循環を
   作らないものです（未宣言の子は`E_BINDING`、循環は`E_SYNTAX`）。リーフ入力とクエリ入力は
   1つの`FROM`/結合チェーンを共有できません。
3. 入力エイリアスは既定で入力名で、明示的な`AS <name>`は`RptqQueryTable`に保存されemit
   されます。リーフのテーブル名とエイリアスは`apply`で構造的で、どちらかの変更は
   `E_UNSUPPORTED`です。コンポジション入力のエイリアスはクエリ内で一意でなければならず、
   重複は`E_UNREPRESENTABLE`です。
4. すべてのフィールド参照は入力エイリアスで修飾されます。クエリにないエイリアスは
   `E_BINDING`（編集プロファイル）または`E_REFERENCE`（スタンドアロンチェッカー）です。
   入力のスキーマまたは出力リストにないフィールドは`E_BINDING`（編集）または`E_FIELD`
   （スタンドアロン）です。

### 5.3 射影

1. リーフの出力リストは捕捉されたすべてのスキーマフィールドをちょうど1回ずつ含む必要が
   あります。フィールドの省略は`E_UNREPRESENTABLE`で、欠落フィールドをソート順に名指しし、
   フィールドの複数選択も`E_UNREPRESENTABLE`です。集約出力は`E_UNREPRESENTABLE`です。
2. リーフ出力のキーは明示的な`AS`名またはフィールド名で、重複キーは`E_SYNTAX`です。
   現在の`save`と`emit`はリーフ出力エイリアスを保持しません。`save`は成功してスキーマ
   フィールドをそのフィールド名の下に保存し、`emit`はフィールド名を書きます。リーフの
   `AS`エイリアスのラウンドトリップに依存しないでください（§6.4）。
3. コンポジションクエリの射影は非空の出力リストで、各出力は
   `<input>.<childOutputKey> AS <key>`（明示キーまたは子出力キー）です。入力エイリアスと
   子出力キーは解決される必要があり（`E_BINDING`）、重複キーは`E_SYNTAX`、集約出力は
   `E_UNREPRESENTABLE`です。
4. 出力順は書かれた順で、対応する`RptqQueryField`行の`outputKey`/`outputIndex`になります。
   結合や述語だけで使われるフィールドは出力ではなく、非出力フィールド行として残ります。
5. 正規の`emit`はリーフフィールドをスキーマフィールド名、次にクエリフィールド識別子で
   並べます。コンポジションクエリの出力を`outputIndex`で並べます。`save`が生成する
   レイアウトはルートのデータフィールドをルートプログラムの書かれた出力順に並べます。

### 5.4 結合

1. 編集プロファイルのリーフは結合を持ちません。1つのリーフで2テーブルを結合すると
   `E_UNREPRESENTABLE`です。コンポジションクエリは最初の入力以外に各入力ごとに1つの
   結合が必要です（`joins.count + 1 == inputs.count`）。そうでなければ
   `E_UNREPRESENTABLE`です。
2. 結合は`left = right`の1つの等値を持ち、両側はフィールドで、両方が子出力キーに解決
   される必要があります。結合型は`INNER`、`LEFT`、`RIGHT`、`FULL`で、`OUTER`は`LEFT`、
   `RIGHT`、`FULL`の後に受け付けられ、`emit`では省略されます。他の結合語はプログラムで
   `E_SYNTAX`です。
3. ドキュメント内で別の保存型（`EQUI`、`NATURAL`、`CROSS`）を使うリンクは意図された
   プロファイル外で、現在の`emit`はそれを`INNER JOIN`に下げます。グラフは非巡回でなければ
   ならず、循環は`E_SYNTAX`（編集）または`E_CYCLE`（スタンドアロン）です。
4. すべての入力は構築上`FROM`/結合チェーンで接続されます。文法にカンマ結合もクロス結合も
   ありません。`apply`はコンポジションクエリの入力、結合、出力バインドの変更を拒否します
   （`E_UNSUPPORTED`）。

### 5.5 述語

1. すべての述語は`field operator (field | literal)`です。左フィールドと右フィールドは
   入力エイリアスとスキーマフィールド（リーフ）または子出力キー（コンポジション）に解決
   されます。リテラルは文字列または数値で、保存形はデコードされた文字列です。バックス
   ラッシュを含む文字列リテラルは編集プロファイルで`E_UNREPRESENTABLE`です。
2. 述語は書かれた順にANDで結合され、重複述語はエラーではなく冗長です。`OR`、`IN`、
   `LIKE`、`BETWEEN`、関数、サブクエリ、`NOT`、`IS NULL`、`NULL`リテラルはありません。
3. オペランドを忠実に比較できない述語はコンポジションクエリで`E_TYPE`です。リーフ述語は
   ドライバの比較に従います。`apply`は編集された各クエリのすべての述語を置換し、既存の
   フィールド行にバインドします。保存順はプログラム順です。
4. `ORDER BY`は編集プロファイルで最大1つの順序を受け付け、それ以上は
   `E_UNREPRESENTABLE`です。そのフィールドは捕捉フィールド（リーフ）または子出力キー
   （コンポジション）に解決される必要があり、そうでなければ`E_BINDING`です。`ASC`が
   既定で、`emit`は常に`ASC`または`DESC`を書きます。
5. 現在の`emit`は各述語を括弧で囲んで書きますが、MADQLパーサーは括弧付き述語を受け付け
   ません。そのため`emit`は`E_INTERNAL`（終了9）で失敗し、述語を持つドキュメントに対して
   テキストを書きません（§6.1）。

### 5.6 ルートと到達可能性

1. ちょうど1つの`ROOT <query symbol>;`が必要で、そのシンボルは宣言されたクエリを名指し
   する必要があります（編集プロファイルは`E_BINDING`、スタンドアロンチェッカーは
   `E_ROOT`）。
2. 単一クエリプログラムはリーフ（`QUERY ... ON ...`）でなければなりません。単一の
   コンポジションクエリは`E_UNREPRESENTABLE`です。複数クエリのプログラムはコンポジション
   ルートを持つ必要があり、複数クエリのリーフルートは`E_UNREPRESENTABLE`です。
3. ルートの上流にないクエリは正当で独立して閲覧可能です（§2.6）。`emit`はそれを宣言し、
   `apply`は他のクエリと同様にそれを対象にしたり保持したりできます。クエリは複数の消費者に
   供給できます。グラフは非巡回でなければなりません。
4. 標準の単一クエリレポートには保存ルート行がありません。`emit`は既定リーフクエリを
   `ROOT main;`として名指し、`apply`はルートなし状態を保持します。コンポジションでは
   保存ルートが保持され、`apply`はそれを変更しません。ルート形状を変えようとするプログラム
   の適用は上記のプログラム検査で拒否されます。

### 5.7 オフラインとバインド済みのチェック

| コマンド | 読み取り | 書き込み | チェックと接続 |
| --- | --- | --- | --- |
| `run` / `madql run` | プログラム、バインディングまたはドキュメント | 行またはファイル | 文法、シンボル、参照、出力、ライブフィールド/型、認証情報；接続する |
| `check` / `madql check` | プログラム、任意のバインディング/ドキュメント | なし | グラフ検査；`--live`またはスナップショットでドキュメント/カタログ検査追加；`--for-save`は`--bindings`と`--live`または`--snapshot`が必要で、保存プロファイルの表現可能性は`--snapshot`の場合のみ評価 |
| `plan` / `madql plan` | プログラム、バインディングまたはドキュメント | なし | 実行ステージとSQL；行なし；`--live`任意 |
| `madql save` | プログラム、バインディング、スナップショットまたはライブメタデータ | 新しい`.mad` | 解析、バインディング、捕捉スキーマ、編集プロファイル診断、生成レイアウト；ライブ捕捉はパスワードソース用に接続 |
| `madql emit` | `.mad` | stdoutまたは`--out`へテキスト | オフライン；プロファイル/形状と正規自己解析；認証情報なし |
| `madql apply` | プログラム、ベース`.mad` | 新しい`.mad` | オフライン；ドキュメント提供スキーマ、編集プロファイル診断、構造検査、任意の`--if-match`；認証情報もバインディングもなし |

`check --for-save`は`saveable`と`saveDiagnostics`を報告し、`checksPerformed`に
`save-profile`を追加します。その保存プロファイルの表現可能性診断は`--snapshot`が供給
された場合のみ評価されます。`--live`でスナップショットなしの場合、`check --for-save`は
スタンドアロン/カタログ検査を実行し、表現可能性を評価せず、`saveable: true`と空の
`saveDiagnostics`を報告します（部分射影プログラムは0で終了します）。`--bindings`も
`--against`もない`check`は`level: "graph"`を報告し、バインディングはあるがカタログが
ない場合は`documentChecks: "pending"`を報告します。スナップショットモードはオフラインで、
認証、`--live`、TLSオプションを拒否します。`--live`と`--snapshot`は相互排他です。
スナップショットは完全で、その`logicalName`が宣言ソースと一致する必要があります。
`logicalName`のない単一ソーススナップショットはプログラムの唯一のソースシンボルを継承
します。`apply`はドキュメントに対して同じプロファイル検査を行い、強制モードはありません。
`--param`と`--params`は`E_UNSUPPORTED`で拒否されます。

---

## 6. シリアライズ、適用、保持

`emit`と`apply`は編集プロファイルのシリアライズ操作です。オフラインで、ソースに接続し
ません。`save`は逆操作で、検査済みプログラムをソース、スキーマ、クエリグラフ、セクション、
生成テーブルレイアウトを持つ新しいドキュメントへ下げます。

### 6.1 正規テキストとemit

`madql emit DOC [--out PATH]`は最初に`MADQL 1;`、最後にLF、BOMなしのUTF-8プログラムを
書きます。`--out PATH`はファイルをアトミックに書き、既存パスを置き換えます。`--out`なし
または`--out -`はstdoutへ書き、`--json`は`--out PATH`が必要で`path`と`bytes`を報告
します（そうでなければ使用法`E_USAGE`）。`emit`はドキュメントだけを読み、更新もキャッシュ
書き込みもしません。

正規規則：

1. ソース宣言が先頭で、ソースシンボルで重複排除され、依存順クエリ間の初出順です。ソースが
   あればその後に空行を置きます。
2. クエリ定義が依存順（消費者より上流クエリが先）で続き、ルートは最後に`ROOT <symbol>;`
   で名指しされます。
3. キーワードは大文字、`SELECT`と`FROM`は2スペース字下げ、クエリごとに1宣言を空行で区切り、
   タブなし、コメントなし。
4. シンボルと識別子は`[A-Za-z_][A-Za-z_0-9]*`に一致しキーワードでなければ裸、それ以外は
   二重引用符と二重化引用符で囲みます。
5. リーフは`QUERY <symbol> ON <source> AS`、正規フィールド順の`SELECT <fields>`、
   `FROM <table> AS <alias>`です。`AS <alias>`は常にemitされます。コンポジションクエリは
   `QUERY <symbol> AS`、`outputIndex`順の出力、`FROM <child> AS <alias>`、各結合
   `INNER|LEFT|RIGHT|FULL JOIN <child> AS <alias> ON <left> = <right>`で、`OUTER`は
   省略されます。
6. 述語は保存順に`AND`で結ばれた`(<left> <op> <right>)`として書かれます。数値に見える
   保存値は引用符なし、それ以外は二重化引用符付きの単一引用符です。現在の`emit`は述語を
   持つ任意のドキュメントで自身の解析検査に失敗します（§6.4）。
7. 単一の順序は`ORDER BY <alias>.<key> ASC|DESC`として書かれ、保存されていなければ順序を
   書きません。
8. `emit`はレイアウトセクション、要素、グループ、ソースエンドポイント、認証情報、
   `sqlSourceText`、その他のメタデータを無視し、グラフだけを書きます。

`emit`は、ドキュメントにクエリがない、リーフがちょうど1つのテーブルでないかリンクを持つ、
コンポジションクエリに入力または出力がない、結合グラフを1つの結合ツリーに還元できない場合に
`E_UNREPRESENTABLE`で失敗し、部分テキストを書きません。生成したテキストが解析できない場合
は`E_INTERNAL`で失敗します。既知のケースは上記の括弧付き述語です。変更されていない
ドキュメントの再emitは決定的で、変更されていないemit済みリーフプログラムの再適用は無操作
です。

### 6.2 Apply

`madql apply PROGRAM --against DOC --out NEW [--if-match SHA256]`：

1. プログラムを解析し、`DOC`をオフラインで開き、ドキュメントからソース記述子と捕捉
   スキーマを導出し（`--bindings`、認証情報、ソース接続なし）、編集プロファイル検査を
   実行します。
2. `--out`が`--against`に等しい（使用法）、`NEW`が存在する（`E_CONFLICT`）、
   `--if-match` SHA-256が入力バイトと一致しない（`E_CONFLICT`）を拒否します。入力はその場で
   変更されません。
3. 各プログラムクエリを保存名で既存クエリと一致させます（無名の単一リーフは位置で一致）。
   一致しないクエリは`E_BINDING`です。
4. 書き込み前に構造的同一性を検査します。リーフの入力数、結合、テーブル名、エイリアス、
   フィールド集合、出力キーが保存リーフと一致する必要があり、そうでなければ
   `E_UNSUPPORTED`です。コンポジションクエリの入力、結合、出力バインドが一致する必要が
   あり、そうでなければ`E_UNSUPPORTED`です。
5. 対象クエリごとに述語と1つのソートを削除・再作成し、既存の`RptqQueryField`行に
   バインドします。クエリ、テーブル、フィールド、リンク、セクション、グループ、ソースは
   削除・再作成しません。
6. `NEW`の隣にステージングされた一時ドキュメントを書き、読み戻し、上書きなしのアトミック
   リネームで公開します。失敗時は`NEW`も`DOC`も変更されません。更新は行わず、新しいファイル
   にキャッシュはありません（その後の`result`は`mad refresh`まで4と`E_NO_RESULT`で終了
   します）。
7. `--json`の成功本文は`path`、`bytes`、`queries`（プログラムのクエリ数）を含み、差分や
   来歴の判断は報告しません。

現在のapplyの制限（検証済み動作）：

- リーフ出力エイリアスは構造的な不一致です。出力キーの変更や追加は`E_UNSUPPORTED`です。
- コンポジションクエリでは、保存出力比較に非出力フィールドを含むすべての子フィールド行が
  含まれます。コンポジションクエリが子出力の一部を省略するemit済みコンポジションを無変更で
  適用すると`E_UNSUPPORTED`で失敗します。すべての子出力が保存キーとともに存在する場合
  （全出力集合をまたぐリネームは、すべてのフィールドが出力のままでキーが一意な場合のみ
  機能します）、無変更のapplyは成功します。
- コンポジションの一部のクエリだけを名指しするプログラムの適用は、そのクエリについて成功し、
  他を変更しません。

### 6.3 保持

`apply`は以下を保持し、ステージング書き込みは決して部分的に更新しません：

- 各クエリのレイアウトセクション、行、要素、タイポグラフィ、ジオメトリ、フィールド
  バインド（`referencesQueryField`同一性が保たれます）；
- すべての`RptqQueryGroup`とそのグループヘッダー/フッターセクション；
- 各ソースの`RptqDatabase`と`RptqDatabaseCredentals`行、エンドポイント、ドライバID、
  ユーザー名ヒント。認証情報はプログラムや出力テキストにコピーされません；
- ドキュメント行、用紙サイズ、メタデータplist、サムネイル、必須機能レコード；
- プログラムが対象にしないすべてのクエリ、および各クエリのID、テーブルエイリアス、ドロップ
  インデックス、リンク、フィールド行、出力キー、出力順；
- 各クエリの`sqlSourceText`。以前に提案された方針と異なり、`apply`はそれを消去も古いと
  マークもせず、来歴変更を報告しません。

フィールド同一性は`(クエリ, クエリテーブル, スキーマフィールド)`です。`apply`はテーブル、
フィールド、リンク、出力バインドの構造変更を拒否するため、プログラム編集によってレイアウト
要素のフィールド参照やグループフィールドを孤立させられません。述語とソートはレイアウトから
参照されません。フィールドを表示するレイアウト要素は、適用された述語またはソート編集を
またいで同じIDとバインドを保ちます。表現可能なリーフドキュメントの無操作`apply`はレイアウト
要素IDを保持し、`diff --scope all --exit-code`は`identical`を報告します。

### 6.4 拒否と表現不可能な形状

| 条件 | コード | サーフェスと動作 |
| --- | --- | --- |
| リーフがちょうど1つのテーブルを読まない、または結合を持つ | `E_UNREPRESENTABLE` | `save`/`apply`検証；`check --for-save`は`--snapshot`時；`emit`も拒否 |
| リーフが捕捉フィールドを省略または重複 | `E_UNREPRESENTABLE` | 欠落フィールドをソート順で列挙；出力を書かない |
| クエリに集約出力 | `E_UNREPRESENTABLE` | レイアウト集約要素を使用 |
| クエリに`GROUP BY` | `E_UNREPRESENTABLE` | レイアウトグループバンドを使用 |
| クエリに2つ以上の順序 | `E_UNREPRESENTABLE` | 保存クエリは1つのソート；出力を書かない |
| 重複する出力キー | `E_SYNTAX` | 編集プロファイル診断；終了6 |
| `SELECT *` | `E_UNSUPPORTED` | パーサー拒否；終了6 |
| `\`を含む文字列リテラル | `E_UNREPRESENTABLE` | ポータブルな述語値は安全に保存できない |
| コンポジション入力エイリアスの重複 | `E_UNREPRESENTABLE` | エイリアスごとに1つの入力テーブル行 |
| コンポジション結合 != 入力 - 1 | `E_UNREPRESENTABLE` | 結合入力ごとに1つの等値 |
| 複数クエリのリーフルート；単一コンポジションクエリ | `E_UNREPRESENTABLE` | ルート形状規則（§5.6） |
| 不明なソース、テーブル、フィールド、クエリ、入力、述語、順序フィールド | `E_BINDING` | 編集検証；スタンドアロンチェッカーは`E_SOURCE`/`E_FIELD`/`E_REFERENCE`/`E_ROOT` |
| 重複クエリシンボルまたはグラフ循環 | `E_SYNTAX` | 編集プロファイル；スタンドアロンは`E_DUPLICATE`/`E_CYCLE` |
| 構造的なapply変更 | `E_UNSUPPORTED` | 入力、結合、テーブル、エイリアス、フィールド、出力バインド；出力なし |
| 一致しないapplyクエリ | `E_BINDING` | クエリの作成も削除もなし |
| クエリなし・複数テーブルリーフ・入力/出力なし・結合不能ツリーのemitドキュメント | `E_UNREPRESENTABLE` | 部分テキストなし |
| 括弧付き述語のemit自己解析失敗 | `E_INTERNAL` | 終了9；部分テキストなし |
| スナップショット欠落、不完全、エンドポイント不一致 | `E_SNAPSHOT` | `save`/`check --for-save`スナップショット検証 |
| スナップショットの論理名が未宣言 | `E_BINDING` | スナップショット検証 |
| 宛先が存在する、または古い`--if-match` | `E_CONFLICT` | 終了7；入力と宛先は未変更 |

その他の現在の実装制限：

- リーフ出力の`AS`エイリアスは`check --for-save`の`--snapshot`と`save`に受け付けられ
  ます（そのスナップショットチェックは`saveable: true`を報告）が、`save`はそれを保存・
  emit・保持しません。保存リーフはスキーマフィールド名を使います。その後`apply`は異なる
  出力キー集合を見て`E_UNSUPPORTED`で拒否します。
- 保存リンク型`EQUI`、`NATURAL`、`CROSS`を持つドキュメントは意図されたプロファイル外です。
  現在の`emit`はそれを黙って`INNER JOIN`としてemitします。
- 保存クエリのソートは保持・emitされますが、ドキュメント更新経路の表示行順はこの仕様で
  保証されません。
- ネイティブSQL入力テキスト（`sqlSourceText`）とレイアウト状態は表現不可能ではありません。
  `emit`はコンパイル済みクエリグラフを読みレイアウトを無視し、`apply`は両方を保持します。
  レポート依存のリーフ射影はプログラムで表現されません。

### 6.5 実例：save -> emit -> applyと拒否

オフラインSQLiteフィクスチャと対応するプログラムを作成します：

```
python3 -I - <<'PY'
import sqlite3, json
db = sqlite3.connect('sales.sqlite3')
db.executescript("CREATE TABLE sales(id INTEGER PRIMARY KEY, region TEXT, amount NUMERIC(12,2));"
                 "INSERT INTO sales VALUES (1,'North',40.00),(2,'South',60.00),(3,'North',20.00);")
db.commit(); db.close()
json.dump({"sales": {"driver": "sqlite3", "file": "sales.sqlite3"}}, open('sources.json', 'w'))
PY
cat > sales.madql <<'EOF'
MADQL 1;
SOURCE sales;
QUERY sales ON sales AS
  SELECT s.id, s.region, s.amount FROM sales AS s ORDER BY s.id ASC;
ROOT sales;
EOF
```

スキーマを捕捉し、完全なsave -> emit -> applyフローを実行します：

```sh
mad sources capture --bindings sources.json --source sales --out sales.schema.json --json
mad check sales.madql --bindings sources.json --snapshot sales.schema.json --for-save --json
mad madql save sales.madql --bindings sources.json --snapshot sales.schema.json --out sales.mad --json
mad madql emit sales.mad --out emitted.madql
mad madql apply emitted.madql --against sales.mad --out applied.mad --json
```

期待される動作：`sources capture`は0で終了し`complete: true`。`check --for-save`（示された
`--snapshot`付き）は0で終了し`saveable: true`と空の`saveDiagnostics`。`save`は0で終了し
`layout: true`、`liveValidation: "pending"`、`outputs: ["amount", "id", "region"]`（ソートされたスキーマ
フィールド名；生成レイアウトのデータフィールドはプログラム順`id`、`region`、`amount`の
まま）。`emitted.madql`は以下を含みます：

```
MADQL 1;
SOURCE sales;

QUERY main ON sales AS
  SELECT s.amount, s.id, s.region
  FROM sales AS s
  ORDER BY s.id ASC;

ROOT main;
```

そのテキストを無変更で適用すると0で終了します。`diff sales.mad applied.mad --scope all
--exit-code`は`identical`を出力し、レイアウトのセクションと要素IDは変わらず、
`mad result applied.mad`は更新まで4と`E_NO_RESULT`で終了します。

次に述語編集を適用します。変更したプログラム（同じフィールド）は：

```
MADQL 1;
SOURCE sales;

QUERY main ON sales AS
  SELECT s.amount, s.id, s.region
  FROM sales AS s
  WHERE s.region = 'North'
  ORDER BY s.amount DESC;

ROOT main;
```

`mad madql apply filtered.madql --against sales.mad --out filtered.mad --json`は0で終了
します。レイアウトIDは保持され、`mad refresh filtered.mad --json`は2行を公開し、
`mad result filtered.mad --json`は列`"sales0"."amount"`、`"sales0"."id"`、
`"sales0"."region"`と行`["40.00", 1, "North"]`、`["20.00", 3, "North"]`を返します。
`mad madql emit filtered.mad --out filtered.madql`は現在拒否されます。終了9、`E_INTERNAL`、
メッセージ`The emitted program does not parse: Expected a name.`、出力ファイルなし（§6.1の
述語括弧の制限）。

検証済みの表現不可能なプログラム（捕捉フィールド`region`の欠落）は：

```
MADQL 1;
SOURCE sales;
QUERY sales ON sales AS
  SELECT s.id, s.amount FROM sales AS s;
ROOT sales;
```

ファイル`bad.madql`のこのプログラムに対し、`check --for-save --bindings sources.json --snapshot sales.schema.json`
と`madql save`はどちらも6で終了します。`check`は`saveable: false`、
`code: "E_UNREPRESENTABLE"`、メッセージ`The query 'sales' does not select every field of
'sales'; missing: region. A stored leaf projects all fields, so a layout element can bind to
any of them.`、`saveDiagnostics`は`query: "sales"`、`field: "region"`、スパンバイト29–34を
持ちます。`bad.mad`は作成されません。`check --for-save --bindings sources.json --live`は保存プロファイル診断を
評価せず、0で終了し`saveable: true`と空の`saveDiagnostics`を報告します。

検証済みの構造編集拒否は変更された出力キーを使います：

```
MADQL 1;
SOURCE sales;

QUERY main ON sales AS
  SELECT s.id AS ident, s.region, s.amount
  FROM sales AS s
  ORDER BY s.id ASC;

ROOT main;
```

`mad madql apply changed.madql --against sales.mad --out changed.mad --json`は6で終了し、
`E_UNSUPPORTED`、メッセージ`Apply cannot change the leaf 'main' fields or output keys; save a
new report instead.`、`changed.mad`を書きません。リーフのテーブルまたはエイリアス変更、
コンポジションの入力/結合/出力バインド変更、コンポジションの結合型変更はすべて同じ
`E_UNSUPPORTED`で失敗します。一致しない`--if-match`は7と`E_CONFLICT`で終了し、出力を
書きません。

編集は再構築ではありません。`save`は検証済みプログラム、バインディング、捕捉スキーマから
ストア割り当てIDと生成テーブルレイアウトを持つ新しいドキュメントを作成します。`apply`は
クエリ同一性、レイアウト、グループ、ソース、メタデータを変えずに既存ドキュメントの述語と
ソートを編集します。ソースエンドポイントや認証情報の変更はCLI/実行時操作でMADQL編集では
ありません。既存ドキュメントのレイアウトを再構築したりスキーマを変更したりすることは
プログラム操作ではありません。

---

## 7. 受け入れコーパス

`Checked-in test`の行は名指しされたチェックイン済みテストが実行します。`Built mad
binary`の行は現在のマスターでビルド済み`mad`バイナリに対して手動検証されたもので、
専用のチェックイン済みプロセスアサーションはまだありません。`Future design`の行は設計
目標で、現在の不足ではありません。

| ケース | カバレッジ | 根拠 |
| --- | --- | --- |
| 2ソースデモプログラム、正確な列と行、JSONエンベロープ | `CLI/Tests/run-cli-tests.sh`（部分文字列チェック）とビルド済み`mad`バイナリ（完全なエンベロープ） | チェックイン済みテスト + 手動検証 |
| パーサー/チェッカー診断：`E_VERSION`、`SELECT *`の`E_UNSUPPORTED`、`E_DUPLICATE`、`E_CYCLE`、`E_ROOT`、`E_FIELD`、グループ化`E_SYNTAX`、UTF-8スパン | `MAD/MADTests/MADQLTests.m` | チェックイン済みテスト |
| 正確な小数`SUM`/`AVG`/`MIN`/`MAX`、宣言スケール、38桁/オーバーフロー/非有限/非整数`E_UNREPRESENTABLE`、NULL集約 | `MAD/MADTests/MADQLTests.m` | チェックイン済みテスト |
| ローカル比較`E_TYPE`、結合一意性警告、独立ソース警告、行上限`E_LIMIT`、ページング | `MAD/MADTests/MADQLTests.m`（行上限、ページング、空でない警告）とビルド済み`mad`バイナリ（`E_TYPE`、警告テキスト） | チェックイン済みテスト + 手動検証 |
| バインディング欠落`E_SOURCE`、不正構文`E_SYNTAX`、ルート`ORDER BY`なしのオフセット`E_UNSUPPORTED` | `CLI/Tests/run-cli-tests.sh` | チェックイン済みテスト |
| `--param`/`--params` `E_UNSUPPORTED` | ビルド済み`mad`バイナリ | 手動検証 |
| 部分リーフ射影を`save`/`check --for-save --snapshot`が`E_UNREPRESENTABLE`で拒否しファイルなし | `CLI/Tests/run-authoring-tests.sh`（`save`）とビルド済み`mad`バイナリ（`check --for-save --snapshot`） | チェックイン済みテスト + 手動検証 |
| `check --for-save`の保存プロファイル診断は`--snapshot`が必要；`--live`は表現可能性を評価しない（部分プログラムは`saveable: true`、空の`saveDiagnostics`を報告） | ビルド済み`mad`バイナリ | 手動検証（専用のチェックイン済みテストなし） |
| 一括`mad describe --query N`のアクティブなコンパイル列 vs. `serve` `describe`の保存エイリアス別テーブル列 | ビルド済み`mad`バイナリ | 手動検証（専用のチェックイン済みテストなし） |
| save、emit、run、無変更applyがレイアウトIDを保持し、`diff`が同一を報告 | `CLI/Tests/run-authoring-tests.sh` | チェックイン済みテスト |
| 古い`--if-match`と既存宛先が`E_CONFLICT`で出力なし | `CLI/Tests/run-authoring-tests.sh`（古いapply、既存save宛先）とビルド済み`mad`バイナリ（既存apply宛先） | チェックイン済みテスト + 手動検証 |
| コンポジションemit（`compose build`から）と構造的な結合型変更を`E_UNSUPPORTED`で拒否し出力なし | `CLI/Tests/run-authoring-tests.sh` | チェックイン済みテスト |
| 集約、`GROUP BY`、複数順序、複数テーブルリーフを`E_UNREPRESENTABLE`で拒否 | ビルド済み`mad`バイナリ | 手動検証 |
| `apply`で述語を編集、更新が行をフィルタ、レイアウトIDは保持 | ビルド済み`mad`バイナリ | 手動検証 |
| 述語を持つドキュメントのemitが`E_INTERNAL`で失敗；リーフ出力エイリアス不保持；子出力の部分集合だけを射影するコンポジションクエリを持つemit済みコンポジションを再適用すると`E_UNSUPPORTED`で失敗 | ビルド済み`mad`バイナリ | 手動検証（現在の制限） |
| リーフエイリアス、自由入力エイリアス、レイアウト/フィールド同一性保持、ソースエンドポイント保持 | ビルド済み`mad`バイナリ | 手動検証 |
| 編集プロファイルによるクエリ作成/削除 | 将来の設計 | §8決定2 |
| 保存された明示的リーフ出力リストと射影モードのオプトイン | 将来の設計 | §8決定1と12 |
| `GROUP BY`/`ORDER BY`のレイアウトグループとセクションへのマッピング | 将来の設計 | §8決定3 |
| パラメータ、型付きリテラル、`NULL`/`IS NULL`、照合順序制御 | 将来の設計 | §8決定6 |
| MADQL周りのレイアウト交換；最終的な統一文法 | 将来の設計 | §8決定8と言語方向 |

編集コーパスは、エンジンがビルドされるLinux、Windows、ネイティブmacOSで同じエンジン
リビジョンで実行されます。解析だけするビルドは適合しません。§6.3が要求するように保存、
emit、適用、再オープン、レイアウト保持を行わなければなりません。

---

## 8. 将来のMADQL方向と未決の決定

この節は将来の設計方向で、現在の不足の説明ではありません。このファイルで説明する実験的な
MADQL 1構文は互換性の約束ではありません。今後の言語はMADQLと呼ばれ、実験的なクエリテキストを
受け入れる必要はありません。実装コードは新しい定義が来るまで、現在の動作と保持保証の参照
であり続けます。

| # | 決定 | 現在の実験的状況 | 将来の方向 |
| --- | --- | --- | --- |
| 1 | リーフ射影 | スタンドアロンは明示的な順序付き出力；編集リーフはすべてのスキーマフィールドをリスト | 保存されたリーフ射影表現、一意キー、安定順序を定義 |
| 2 | 作成とID | `madql save`はストア割り当てIDで新ドキュメント作成；`apply`はクエリ作成/削除不可 | 将来のプログラムがクエリを作成するか既存ドキュメント編集に留まるかを決める |
| 3 | グループ化と表示グループ | スタンドアロンは`GROUP BY`/`ORDER BY`と集約；編集は拒否しレイアウトグループを保持 | セクション作成/削除が安全になってからグループ化をレイアウトグループ/セクションにマッピング |
| 4 | 結合型 | プログラムは`INNER`、`LEFT`、`RIGHT`、`FULL`をサポート；他の保存型はemitで`INNER`に下げる | 保存された`EQUI`/`NATURAL`/`CROSS`を拒否するか明示表現するかを決める |
| 5 | SQL入力来歴 | `apply`は`sqlSourceText`を未変更で保持し何も報告しない | 変更時に消去、古いとマーク、拒否のいずれかを選び結果で報告 |
| 6 | リテラル型付け、NULL、照合順序 | ストアは述語値を文字列で保持；`NULL`/`IS NULL`や照合順序オーバーライドなし | パリティを主張する前に型付きリテラル、NULL、ドライバ別変換規則を固定 |
| 7 | スキーマとカタログ修飾 | 捕捉スキーマはテーブル/フィールド名を保持；点付き名は捕捉名 | 第二の文法を作らず修飾名の綴りを定義 |
| 8 | レイアウト交換 | レイアウトはMADQLにない；別のレイアウトコマンドが存在 | クエリとレイアウトの仕様を分離し、各ラウンドトリップを保護 |
| 9 | ドライバ間等値 | コンポジション比較はローカルSQLite；忠実でない比較は`E_TYPE` | 明示的失敗を維持；黙って変換しない |
| 10 | 言語とドキュメントの命名 | `MADQL 1`プログラムバージョンはエンジンや形式バージョンと独立 | 機械可読契約をバージョン化し未知言語バージョンを`E_VERSION`で拒否 |
| 11 | 公開スキーマサーフェス | スタンドアロンは出力；ドキュメントはアクティブ+必須列 | 安定した公開スキーマと`describe`/`node-result`/exportの報告方法を定義 |
| 12 | 射影モードのオプトイン | 編集リーフは常にレイアウト駆動の全フィールドクエリ | クエリごとのフラグか明示宣言による意図的オプトインと移行を決定 |
| 13 | ソースバインドと認可 | バインドファイルまたは`--against`と別個の認証情報モード；秘密は外に | すべてのインターフェースでバインドと認可をプログラムテキスト外に保つ |
| 14 | ドキュメントなし実行 | 実行者は隔離SQLiteで中間クエリをマテリアライズし型付き結果を返す | 結果意味論やキャッシュ動作を変えずにストリーミングを検討 |
| 15 | `.mad`への保存 | `madql save`は生成テーブルレイアウト付きドキュメントを作成；バインディングとスキーマが必要 | 将来の言語でレイアウト任意またはレイアウト指定の保存を定義 |

---

## 9. 引き継ぎ要約

- **このクエリはどのデータを公開するか？** スタンドアロンプロファイルではプログラムの
  明示的な順序付き出力で、呼び出し元はドキュメントもレイアウトもなしに型付き列、行、
  行数を得ます。編集プロファイルでは、リーフの実行時列はドキュメントのアクティブ+必須
  フィールドで、`node-result`またはノードexportが権威ある読み取りで、`describe`や
  プログラムテキストではありません。コンポジションクエリは順序付き出力キーを公開します。
- **編集と再適用で何が残るか？** `emit`はドキュメントを変更せずに読みます。`apply`は
  クエリID、未対象クエリ、テーブル、エイリアス、フィールド同一性、リンク、出力キーと順序、
  レイアウト要素とバインド、グループとグループセクション、ソース行、エンドポイント、
  認証情報、用紙、サムネイル、メタデータ、`sqlSourceText`を保持して新しいドキュメントを
  書きます。対象クエリの述語と1つのソートを置換し、構造変更は`E_UNSUPPORTED`、拒否された
  編集は何も書かず入力と宛先を未変更にします。新しいドキュメントは更新までキャッシュを
  持ちません。
- **空のディレクトリから作成するには何が必要か？** `madql save`はソースバインディングと
  捕捉スキーマが供給されればプログラムからレポートを作成し、編集可能なテーブルレイアウトを
  生成します。レイアウト作成は別のレイアウトコマンドです。レイアウト交換、レイアウト任意の
  レポート、パラメータ、最終的なMADQL文法は将来の設計のままです（§8）。

---

## 10. 参照

- [`docs/developers/cli.md`](cli.html) — 現在のCLIコマンド、オプション、例、編集プロファイルの
  制限。
- [`docs/developers/cli-spec.md`](cli-spec.html) — コマンド、プロセス、出力、認証情報、
  レイアウト、プラットフォームの契約。
- [`docs/developers/sql-entry.md`](sql-entry.html) — MADQL編集プロファイルが置換に使わない
  独立したSQL入力パーサー/コンパイラ。
- [`docs/developers/data-object.md`](data-object.html) — 定義、スキーマ、結果セット契約；
  アクティブフィールドと単一クエリの事実。
- [Composition Reports](../composition.html) — すべてのノードはレポート；ルートは既定ノード。
- [`docs/developers/data-sources.md`](data-sources.html) — ソース同一性、エンドポイント
  正規化、認証情報バインド。
- `MAD/Source/rptq/store/MADStoreSchema.m` — クエリグラフのエンティティ；編集プロファイルは
  これらの行を保持します。
- `MAD/Source/MADQueryFull.m` — リーフとコンポジションのクエリコンパイラ；
  `MAD/Source/MADQueryActiveQueryFields.m` — アクティブフィールド規則；
  `MAD/Source/MADOperationRefresh.m` — 親がリーフに課す必須フィールド。
- `CLI/Source/Authoring/MADCLIEditingProfile.h`と`.m` — 編集プロファイル診断、save下げ、
  正規emit、apply/保持。
- `CLI/Source/Commands/MADCLIAuthoringCommands.m`と
  `CLI/Source/Commands/MADCLIQueryCommands.m` — `check --for-save`、`madql save|emit|apply`、
  スタンドアロンコマンド登録。
- `MAD/Source/MADQL/` — プログラムパーサー、チェッカー、実行者、結果モデル；
  `MAD/MADTests/MADQLTests.m` — 文法、チェッカー、実行者テスト。
- `CLI/Tests/run-cli-tests.sh`と`CLI/Tests/run-authoring-tests.sh` — スタンドアロンMADQL
  とオーサリング/編集サーフェスのプロセステスト。
