---
layout: default
title: "MADQL（已实现的 Stage 1 子集）"
description: "已发布的独立查询文本、其语法、语义，以及拟议的现有文档编辑配置。"
lang: zh-CN
---

# MADQL（已实现的 Stage 1 子集）

**已实现的 Stage 1 子集，外加一个拟议的编辑配置。** 已发布的 `mad` 二进制会解析并
执行 §0.1 和 §0.1.1 中的独立语言，作用于调用者绑定的源。§1.1 和 §2-§6 中的现有
文档配置——`madql emit`、`madql apply` 以及把程序保存到 `.mad`——仍是拟议的，
任何阶段都未实现。`MUST` 和 `MUST NOT` 是对声称实现该核心的主机的要求；`SHOULD`
标记建议，实现若违反必须记录。Stage 1 的实现记录位于内部设计树中；配套文件
[`cli-spec.md`](cli-spec.html) 负责命令、进程契约、凭据、输出封装和平台适配器；
本文件负责程序、其语法、其静态语义、其规范文本，以及其到文档查询图的映射。
编辑配置的验收示例是未来工作的规范；§0.1 中的示例由 Stage 1 进程测试执行。

---

## 0. 已实现的独立契约

MADQL 是一种独立的关系查询语言，作用于具名、已配置的数据源。给定源
绑定和授权，作者可以引用可访问的关系，定义新的联接和中间查询，并执行程序以
获得一个表格结果。`.mad` 文档、预先存在的报表图和报表布局都是可选的：编写或
运行 MADQL 程序都不需要其中任何一个。

程序为其源命名；调用者把每个名称绑定到一个已配置的数据源，并提供授权。凭据
从不出现于程序中。程序的显式输出，而不是报表布局，决定结果列。`.mad` 可以
通过 `mad run --against DOC` 可选地提供源绑定；它不是运行所必需的。

### 0.1 示例：两个数据库系统，无报表（已实现）

下面的程序就是 `mad demo` 写出的程序，Stage 1 进程测试会执行它。这里的 `billing`
和 `ledger` 是 SQLite 文件，因此示例可以离线运行；只要更改 `sources.json`，同一
程序就能绑定到 MySQL、PostgreSQL 或 SQL Server：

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

每个叶都有一个显式输出列表；组合查询读取叶的输出键。调用者绑定这些名称：

```json
{"billing":{"driver":"sqlite3","file":"billing.sqlite3"},
 "ledger":{"driver":"sqlite3","file":"ledger.sqlite3"}}
```

然后运行：

```sh
mad run balance.madql --bindings sources.json --format json
```

给定 Invoice 行 `(1, 40)`、`(2, 60)`，以及 Payment 行 `(1, 10)`、`(1, 15)`，有序列
是 `invoice_id`、`total`、`amount`，行是 `(1, "40.00", "10.00")`、
`(1, "40.00", "15.00")`、`(2, "60.00", NULL)`：

```json
{"ok":true,"command":"run","commandContractVersion":1,
 "columns":[{"key":"invoice_id","type":"Integer"},
            {"key":"total","type":"String"},
            {"key":"amount","type":"String"}],
 "rows":[[1,"40.00","10.00"],[1,"40.00","15.00"],[2,"60.00",null]],
 "rowCount":3}
```

CLI 负责结果封装和命令契约（[`cli-spec.md`](cli-spec.html)）。语言固定下来的是
契约：源名称在文本之外绑定，凭据在文本之外，而程序的输出决定列。

### 0.1.1 已实现的语法

Stage 1 解析器接受以下语法；其之外的构造会产生诊断，而不是被静默近似。

```ebnf
program    = "MADQL", "1", ";", {source}, query, {query}, "ROOT", name, ";" ;
source     = "SOURCE", name, ";" ;
query      = "QUERY", name, ["ON", name], "AS", "SELECT", output, {",", output},
             "FROM", input, {join}, ["WHERE", predicate, {"AND", predicate}],
             ["GROUP", "BY", field, {",", field}],
             ["ORDER", "BY", ordering, {",", ordering}], ";" ;
output     = field | aggregate, ["AS", name] ;
aggregate  = ("COUNT", "(", ("*" | field), ")")
           | ("SUM" | "MIN" | "MAX" | "AVG"), "(", field, ")" ;
input      = name, ["AS", name] ;
join       = ("INNER" | "LEFT" | "RIGHT" | "FULL"), ["OUTER"], "JOIN", input, "ON", field, "=", field ;
predicate  = field, ("=" | "<>" | ">" | ">=" | "<" | "<="), (field | string | number) ;
ordering   = field, ["ASC" | "DESC"] ;
field      = name, ".", name ;
name       = bare | quoted ;
```

规则：

- UTF-8，无 BOM。空格、制表符、CR、LF，以及从 `--` 到行尾的行注释分隔记号。
- 关键字是 ASCII、大小写不敏感且保留：`MADQL`、`SOURCE`、`QUERY`、`ON`、
  `AS`、`SELECT`、`FROM`、`INNER`、`LEFT`、`RIGHT`、`FULL`、`OUTER`、`JOIN`、`WHERE`、
  `AND`、`GROUP`、`BY`、`ORDER`、`ASC`、`DESC`、`ROOT`、`COUNT`、`SUM`、`MIN`、`MAX`、
  `AVG`。作为名称使用的保留字必须加双引号。
- `bare` 匹配 `[A-Za-z_][A-Za-z_0-9]*`。双引号名称中的内嵌引号写两次，
  表示精确解码后的标量序列；比较区分大小写。
- `string` 是单引号，内嵌引号写两次。`number` 是可选的 `-` 加 ASCII 数字，
  没有指数。
- 带 `ON` 的查询是叶：其输入是该源的物理表，`field` 命名表别名和架构字段。
  不带 `ON` 的查询是组合查询：其输入是查询符号，`field` 命名子输出键。
- 输出的键是显式的 `AS` 名称；省略 `AS` 时则是字段名。输出是字段或五种聚合之一；
  任意表达式不是输出。
- 叶可以联接其源的多个表；组合查询联接物化的子输出。每个联接恰好有一个
  等值条件，从左到右求值。
- 谓词按 AND 连接，把字段与字段、字符串或数字比较。
- 同时混合聚合和非聚合输出的查询必须对每个非聚合输出分组；没有聚合的
  `GROUP BY` 是错误。`ORDER BY` 命名作用域内的字段；在聚合查询中它必须被分组
  或是输出。
- `ROOT` 命名返回的查询。每个声明的查询都会被检查，包括根闭包之外的节点。
- `SELECT *`、任意表达式、`OR`、`IN`、`LIKE`、`BETWEEN`、`DISTINCT`、`LIMIT`、
  参数和子查询不在语法中。

`COUNT(*)` 统计行数。`SUM` 和 `AVG` 返回精确小数，`MIN` 和 `MAX` 保留操作数的
种类，`COUNT` 返回整数。聚合和分组在输入物化之后用精确十进制算术在本地求值。

**本地比较语义。** 组合联接或谓词比较物化的 SQLite 值。文本相等是精确的 Unicode
码点相等（SQLite `BINARY`），与源排序规则无关。两个操作数必须同为整数/布尔，
或同为文本/日期/时间/时间戳；精确小数或浮点操作数是 `E_TYPE`，因为 SQLite 无法
无损比较它，不兼容的种类同样是 `E_TYPE`。叶联接或谓词则遵循其源驱动的比较。

语言诊断使用 `E_SYNTAX`、`E_VERSION`、`E_DUPLICATE`、`E_REFERENCE`、`E_FIELD`、
`E_TYPE`、`E_CYCLE`、`E_ROOT`、`E_BINDING`、`E_SOURCE`、`E_CREDENTIAL`、
`E_UNREPRESENTABLE`、`E_UNSUPPORTED` 和 `E_LIMIT`；输入和输出失败使用
`E_INPUT` 和 `E_OUTPUT`。语法或语义诊断在已知时携带一个从零开始、末端不含的
UTF-8 跨度。

### 0.2 与布局无关的投影已在独立程序中实现

独立配置实现了与布局无关的投影：查询的显式输出列表，而不是报表布局，决定它
暴露什么。叶恰好按其输出键、按顺序暴露其列出的字段；组合查询暴露其有序输出。
仅用于联接、筛选或分组的字段会在内部读取，但不属于公共结果。不接受
`SELECT *`。

现有文档编辑配置（§1.1、§2-§6）仍从文档布局推导叶的字段，其投影表示——显式
输出是复用 `outputKey`/`outputIndex`、引入新的投影实体，还是采用逐查询模式——
仍是设计决定。§2.2.5 给出这些设计，§8 给出开放选择。

### 0.3 设计意图与历史

第一版提案（在引擎评审之前）从一个干净的关系模型开始：每个查询——无论叶还是
组合——都有一个具名、有序的输出架构；叶是一个带显式投影和别名的 `SELECT`；
组合查询读取其他节点的输出。已实现的引擎不为叶存储这些。改写保留了图编辑和
保真意图，并把叶投影移入目标配置。Stage 1 为独立程序实现了该目标：一个
作用于已配置源的查询，带有与布局无关的投影。

| 能力 | 状态 | 原因 |
| --- | --- | --- |
| 显式的叶投影和别名 | **已实现**（针对独立程序）；编辑配置仍开放 | 结果架构来自程序，而不是布局 |
| 每个查询都有有序输出架构 | **已实现**（针对独立叶和组合查询） | 输出列表就是结果架构 |
| 独立源绑定 | **已实现**（`--bindings`/`--against`） | 程序为源命名；调用者把它们绑定到已配置源 |
| 谓词 | **已实现**（扁平 AND 比较） | 谓词模型支持扁平的 AND 比较 |
| 分组与排序 | **已实现**（在独立程序中）；编辑配置保留分组 | 分组还拥有报表带区；编辑仍存在布局耦合 |
| 创建与 id 分配 | 独立文本为查询命名；保存到 `.mad` 推迟 | 编辑配置要求存储 id；目标不要求 |
| 原生 SQL 录入文本 | 不是语义输入；来源记录保留 | 编译后的图就是查询；`sqlSourceText` 是来源记录 |
| 根闭包之外的节点 | **已实现**（在独立程序中） | 组合中的每个节点都是一份报表 |
| 布局交换 | 单独处理（CLI 规范 §7） | 布局不是查询文本 |

长期目标不变：定义一个无需报表布局就能理解和使用的多源查询。Stage 1 在独立
配置中交付了它；§1.1 和决定 1 承载剩余的编辑配置选择。

---

## 1. MADQL 是什么，不是什么

MADQL 有两种运行配置。**独立配置**（§0）已实现：程序定义自己的查询，源名称由
调用者绑定到已配置的数据源，显式输出决定结果；不需要 `.mad`、报表图或布局。
**现有文档编辑配置**（§1.1、§2–§6）是拟议的：程序将是 `.mad` 已存储的查询图的
文本投影，编辑该图，保留文档的查询成员关系和根，解析存储标识符，并保留布局
及其周围状态。没有任何 Stage 1 命令实现 `emit`、`apply` 或 `save`。

| 关注点 | 归属 |
| --- | --- |
| 目标语法、源引用、投影、静态语义、规范文本、结果形状 | 本文件 |
| 独立运行、源绑定、授权、凭据、输出封装、`emit`/`apply` 命令 | [`cli-spec.md`](cli-spec.html) |
| 现有文档配置的查询图映射与保真规则 | 本文件 |
| 把一段粘贴的 `SELECT` 转换为一个查询 | [`docs/developers/sql-entry.md`](sql-entry.html) |
| 文档与存储格式、查询行标识、布局行 | [`.mad` 格式规范](../README.html) 与 `MAD/Source/rptq/store/MADStoreSchema.m` |

三种规则在两种配置中都成立：

1. **程序中没有机密或端点。** 在目标中，调用者把一个逻辑源名称绑定到一个
   已配置源，并提供授权。在编辑配置中，源声明按存储标识符绑定到已有的
   `RptqDatabase` 行。程序从不携带主机、端口、数据库、用户名、密码或连接
   字符串。
2. **程序中没有布局。** 目标完全没有布局。编辑配置保留文档的布局，但不表达
   它；布局交换是 CLI 规范的 §7。
3. **输出是程序的事。** 独立配置要求显式输出，且它们决定列。拟议的编辑配置
   将从文档的布局、链接、分组和消费者推导叶的字段；未来的实现必须保留该
   行为。

编辑配置还固定查询成员关系和根标识，使用存储标识符，并保留布局、分组、源和
元数据。那些规则只适用于该配置；它们不约束目标。

### 1.1 两种配置

| 能力 | 独立配置（已实现） | 编辑配置（拟议） |
| --- | --- | --- |
| 基础文档 | 可选；不要求 | 必需；查询成员关系和根属于基础 |
| 源绑定 | 调用者把逻辑名称绑定到已配置源 | `SOURCE ... ID` 绑定已有的 `RptqDatabase` 行 |
| 授权 | 调用者在文本之外提供凭据 | 调用者在刷新时提供凭据；文档中无机密 |
| 存储标识符 | 程序中没有 | 查询、源和字段的存储 id 就是标识 |
| 叶投影 | 显式、有序输出（**已实现**） | 布局驱动的活跃字段；写作 `SELECT *` |
| 组合输出 | 显式、有序输出 | 显式 `field AS key` |
| 分组与聚合 | `GROUP BY` 和聚合（**已实现**） | 保留，不表达 |
| 布局 | 不要求 | 保留；不表达 |
| 结果架构 | 由程序定义 | 取决于布局、链接、分组和消费者 |
| 公共架构 | 仅输出；私有字段不可寻址 | 整个活跃加必需的结果 |
| 联接键 | 输出，或声明的隐藏键（开放设计） | 父节点所需的任何架构字段 |
| 持久化 | 文本；保存到 `.mad` 是未来能力 | 编辑现有 `.mad` |

独立配置在 Stage 1 中实现。编辑配置，包括其投影表示和迁移路径，仍是拟议的
（§0.2、§8）。

现有 SQL 录入编译器为编辑配置中的 `SELECT` 体复用，但不复用它替换查询的策略。
SQL 录入会删除并重建查询，可能使布局引用悬空；编辑配置必须保留字段标识，并
拒绝会使布局、分组或父引用悬空的编辑（见 §6.3）。目标的编译器可以共享体
解析器，但其输出和源绑定语义是它自己的。

---

## 2. 现有文档配置能表示什么

这一节记录拟议编辑配置必须保留的已实现存储和编译器。已实现的独立配置复用
相同的引擎原语，但不使用该文档模型。本节中的任何内容都不构成对独立语言的
约束。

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

如果编辑产品需要文本定义的叶投影，那是编译器和存储写入变更：让叶编译器遵循每个
`RptqQueryField` 上现有的 `outputKey`/`outputIndex`。独立配置已经使用显式输出；
编辑配置则不使用。

#### 2.2.1 `SELECT *` 是什么意思

在初始的、布局驱动的配置下，`SELECT *` **不是** SQL 的“所有列”。它表示
“该叶不声明投影；由文档决定运行时列”。文档的数据元素、聚合元素、条码元素、
链接、分组和下游消费者提供活跃字段；叶编译器按生成的别名排序。如果它们都不
引用某个字段，该叶就没有活跃字段：刷新会编译一个空 SELECT，并以“Empty query
while using only active fields”失败。全字段形式是设计器预览，不是刷新结果。
因此，没有布局字段且没有链接、分组或下游消费者引用的叶无法产生结果，而不是
返回每个架构列。

已实现的独立配置禁止 `SELECT *`：每个输出都显式列出，因此结果顺序就是书写顺序，
绝不依赖元数据。编辑配置保留上面的布局驱动含义。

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

#### 2.2.2 一个带布局、分组和父节点要求的叶

取一张 `Customer` 表，包含 `CustomerID`、`CompanyName`、`City`、`Phone` 和
`Country`。该叶的布局在 Report Detail 中显示 `CompanyName`；查询按 `City`
分组；一个组合父节点按 `CustomerID` 联接。

引擎选择 `CompanyName`，因为数据标签引用它；选择 `City`，因为分组引用它；
选择 `CustomerID`，因为父节点的联接字段是必需字段。`Phone` 和 `Country` 不是
活跃的，也没有消费者需要它们。叶的 SQL 是生成的别名 `"Customer0"."City"`、
`"Customer0"."CompanyName"` 和 `"Customer0"."CustomerID"`，按完整别名排序。
结果以这些键暴露这三列。

布局决定选择哪些字段；父节点决定 `CustomerID` 也是必需的；两者都不决定顺序。
叶编译器决定。

为 `Phone` 添加一个数据标签：它加入活跃集和结果，在这个单表示例中追加在
`CustomerID` 之后。移除 `CompanyName` 标签：只有当没有元素、链接、分组或
父节点需要它时，`CompanyName` 才会退出；父节点的 `CustomerID` 联接不受影响。
移除 `City` 分组：除非其他东西引用它，`City` 会退出。从父节点的联接和输出中
移除 `CustomerID`：叶可能停止选择它，父引用也必须随之移除。

完全没有布局时，分组仍使 `City` 活跃，父要求仍使 `CustomerID` 活跃；除非
父节点需要，`CompanyName` 消失。没有布局、没有分组、没有链接、没有父要求时，
活跃集为空：活跃字段编译器返回空 SELECT，刷新以代码 5774（“Empty query while
using only active fields”）失败。它不返回每个架构列。

#### 2.2.3 字段选择模式

| 模式 | 选择什么 | 在哪里使用 | 消费者可寻址 |
| --- | --- | --- | --- |
| 活跃加必需（刷新） | 元素、链接、分组和下游必需字段 | `MADQueryFull` 带 `onlyActiveFields:YES`；刷新 | 今天：叶结果中的每个所选列 |
| 所有字段 | 每个查询表的每个字段 | 设计器预览；`serve` `query` 回退；`SQLOnlyActiveFields:NO` | 否；它不是刷新结果 |
| 显式有序输出（提议目标） | 公共输出加上用于布局、联接、分组和谓词的私有字段 | 目标编译器 | 仅输出 |

叶谓词是特例：SQL 可以筛选未选择的列，因此叶谓词本身不会增加结果列。组合
谓词不同：子节点必须投影操作数，因此刷新遍历会把它加入必需字段。

#### 2.2.4 查找有效架构

叶的有效列取决于文档上下文：其布局元素、链接、分组和父节点的必需字段。
程序文本不能当作架构来读。

| 接口面 | 它报告什么 | 它是有效架构吗？ |
| --- | --- | --- |
| `describe --query N` | 叶的已声明字段（每个查询表的每个字段）；组合节点的输出 | 对叶而言否；它是候选集，不是所选集 |
| `layout-model --query N` | 带区、元素、字段绑定 | 否；它显示布局选择了哪些字段，不是结果列 |
| `node-result --query N` | 保留结果的实际 `columns` 和 `rows` | 是，在刷新之后；对叶和节点具有权威性 |
| `export --query N --format json` | 节点的实际列和行 | 是；在当前契约中 `json-report` 仅限根 |
| 单次 `mad query --query N` | 叶的活跃字段 SQL | SQL，不是架构；它可能为空并失败 |
| `serve` `query` | 先全字段 SQL，后活跃 SQL 回退 | 否；回退是预览，不是刷新查询 |

生成的 SQL 使用查询别名（`Customer0`）；`describe` 报告存储的别名（`Customer`）。
跨接口面比较键的调用者必须考虑到这一点。返回实际列键和顺序的读取是
`node-result`，或节点的 `export`。

#### 2.2.5 公共架构目标

今天叶没有公共/私有区分。其物化表包含活跃和必需字段，父节点可以通过把字段
设为必需来引用其中任何一个。添加一个布局字段可能添加一个消费者可读取的列；
移除它可能移除该列。架构是文档的函数，不是查询的。

目标配置给查询一个稳定的公共架构：其有序输出列表。结果表可能仍携带用于布局、
联接、分组和谓词的私有字段，但消费者只解析输出。有三种设计可行：

| 设计 | 公共架构 | 联接键 | 成本 |
| --- | --- | --- | --- |
| A. 仅输出 | 按 `outputIndex` 顺序的 `outputKey` 字段 | 父联接键必须是输出 | 编译器、解析器和 `describe`/`node-result` 变更；无隐藏标志 |
| B. 输出加隐藏键 | 输出加上声明的私有键 | 私有键可被父节点引用，但不向外暴露 | 需要隐藏/投影标志和解析器规则；可能需要存储修订 |
| C. 当前所有必需可见 | 整个活跃加必需的结果 | 任何架构字段 | 无变更；没有稳定架构 |

两种设计都要求唯一的输出键，以及完整、无重复的 `outputIndex` 顺序。当前的
`orderedOutputFieldsWithError:` 只检查非空键是否存在；目标编译器还必须拒绝重复键以及
重复或空缺的索引。

推荐：目标用 A，只有真实报表需要隐藏联接键时才用 B。C 是初始配置。现有文档
保持 C，除非作者选择加入 A 或 B。作者通过声明查询的有序输出（未来的 GUI 或
`serve` 输出编辑器，以及目标 MADQL 输出列表）并设置其投影模式来选择加入；
现有文档不会自行改变。

跟踪一个输出穿过嵌套组合。叶 L 发布 `customer_id`、`company_name` 和 `city`；父节点 P
联接 `L.customer_id` 并发布 `customer_name` 和 `customer.city`；根节点 R 消费 P 并发布
`customer_name`。L 的私有 `Phone` 和任何仅布局字段永远不会到达 P。如果 L 移除
`company_name`，P 的输出是 `E_BINDING`；如果 L 重命名它，P 必须更新；如果 L 在其布局中
添加或移除 `Phone`，公共架构不变。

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

## 3. 现有文档程序（拟议）

**Stage 1 未实现。** 本节中的一切描述的都是拟议的编辑配置。已实现的独立示例
是 §0.1；`emit`、`apply` 和 `save` 是未来的命令，因此没有已发布的二进制读取
这种形式。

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
| 与布局无关的叶投影 | 编辑配置之外 | 独立配置中**已实现**；编辑配置的存储仍开放 |
| 自由表别名（`Invoice AS i`） | `E_UNREPRESENTABLE` | 别名是计算出来的 |
| `GROUP BY`、`ORDER BY`、聚合 | 编辑程序为 `E_SYNTAX` | 独立配置中**已实现**；编辑配置保留分组 |
| `NATURAL`、`CROSS`、`EQUI` 联接 | 文档中为 `E_UNREPRESENTABLE`；程序中为 `E_SYNTAX` | 生成器的单对形状不适合 |
| `OR`、`IN`、`LIKE`、`BETWEEN`、函数、子查询、`NOT` | `E_SYNTAX` | 谓词模型无法表示 |
| `DISTINCT`、`LIMIT` | `E_SYNTAX` | 未存储；应用拥有其结果上限 |
| 端点、凭据、连接字符串 | 不适用 | CLI 与文档状态 |
| 布局、带区、元素 | 不适用 | CLI 规范 §7 |

---

## 4. 编辑配置的具体语法（拟议）

EBNF 约定：带引号的终结符；逗号表示序列；`|` 表示选择；`{}` 表示零个或多个；
`[]` 表示可选。起始符号消费整个输入。下面的词法记号是原子的。
这是核心 1 的编辑语法；已实现的独立语法是 §0.1.1。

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

## 5. 编辑配置的静态语义（拟议）

本节中的成员规则、存储标识符、布局推导字段和绑定规则属于拟议的编辑配置。
已实现的独立语义共享关系意图，但不共享这些文档标识规则。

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

## 6. 序列化、apply 与保真（编辑配置，拟议）

`emit` 和 `apply` 是拟议编辑配置的操作，没有任何 Stage 1 命令实现它们。独立
运行不使用它们：其程序就是源文本，运行它产生一个结果，而不是编辑一份报表。
下面的保真规则是未来的编辑实现必须保留的。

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

### 6.5 针对组合文档的实际编辑

取 §3.1 示例：叶 `q21` 和 `q22`，组合根 `q23`，每个节点上有一个布局。
`emit` 写出图，而不是布局。

**原样应用发出的文本。** 这是无操作：相同的查询 id、表、链接、谓词、输出键
和顺序以及根；布局、分组、源、端点、凭据、纸张和元数据都不受影响；
`sqlSourceText` 被保留，因为没有图改变。不运行刷新，因此不发布缓存。

**编辑一个谓词。** 把 `q21` 的 `WHERE Customer.City = 'London'` 改为
`'Paris'`。查询由 id 21 标识；谓词操作数由其输入别名和字段标识。对于被编辑
的查询，谓词和链接被整体替换；表、字段、输出键和顺序、布局绑定、分组和源都
保留。`q21` 的 `sqlSourceText` 因其图改变而被清除，apply 结果会报告这一点。
缓存保持上一代，直到刷新；写入新路径的文档没有缓存。

**移除或重命名下游使用的输出。** 移除组合父节点消费的子输出——例如 `q23`
联接所用的客户键——而父节点仍引用它，是 `E_BINDING`；什么都不写入。重命名
它会保留字段行和每个布局绑定，但会改变公共键；仍引用旧键的父节点是
`E_BINDING`，除非同一程序更新父节点。移除没人使用的输出是允许的；字段可以
保持私有，公共架构缩小，读取旧列的外部消费者会以 MAD 无法看到的方式破坏。
这就是为什么移除是显式的，且 apply 结果会指明公共架构变更。

**歧义规则。** 查询由 `RptqQuery.identifier` 标识，绝不由显示名称标识。字段
由其查询表（别名和序号后缀）和架构字段标识；解析为两个副本的名称是
`E_REFERENCE`，重复的输出键是 `E_DUPLICATE`。谓词和链接按被编辑查询整体
替换，因此重复的 `(left, operator, value)` 三元组不会被混淆；两者都不被布局
引用。同一字段上改变输出键是重命名；同一键改变字段是替换；如果无法分类下游
引用，编辑是 `E_BINDING`。

删除表也会删除其链接和谓词；如果任何保留的布局、分组、父输出或父链接引用其字段之一，该编辑是 `E_BINDING`。联接本身不是命名引用，因此一致的程序可以替换它；它永远不会仅按名称保留。

**语言无法表达且必须保留的内容。** 布局几何、内容、排版、带区行、分组带区、
连接字段、凭据、纸张和文档元数据不在程序中。Apply 保留它们。更改源端点或
凭据是 CLI/运行时操作，不是 MADQL 编辑；在程序中更改源 id 是 `E_REFERENCE`。

**编辑不是重建。** 核心 1 编辑现有 `.mad`。程序依赖基础的查询 id、捕获的
架构、源、布局、分组和元数据。仅从 MADQL 文本重建文档还需要文档创建、源定义
和凭据、架构捕获、查询/布局/分组/带区创建、id 分配和布局交换。MADQL 不提供
这些；CLI 的创建、凭据和布局接口面提供。这个差距就是“MAD 在从空目录编辑
之前还需要什么”的答案。

---

## 7. 验收语料库

L 和 C 用例是拟议的现有文档编辑配置测试。`L01`–`L12` 修订原语料库；`L13`–`L23`
增加评审发现缺失的用例。T 用例是独立要求：T01 由 Stage 1 进程测试实现，而
编辑用例尚未由任何已发布命令实现。

**依据。** L 行是提议的验收测试；L12、L16–L18 和 L21–L22 还断言当前引擎
已有的行为（而且对大多数而言，测试已钉住它）。C 行明确说明预期行为是当前的
还是提议的。现有证据：

| 现有测试 | 它钉住什么 |
| --- | --- |
| `MADQuerySelectExpressionTests.m` | 元素、聚合、条码、链接和分组使字段活跃；未被引用的字段不活跃 |
| `MADQueryFullTests.m` | 活跃与全字段 SQL；生成的别名顺序；空活跃查询契约（代码 5774） |
| `RptqStoreContextTests.m` | `outputKey`/`outputIndex` 以及通过嵌套组合的重新绑定 |
| `MADReportExporterTests.m` | 节点投影、窄投影和已发布列 |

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
| L11 | 源字段命名为 `Order`、`a.b` 和 `a"b"` | 带引号名称在往返后保留 |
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
| L23 | 编辑配置下一个带显式有序输出的叶 | 独立配置接受它；拟议的编辑配置以该配置之外拒绝它；这是编辑配置投影决定的第一个测试 |

§2.2.2 的叶示例，以带当前/提议依据的用例表述：

| ID | 变更或 fixture | 依据 | 可观察结果 |
| --- | --- | --- | --- |
| C01 | 布局显示 `CompanyName`，按 `City` 分组，父节点联接 `CustomerID` | 当前 | 有效列为 `Customer0.City`、`Customer0.CompanyName`、`Customer0.CustomerID`，按该顺序；父节点读取 `CustomerID` |
| C02 | C01 加一个 `Phone` 数据标签 | 旧版为当前；目标为提议 | 旧版添加 `Customer0.Phone`；目标公共输出不变，`Phone` 为私有 |
| C03 | C01 去掉 `CompanyName` 标签，分别带与不带父要求 | 当前 | 没有父要求时 `CompanyName` 缺席；有父要求时它保留 |
| C04 | C01 完全没有布局 | 当前 | `City`（分组）和 `CustomerID`（父节点）保留；`CompanyName` 缺席 |
| C05 | 没有布局、分组、链接或父要求 | 当前 | 活跃字段 SQL 为空；刷新以代码 5774 失败；`describe` 仍列出每个字段，`serve` 全字段预览不是结果 |
| C06 | 显式叶输出 `customer_id`、`company_name`、`city`；私有 `Phone` | 提议 | 按 `outputIndex` 顺序的公共列；`Phone` 不被父节点寻址；`describe` 和 `node-result` 仅报告输出 |
| C07 | 嵌套：L 输出 `customer_id`/`company_name`/`city`；P 联接 `customer_id` 并输出 `customer_name`/`city`；R 消费 P | 提议 | P 只看到 L 的输出；R 只看到 P 的输出；在 L 上添加或移除私有布局字段两者都不变 |
| C08 | 移除 L 的 `company_name` 输出，而 P 输出它 | 提议 | `E_BINDING`；什么都不写入 |
| C09 | 把 L 的 `company_name` 重命名为 `name`，而 P 仍引用 `company_name` | 提议 | `E_BINDING`；如果同一程序更新 P，字段标识和布局保留，公共键改变 |
| C10 | 只编辑一个谓词 | 提议 | 布局、分组、源和输出保留；该查询的 `sqlSourceText` 被清除；缓存直到刷新不变 |
| C11 | 原样 emit 和 apply | 提议 | 无操作；重新发出的字节相同；布局、分组、源和元数据不变 |
| C12 | 具有相同架构字段的重复表副本；重复输出键 | 歧义为当前；诊断为提议 | 按架构字段 id 的要求可能选中两个副本；程序中的非限定引用是 `E_REFERENCE`；重复输出键是 `E_DUPLICATE` |
| C13 | 同一个 `SELECT *` 叶程序针对两个不同布局 | 当前 | 两个 `node-result` 架构不同；调用者必须读取 `node-result` 或节点导出，而不是程序文本或 `describe` |

目标的说明性用例：

| ID | 用例 | 依据 | 可观察结果 |
| --- | --- | --- | --- |
| T01 | §0.1 的双系统程序，两个名称都已绑定 | **已实现**（Stage 1） | §0.1 中的有序列和三行；不存在 `.mad`、报表图或布局 |
| T02 | 省略 `ledger` 绑定 | **已实现**（Stage 1） | 连接前为 `E_SOURCE`；诊断指明 `ledger`；没有部分结果 |
| T03 | 省略或拒绝 `billing` 凭据 | **已实现**（Stage 1） | 连接前为 `E_CREDENTIAL`/`E_SOURCE`；输出中不出现机密 |
| T04 | 用可选文档运行同一程序，其源与之匹配 | **已实现**（`--against`） | 名称解析到文档的源；程序文本不变 |
| T05 | 把程序保存到 `.mad` | 未来 | 文档携带该定义；布局可选；运行它不需要 `emit`/`apply` |

编辑语料库在 Linux、Windows、原生 macOS 以及 iOS 动作存在时的同一引擎修订上
运行。只解析的构建不一致：它必须 apply、保存、重新打开并保留布局（§6.3）。
目标独立运行必须在没有文档的情况下，从同一引擎修订产生 §0.1 的结果。平台
矩阵和已安装二进制检查见 [`cli-spec.md`](cli-spec.html) §8.3。

---

## 8. 在把语言称为 1.0 之前要做的决定

这些是设计决定和开放实现选择。Stage 1 实现了带与布局无关投影、源绑定和无
文档执行器的独立关系语言。编辑配置的表示、迁移和保存到 `.mad` 仍是决定。
实现最直接依赖的决定：

| 决定 | 建议方向 | 为什么重要 | 依赖于 |
| --- | --- | --- | --- |
| 1. 叶投影 | **已实现**（针对独立输出）；编辑配置表示开放 | 结果架构必须来自程序，而不是布局 | 目标编译器、公共/私有解析、迁移 |
| 2. 创建与 id | 编辑配置：单独创建；目标：程序定义查询；保存推迟 | 空目录编辑需要一种不是存储 id 的查询标识 | 保存的存储插入、布局可选节点 |
| 3. 分组 | **已实现**（在独立程序中）；编辑配置保留分组 | 现有分组必须仍可表达；目标分组是关系性的 | 带区创建/删除；目标语法 |
| 5. SQL 录入来源记录 | 图改变时清除 `sqlSourceText` | 保持“As entered”诚实 | apply 差异、编辑器 UI |
| 11. 公共架构接口面 | 显式叶仅报告输出 | 调用者必须知道什么是公共的 | `describe`、`node-result`、export |
| 12. 投影模式选择加入 | 下一次存储修订时的逐查询模式标志 | 旧版文档必须保持行为；选择加入必须审慎 | 存储修订/迁移、GUI/serve 输出编辑器、apply |
| 13. 源绑定 | **已实现：** 带非机密字段的绑定文件加单独的凭据模式 | 名称必须在文本之外绑定，凭据必须留在外面 | CLI `run`、源校验 |
| 14. 无文档执行 | **已实现：** 通过驱动执行；物化节点；返回架构和行 | 目标不能依赖 `.mad` 或布局 | 引擎执行器、结果契约、T01 |
| 15. 保存到 `.mad` | 把独立定义保存到没有布局的文档 | `.mad` 可以接收定义；布局仍可选 | 存储写入/id 分配、布局可选报表 |

1. **叶投影（独立配置已实现）。** 独立程序、而不是布局，决定其输出：每个
   查询都有显式、有序的输出。编辑配置保留布局驱动的 SELECT 和 `SELECT *`，
   并且仍是拟议的。开放的编辑选择：复用 `outputKey`/`outputIndex`、引入投影
   实体，或使用逐查询模式；公共/私有解析；隐藏联接键；旧版文档迁移。**建议
   方向：** 显式有序输出，带唯一键和完整、无重复的索引顺序（§2.2.5），编辑
   配置也如此。
2. **创建与 id 分配。** 拟议的编辑配置禁止新查询和新源。添加节点需要查询 id、
   默认布局，可能还需要一个源。**建议：** 单独的创建配置，只添加查询；源仍是
   CLI/`serve` 操作，因为它们需要实时连接和架构导入。
3. **分组与呈现分组。** 独立配置实现了 `GROUP BY` 和 `ORDER BY`。编辑配置保留
   `RptqQueryGroup` 行；后续的编辑配置可以把 `GROUP BY`/`ORDER BY` 映射到它们
   之上，并像 SQL 录入编译器那样创建分组带区。**建议：** 在 apply 路径能够创建
   和删除带区而不使元素悬空之后加入它。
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
11. **公共架构接口面。** 对于显式投影查询，`describe --query` 和
    `node-result --query` 应仅报告输出；私有字段仍可通过 `layout-model` 和
    渲染后的报表看到。另一种做法是报告每个物化列并带 `public`/`private`
    标记。**建议：** 默认读取仅输出，如有需要可使用选择加入的 `includePrivate`
    诊断。**为什么重要：** 目标配置的要点是稳定的公共架构；看到私有列的
    调用者无法分辨什么是契约性的。**依赖于：** `describe`、`node-result` 和
    节点 `export` 变更；语料库 C06/C07。
12. **编辑配置中的投影模式选择加入。** 旧版叶如何变为显式？(a) 叶上存在任何
    `outputKey`；(b) 下一次存储修订时的逐查询 `projectionMode` 标志；(c)
    文档级模式。**建议：** (b) 逐查询标志，旧版文档迁移到布局驱动，并通过
    审慎的作者操作选择加入。(a) 很诱人，但一个游离或混合的 `outputKey` 会让
    “显式”变得模糊，而且今天 GUI 中没有叶输出编辑器。**为什么重要：** 现有
    文档必须保持其行为；作者必须能够选择稳定架构，而不需要一次性切换。
    **依赖于：** 存储修订和迁移、GUI/`serve` 叶输出编辑器，以及 MADQL apply
    路径。
13. **源绑定与授权（已实现）。** 程序为其源命名；调用者把每个名称绑定到一个
    已配置源，并提供凭据。Stage 1 实现了带非机密端点字段的绑定文件
    （`--bindings`）或文档的源（`--against`），外加单独的凭据模式：
    `--store user`、服务映射或一次性输入。程序或绑定中都不含机密。**为什么
    重要：** 该语言若没有绑定和授权方案就无法运行，而文档不得成为必需。
    **依赖于：** CLI `run`、源校验、凭据契约。
14. **无文档执行与结果契约（已实现）。** 执行器通过驱动运行程序，在一个隔离
    的本地 SQLite 数据库中物化中间查询，并把根返回为有序列、带类型的行和
    行数（`MADQueryResult`）。流式传输仍是一种优化。**为什么重要：** 该语言
    是一种查询语言，不是报表，其结果就是调用者的契约。**依赖于：** 无文档
    执行器、查询编译器、CLI 结果封装、T01/T02。
15. **把独立程序保存到 `.mad`（未来）。** `.mad` 可以接收保存的定义。候选：
    一个新的 `mad madql save`，它写出一个带程序图和源绑定、没有布局的文档；
    或扩展 `apply` 以创建新文档。**建议方向：** 在编辑配置存在之后再实现
    `save`；保存的节点可以作为行查看，之后可以接收布局。**为什么重要：**
    它是从独立查询到报表的桥梁，而不使文档成为必需。**依赖于：** 存储写入和
    id 分配、布局可选节点、编辑配置、CLI `save`。

---

## 9. 交接摘要

- **这个查询暴露什么数据？** 在已实现的独立配置中，程序的显式有序输出；
  调用者收到那些列、带类型的行和行数，不涉及文档或布局。在拟议的编辑配置
  中，有效列将是叶的活跃加必需结果，取决于布局、链接、分组和父要求；
  `node-result`（或节点导出）是权威读取，而不是 `describe` 或程序文本。
- **一次编辑和重新应用后什么保留？** 在独立配置中，一次运行不留下要保真的
  文档状态；程序文本就是定义，把它保存到 `.mad` 是未来的能力。在拟议的编辑
  配置中，查询 id、幸存的表和字段、输出键和顺序、布局及其字段绑定、分组、
  源、端点、凭据、纸张和文档元数据保留。被下游消费者或同节点布局使用的
  已移除或重命名输出是 `E_BINDING`；被任何保留引用使用的已移除字段/表也是
  `E_BINDING`。谓词和链接按被编辑查询替换；`sqlSourceText` 在改变的查询上
  清除，在无操作时保留。
- **MAD 在从空目录编辑之前还需要什么？** 独立配置实现了与布局无关的投影、
  源绑定和授权、无文档执行器和结果契约。把程序保存到 `.mad` 另外还需要存储
  写入、id 分配和布局可选节点。现有文档编辑配置仍是拟议的，不依赖那些独立
  部件。

---

## 10. 参考资料

- [`docs/developers/sql-entry.md`](sql-entry.html)——本草稿复用并扩展的解析器、
  求解器、编译器、支持的子集和原子 apply。
- [`docs/developers/data-object.md`](data-object.html)——定义、架构和结果集
  契约；§3 记录活跃字段和单查询事实。
- [组合报表](../composition.html)——每个节点都是一份报表；根是默认节点。
  查询作用域布局、describe、node-result 和导出契约见内部记录
  `docs/project/design/MAD_COMPOSITION_NODE_VIEW.md` §3.3-3.4b。
- [`docs/developers/data-sources.md`](data-sources.html)——源标识、
  端点规范化和 CLI 规范采用的无人值守凭据绑定。
- [`cli-spec.md`](cli-spec.html)——命令、进程、输出、凭据、布局和平台契约。
- `MAD/Source/rptq/store/MADStoreSchema.m:494-586`——查询图实体；
  `MAD/Source/MADQueryFull.m:245-480`——叶和组合编译器；
  `MAD/Source/MADQueryActiveQueryFields.m:37-97`——活跃字段规则；
  `MAD/Source/MADOperationRefresh.m:384-451`——父节点对叶施加的必需字段。
- `MAD/MADTests/MADQuerySelectExpressionTests.m`——元素/链接/分组活跃字段
  用例；`MAD/MADTests/MADQueryFullTests.m`——生成的别名顺序和空活跃查询
  契约；`MAD/MADTests/RptqStoreContextTests.m`——输出键和嵌套重新绑定；
  `MAD/MADTests/MADReportExporterTests.m`——节点投影和窄投影。
