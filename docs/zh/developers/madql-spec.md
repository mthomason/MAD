---
layout: default
title: "MADQL（草稿）"
description: "关于拟议查询定义文本的工作草稿：语法、语义、规范形式与文档保真。"
lang: zh-CN
---

# MADQL（草稿）

**草稿——尚未发布。** 这是供设计评审的候选核心，不是已发布语言，也没有任何
已发布二进制解析它。`MUST` 和 `MUST NOT` 是对声称支持该拟议核心的主机的要求；
`SHOULD` 标记建议，实现若违反必须记录。基线是 `a84df882f` 处的 `master`
（引擎 9.1，构建 `r5260`）。配套文件 [`cli-spec.md`](cli-spec.html) 负责命令、
进程契约、凭据、输出封装和平台适配器；本文件负责程序、其语法、其静态语义、
其规范文本，以及其到文档查询图的映射。MADQL 的任何部分都尚未发布：§2 记录
约束该语言的已实现引擎事实，§2 之外的每条语法和行为规则都是提议。验收示例是
未来测试的规范，不是关于已发布二进制的证据。

---

## 1. MADQL 是什么，不是什么

MADQL 是 `.mad` 文档已经存储的查询图的文本投影。程序表示对该图的一次编辑：
查询读取哪些源、哪些表和上游查询为每个查询提供输入、它们如何联接、应用哪些
筛选器、哪个节点是根，以及（对于组合查询）它发布哪些输出列。它不表示报表
布局、连接端点、凭据、物化行或文档元数据。

| 关注点 | 归属 |
| --- | --- |
| 程序语法、命名空间、规范文本、查询图映射、保真规则 | 本文件 |
| 命令、参数、流、退出状态、JSON 封装、凭据、绑定、布局交换、平台适配器 | [`cli-spec.md`](cli-spec.html) |
| 把一段粘贴的 `SELECT` 转换为一个查询 | [`docs/developers/sql-entry.md`](sql-entry.html) |
| 文档与存储格式、查询行标识、布局行 | [`.mad` 格式规范](../README.html) 与 `MAD/Source/rptq/store/MADStoreSchema.m` |

由此产生三个结论，它们支配本文件的其余部分。

1. **程序只编辑；它不创建文档。** 核心 1 要求一个基础文档，并保留其查询成员
   关系和根标识。创建文档是 CLI 操作。分配新的查询 id 是后续配置（§8）。
2. **程序从不携带机密或端点。** 源声明把一个程序局部符号按存储标识符绑定到
   已有的 `RptqDatabase` 行。它不携带主机、端口、数据库、用户名、密码或连接
   字符串。那些是文档和运行时状态。
3. **程序从不携带布局。** 字段标识、带区、元素及其绑定由编辑保留，而不是由
   编辑表达。布局交换是 CLI 规范的 §7，不是本文件。

### 1.1 两种配置

| 能力 | 初始配置：编辑现有文档 | 目标配置：与布局无关的编辑 |
| --- | --- | --- |
| 基础文档 | 必需；查询成员关系和根属于基础 | 可以创建查询和源 |
| 叶投影 | 布局驱动；写作 `SELECT *` | 显式、有序的叶输出 |
| 组合输出 | 显式 `field AS key` | 显式 `field AS key` |
| 分组与聚合 | 保留，不表达 | 表达并编辑 |
| 布局 | 保留；不表达 | 可以单独编辑 |
| 结果架构 | 取决于文档的布局、链接、分组和消费者 | 由程序定义 |

初始配置就是核心 1。目标配置是长期目标：一个与布局无关的多源查询，可以完全
从文本编辑，而不由报表布局决定其列。显式、有序的叶投影是目标配置的决定性
功能；它仍然开放（§8 中的决定 1），不是假设。

现有 SQL 录入编译器为 `SELECT` 体复用，但不复用其替换查询的策略。SQL 录入
会删除并重建查询，可能使布局引用悬空；MADQL 必须保留字段标识，并拒绝会使
布局、分组或父引用悬空的编辑（见 §6.3）。两者在语法上兼容，在保真上不同。

---

## 2. 文档能表示什么

这一节是规范中无关品味的部分。它记录已实现的存储和编译器；语言是围绕它们
构建的。

### 2.1 查询图

文档存储由 `RptqQuery` 行组成的图。每个查询拥有：

- 零个或多个 `RptqQueryTable` 行，每一行都有一个计算别名，以及一个
  `RptqDatabaseSchemaTable`（该查询 `inDatabase` 中的物理表）或一个
  `upstreamQuery`（另一个报表节点）；
- 每个所包含表的每个架构字段对应一个 `RptqQueryField`；
- 零个或多个 `RptqQueryLinks`（每个一个联接条件：左字段、右字段和一个
  `MADLinkType`）；
- 零个或多个 `RptqQueryPredicate` 行（左侧、比较运算符，以及一个作为字段或
  存储值字符串的右侧；谓词扁平地按 AND 连接）；
- 零个或多个 `RptqQueryGroup` 行（一个字段、一个排序方向、一个权重，以及
  报表的分组页眉/页脚带区）；
- 一个 `sqlSourceText`（最后应用的 SQL 录入文本的来源记录）、`override` 和
  `overrideText`（今天只有调试描述会读取），以及一个 `cachedText` 槽位。

实体和列声明在
[`MADStoreSchema.m:494-586`](https://github.com/mthomason/MAD/blob/master/MAD/Source/rptq/store/MADStoreSchema.m)。联接
类型见 [`MADQueryLinkType.h:12-20`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryLinkType.h)；谓词
运算符见 [`MADPredicateOperator.h:12-19`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADPredicateOperator.h)。

**源查询**（叶）拥有 `inDatabase` 和物理表。**组合查询**拥有查询表，其
`upstreamQuery` 指向另一个查询。两者兼具的查询不在配置内；两者皆无的查询
（空查询）也不在，例外是新建的根在首次输入之前——MADQL 从不会看到它。

### 2.2 查询的输出不是存储的 SELECT 列表

这是决定性的事实，而原草稿的假设正好相反。

- **叶查询没有投影。** 生成的 `SELECT` 是报表的数据元素、聚合元素、条码
  元素、链接和分组所引用的字段集——`MADQueryActiveQueryFields`——加上下游
  消费者需要的字段
  （[`MADQueryActiveQueryFields.m:37-97`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryActiveQueryFields.m)）。
  全字段形式是设计器预览；刷新使用活跃集。列名是生成的
  `"<queryAlias>"."<schemaField>"` 别名——即 SQL 别名，例如
  `Invoice0.InvoiceId`——按该别名排序
  （[`MADQuerySelectExpressionActiveFields.m:32-56`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQuerySelectExpressionActiveFields.m)）。
  `outputKey`/`outputIndex` 列存在于每个字段行上，但叶编译器忽略它们；
  没有叶投影是它遵循的。
- **组合查询确实有输出列表。** 它的 `SELECT` 是
  `orderedOutputFieldsWithError:`：具有非空 `outputKey` 的字段，按
  `outputIndex` 排序，每个都在该键下发出
  （[`MADQueryFull.m:415-480`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryFull.m)）。这是程序
  可以命名输出列的唯一位置。

因此：

- 叶查询写作 `SELECT *`。`*` 表示“叶没有要声明的投影”；它**不是**承诺运行时
  结果拥有每个架构字段。运行时列是图*和*布局的函数。
- 叶投影中的 `AS` 别名在核心 1 中是 `E_UNREPRESENTABLE`。没有地方存储它。
- 组合查询用显式的 `field AS key` 输出写作；顺序就是输出顺序。输出键必须
  非空且唯一。

如果产品需要文本定义的叶投影，那是编译器和存储写入变更：让叶编译器遵循每个
`RptqQueryField` 上现有的 `outputKey`/`outputIndex`。那是 §8 中的决定 1；核心 1
不假设它。

#### 2.2.1 `SELECT *` 是什么意思

在初始的、布局驱动的配置下，`SELECT *` **不是** SQL 的“所有列”。它表示
“该叶不声明投影；由文档决定运行时列”。文档的数据元素、聚合元素、条码元素、
链接、分组和下游消费者提供活跃字段；叶编译器按生成的别名排序。如果它们都不
引用某个字段，该叶就没有活跃字段：刷新会编译一个空 SELECT，并以“Empty query
while using only active fields”失败。全字段形式是设计器预览，不是刷新结果。
因此，没有布局字段且没有链接、分组或下游消费者引用的叶无法产生结果，而不是
返回每个架构列。

在目标的、显式投影的配置下，必须给 `SELECT *` 一个不同的含义，或禁止它。
如果保留，它表示按目标配置定义的一种顺序列出所有已声明输入的所有字段；该
顺序必须在模式发布前规定（例如先输入顺序、后架构顺序，或显式的输出索引）。
如果未定义顺序，则禁止 `*`，程序必须显式列出每个输出。如果禁止，程序显式
列出每个输出。前者更接近 SQL；后者没有歧义。这是决定 1 的一部分。

会误导 SQL 读者的写法：

| 写法 | 它是什么 | 为什么误导 |
| --- | --- | --- |
| `SELECT *`（初始配置） | “没有存储的投影；由布局决定” | SQL 读者期待所有列；没有活跃字段的叶会失败，而不是返回它们 |
| `FROM q21` | 上游查询输入，不是表 | 看起来像表名 |
| `field AS key`（组合） | 输出键绑定，不是表达式别名 | 看起来像 SQL 别名；它设置发布的列名 |
| `WHERE n = 1` | 存储的字符串字面量，规范化为 `'1'` | SQL 读者期待数字类型 |
| `JOIN ... ON a = b` | 图边中的一个等值条件 | SQL 读者期待任意联接谓词 |
| 没有 `GROUP BY` | 分组被保留，不表达 | SQL 读者期待语句中的分组 |

未来像 `SELECT BY LAYOUT`（初始）或 `SELECT OUTPUT ...`（目标）这样的写法会
避免第一行的歧义；核心 1 保留 `SELECT *` 并在此记录它。

### 2.3 表别名是计算出来的，不是声明的

`RptqQueryTable` 存储的别名，对第一个副本是架构表的名称，对后续副本是名称
加一个序号后缀（`Invoice`、`Invoice0`、……）。生成的 SQL 使用单独的
`queryAlias`，它总是携带索引（`Invoice0`、`Invoice1`、……）；MADQL 使用存储
的别名，编译器把它映射到 SQL 别名。SQL 录入解析器接受两种形式，并拒绝
`Invoice AS i`
（[`docs/developers/sql-entry.md`](sql-entry.html) §5）。MADQL 遵循同一规则：
输入的别名是文档计算出的别名。程序可以写出别名，但不能重命名表。自由别名是
`E_UNREPRESENTABLE`。

组合输入没有可计算的架构表别名；它由其 `upstreamQuery` 标识。它的程序符号
是子查询的符号，字段引用是 `<childSymbol>.<outputColumn>`。

### 2.4 联接与谓词

一个链接恰好是一个字段对，生成器为每个链接类型追加 `ON left = right`
（[`MADQueryFull.m:366-380`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryFull.m)）。存储可以
持有 `INNER`、`EQUI`、`NATURAL`、`CROSS`、`LEFT OUTER`、`RIGHT OUTER` 和
`FULL OUTER`；SQL 录入解析器拒绝 `NATURAL` 和 `CROSS`，因为它们的 SQL 形式
不采用该条件。核心 1 支持 `INNER`、`LEFT`、`RIGHT` 和 `FULL`，每个都带一个
`ON`。其他三种不在配置内：程序不得写出它们，包含它们的文档不可表示
（`E_UNREPRESENTABLE`）。

谓词有一个运算符，取自 `=`、`<>`、`>`、`>=`、`<`、`<=`，以及一个作为字段的
左侧。右侧是字段或存储值字符串。所有谓词都按 AND 连接。没有 `OR`、`IN`、
`LIKE`、`BETWEEN`、函数、子查询或 `NOT`。值在存储中是一个字符串；驱动在
生成时引用它。核心 1 接受带引号的字符串或数字作为糖，并把两者都规范化为
单引号字符串，因为存储持有的就是后者。

### 2.5 分组既是定义也是呈现

`RptqQueryGroup` 既是查询级排序键，也是报表分组页眉/页脚带区的拥有者。
SQL 生成器从不发出 `GROUP BY`；分组和聚合是在物化 SQLite 表上计算的。
核心 1 不在程序中表达分组。`emit` 省略它们，`apply` 保留它们，会删除分组的
字段或表的编辑是 `E_BINDING`。后续配置可以增加 `GROUP BY`/`ORDER BY`，并
采用 SQL 录入编译器已有的带区创建语义；那是 §8 中的决定 3。

### 2.6 组合与逐节点报表

组合中的每个节点都是一份完整报表，拥有自己的查询和布局；根是文档的默认
节点，而不是唯一的报表（[组合报表](../composition.html)）。不是根的上游
输入的非根节点仍是一份合法、可查看的报表。程序必须保留这样的节点；它不得因
其位于根的传递闭包之外而拒绝它。这更正了原草稿的 §4.4。

一个节点可以被多个查询消费。一个节点可以以任意有限深度馈送另一个组合节点。
图必须无环。

---

## 3. 程序

### 3.1 示例

示例使用规范符号（`s<sourceID>`、`q<queryID>`），因此它也是合法的 `emit`
输出。源 7 是 SQL Server，表为 `Invoice`；源 9 是 PostgreSQL，表为 `Payment`。
这些 id 仅用于说明。

```
MADQL 1;
SOURCE s7 ID 7;
SOURCE s9 ID 9;
QUERY q21 ID 21 ON s7 AS SELECT * FROM Invoice;
QUERY q22 ID 22 ON s9 AS SELECT * FROM Payment;
QUERY q23 ID 23 AS SELECT q21.InvoiceId AS invoice_id, q22.Amount AS paid FROM q21 LEFT JOIN q22 ON q21.InvoiceId = q22.InvoiceId;
ROOT q23;
```

为便于阅读，下面是带换行的同一程序；`emit` 写出 §6.1 的单行规范形式：

```
MADQL 1;
SOURCE s7 ID 7;
SOURCE s9 ID 9;

QUERY q21 ID 21 ON s7 AS
  SELECT * FROM Invoice;

QUERY q22 ID 22 ON s9 AS
  SELECT * FROM Payment;

QUERY q23 ID 23 AS
  SELECT q21.InvoiceId AS invoice_id, q22.Amount AS paid
  FROM q21
  LEFT JOIN q22 ON q21.InvoiceId = q22.InvoiceId;

ROOT q23;
```

`q21` 和 `q22` 是叶。`q23` 是组合查询：其输入是两个查询符号，其输出是两个
具名列。`q21.InvoiceId` 按架构字段的名称命名叶的输出列（叶生成的别名是
内部的）；`q22.Amount` 同理。如果 `q22` 是组合查询，其输出将是它的
`outputKey`。

数据：Invoice id 为 1、2、3；Payment 行为 `(1, 10)`、`(1, 15)`、`(3, 0)`。
结果是结果包 `(1, 10)`、`(1, 15)`、`(2, NULL)`、`(3, 0)`：两笔付款都保留，
未付款的发票也保留，而 `paid` 列在左联接的右侧可空。这是报表分组、排序或
分页之前的查询结果。

叶自身的运行时列不由该程序指定：`SELECT *` 是 §2.2.1 的布局驱动形式，而不是
SQL 的全列形式，运行时列是报表所选的字段（§2.2）。组合程序引用了其中两个，
这使它们在每个叶生成的 `SELECT` 中成为必需；叶仍可以为其自身布局投影更多
字段。

### 3.2 核心 1 范围

范围内：

- 源、查询 id 和符号、根、源查询与组合查询；
- 叶中的物理表和计算别名；
- 组合查询中的上游查询输入；
- 带一个等值条件的 `INNER`、`LEFT`、`RIGHT` 和 `FULL` 联接；
- 对字段和字符串/数字值的 AND 连接谓词；
- 带名称和顺序的组合输出列；
- 对现有文档的规范 emit 和暂存 apply；
- 保留布局、分组、源、端点、凭据和元数据。

核心 1 范围外，以及原因：

| 构造 | 状态 | 原因 |
| --- | --- | --- |
| 创建或删除查询 | `E_REFERENCE` | 查询成员关系属于基础；分配是后续配置 |
| 核心 1 中的叶投影或别名 | `E_UNREPRESENTABLE` | 叶编译器没有可遵循的存储投影 |
| 与布局无关的叶投影 | 配置之外 | 目标配置；显式有序的叶输出仍由决定 1 决定 |
| 自由表别名（`Invoice AS i`） | `E_UNREPRESENTABLE` | 别名是计算出来的 |
| `GROUP BY`、`ORDER BY`、聚合 | `E_SYNTAX` | 分组拥有报表带区；后续配置 |
| `NATURAL`、`CROSS`、`EQUI` 联接 | 文档中为 `E_UNREPRESENTABLE`；程序中为 `E_SYNTAX` | 生成器的单对形状不适合 |
| `OR`、`IN`、`LIKE`、`BETWEEN`、函数、子查询、`NOT` | `E_SYNTAX` | 谓词模型无法表示 |
| `DISTINCT`、`LIMIT` | `E_SYNTAX` | 未存储；应用拥有其结果上限 |
| 端点、凭据、连接字符串 | 不适用 | CLI 与文档状态 |
| 布局、带区、元素 | 不适用 | CLI 规范 §7 |

---

## 4. 具体语法

EBNF 约定：带引号的终结符；逗号表示序列；`|` 表示选择；`{}` 表示零个或多个；
`[]` 表示可选。起始符号消费整个输入。下面的词法记号是原子的。

```ebnf
program    = "MADQL", version, ";", {source}, query, {query}, "ROOT", symbol, ";" ;
source     = "SOURCE", symbol, "ID", positive, ";" ;
query      = "QUERY", symbol, "ID", positive, ["ON", symbol], "AS", select, ";" ;
select     = "SELECT", projection, "FROM", input, {join}, [where] ;
projection = "*" | output, {",", output} ;
output     = field, "AS", name ;
input      = (tableName | symbol), ["AS", name] ;
join       = joinType, "JOIN", input, "ON", field, "=", field ;
joinType   = "INNER" | "LEFT" ["OUTER"] | "RIGHT" ["OUTER"] | "FULL" ["OUTER"] ;
where      = "WHERE", predicate, {"AND", predicate} ;
predicate  = field, operator, (field | literal) ;
field      = name, ".", name ;
operator   = "=" | "<>" | ">" | ">=" | "<" | "<=" ;
literal    = string | number ;
name       = bare | quoted ;
tableName  = name ;
symbol     = name ;
version    = "1" ;
positive   = decimal, 1..9223372036854775807, no leading zero ;
```

词法规则：

- UTF-8，无 BOM。记号之间：空格、制表符、CR、LF，以及从 `--` 到行尾或文件尾
  的行注释。
- 扫描最长记号。相邻的单词或数字记号需要分隔符。
- `bare` 匹配 `[A-Za-z_][A-Za-z_0-9]*`。关键字是 ASCII、大小写不敏感且保留：
  `MADQL`、`SOURCE`、`QUERY`、`ID`、`ON`、`AS`、`SELECT`、`FROM`、`INNER`、
  `LEFT`、`RIGHT`、`FULL`、`JOIN`、`WHERE`、`AND`、`ROOT`。
- `quoted` 是双引号名称；双写的引号编码一个引号。解码后的名称必须非空，
  且不得包含 NUL、CR 或 LF。裸名称和带引号名称表示精确解码后的 Unicode
  标量值序列；比较区分大小写，不做规范化。
- `string` 是单引号；双写的单引号编码一个引号。解码后的值可以包含除 NUL 外的
  任何标量。`number` 是可选的 `-` 加 ASCII 数字，没有指数，也没有前导零，
  除非值恰好是 `0`。
- 版本不是 `1` 时为 `E_VERSION`。
- 在带引号名称或字符串内部遇到输入结束时为 `E_SYNTAX`。
- 作为裸关键字出现的名称必须加引号。

该语法有意为两种查询共用一个 `projection` 产生式，但语义不同（§5.3）：
`*` 仅在叶中合法；输出列表仅在组合查询中合法。写错一种是
`E_UNREPRESENTABLE`，而不是解析错误，因为文本是格式良好的，拒绝它的是
文档模型。

当查询声明 `ON <source>` 时，`input` 是物理表名；当查询不声明时，它是查询
符号。两个命名空间在一个查询内不重叠。

输入上可选的 `AS <name>` 必须等于输入的计算别名（§2.3）。当它会重复表名时，
`emit` 省略它。不同的别名是 `E_UNREPRESENTABLE`。

---

## 5. 静态语义

### 5.1 命名空间与标识

1. 源符号和查询符号是程序局部的。每个恰好声明一次。源符号和查询符号是
   独立的命名空间；一个源和一个查询可以共享名称。规范符号是
   `s<十进制源 id>` 和 `q<十进制查询 id>`。
2. 源 `ID` 是基础中已有的 `RptqDatabase.identifier`。查询 `ID` 是已有的
   `RptqQuery.identifier`。id 不存在、或 id 属于错误种类的声明是
   `E_REFERENCE`。
3. 程序必须恰好一次声明基础中的每个查询，使用相同的 id 和相同的根。缺失、
   多余、重复或重新编号的查询是 `E_REFERENCE`。这是成员规则。它使针对性
   编辑能够保留不相关的节点。
4. 一个源可以被声明，并被多个叶使用。基础中没有被任何叶使用的源不声明，
   并被保留。
5. 符号不是文档名称。声明 `QUERY q21` 不读写 `RptqQuery.name`；它不是重命名。
   查询的显示名称是文档元数据。

### 5.2 输入与别名

1. 在叶中，每个输入都是查询所声明源的物理表，针对该源捕获的架构解析。表名
   必须与捕获的拼写匹配；带引号的名称精确比较。核心 1 中没有 catalog 或
   schema 限定：带点的名称是一个加引号的表名。
2. 在组合查询中，每个输入都是查询符号，该查询必须存在、不得是查询本身，
   且不得产生环。叶输入和查询输入不能共享一个 `FROM`。
3. 输入别名必须是计算别名：第一个副本用表名，后续副本用名称加一个十进制
  序号后缀，组合输入用子查询符号。重命名的别名是 `E_UNREPRESENTABLE`。
4. 关系别名在一个 `FROM` 内唯一。同一张表的两个副本使用两个不同的计算别名。
5. 每个字段引用都由输入别名限定。引用不在 `FROM` 中的别名是 `E_REFERENCE`；
   字段不在该输入的架构上是 `E_FIELD`。

### 5.3 投影

1. 叶的投影必须是 `*`。它声明叶没有存储的投影；运行时列遵循 §2.2。叶中任何
   显式输出列表都是 `E_UNREPRESENTABLE`。
2. 组合查询的投影必须是非空输出列表。每个输出是
   `<input>.<field> AS <key>`：
   - `<input>` 是 `FROM` 中的输入别名；
   - `<field>` 是该输入输出架构的一个字段——叶子的架构字段名，或组合子节点的
     `outputKey`；
   - `<key>` 非空且在列表中唯一；重复是 `E_DUPLICATE`。
3. 输出顺序是书写顺序，它成为对应 `RptqQueryField` 行上的
   `outputKey`/`outputIndex` 对。只用于联接或谓词的字段不是输出；它作为
   非输出字段留在查询中。
4. 组合查询必须至少有一个输出。零输出的组合查询在核心 1 中没有可表示的
   结果列；它是 `E_UNREPRESENTABLE`，而不是空列表。

### 5.4 联接

1. 一个联接恰好有一个等值条件，`left = right`。每一侧都是字段。恰好一侧属于
   新引入的输入；另一侧属于累积的左侧。联接从左到右求值。
2. 联接类型是 `INNER`、`LEFT`、`RIGHT`、`FULL` 之一。`OUTER` 被接受为
   `LEFT`、`RIGHT` 或 `FULL` 之后的可选词；`emit` 省略它。此集合之外的类型
   在程序中是 `E_SYNTAX`，在文档中是 `E_UNREPRESENTABLE`。
3. 联接图必须无环。回边是 `E_CYCLE`，诊断会指明环中的一个成员。
4. 按构造，每个输入都由 `FROM`/联接链连接；语法没有逗号联接，交叉联接不在
   核心 1 中。

### 5.5 谓词

1. 每个谓词是 `field operator (field | literal)`。字段操作数的解析方式与投影
   字段相同。字面量是字符串或数字；其存储形式是解码后的字符串。
2. 对不在 `FROM` 中的输入字段的谓词是 `E_REFERENCE`。操作数无法忠实比较的
   比较是 `E_TYPE`；核心 1 不定义超出叶驱动自身比较和组合查询 SQLite 物化
   规则之外的跨驱动强制转换。
3. 谓词按书写顺序按 AND 连接。重复谓词不是错误；它们是冗余的，不是错误的。
4. 字面量 `NULL` 不在核心 1 中。与 SQL NULL 的比较没有可表示的谓词；请使用
   字段比较，或省略该筛选器。

### 5.6 根与可达性

1. 恰好需要一个 `ROOT <query symbol>;`。该符号必须命名一个已声明的查询。
2. 在组合中，根 id 必须等于基础存储的根 id；不同的根是 `E_ROOT`。在普通
   报表中没有存储的 `RptqDocument.rootQuery`：其单一默认查询就是程序的报表
   根。`emit` 命名该查询，`apply` 保留无根的存储状态；在普通报表上创建根行
   是 `E_ROOT`，而不是兼容性修复。
3. 不是根上游的查询仍然合法：组合可以包含根不消费的叶报表，该报表可独立
   查看（§2.6）。程序像声明任何其他查询一样声明它。
4. 图必须无环。一个查询可以馈送多个消费者。一个消费者可以消费多个输入。

### 5.7 离线检查与绑定检查

1. 语法、符号命名空间、重复声明、输出名称唯一性、别名语法和依赖图无需文档
   即可检查（`check PROGRAM`）。
2. 计算别名匹配、源架构解析、源/查询 id 存在性、成员关系、根标识、叶可表示
   性、输出字段存在性，以及布局/分组/父绑定保真需要基础（`check --against
   BASE` 和 `apply`）。
3. 两种模式都不连接源。物理字段检查使用捕获的架构，而不是实时服务器。没有
   基础的 `check PROGRAM` 报告 `documentChecks: "pending"`。
4. `apply` 执行与绑定 `check` 相同的检查；核心 1 中没有单独的“force”模式。

---

## 6. 序列化、apply 与保真

### 6.1 规范文本

`emit BASE` 写出一个 UTF-8 程序，`MADQL 1;` 在最前，末尾一个 LF，无 BOM。
它写出：

1. 按源 id 升序的源声明；
2. 按查询 id 升序的查询定义；
3. `ROOT q<id>;`。

格式规则：

- 关键字大写；记号之间一个 ASCII 空格；逗号后跟一个空格；`.` 周围无填充；
  无制表符；每行一个声明。
- 规范符号是 `s<sourceID>` 和 `q<queryID>`，始终为裸形式。
- 表、字段或输出名称在匹配 `[A-Za-z_][A-Za-z_0-9]*` 且不是关键字时为裸形式；
  否则为双引号形式，双写引号。
- 谓词值始终是单引号字符串，即使它看起来像数字。这是可存储形式；程序可以
  写数字，`apply` 存储其十进制文本。
- 叶是 `SELECT * FROM <table> [AS <computed alias>] ...`；当别名等于表名时
  省略 `AS`。
- 组合输入是 `FROM q<childID>`；字段是 `q<childID>.<name>`。
- 联接是 `LEFT JOIN <input> ON <left> = <right>`。内联接写作 `INNER`；
  省略 `OUTER`。
- `WHERE` 子句是 `WHERE <predicate> AND <predicate> ...`，按存储顺序。
- 输入中忽略注释，且从不发出。
- 如果任何查询无法表示，`emit` 以 `E_UNREPRESENTABLE` 失败，且不写出部分
  文本。

发出后再 `apply` 必须重现查询 id、表别名和序号后缀、链接类型和字段对、谓词
及其存储值、输出键和顺序、根 id，以及每个不是根上游的查询。重新发出成功
应用的程序必须逐字节相同。

### 6.2 Apply 是暂存的文档编辑

`apply PROGRAM --against BASE --out NEW`：

1. 解析并检查程序，然后对照 `BASE` 检查它（§5.7）。
2. 把 `BASE` 复制到目标文件系统上的暂存目录。
3. 对暂存存储应用图编辑，使用查询设计器和 `serve` 所用的同一批工厂
   （`newQueryTableForSchemaTable:`、`newQueryLinksWithLeftField:`、
   `newQueryPredicateFactory…`、分组和输出辅助方法）。它不使用 SQL 录入编译器
   的删除并重建式替换。
4. 保存、重新打开暂存文档，并验证 id、边、输出和幸存的绑定。
5. 用不替换的原子重命名发布 `NEW`；任何失败时，`NEW` 未受影响。

命令契约、暂存和退出码见 [`cli-spec.md`](cli-spec.html) §5.4。`apply` 不刷新。
新路径没有缓存，也没有凭据绑定。

### 6.3 保真

在格式允许的地方，Apply 必须逐字节保留：

- 每个查询的布局带区、行、元素、排版、几何和字段绑定；
- 每个 `RptqQueryGroup` 及其分组页眉/页脚带区；
- 每个源的 `RptqDatabase` 和 `RptqDatabaseCredentals` 行、端点、驱动 id 和
  用户名提示；
- 文档行、纸张尺寸、元数据 plist、缩略图和所需能力记录；
- 当程序不改变某查询的图时，该查询的 `sqlSourceText`；
- 每个不是根上游的查询。

字段标识是 `(query, query table, schema field)`。保留表和字段的编辑会保留
`RptqQueryField` 行，因此布局元素的 `referencesQueryField` 保持有效。保留其
键和字段的组合输出保留其输出行；重命名输出会在同一字段行上改变键，而解析
共享架构字段的父节点会跟随新键。移除输出本身则不同：需要该列的消费者不再
拥有它。

当编辑会使任何保留的引用悬空时，Apply 必须以 `E_BINDING` 拒绝整个编辑：

- 布局元素的 `referencesQueryField`，其表或字段将被移除；
- 分组的字段或其带区；
- 组合父节点对某个子字段的引用，该字段将不再是输出；
- 同一节点上的布局元素所显示的某个输出，若该输出被移除。

不会写入任何部分内容：基础和目标均未改变。

`sqlSourceText` 是来源记录，不是语义。SQL 录入查询从其编译后的图发出；输入的
文本不是程序的一部分。核心 1 应在程序改变某查询的图时清除该查询的
`sqlSourceText`，并必须在程序不改变某查询时保留它；apply 结果必须报告发生了
哪一种。§8 中的决定 5 记录了另一种做法（保留陈旧文本并标记为陈旧）和建议。

### 6.4 什么是不可表示的

核心 1 无法重现的文档状态在 `emit` 时是 `E_UNREPRESENTABLE`。它不得被静默
丢弃或近似：

- 同时拥有源数据库和上游输入、或两者皆无的查询；
- 联接类型为 `EQUI`、`NATURAL` 或 `CROSS` 的查询；
- 字段引用无法解析为恰好一个架构字段的查询；
- 具有重复或空 `outputKey`，或输出顺序不连续且无法重建的组合查询；
- `override` 或 `overrideText` 会被未来编译器读取的查询（今天不是；今天它
  作为元数据保留）；
- 存储修订新于引擎可读取版本的文档，它会更早地以容器/文档错误失败。

原生 SQL 录入文本和依赖报表的投影**不是**不可表示的。它们分别是来源记录和
布局；MADQL 读取的是编译后的图，布局被保留。这更正了原草稿的 L08 及其
“原生 SQL 录入”规则。

---

## 7. 验收语料库

下面的 id 是稳定的测试名称。每一行命名一个变更或 fixture 以及可观察结果。
`L01`–`L12` 修订原语料库；`L13`–`L21` 增加评审发现缺失的用例。

| ID | 变更或 fixture | 可观察结果 |
| --- | --- | --- |
| L01 | 在 §3.1 的行上运行 §3.1 示例 | 有序架构 `invoice_id, paid` 和四行结果包 `(1,10) (1,15) (2,NULL) (3,0)` |
| L02 | 在 `q21`/`q22` 之前声明 `q23` | 相同的图和结果；前向引用合法 |
| L03 | 一个添加第四个查询的程序，该查询消费 `q23` 和 `q22`，并将其设为根 | 核心 1 下为 `E_REFERENCE`（成员关系属于基础）；同一用例是 §8 中创建配置的第一个测试 |
| L04 | 把组合 `FROM` 改为未声明的查询符号 | 该输入上为 `E_REFERENCE` |
| L05 | 引入回边 | `E_CYCLE`；诊断指明一个环成员 |
| L06 | 重复输出键、查询 id 或查询符号 | 第二次定义上为 `E_DUPLICATE` |
| L07 | 拼错投影的源字段 | `E_FIELD`，带查询和字段位置 |
| L08 | 发出一个查询通过 SQL 录入构建的文档 | 从编译后的图发出；断言 §6.3 的 `sqlSourceText` 策略；不因来源记录而报 `E_UNREPRESENTABLE` |
| L09 | 对每个节点带布局的可表示图执行 emit/apply/emit | 相同的规范字节；每个布局、字段绑定和分组不变 |
| L10 | 移除父节点或同一节点上的布局仍在使用的输出 | `E_BINDING`；基础和目标均未改变 |
| L11 | 源字段命名为 `Order`、`a.b` 和 `a"b` | 带引号名称在往返后保留 |
| L12 | 单一 SQLite 源、一个叶、无联接、无存储的根行 | `emit` 把默认查询命名为 `ROOT`；apply 保留普通（无根）报表及其布局 |
| L13 | 在叶上使用 `SELECT i.Id AS x` | `E_UNREPRESENTABLE`；叶没有投影 |
| L14 | `FROM Invoice AS i`（自由别名） | `E_UNREPRESENTABLE`；别名是计算出来的 |
| L15 | 谓词 `WHERE Invoice.City = 'London'` 以及包含引号的值 | 往返逐字节保留运算符和解码后的值 |
| L16 | 具有 `CROSS`、`NATURAL` 或 `EQUI` 链接的文档 | `emit` 给出 `E_UNREPRESENTABLE`；写出其中之一的程序给出 `E_SYNTAX` |
| L17 | 分组报表在不带 `GROUP BY` 的情况下发出；apply 使其分组带区不变；移除分组字段 | 规范文本省略该分组；带区保留；移除是 `E_BINDING` |
| L18 | 应用查询编辑并重新打开 | `document-info` 显示相同的驱动、端点和用户名提示；文档中任何地方都不出现凭据 |
| L19 | 更改根 id | `E_ROOT`；什么都不写入 |
| L20 | 省略一个基础查询、添加新查询或重新编号一个查询 | `E_REFERENCE`；成员关系精确 |
| L21 | 一个根不消费的非根叶 | 合法；emit 声明它，apply 保留它及其布局 |
| L22 | 初始配置下一个没有活跃字段的叶 | `emit` 写出 `SELECT *`；刷新以“Empty query while using only active fields”失败；不发明任何列 |
| L23 | 目标配置下一个带显式有序输出的叶 | 核心 1 以配置之外拒绝它；当决定 1 选择显式投影模式时，它是第一个测试 |

语料库在 Linux、Windows、原生 macOS 以及 iOS 动作存在时的同一引擎修订上
运行。只解析的构建不一致：它必须 apply、保存、重新打开并保留布局（§6.3）。
平台矩阵和已安装二进制检查见 [`cli-spec.md`](cli-spec.html) §8.3。

---

## 8. 在把语言称为 1.0 之前要做的决定

这些是真正的产品决定，不是措辞。每一项都列出备选方案和建议；由维护者决定。

1. **叶的投影。** (a) 为初始配置保留布局驱动的 SELECT 和 `SELECT *`（无存储
   变更；核心 1）。在此模式下，`SELECT *` 表示“没有存储的投影；由布局决定”，
   而没有活跃字段的叶会失败，而不是返回所有列。(b) 为目标配置让叶编译器遵循
   每个字段上现有的 `outputKey`/`outputIndex`，使叶可以声明一个有序的、
   与布局无关的投影（无新列；编译器和存储写入变更）。在 (b) 下，`SELECT *`
   应表示按文档顺序列出所有已声明输入字段，或为了显式输出而禁止它。
   **建议：** 1.0 用 (a)；当无头调用者必须在不编写布局的情况下定义叶的列时，
   再重新考虑 (b)。这是草稿中最大的单一约束，而且 `SELECT *` 的拼写在两种
   模式之间改变了含义。
2. **创建与 id 分配。** 核心 1 禁止新查询和新源。添加节点需要查询 id、默认
   布局，可能还需要一个源。**建议：** 单独的创建配置，只添加查询；源仍是
   CLI/`serve` 操作，因为它们需要实时连接和架构导入。
3. **分组与呈现分组。** 核心 1 保留分组。后续配置可以增加 `GROUP BY`/
   `ORDER BY`，映射到 `RptqQueryGroup`，并像 SQL 录入编译器那样创建分组带区。
   **建议：** 在 apply 路径能够创建和删除带区而不使元素悬空之后加入它。
4. **联接类型。** 核心 1 支持 `INNER`、`LEFT`、`RIGHT`、`FULL`。`NATURAL`、
   `CROSS` 和 `EQUI` 存在于存储中，但不在生成器的单对形状中。**建议：** 不
   包含它们；包含它们的文档是 `E_UNREPRESENTABLE`，而不是被近似。
5. **SQL 录入来源记录。** 当其查询的图改变时清除 `sqlSourceText`，保留它并
   标记为陈旧，或拒绝编辑。**建议：** 变更时清除，无操作时保留，并在 apply
   结果中报告。另一种做法会让 UI 的“As entered”标签声称一条不再编译到图的
   语句。
6. **字面量类型、NULL 与排序规则。** 存储把谓词值保存为字符串，驱动引用
   它们。核心 1 没有 `NULL`、没有 `IS NULL`、没有排序规则覆盖。**建议：**
   保持该边界，并在声称跨驱动数据对等之前按驱动钉住类型/强制转换向量。
7. **Schema 与 catalog 限定。** 捕获的架构有表和字段名称，没有 catalog/schema
   层级。核心 1 把带点名称视为一个带引号名称。需要 `schema.table` 或
   `catalog.schema.table` 的驱动必须要么把限定名称捕获为表名，要么等待
   限定名称配置。**建议：** 捕获限定拼写；不要发明第二套名称语法。
8. **布局交换。** 布局不在 MADQL 中。CLI 规范的 §7 提议声明式布局文档。
   **建议：** 保持查询规范和布局规范分离；布局往返仍必须保护查询，反之亦然。
9. **跨驱动相等。** 组合联接比较物化的 SQLite 值；叶比较遵循其驱动。当等值
   条件无法忠实表示时，核心 1 以 `E_TYPE` 失败。**建议：** 保留该失败；不要
   静默强制转换。
10. **语言与文档命名。** `MADQL 1` 是程序版本；文档格式和存储修订是独立的。
    未来的语言版本必须被 `1` 解析器以 `E_VERSION` 拒绝，并由 `madqlVersions`
    公布（[`cli-spec.md`](cli-spec.html) §2）。不要复用引擎或格式版本号作为
    语言版本。

---

## 9. 参考资料

- [`docs/developers/sql-entry.md`](sql-entry.html)——本草稿复用并扩展的解析器、
  求解器、编译器、支持的子集和原子 apply。
- [`docs/developers/data-object.md`](data-object.html)——定义、架构和结果集
  契约；§3 记录活跃字段和单查询事实。
- [组合报表](../composition.html)——逐节点模型。查询作用域布局、describe、
  node-result 和导出契约见内部记录
  `docs/project/design/MAD_COMPOSITION_NODE_VIEW.md` §3.3-3.4b。
- [`docs/developers/data-sources.md`](data-sources.html)——源标识、
  端点规范化和 CLI 规范采用的无人值守凭据绑定。
- [`cli-spec.md`](cli-spec.html)——命令、进程、输出、凭据、布局和平台契约。
- `MAD/Source/rptq/store/MADStoreSchema.m:494-586`——查询图实体；
  `MAD/Source/MADQueryFull.m:245-480`——叶和组合编译器；
  `MAD/Source/MADQueryActiveQueryFields.m:37-97`——活跃字段规则。
