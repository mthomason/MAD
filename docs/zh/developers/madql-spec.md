---
layout: default
title: "MADQL 1（实验性实现）"
description: "实验性 MADQL 1 的独立配置与现有文档编辑配置：语法、语义、可表示性限制、规范文本以及 save/emit/apply 行为。"
lang: zh-CN
---

# MADQL 1（实验性实现）

**Stage 3A 实现说明。** 独立的 `mad run`、`mad check`、`mad plan` 以及 `madql` 别名命令现在接受本页定义的候选 2 语法，包括嵌套 SELECT 关系、作用域别名以及跨独立绑定源的本地组合。下文描述的实验性 `MADQL 1;` 文本不再被这些独立命令接受；在可移植存储尚未具备精确实时关系表示之前，它仅暂时仍由现有文档编辑命令 `madql save|emit|apply` 和 `check --for-save` 接受。独立程序已实现带类型的执行时参数绑定（见下方 Stage 3B 说明）。 本版本中 SQLite 声明的 `NUMERIC`/`DECIMAL` 列仍使用旧版 SQLite 数值映射（REAL/double），因此对超出双精度范围的值，源本地谓词比较驱动存储值与包装/本地谓词比较规范化物化值可能结果不同；迁移决策记录在 Stage 3B 财务发现中。

**Stage 3B 实现说明——类型化参数与预算。** 独立程序可声明 `PARAMETER name TYPE [NULL];`，类型为 `INTEGER`、`DECIMAL(p, s)`、`TEXT`、`BOOLEAN`、`DATE`、`TIME`、`TIMESTAMP` 或 `TIMESTAMPTZ`，并以 `:name` 引用。通过可重复的 `--param NAME=JSON` 或 `--params FILE` 中的 JSON 对象绑定值：整数为无损 JSON 整数，小数为声明刻度上的不变式 JSON 字符串，布尔值为 JSON 布尔值，时间和文本为 JSON 字符串，显式 `NULL` 需要 `NULL` 声明。缺失、未知、重复、类型不匹配、越界或无法表示的值会在打开任何源连接或本地工作区之前被拒绝。本地 SQLite 步骤以占位符绑定值；源下推通过驱动程序的已验证字面量引用渲染（绝不作为标识符或 SQL 语法），诊断、计划和执行跟踪 SQL 不包含这些值。`--max-rows` 与 `--max-bytes` 按每个源查询、中间节点和最终结果应用（不是跨独立叶子的总和）；`--max-temp-bytes` 限制私有 SQLite 工作区数据库。

**当前 master 上的实验性实现。** 本文件描述当前在两个配置中实现的 MADQL 1 语法：
**独立配置**（§0），由 `mad run`、`mad check`、`mad plan`、`madql run|check|plan`
别名、`mad sources list|show|test|schema` 和 `mad demo` 执行；以及**现有文档编辑
配置**（§1–§6），由 `check --for-save`、`madql save`、`madql emit` 和 `madql apply`
实现。两个配置都是实验性的。即将推出的语言将称为 MADQL，不要求接受这里描述的
实验性查询文本；本文件不对该文本作向后兼容承诺。

**最新公开稳定版本。** 标记发行版 `v0.8.0`（MAD Designer 0.8.0，引擎 9.1 r5164）
不包含 MADQL 或创作 CLI：其 `mad` 工具只检查、打印 SQL、刷新、导出并写入现有
`.mad` 文档。这里描述的实现在 `v0.8.0` 之后的当前 master 上存在，尚未在任何标记
稳定版本中发布。

配套文件 [`cli.md`](cli.html) 和 [`cli-spec.md`](cli-spec.html) 负责命令、进程契约、
凭据、输出封装和平台适配器；本文件负责程序、语法、静态语义、规范文本、到文档查询图
的映射，以及编辑配置的可表示性和保留规则。`MUST` 和 `MUST NOT` 描述已实现配置所要
求的行为；§8 只记录未来设计方向，不是当前缺口的列表。

---

## 0. 已实现的独立配置

MADQL 是一种作用于具名、已配置数据源的独立关系查询语言。给定源绑定和授权，作者
可以引用可访问的关系，定义联接和中间查询，并执行程序以获得表格结果。`.mad` 文档、
预先存在的报表图和报表布局都是可选的：编写或运行独立程序不需要其中任何一个。

程序为源命名；调用者把每个名字绑定到已配置的数据源并提供授权。凭据从不出现于
程序中。程序的显式输出而不是报表布局决定结果列。`.mad` 可以通过
`mad run --against DOC` 可选地提供源绑定；它不是运行所必需的。

### 0.1 示例：两个源，无报表

下面的程序就是 `mad demo` 写出的程序，Stage 1 进程测试会执行它。这里的 `billing`
和 `ledger` 是 SQLite 文件，因此示例可离线运行；只要更改 `sources.json`，同一程序
即可绑定到 MySQL、PostgreSQL 或 SQL Server：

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

每个叶有显式输出列表；组合查询读取叶的输出键。调用者绑定这些名称：

```json
{"billing":{"driver":"sqlite3","file":"billing.sqlite3"},
 "ledger":{"driver":"sqlite3","file":"ledger.sqlite3"}}
```

并创建和运行离线演示：

```sh
mad demo --out trial
cd trial
mad run balance.madql --bindings sources.json --json
```

当 Invoice 行为 `(1, 40)`、`(2, 60)`，Payment 行为 `(1, 10)`、`(1, 15)` 时，有序
列为 `invoice_id`、`total`、`amount`，行为 `(1, "40.00", "10.00")`、
`(1, "40.00", "15.00")`、`(2, "60.00", NULL)`：

```json
{"ok":true,"columns":[{"key":"invoice_id","encoding":"number","name":"invoice_id","type":"Integer"},{"key":"total","encoding":"string","name":"total","type":"String"},{"key":"amount","encoding":"string","name":"amount","type":"String"}],"truncated":false,"commandContractVersion":2,"rows":[[1,"40.00","10.00"],[1,"40.00","15.00"],[2,"60.00",null]],"returned":3,"command":"run","rowCount":3}
```

CLI 负责结果封装和命令契约（[`cli-spec.md`](cli-spec.html)）。语言固定的是契约：
源名称在文本之外绑定，凭据在文本之外，程序的输出决定列。`mad run` 接受程序路径或
`-`、`--bindings FILE` 或 `--against DOC`（互斥；两者都没有时在程序旁查找
`sources.json`），以及独立的凭据模式。输出格式为 `table`、`text`、`csv`、`json` 和
`ndjson`；`--json` 写出命令封装。可重复的 `--param NAME=JSON` 与 `--params FILE` 绑定已声明的类型化运行时参数，并在连接任何源之前验证；
`--offset` 要求根查询显式写出 `ORDER BY`，否则以 `E_UNSUPPORTED` 失败。`mad run`
不读写文档结果缓存。

### 0.1.1 已实现的语法

MADQL 1 的两个配置共用一套语法。语法之外的构造会产生诊断，而不是静默近似。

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

规则：

- UTF-8，无 BOM。空格、制表符、CR、LF 以及从 `--` 到行尾的行注释分隔词法单元。
  BOM 或无效 UTF-8 为 `E_SYNTAX`。
- 关键字为 ASCII、大小写不敏感且保留：`MADQL`、`SOURCE`、`QUERY`、`ON`、`AS`、
  `SELECT`、`FROM`、`INNER`、`LEFT`、`RIGHT`、`FULL`、`OUTER`、`JOIN`、`WHERE`、
  `AND`、`GROUP`、`BY`、`ORDER`、`ASC`、`DESC`、`ROOT`、`COUNT`、`SUM`、`MIN`、
  `MAX`、`AVG`。保留字用作名称时必须用双引号括起。
- `bare` 匹配 `[A-Za-z_][A-Za-z_0-9]*`。双引号名称通过双写引号表示嵌入引号，并
  表示精确解码后的标量序列；名称不得为空，也不得包含 NUL、CR 或 LF。比较区分大小写。
- `string` 用单引号括起，通过双写引号表示嵌入引号；不得包含 NUL。`number` 是可选 `-`
  加 ASCII 数字，无指数；除非值恰为 `0`，不得有前导零。前导零为 `E_SYNTAX`。
- `MADQL` 后必须跟版本 `1` 和 `;`。其他版本或缺少版本号为 `E_VERSION`。
- `SELECT *` 以 `E_UNSUPPORTED` 拒绝；每个输出必须命名一个字段（或聚合），具有显式
  键或采用字段名。
- 带 `ON` 的查询是叶：输入是该源的物理表，`field` 命名表别名和架构字段。不带 `ON`
  的查询是组合查询：输入是查询符号，`field` 命名子输出键。
- 输入接受可选 `AS` 别名。叶可以联接其源的多个表；组合查询联接物化的子输出。每个
  联接恰有一个等值条件，从左到右求值。
- 谓词用 AND 连接，将字段与字段、字符串或数字比较。
- 混合聚合与非聚合输出的查询必须对每个非聚合输出分组；无聚合的 `GROUP BY` 是错误。
  `ORDER BY` 命名作用域内字段；在聚合查询中它必须被分组或是输出。
- `ROOT` 命名返回的查询。每个声明的查询都会被检查，包括根闭包之外的节点。
- `SELECT *`、任意表达式、`OR`、`IN`、`LIKE`、`BETWEEN`、`DISTINCT`、`LIMIT`、
  参数和子查询不在语法中。

`COUNT(*)` 计数行；`COUNT(field)` 计数非 NULL 输入；`SUM` 和 `AVG` 返回精确小数，
`MIN` 和 `MAX` 保留操作数种类，`COUNT` 返回整数。聚合忽略 NULL 输入，全 NULL 组返回
NULL。`AVG` 舍入到六位小数。聚合和分组在输入物化后以精确小数算术在本地求值：输入
超过 38 位有效数字、数值聚合中出现非数值、结果不可表示或溢出、非有限值，或值不能
装入其输出种类时，以 `E_UNREPRESENTABLE` 失败。SQLite 列的声明小数标度是其值的组成
部分（`NUMERIC(12,2)` 返回 `"40.00"`）。小数排序使用数值比较，因此 `10` 排在 `9`
之后。

**本地比较语义。** 组合查询的联接或谓词比较物化的 SQLite 值。文本相等是精确的
Unicode 码点相等（SQLite `BINARY`），与源排序规则无关。两个操作数必须同为整数/布尔，
或同为文本/日期/时间/时间戳；精确小数、浮点或二进制操作数为 `E_TYPE`，因为 SQLite
无法无损失地比较，类型不兼容也为 `E_TYPE`。叶的联接或谓词则遵循其源驱动的比较。
MySQL 没有 `FULL JOIN`；执行时以 `E_UNSUPPORTED` 拒绝。检查器警告联接键没有已证明的
唯一性，以及多源读取相互独立而非一个事务。

语言诊断使用 `E_SYNTAX`、`E_VERSION`、`E_DUPLICATE`、`E_REFERENCE`、`E_FIELD`、
`E_TYPE`、`E_CYCLE`、`E_ROOT`、`E_BINDING`、`E_SOURCE`、`E_CREDENTIAL`、
`E_UNREPRESENTABLE`、`E_UNSUPPORTED`、`E_TIMEOUT`、`E_LIMIT`、`E_INPUT`、`E_OUTPUT`
和 `E_CANCELLED`。语法或语义诊断在已知时携带从零开始、结束位置排他的 UTF-8 字节
`span`。CLI 创作界面增加 `E_SNAPSHOT`、`E_CONFLICT`、`E_USAGE`、`E_LAYOUT` 和
`E_INTERNAL`。退出码由 [`cli-spec.md`](cli-spec.html) 负责；在本文件中，验证或配置
失败退出 6，目标或 `--if-match` 冲突退出 7，用法错误退出 1，emit 自解析失败退出 9。

### 0.2 与布局无关的投影（独立配置）

独立配置实现与布局无关的投影：查询的显式输出列表而不是报表布局决定它公开什么。
叶按顺序在其输出键下公开所列字段；组合查询公开其有序输出。仅用于联接、过滤或分组的
字段在内部读取，但不属于公共结果。不接受 `SELECT *`；`check`/`run` 检查语法、符号、
引用、输出和绑定（物理字段/类型仅在 `--live` 或快照时检查）。

现有文档编辑配置不从布局推导叶的程序文本。它要求显式列出每个捕获的架构字段，并把
它们全部存储为文档的叶查询字段；文档的运行时列仍是 §2.2 描述的活跃加必需字段。
显式叶输出存储的长期设计仍未确定（§2.2.5、§8）。

### 0.3 状态与历史

最初提案假设叶有存储的 `SELECT` 列表。已发布的存储没有：叶生成的 `SELECT` 由活跃
字段驱动。独立配置为程序解决了结果架构问题；编辑配置要求叶程序命名每个存储字段，
并保留文档的活跃字段运行时。Stage 2 在同一程序解析器和查询图上增加了 `madql save`、
`madql emit`、`madql apply` 和 `check --for-save`。

| 能力 | 当前 master | 说明 |
| --- | --- | --- |
| 独立解析/检查/执行 | **已实现** | `run`/`check`/`plan`、`madql` 别名、`demo` |
| 独立源绑定与授权 | **已实现** | 绑定文件或 `--against`；独立凭据模式 |
| 独立显式有序输出 | **已实现** | 结果架构来自程序而非布局 |
| 独立 `GROUP BY`、聚合、`ORDER BY` | **已实现** | 精确小数；本地物化 |
| 现有文档保存 | **已实现** | `madql save` 创建带生成表布局的文档 |
| 现有文档 emit | **已实现，有限制** | 规范文本；§6.4 的拒绝；谓词 emit 触发 `E_INTERNAL`（§6.1） |
| 现有文档 apply | **已实现，有限制** | 替换谓词和一个排序；结构变更 `E_UNSUPPORTED`（§6.2） |
| 公开稳定版本 `v0.8.0` | **未包含** | 标记发行版中无 MADQL 或创作命令 |
| 未来 MADQL 语言 | **仅设计** | 保留名称；实验性语法无兼容承诺（§8） |

长期目标不变：定义无需报表布局即可理解和使用的多源查询。独立配置已经实现它；编辑
配置在不表达布局的情况下编辑现有文档。

---

## 1. MADQL 是什么，不是什么

MADQL 有两种运行配置，均已在当前 master 实现，且均为实验性。**独立配置**（§0）
定义自己的查询；调用者把源名称绑定到已配置数据源，显式输出决定结果；不需要 `.mad`、
报表图或布局。**现有文档编辑配置**（§1.1、§2–§6）是 `.mad` 已存储的查询图的文本
投影：它从程序保存新文档，把现有文档的图发射为规范文本，并应用对现有文档的编辑，
替换谓词和一个排序，同时保留布局、分组、源行、端点、凭据和元数据。当前编辑命令为
`madql save`、`madql emit`、`madql apply` 和 `check --for-save`。

| 关注点 | 负责者 |
| --- | --- |
| 目标语法、源引用、投影、静态语义、规范文本、结果形状 | 本文件 |
| 独立运行、源绑定、授权、凭据、输出封装、布局交换 | [`cli.md`](cli.html) 和 [`cli-spec.md`](cli-spec.html) |
| 现有文档配置的查询图映射和保留规则 | 本文件 |
| 把一个粘贴的 `SELECT` 翻译成一个查询 | [`sql-entry.md`](sql-entry.html) |
| 文档与存储格式、查询行标识、布局行 | [`.mad` 格式规范](../README.html) 和 `MAD/Source/rptq/store/MADStoreSchema.m` |

两条配置都遵守三条规则：

1. **程序中没有秘密或端点。** 在独立配置中，调用者把逻辑源名绑定到已配置源并提供
   授权。在编辑配置中，源声明命名文档中已存储的源（供 `apply`）或绑定文件提供的源
   （供 `save`）；文档记录端点，从不记录凭据。程序从不携带主机、端口、数据库、用户名、
   密码或连接字符串。
2. **程序中没有布局。** 独立配置没有布局。编辑配置保留文档布局但不表达它；`save`
   生成表布局；布局交换是独立的 CLI 界面。
3. **输出是程序的事。** 独立配置要求显式输出，它们决定列。编辑配置也要求显式输出：
   叶列出每个捕获的架构字段，组合查询按顺序列出其输出键。未来语言可能改变叶的公共
   投影的存储方式；那是设计决定（§8），不是当前编辑功能。

编辑配置还保留查询标识、布局、分组、源和元数据，并使用文档派生的源名和查询名，而
不是程序中的存储 ID。`save` 创建新文档；`apply` 写出新文件，从不原地编辑输入。

### 1.1 两种配置

| 能力 | 独立配置 | 现有文档编辑配置 |
| --- | --- | --- |
| 基础文档 | 可选；不需要 | `emit`/`apply` 需要；`save` 创建一个 |
| 源绑定 | 调用者把逻辑名绑定到已配置源 | 程序源符号必须匹配文档源名（`apply`）或绑定/快照（`save`） |
| 授权 | 调用者在文本外提供凭据 | 调用者仅为实时捕获提供凭据；`emit`/`apply` 离线且不存储秘密 |
| 标识符 | 无存储 ID；符号是程序局部名 | 文本中无存储 ID；`apply` 按存储查询名匹配（或一个无名叶）；emit 推导符号 |
| 叶投影 | 显式有序输出；键来自 `AS` 或字段名 | 每个捕获架构字段的显式列表；键默认为字段名 |
| 组合输出 | 显式有序输出 | 按书写顺序的显式 `field AS key` 输出 |
| 分组与聚合 | `GROUP BY`、聚合、`ORDER BY` | 程序中拒绝（`E_UNREPRESENTABLE`）；保留文档布局分组 |
| 布局 | 不需要 | `apply` 保留；`madql emit` 忽略/不发射；`save` 生成 |
| 结果架构 | 由程序定义 | 文档运行时活跃字段；`result`/`node-result` 为权威 |
| 公共架构 | 仅输出；私有字段不可寻址 | 整个活跃加必需的文档结果；公共架构设计属于未来（§2.2.5） |
| 联接键 | 输出，或未来隐藏键设计 | 父节点要求的任意捕获架构字段；组合联接使用子输出 |
| 持久化 | 文本；`madql save` 可写 `.mad` | `emit` 读取；`apply` 写出新 `.mad` 并保留基础文档 |

现有 SQL 输入编译器不被 `madql save`/`emit`/`apply` 使用：SQL 输入通过删除并重建
查询来替换，可能使布局引用孤立。编辑配置使用查询图的工厂，保留现有字段标识，并
拒绝结构变更（`E_UNSUPPORTED`）而不是重建查询。

---

## 2. 现有文档配置能表示什么

本节记录编辑配置所保留的文档存储和编译器行为。独立配置共享引擎原语但不使用此文档
模型；这里的内容不约束独立语言。

### 2.1 查询图

文档存储一组 `RptqQuery` 行。每个查询拥有：

- 零个或多个 `RptqQueryTable` 行，每行有别名和 `RptqDatabaseSchemaTable`（该查询
  `inDatabase` 中的物理表）或 `upstreamQuery`（另一个报表节点）；
- 每个包含表的每个架构字段对应一个 `RptqQueryField`；
- 零个或多个 `RptqQueryLinks`（每个一个联接条件：左字段、右字段和 `MADLinkType`）；
- 零个或多个 `RptqQueryPredicate` 行（左侧、比较运算符、右侧为字段或存储值字符串；
  谓词用 AND 连接）；
- 零个或多个 `RptqQueryGroup` 行（字段、排序方向、权重以及报表的分组头/尾节）；
- `sqlSourceText`（最后应用的 SQL 输入文本的来源）、`override` 和 `overrideText`，
  以及 `cachedText` 槽。

实体和列在 `MAD/Source/rptq/store/MADStoreSchema.m` 中声明。联接类型在
`MAD/Source/MADQueryLinkType.h`；谓词运算符在 `MAD/Source/MADPredicateOperator.h`。

**源查询**（叶）有 `inDatabase`、零个或多个物理表，并在编辑配置下恰有一个表。
**组合查询**有 `upstreamQuery` 指向其他查询的查询表、零个或多个链接和输出字段。
同时具有源和上游输入、或两者都没有的查询不由 `madql save` 创建，且不在编辑配置内；
`emit` 拒绝没有表、多于一个表或带链接的叶，以及没有输入、没有输出或无法归约为单一
联接树的组合查询（§6.1）。图必须无环。标准单查询报表没有 `RptqDocument.rootQuery`；
其默认叶查询是报表的根。组合报表有存储的根查询。

### 2.2 叶输出、活跃字段与存储投影

叶查询没有存储的 `SELECT` 列表。它生成的 `SELECT` 是报表的数据元素、聚合元素、
条码元素、链接、分组和下游消费者所要求的字段集合——`MADQueryActiveQueryFields`——
列名为生成的 `"<queryAlias>"."<schemaField>"` 别名，按别名排序
（`MADQuerySelectExpressionActiveFields`）。全字段形式是设计器预览；刷新使用活跃集合。
每个字段行都有 `outputKey`/`outputIndex` 列，但叶编译器忽略它们；没有它会遵从的
叶输出列表。

组合查询有输出列表：其 `SELECT` 是 `orderedOutputFieldsWithError:`，即具有非空
`outputKey` 的字段按 `outputIndex` 排序，每个都在该键下发射（`MAD/Source/MADQueryFull.m`）。

因此，没有任何活跃字段（无布局、链接、分组或父节点要求）的叶编译出空 SELECT，
刷新失败并返回代码 5774（"Empty query while using only active fields"）；它不会返回
所有架构列。叶谓词本身不增加结果列；组合谓词要求子查询投影其操作数，因此刷新遍历
会把它加入必需字段。

#### 2.2.1 MADQL 1 中的叶投影

MADQL 1 不接受 `SELECT *`：解析器以 `E_UNSUPPORTED` 拒绝。编辑配置要求叶程序以任意
顺序恰好列出每个捕获的架构字段一次；`save` 为每个架构字段存储一个 `RptqQueryField`，
`emit` 按规范字段名顺序写出它们。已保存文档的运行时列仍是 §2.2 的活跃加必需字段，
而不是程序书写顺序：生成的表布局按程序输出顺序从左到右绑定输出字段，刷新选择布局、
链接、分组和父节点所要求的字段。

会误导 SQL 读者的写法：

| 写法 | 它是什么 | 为什么误导 |
| --- | --- | --- |
| `SELECT *` | 以 `E_UNSUPPORTED` 拒绝 | SQL 读者期望所有列；MADQL 要求显式输出 |
| `FROM q21` | 上游查询输入，不是表 | 看起来像表名 |
| `field AS key` | 输出键绑定（组合；叶别名不保留） | 看起来像 SQL 表达式别名 |
| `WHERE n = 1` | 存储的值字符串，看起来是数字时不加引号发射 | SQL 读者期望数值类型 |
| `JOIN ... ON a = b` | 图边中的一个等值条件 | SQL 读者期望任意联接谓词 |
| 无 `GROUP BY` | 分组是布局状态，不是查询文本 | SQL 读者期望语句中有分组 |

#### 2.2.2 带布局、分组和父节点要求的叶

取具有 `CustomerID`、`CompanyName`、`City`、`Phone` 和 `Country` 的 `Customer` 表。
叶的布局在 Report Detail 中显示 `CompanyName`；查询按 `City` 分组；组合父节点按
`CustomerID` 联接。

引擎选择 `CompanyName`，因为数据标签引用它；选择 `City`，因为分组引用它；选择
`CustomerID`，因为父节点的联接字段是必需字段。`Phone` 和 `Country` 不活跃，没有
消费者要求它们。叶 SQL 是生成的别名 `"Customer0"."City"`、`"Customer0"."CompanyName"`
和 `"Customer0"."CustomerID"`，按完整别名排序。结果以这些键公开这三列。

添加 `Phone` 的数据标签：它加入活跃集合和结果，在这个单表示例中追加在 `CustomerID`
之后。移除 `CompanyName` 标签：只有在没有元素、链接、分组或父节点要求它时，
`CompanyName` 才消失。移除 `City` 分组：除非其他东西引用它，`City` 消失。从父节点
联接中移除 `CustomerID`：叶可以停止选择它，父节点引用也必须随之移除。即使没有任何
布局，分组仍使 `City` 活跃，父节点要求仍使 `CustomerID` 活跃；没有布局、分组、链接
或父节点要求时，活跃集合为空，刷新以代码 5774 失败。

#### 2.2.3 字段选择模式

| 模式 | 选择什么 | 使用位置 | 消费者可寻址 |
| --- | --- | --- | --- |
| 活跃加必需（刷新） | 元素、链接、分组和下游必需字段 | `onlyActiveFields:YES` 的 `MADQueryFull`；刷新 | 叶结果中每个选中的列 |
| 全字段 | 每个查询表的每个字段 | 设计器预览；`serve` 的 `query` 回退；`SQLOnlyActiveFields:NO` | 否；不是刷新结果 |
| 显式有序输出（独立） | 公共输出；私有字段保持内部 | 独立执行器 | 仅输出 |

#### 2.2.4 查找有效架构

叶的有效列依赖文档上下文：其布局元素、链接、分组和父节点的必需字段。程序文本不是
架构。

| 界面 | 报告内容 | 是否为有效架构 |
| --- | --- | --- |
| 一次性 `mad describe --query N` | 叶的编译后活跃字段列/输出键，来自 `MADQueryFull`（生成的查询别名键，如 `"Customer0"."City"`；`table` 携带存储的架构表名，并附捕获的架构表）；组合节点的有序输出 | 否；它是编译后/活跃投影（叶）或声明输出（组合），不是中立候选集合或保留的结果架构 |
| 带 `query` 的 `serve` `describe` | 叶按存储别名键（`<alias>.<field>`；`table` 携带存储别名）的每个逐表字段，或组合节点的有序输出；刷新前即可用 | 对叶为否；它是候选字段列表，不是活跃刷新选择或结果列 |
| `layout-model --query N` | 节、元素、字段绑定 | 否；显示布局选择哪些字段，而不是结果列 |
| `node-result --query N` | 保留结果的实际 `columns` 和 `rows` | 是，刷新后；对叶和节点为权威 |
| `export --query N --format json` | 节点的实际列和行 | 是；`json-report` 仅限根 |
| 一次性 `mad query --query N` | 叶的活跃字段 SQL | SQL，不是架构；可能为空 |
| `serve` `query` | 先全字段 SQL，再活跃 SQL 回退 | 否；回退是预览，不是刷新查询 |

一次性 `mad describe --query N` 从编译后的活跃字段查询
（`MADQueryFull -copySQLWithManagedObjectContext:`）推导叶的列，并报告生成的查询别名键，
如 `"Customer0"."City"`；列的 `table` 字段携带存储的架构表名，而不是该键。带 `query` 的
`serve` `describe` 则使用存储别名键如 `Customer.City` 报告叶查询表的每个字段，其 `table`
字段携带存储别名；组合节点在两种界面都报告有序输出（在 `serve` 中 `table` 字段是上游
查询名）。两种界面都不是有效或保留的结果架构。返回实际结果列键和顺序的读取是
`node-result` 或节点导出。

#### 2.2.5 公共架构目标（未来设计）

今天叶没有公共/私有区分：其物化表包含活跃和必需字段，父节点可以通过使字段成为必需
来引用其中任何一个。以下三种设计记录为未来设计方向，而不是当前行为：

| 设计 | 公共架构 | 联接键 | 代价 |
| --- | --- | --- | --- |
| A. 仅输出 | 按 `outputIndex` 顺序的 `outputKey` 字段 | 父联接键必须是输出 | 编译器、解析器和 `describe`/`node-result` 变更；无隐藏标志 |
| B. 输出加隐藏键 | 输出加声明的私有键 | 私有键可被父节点引用但不向外公开 | 需要隐藏/投影标志和解析规则；可能需要存储修订 |
| C. 当前活跃加必需 | 整个活跃加必需结果 | 任意架构字段 | 无变更；无稳定公共架构 |

独立配置已经只发布其显式输出。未来编辑配置需要唯一输出键以及完整、无重复的
`outputIndex` 顺序；`orderedOutputFieldsWithError:` 目前只检查存在非空键。现有文档
必须保持当前行为，除非作者有意选择加入；该迁移和模式标志属于未来工作（§8）。

### 2.3 表别名和输入名称

`RptqQueryTable` 带有存储别名。SQL 输入计算别名（`Invoice`、`Invoice0`……）并拒绝
自由别名；生成的 SQL 使用带索引的独立 `queryAlias`。MADQL 的编辑配置接受每个输入的
可选 `AS` 别名，存储在查询表上并发射它；叶的输入别名默认为表名。`apply` 要求叶程序的
表名和别名等于存储值；更改任一个为 `E_UNSUPPORTED`。组合输入由子查询符号标识，可以
带别名；输入别名在查询内必须唯一。重复的组合输入别名为 `E_UNREPRESENTABLE`。

组合输入的程符号是子查询的符号，字段引用为 `<childSymbol>.<childOutputKey>`；带别名
时程序使用 `<alias>.<childOutputKey>`，别名被存储并发射。

### 2.4 联接与谓词

存储的链接恰是一个字段对，生成器为每个链接类型追加 `ON left = right`
（`MAD/Source/MADQueryFull.m`）。存储可包含 `INNER`、`EQUI`、`NATURAL`、`CROSS`、
`LEFT OUTER`、`RIGHT OUTER` 和 `FULL OUTER`。编辑程序只接受 `INNER`、`LEFT`、
`RIGHT` 和 `FULL`，每个有一个 `ON` 和可选 `OUTER`；其他联接词是语法错误。编辑配置
中的叶只读一个表，因此没有联接；组合查询用一个等值连接每个输入。其他存储链接类型
（`EQUI`、`NATURAL`、`CROSS`）在预期配置之外；当前 `emit` 将任何非 LEFT/RIGHT/FULL
链接降级为 `INNER JOIN` 而不是拒绝（§6.4）。

谓词有一个来自 `=`、`<>`、`>`、`>=`、`<`、`<=` 的运算符，左侧是字段。右侧是字段
或存储值字符串。所有谓词用 AND 连接。没有 `OR`、`IN`、`LIKE`、`BETWEEN`、函数、
子查询、`NOT`、`IS NULL` 或 `NULL` 字面量。值存储为字符串；程序可以写字符串或数字。
包含反斜杠的字符串字面量在编辑配置中为 `E_UNREPRESENTABLE`。规范 `emit` 对看起来
是数字的存储值不加引号，对其他值使用单引号。

### 2.5 分组既是呈现也是定义

`RptqQueryGroup` 既是查询级排序键，又是报表分组头/尾节的拥有者。SQL 生成器从不
发射 `GROUP BY`；分组和聚合在物化的 SQLite 表上计算。编辑配置在程序中以
`E_UNREPRESENTABLE` 拒绝 `GROUP BY` 和聚合输出（"use layout group bands"）。`emit`
省略分组；`apply` 保留每个分组及其节，因为它从不改变查询的表、字段或布局。未来
配置可以把 `GROUP BY`/`ORDER BY` 映射到存储的分组和节（§8，决定 3）。

### 2.6 组合与逐节点报表

组合中的每个节点都是带自己的查询和布局的完整报表；根是文档的默认节点，而不是唯一
报表（[Composition Reports](../composition.html)）。不是根的上游输入的非根节点仍是
合法、可查看的报表。`emit` 声明文档中的每个查询，包括根闭包之外的节点。`apply` 可以
针对程序命名的任意存储查询子集，并保持其余不变。节点可被多个查询消费，并可达到任意
有限深度；图必须无环。

---

## 3. 现有文档编辑配置

编辑配置在当前 master 上由 `check --for-save`、`madql save`、`madql emit` 和
`madql apply` 实现。程序文本不包含存储 ID 也不包含 `ID` 关键字：源和查询由程序局部
符号命名。`save` 分配存储标识并写出新文档；`emit` 读取现有文档；`apply` 从基础文档
写出新文档。

### 3.1 程序示例

保存为 `sales.mad` 的单叶程序（描述为匹配 SQLite 源 `sales`）是：

```
MADQL 1;
SOURCE sales;
QUERY sales ON sales AS
  SELECT s.id, s.region, s.amount FROM sales AS s ORDER BY s.id ASC;
ROOT sales;
```

`madql emit sales.mad` 写出下面的规范文本。因为标准单查询报表没有存储查询名，发射器
合成查询符号 `main`；因为没有存储源逻辑名，发射器从文档文件名主干（`sales`）推导源
符号。叶字段按规范字段名顺序（`amount`、`id`、`region`）发射，而不是程序顺序；生成
布局和 `save` 的 JSON `outputs` 列表在布局方面仍反映程序的输出顺序。

```
MADQL 1;
SOURCE sales;

QUERY main ON sales AS
  SELECT s.amount, s.id, s.region
  FROM sales AS s
  ORDER BY s.id ASC;

ROOT main;
```

组合声明叶和组合根：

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

`madql emit` 写出：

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

这里保存的文档存储叶查询名（`invoices`、`payments`）和根名（`joined`），因此发射的
源符号来自叶查询名；组合输出保持书写顺序，每个叶的字段按规范名称顺序。`ORDER BY`
前的空行是当前发射器的格式。

### 3.2 范围与可表示性限制

编辑配置范围：

- 源声明、符号、根、叶和组合查询；
- 读取恰好一个捕获表及所有捕获字段、带可选谓词和至多一个排序的叶；
- 读取已声明查询符号、以等值连接每个输入、投影命名输出并带谓词和至多一个排序的
  组合查询；
- `check --for-save`、`save`（创建带生成表布局的文档）、`emit` 以及对现有文档的
  `apply`。

配置外或被拒绝：

| 构造 | 结果 | 说明 |
| --- | --- | --- |
| 叶读取不是恰好一个表 | `E_UNREPRESENTABLE` | 拆分为每表一个查询并在组合查询中联接 |
| 叶遗漏或重复捕获字段 | `E_UNREPRESENTABLE` | 缺失字段按排序命名 |
| 查询中有聚合输出或 `GROUP BY` | `E_UNREPRESENTABLE` | 文档通过布局元素和分组带进行聚合 |
| 多于一个排序 | `E_UNREPRESENTABLE` | 存储查询有一个排序字段 |
| 重复输出键 | `E_SYNTAX` | 编辑配置诊断 |
| `SELECT *` | `E_UNSUPPORTED` | 解析器拒绝；退出 6 |
| 包含反斜杠的字符串字面量 | `E_UNREPRESENTABLE` | 便携谓词值无法安全存储 |
| 重复组合输入别名 | `E_UNREPRESENTABLE` | 文档查询不能自联同一输入 |
| 组合联接数不等于输入数减一 | `E_UNREPRESENTABLE` | 每个联接输入一个等值条件 |
| 多查询的叶根，或单个组合查询 | `E_UNREPRESENTABLE` | 多个查询需要组合根 |
| 应用结构变更 | `E_UNSUPPORTED` | 更改表、别名、字段、联接、输入或输出绑定 |
| 应用新增或删除查询 | `E_BINDING` | `apply` 保留现有查询标识 |
| 联接词 `NATURAL`、`CROSS`、`EQUI` | `E_SYNTAX` | 不在编辑程序语法中 |

保存程序会创建源行、架构、查询图、非根节点的结构节，以及根本的生成可编辑表布局：
report-header 中的标题标签、page-header 中的列标题，以及按根程序输出顺序排列的
detail 数据字段。`save` 总是写 `"layout": true`；不创建无布局报表。

---

## 4. 编辑配置的具体语法

编辑配置原样使用 §0.1.1 的语法。它不增加 `ID` 关键字、存储标识符产生式、`SELECT *`
形式，也不增加新的字面量或联接语法。以下语义规则决定解析后的程序是否可表示。

- 版本不是 `1` 为 `E_VERSION`；畸形词法单元或缺少 `AS`、`SELECT`、`FROM`、`;`、
  `ROOT` 为 `E_SYNTAX`。`SELECT *` 为 `E_UNSUPPORTED`。
- `quoted` 名称用双引号括起；双写引号编码一个引号。解码后的名称必须非空且不含 NUL、
  CR 或 LF。裸名和引号名表示精确的 Unicode 标量序列；比较区分大小写。
- `string` 字面量用单引号括起；双写引号编码一个引号；禁止 NUL。`number` 是可选 `-`
  加 ASCII 数字，无指数，除 `0` 外无前导零。
- 当查询声明 `ON <source>` 时，`input` 是物理表名；否则是查询符号。可选 `AS <name>`
  命名别名；省略时别名为输入名。两个命名空间在一个查询内不重叠。
- `projection` 始终是非空输出列表。叶的输出必须恰好覆盖每个捕获字段一次；组合查询
  的输出必须命名子输出键。解析器在语法上接受聚合，编辑配置随后以 `E_UNREPRESENTABLE`
  拒绝。
- `GROUP BY` 和多个 `ORDER BY` 项可被解析，编辑配置以 `E_UNREPRESENTABLE` 拒绝。
  `WHERE` 谓词用 AND 连接；不接受 `NATURAL`、`CROSS`、`EQUI`、`OR`、`IN`、`LIKE`、
  `BETWEEN`、函数、子查询、`NOT`、`IS NULL` 和 `NULL`。

---

## 5. 编辑配置的静态语义

编辑配置诊断来自 `MADCLIEditingProfile`。它们使用 `E_UNREPRESENTABLE`、`E_BINDING`、
`E_SYNTAX` 和 `E_SNAPSHOT`，并携带诊断对象，包含 `code`、`message`、可选 `query`、
可选 `field` 和 `span`（`startByte`/`endByte`，UTF-8 字节或 `null`）。独立
`check`/`run`/`plan` 使用 `MADQLChecker` 及其 `E_DUPLICATE`、`E_REFERENCE`、`E_FIELD`、
`E_TYPE`、`E_CYCLE`、`E_ROOT` 代码（适用时）。`check --for-save` 运行独立检查器；
其保存配置的编辑配置诊断仅在提供 `--snapshot` 时求值。使用 `--live` 且无快照时，
不求值可表示性，结果报告 `saveable: true` 和空的 `saveDiagnostics`。

### 5.1 命名空间、标识与成员关系

1. 源符号和查询符号是程序局部名。每个查询符号必须唯一（编辑配置为 `E_SYNTAX`；
   独立检查器为 `E_DUPLICATE`）。源符号和查询符号是独立命名空间。规范发射的查询
   符号是存储查询名、单无名报表查询的 `main`，或多查询文档中无名时的 `q<queryID>`；
   重名得到 `_2`、`_3`……后缀。规范发射的源符号在组合中是叶查询名、单叶报表中
   是文档文件名主干，或 `s<queryID>` 回退，需要时加后缀。
2. 程序中没有存储 ID。`apply` 按存储的 `RptqQuery.name` 把每个程序查询与现有文档
   查询匹配；唯一叶查询无名的标准报表按位置匹配。匹配不到现有查询的程序查询为
   `E_BINDING`；`apply` 从不创建或删除查询。它可以命名组合查询的子集；未命名的
   查询被保留。`ROOT` 必须命名程序中声明的查询。
3. 声明的源符号必须命名命令能解析的源：`save` 要求每个声明的源有绑定和捕获架构
   （来自 `--snapshot` 文件或实时捕获）；`check --for-save` 需要 `--bindings` 加
   `--live` 或 `--snapshot`，但仅在提供 `--snapshot` 时求值编辑配置的可表示性诊断
   （`--live` 检查独立/目录路径，不求值可表示性）；`apply` 要求文档有该名的源（单叶
   报表从文件名主干推导，组合从叶查询名推导）。未知源为 `E_BINDING`；缺失、不完整或
   不匹配的快照为 `E_SNAPSHOT`（无法读取的快照文件为 `E_INPUT`）。
4. 符号不是文档名。`QUERY q21` 不读写 `RptqQuery.name`；`save` 对多查询文档把程序
   查询符号写为存储名，并让单一报表的叶查询保持无名。
5. 查询之间的前向引用合法；查询按依赖顺序处理。编辑配置中循环为 `E_SYNTAX`，独立
   检查器中为 `E_CYCLE`。

### 5.2 输入与别名

1. 叶中唯一输入是查询声明源的物理表，针对该源的捕获架构解析。表名必须匹配捕获
   拼写；引号名精确比较。
2. 组合查询中每个输入是已声明查询符号，不是查询本身且不形成循环（未声明子节点为
   `E_BINDING`，循环为 `E_SYNTAX`）。叶输入和查询输入不能共享一条 `FROM`/联接链。
3. 输入别名默认为输入名；显式 `AS <name>` 存储在 `RptqQueryTable` 上并发射。叶的
   表名和别名在 `apply` 中是结构性的：更改任一个为 `E_UNSUPPORTED`。组合输入别名在
   查询内必须唯一；重复别名为 `E_UNREPRESENTABLE`。
4. 每个字段引用由输入别名限定。引用不在查询中的别名为 `E_BINDING`（编辑配置）或
   `E_REFERENCE`（独立检查器）；字段不在该输入的架构或输出列表中为 `E_BINDING`
   （编辑）或 `E_FIELD`（独立）。

### 5.3 投影

1. 叶的输出列表必须恰好包含每个捕获架构字段一次。遗漏字段为 `E_UNREPRESENTABLE`，
   按排序命名缺失字段；多次选择字段为 `E_UNREPRESENTABLE`。聚合输出为
   `E_UNREPRESENTABLE`。
2. 叶输出的键是显式 `AS` 名或字段名；重复键为 `E_SYNTAX`。当前 `save` 和 `emit`
   不保留叶输出别名：`save` 成功并把架构字段存储在其字段名之下，`emit` 写出字段名。
   不要依赖叶 `AS` 别名往返（§6.4）。
3. 组合查询的投影必须是非空输出列表；每个输出为 `<input>.<childOutputKey> AS <key>`
   （显式键或子输出键）。输入别名和子输出键必须解析（`E_BINDING`）；重复键为
   `E_SYNTAX`；聚合输出为 `E_UNREPRESENTABLE`。
4. 输出顺序是书写顺序，并成为相应 `RptqQueryField` 行上的 `outputKey`/`outputIndex`。
   仅用于联接或谓词的字段不是输出；它保持为非输出字段行。
5. 规范 `emit` 按架构字段名再按查询字段标识符排序叶字段；按 `outputIndex` 排序组合
   查询输出。`save` 生成的布局按根程序书写输出顺序排序根的数据字段。

### 5.4 联接

1. 编辑配置中的叶没有联接：在一个叶中联接两个表为 `E_UNREPRESENTABLE`。组合查询
   在第一个输入之后每个输入必须有一个联接（`joins.count + 1 == inputs.count`）；
   否则为 `E_UNREPRESENTABLE`。
2. 联接恰有一个等值 `left = right`；两侧都是字段，且都必须解析为子输出键。联接
   类型为 `INNER`、`LEFT`、`RIGHT`、`FULL`；`OUTER` 可在 `LEFT`、`RIGHT` 或
   `FULL` 后接受，`emit` 省略它。程序中其他联接词为 `E_SYNTAX`。
3. 文档中使用其他存储类型（`EQUI`、`NATURAL`、`CROSS`）的链接在预期配置之外；
   当前 `emit` 将其降级为 `INNER JOIN`。图必须无环；循环为 `E_SYNTAX`（编辑）或
   `E_CYCLE`（独立）。
4. 每个输入按构造由 `FROM`/联接链连接；语法没有逗号联接或交叉联接。`apply` 拒绝
   对组合查询输入、联接或输出绑定的任何更改（`E_UNSUPPORTED`）。

### 5.5 谓词

1. 每个谓词是 `field operator (field | literal)`。左字段和右字段针对输入别名和
   架构字段（叶）或子输出键（组合）解析。字面量是字符串或数字；其存储形式是解码
   后的字符串。包含反斜杠的字符串字面量在编辑配置中为 `E_UNREPRESENTABLE`。
2. 谓词按书写顺序用 AND 连接，重复谓词是冗余而非错误。没有 `OR`、`IN`、`LIKE`、
   `BETWEEN`、函数、子查询、`NOT`、`IS NULL` 或 `NULL` 字面量。
3. 操作数无法忠实比较的谓词在组合查询中为 `E_TYPE`；叶谓词遵循其驱动的比较。
   `apply` 替换每个编辑查询的所有谓词，并绑定到现有字段行。存储顺序是程序顺序。
4. 编辑配置中 `ORDER BY` 至多接受一个排序；更多为 `E_UNREPRESENTABLE`。其字段必须
   解析为捕获字段（叶）或子输出键（组合），否则为 `E_BINDING`。`ASC` 为默认；
   `emit` 总是写出 `ASC` 或 `DESC`。
5. 当前 `emit` 将每个谓词用括号括起；MADQL 解析器不接受带括号谓词。因此对带任何
   谓词的文档，`emit` 以 `E_INTERNAL`（退出 9）失败且不写出文本（§6.1）。

### 5.6 根与可达性

1. 恰需要一个 `ROOT <query symbol>;`，符号必须命名已声明查询（编辑配置为
   `E_BINDING`；独立检查器为 `E_ROOT`）。
2. 单查询程序必须是叶（`QUERY ... ON ...`）；单个组合查询为 `E_UNREPRESENTABLE`。
   多查询程序必须有组合根；多查询的叶根为 `E_UNREPRESENTABLE`。
3. 不在根上游的查询合法且可独立查看（§2.6）；`emit` 声明它，`apply` 可以像任何其他
   查询一样针对或保留它。一个查询可以供给多个消费者。图必须无环。
4. 标准单查询报表没有存储根行；`emit` 把默认叶查询命名为 `ROOT main;`，`apply`
   保留无根状态。组合中保留存储根；`apply` 不更改它。试图更改根形状的程序应用会被
   上述程序检查拒绝。

### 5.7 离线与绑定检查

| 命令 | 读取 | 写入 | 检查与连接 |
| --- | --- | --- | --- |
| `run` / `madql run` | 程序、绑定或文档 | 行或文件 | 语法、符号、引用、输出、实时字段/类型、凭据；连接 |
| `check` / `madql check` | 程序、可选绑定/文档 | 无 | 图检查；`--live` 或快照增加文档/目录检查；`--for-save` 需要 `--bindings` 加 `--live` 或 `--snapshot`，并仅在 `--snapshot` 时求值保存配置可表示性 |
| `plan` / `madql plan` | 程序、绑定或文档 | 无 | 执行阶段与 SQL；不读行；`--live` 可选 |
| `madql save` | 程序、绑定、快照或实时元数据 | 新 `.mad` | 解析、绑定、捕获架构、编辑配置诊断、生成布局；实时捕获为密码源连接 |
| `madql emit` | `.mad` | 文本到 stdout 或 `--out` | 离线；配置/形状和规范自解析；无凭据 |
| `madql apply` | 程序、基础 `.mad` | 新 `.mad` | 离线；文档提供的架构、编辑配置诊断、结构检查、可选 `--if-match`；无凭据或绑定 |

`check --for-save` 报告 `saveable` 和 `saveDiagnostics`，并在 `checksPerformed` 中
加入 `save-profile`。其保存配置可表示性诊断仅在提供 `--snapshot` 时求值；使用 `--live`
且无快照时，`check --for-save` 运行独立/目录检查，不求值可表示性，并报告
`saveable: true` 和空的 `saveDiagnostics`（部分投影程序退出 0）。没有 `--bindings` 或
`--against` 时，`check` 报告 `level: "graph"`；有绑定但无目录时报告
`documentChecks: "pending"`。快照模式离线，拒绝认证、`--live` 和 TLS 选项；`--live` 与
`--snapshot` 互斥。快照必须完整，其 `logicalName` 必须匹配已声明源；无 `logicalName` 的
单源快照继承程序的唯一源符号。`apply` 对文档执行相同的配置检查，没有强制模式。`--param`
和 `--params` 以 `E_UNSUPPORTED` 拒绝。

---

## 6. 序列化、apply 与保留

`emit` 和 `apply` 是编辑配置的序列化操作。它们离线，不连接任何源。`save` 是逆操作：
把已检查程序降低为带源、架构、查询图、节和生成表布局的新文档。

### 6.1 规范文本与 emit

`madql emit DOC [--out PATH]` 写出一段 UTF-8 程序，首行为 `MADQL 1;`，末尾 LF，无
BOM。`--out PATH` 原子写出文件并替换现有路径；无 `--out` 或 `--out -` 写到 stdout；
`--json` 需要 `--out PATH` 并报告 `path` 和 `bytes`（否则用法 `E_USAGE`）。`emit`
只读取文档，从不刷新也不写缓存。

规范规则：

1. 源声明在前，按源符号去重，按依赖顺序查询中的首次使用顺序排列；如果有源则后跟
   一个空行。
2. 查询定义按依赖顺序（上游查询在消费者之前）跟随；根最后以 `ROOT <symbol>;` 命名。
3. 关键字大写；`SELECT` 和 `FROM` 两空格缩进；每个查询一个声明，空行分隔；无制表符；
   无注释。
4. 符号和标识符若匹配 `[A-Za-z_][A-Za-z_0-9]*` 且不是关键字则裸写；否则用双引号和
   双写引号括起。
5. 叶为 `QUERY <symbol> ON <source> AS`，`SELECT <fields>` 按规范字段顺序，
   `FROM <table> AS <alias>`；`AS <alias>` 总是发射。组合查询为 `QUERY <symbol> AS`，
   输出按 `outputIndex` 排序，`FROM <child> AS <alias>`，每个联接
   `INNER|LEFT|RIGHT|FULL JOIN <child> AS <alias> ON <left> = <right>`；省略 `OUTER`。
6. 谓词写为 `(<left> <op> <right>)`，按存储顺序用 `AND` 连接；看起来是数字的存储值
   不加引号，其他值用单引号并双写引号。当前 `emit` 随后对带任何谓词的文档自身解析
   检查失败（§6.4）。
7. 单个排序写为 `ORDER BY <alias>.<key> ASC|DESC`；没有存储排序时不写。
8. `emit` 忽略布局节、元素、分组、源端点、凭据、`sqlSourceText` 和其他元数据：只
   写出图。

当文档没有查询、叶不是恰有一个表或有链接、组合查询没有输入或输出、或联接图无法归约
为单一联接树时，`emit` 以 `E_UNREPRESENTABLE` 失败且不写部分文本。当其生成的文本
无法解析时以 `E_INTERNAL` 失败；已知情况是上面的带括号谓词。重新发射未更改的文档是
确定性的；重新应用未更改的已发射叶程序是无操作。

### 6.2 Apply

`madql apply PROGRAM --against DOC --out NEW [--if-match SHA256]`：

1. 解析程序，离线打开 `DOC`，从文档推导源描述符和捕获架构（无 `--bindings`、凭据
   或源连接），并运行编辑配置检查。
2. 拒绝 `--out` 等于 `--against`（用法）、已存在的 `NEW`（`E_CONFLICT`）以及不匹配
   输入字节的 `--if-match` SHA-256（`E_CONFLICT`）。输入从不原地修改。
3. 按存储名称把每个程序查询匹配到现有查询（单个无名叶按位置）；未匹配查询为
   `E_BINDING`。
4. 写入前检查结构标识：叶的输入数、联接、表名、别名、字段集和输出键必须匹配存储
   叶，否则 `E_UNSUPPORTED`；组合查询的输入、联接和输出绑定必须匹配，否则
   `E_UNSUPPORTED`。
5. 删除并重建每个目标查询的谓词和单个排序，绑定到现有 `RptqQueryField` 行。不删除
   或重建查询、表、字段、链接、节、分组或源。
6. 在 `NEW` 旁写出暂存临时文档，读回并以无覆盖原子重命名发布。任何失败时 `NEW`
   不变且 `DOC` 不变。命令不刷新；新文件没有缓存（之后的 `result` 在 `mad refresh`
   前以 4 和 `E_NO_RESULT` 退出）。
7. 使用 `--json` 时，成功体包含 `path`、`bytes` 和 `queries`（程序的查询数）；不报告
   差异或来源决定。

当前 apply 限制（已验证行为）：

- 叶输出别名是结构不匹配：更改或添加输出键为 `E_UNSUPPORTED`。
- 对组合查询，存储输出比较包括每个子字段行，包括非输出字段。对省略任一子输出的
  已发射组合无更改应用会以 `E_UNSUPPORTED` 失败。当每个子输出都以其存储键存在时
  （跨全部输出集重命名只有在所有字段仍是输出且键唯一时有效），无更改 apply 成功。
- 对只命名组合中某些查询的程序应用对这些查询成功，并保持其余不变。

### 6.3 保留

`apply` 保留以下内容，且暂存写入从不部分更新：

- 每个查询的布局节、行、元素、排版、几何和字段绑定（`referencesQueryField` 标识
  保留）；
- 每个 `RptqQueryGroup` 及其分组头/尾节；
- 每个源的 `RptqDatabase` 和 `RptqDatabaseCredentals` 行、端点、驱动 ID 和用户名
  提示；凭据从不复制到程序或输出文本；
- 文档行、纸张大小、元数据 plist、缩略图和所需能力记录；
- 程序未针对的每个查询，以及每个查询的 ID、表别名、drop 索引、链接、字段行、
  输出键和输出顺序；
- 每个查询的 `sqlSourceText`；与早先提出的策略不同，`apply` 既不清理也不标记过期，
  也不报告来源变更。

字段标识为 `(查询, 查询表, 架构字段)`。因为 `apply` 拒绝表、字段、链接和输出绑定的
结构变更，它不能通过程序编辑使布局元素的字段引用或分组字段孤立；谓词和排序不被布局
引用。显示字段的布局元素在应用谓词或排序编辑后保留相同 ID 和绑定。可表示叶文档的
无操作 `apply` 保留布局元素 ID，`diff --scope all --exit-code` 报告 `identical`。

### 6.4 拒绝与不可表示形状

| 条件 | 代码 | 界面与行为 |
| --- | --- | --- |
| 叶读取不是恰好一个表，或有联接 | `E_UNREPRESENTABLE` | `save`/`apply` 验证；带 `--snapshot` 的 `check --for-save`；`emit` 也拒绝 |
| 叶遗漏或重复捕获字段 | `E_UNREPRESENTABLE` | 缺失字段按排序列出；不写输出 |
| 查询有聚合输出 | `E_UNREPRESENTABLE` | 使用布局聚合元素 |
| 查询有 `GROUP BY` | `E_UNREPRESENTABLE` | 使用布局分组带 |
| 查询有多个排序 | `E_UNREPRESENTABLE` | 存储查询有一个排序；不写输出 |
| 重复输出键 | `E_SYNTAX` | 编辑配置诊断；退出 6 |
| `SELECT *` | `E_UNSUPPORTED` | 解析器拒绝；退出 6 |
| 包含 `\` 的字符串字面量 | `E_UNREPRESENTABLE` | 便携谓词值无法安全存储 |
| 重复组合输入别名 | `E_UNREPRESENTABLE` | 每个别名一个输入表行 |
| 组合联接 != 输入 - 1 | `E_UNREPRESENTABLE` | 每个联接输入一个等值条件 |
| 多查询的叶根；单个组合查询 | `E_UNREPRESENTABLE` | 根形状规则（§5.6） |
| 未知源、表、字段、查询、输入、谓词或排序字段 | `E_BINDING` | 编辑验证；独立检查器使用 `E_SOURCE`/`E_FIELD`/`E_REFERENCE`/`E_ROOT` |
| 重复查询符号或图循环 | `E_SYNTAX` | 编辑配置；独立配置使用 `E_DUPLICATE`/`E_CYCLE` |
| apply 结构变更 | `E_UNSUPPORTED` | 输入、联接、表、别名、字段、输出绑定；无输出 |
| apply 未匹配查询 | `E_BINDING` | 不创建或删除查询 |
| emit 文档无查询、多表叶、无输入/输出或不可联树 | `E_UNREPRESENTABLE` | 无部分文本 |
| 带括号谓词 emit 自解析失败 | `E_INTERNAL` | 退出 9；无部分文本 |
| 缺失快照、不完整快照或端点不匹配 | `E_SNAPSHOT` | `save`/`check --for-save` 快照验证 |
| 快照逻辑名未声明 | `E_BINDING` | 快照验证 |
| 已存在目标或过期 `--if-match` | `E_CONFLICT` | 退出 7；输入和目标不变 |

其他当前实现限制：

- 叶输出 `AS` 别名被带 `--snapshot` 的 `check --for-save` 和 `save` 接受（这种快照检查
  报告 `saveable: true`），但 `save` 不存储、发射或保留它：存储叶使用架构字段名。之后
  `apply` 看到不同的输出键集合并以 `E_UNSUPPORTED` 拒绝。
- 具有存储链接类型 `EQUI`、`NATURAL` 或 `CROSS` 的文档在预期配置之外；当前 `emit`
  会静默地将其发射为 `INNER JOIN`。
- 存储查询排序被保留和发射；文档刷新路径的可见行顺序不受本规范保证。
- 原生 SQL 输入文本（`sqlSourceText`）和布局状态不是不可表示的：`emit` 读取编译
  后的查询图并忽略布局；`apply` 保留两者。依赖报表的叶投影不在程序中表达。

### 6.5 实际 save -> emit -> apply 与拒绝示例

创建离线 SQLite 夹具和匹配程序：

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

捕获架构并运行完整的 save -> emit -> apply 流程：

```sh
mad sources capture --bindings sources.json --source sales --out sales.schema.json --json
mad check sales.madql --bindings sources.json --snapshot sales.schema.json --for-save --json
mad madql save sales.madql --bindings sources.json --snapshot sales.schema.json --out sales.mad --json
mad madql emit sales.mad --out emitted.madql
mad madql apply emitted.madql --against sales.mad --out applied.mad --json
```

预期行为：`sources capture` 退出 0 且 `complete: true`；`check --for-save`（使用所示的
`--snapshot`）退出 0、`saveable: true`、`saveDiagnostics` 为空；`save` 退出 0、
`layout: true`、
`liveValidation: "pending"`、`outputs: ["amount", "id", "region"]`（排序的架构字段名；
生成布局的数据字段保持程序顺序 `id`、`region`、`amount`）；`emitted.madql` 包含：

```
MADQL 1;
SOURCE sales;

QUERY main ON sales AS
  SELECT s.amount, s.id, s.region
  FROM sales AS s
  ORDER BY s.id ASC;

ROOT main;
```

无更改应用该文本退出 0；`diff sales.mad applied.mad --scope all --exit-code` 打印
`identical`，布局节和元素 ID 不变，`mad result applied.mad` 在刷新前以 4 和
`E_NO_RESULT` 退出。

现在应用谓词编辑。更改后的程序（相同字段）为：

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

`mad madql apply filtered.madql --against sales.mad --out filtered.mad --json` 退出 0；
布局 ID 保留；`mad refresh filtered.mad --json` 发布两行，`mad result filtered.mad
--json` 返回列 `"sales0"."amount"`、`"sales0"."id"`、`"sales0"."region"`，行为
`["40.00", 1, "North"]` 和 `["20.00", 3, "North"]`。`mad madql emit filtered.mad
--out filtered.madql` 当前被拒绝：退出 9、`E_INTERNAL`、消息
`The emitted program does not parse: Expected a name.`，且无输出文件（§6.1 的谓词
括号限制）。

已验证的不可表示程序（缺少捕获字段 `region`）为：

```
MADQL 1;
SOURCE sales;
QUERY sales ON sales AS
  SELECT s.id, s.amount FROM sales AS s;
ROOT sales;
```

对于文件 `bad.madql` 中的该程序，`check --for-save --bindings sources.json --snapshot sales.schema.json` 和
`madql save` 都以 6 退出，`check` 中 `saveable: false`、`code: "E_UNREPRESENTABLE"`、
消息 `The query 'sales' does not select every field of 'sales'; missing: region. A
stored leaf projects all fields, so a layout element can bind to any of them.`，
`saveDiagnostics` 命名 `query: "sales"`、`field: "region"` 以及 span 字节 29–34；
不创建 `bad.mad`。`check --for-save --bindings sources.json --live` 不求值保存配置诊断，退出 0、`saveable: true`
和空的 `saveDiagnostics`。

已验证的结构编辑拒绝使用更改后的输出键：

```
MADQL 1;
SOURCE sales;

QUERY main ON sales AS
  SELECT s.id AS ident, s.region, s.amount
  FROM sales AS s
  ORDER BY s.id ASC;

ROOT main;
```

`mad madql apply changed.madql --against sales.mad --out changed.mad --json` 退出 6、
`E_UNSUPPORTED`、消息 `Apply cannot change the leaf 'main' fields or output keys; save a
new report instead.`，且不写 `changed.mad`。叶表或别名更改、组合输入/联接/输出绑定
更改、组合联接类型更改都以同样的 `E_UNSUPPORTED` 失败；不匹配的 `--if-match` 退出 7、
`E_CONFLICT`，且不写输出。

编辑不是重建。`save` 从已验证程序、绑定和捕获架构创建新文档，使用存储分配的 ID 和
生成表布局。`apply` 编辑现有文档的谓词和排序，不更改其查询标识、布局、分组、源或
元数据。更改源端点或凭据是 CLI/运行时操作，不是 MADQL 编辑；重建现有文档布局或
更改架构不是程序操作。

---

## 7. 验收语料库

`Checked-in test` 行由命名的已检入测试执行。`Built mad binary` 行是在当前 master 上
对构建后的 `mad` 二进制手动验证的，尚无专用的已检入进程断言。`Future design` 行是
设计目标，不是当前缺口。

| 用例 | 覆盖 | 依据 |
| --- | --- | --- |
| 双源演示程序、精确列与行、JSON 封装 | `CLI/Tests/run-cli-tests.sh`（子串检查）和构建后的 `mad` 二进制（完整封装） | 已检入测试 + 手动验证 |
| 解析器/检查器诊断：`E_VERSION`、`SELECT *` 的 `E_UNSUPPORTED`、`E_DUPLICATE`、`E_CYCLE`、`E_ROOT`、`E_FIELD`、分组 `E_SYNTAX`、UTF-8 span | `MAD/MADTests/MADQLTests.m` | 已检入测试 |
| 精确小数 `SUM`/`AVG`/`MIN`/`MAX`、声明标度、38 位/溢出/非有限/非整数 `E_UNREPRESENTABLE`、NULL 聚合 | `MAD/MADTests/MADQLTests.m` | 已检入测试 |
| 本地比较 `E_TYPE`、联接唯一性警告、独立源警告、行上限 `E_LIMIT`、分页 | `MAD/MADTests/MADQLTests.m`（行上限、分页、非空警告）和构建后的 `mad` 二进制（`E_TYPE`、警告文本） | 已检入测试 + 手动验证 |
| 缺失绑定 `E_SOURCE`、错误语法 `E_SYNTAX`、无根 `ORDER BY` 的 offset `E_UNSUPPORTED` | `CLI/Tests/run-cli-tests.sh` | 已检入测试 |
| 类型化运行时参数（INTEGER、DECIMAL、TEXT、BOOLEAN、DATE/TIME/TIMESTAMP/TIMESTAMPTZ、NULL）、连接前验证、本地/源绑定、跟踪脱敏 | `CLI/Tests/run-madql-select-tests.sh` 与 `MAD/MADTests/MADQLTests.m` | 签入测试 |
| `save`/`check --for-save --snapshot` 以 `E_UNREPRESENTABLE` 拒绝部分叶投影且无文件 | `CLI/Tests/run-authoring-tests.sh`（`save`）和构建后的 `mad` 二进制（`check --for-save --snapshot`） | 已检入测试 + 手动验证 |
| `check --for-save` 保存配置诊断需要 `--snapshot`；`--live` 不求值可表示性（部分程序报告 `saveable: true`、空 `saveDiagnostics`） | 构建后的 `mad` 二进制 | 手动验证（无专用已检入测试） |
| 一次性 `mad describe --query N` 活跃编译列 vs. `serve` `describe` 按存储别名的逐表列 | 构建后的 `mad` 二进制 | 手动验证（无专用已检入测试） |
| save、emit、run 和无更改 apply 保留布局 ID；`diff` 报告相同 | `CLI/Tests/run-authoring-tests.sh` | 已检入测试 |
| 过期 `--if-match` 和已存在目标为 `E_CONFLICT` 且无输出 | `CLI/Tests/run-authoring-tests.sh`（过期 apply、已存在 save 目标）和构建后的 `mad` 二进制（已存在 apply 目标） | 已检入测试 + 手动验证 |
| 组合 emit（来自 `compose build`）和结构联接类型更改以 `E_UNSUPPORTED` 拒绝且无输出 | `CLI/Tests/run-authoring-tests.sh` | 已检入测试 |
| 聚合、`GROUP BY`、多个排序、多表叶以 `E_UNREPRESENTABLE` 拒绝 | 构建后的 `mad` 二进制 | 手动验证 |
| `apply` 编辑谓词、刷新过滤行、布局 ID 保留 | 构建后的 `mad` 二进制 | 手动验证 |
| 带谓词文档的 emit 失败 `E_INTERNAL`；叶输出别名不保留；重新应用其组合查询只投影部分子输出的已发射组合失败 `E_UNSUPPORTED` | 构建后的 `mad` 二进制 | 手动验证（当前限制） |
| 叶别名、自由输入别名、布局/字段标识保留、源端点保留 | 构建后的 `mad` 二进制 | 手动验证 |
| 通过编辑配置创建/删除查询 | 未来设计 | §8 决定 2 |
| 存储显式叶输出列表和投影模式选择加入 | 未来设计 | §8 决定 1 和 12 |
| `GROUP BY`/`ORDER BY` 映射到布局分组和节 | 未来设计 | §8 决定 3 |
| 参数、类型化字面量、`NULL`/`IS NULL`、排序规则控制 | 未来设计 | §8 决定 6 |
| 围绕 MADQL 的布局交换；最终统一语法 | 未来设计 | §8 决定 8 和语言方向 |

编辑语料库在构建引擎的 Linux、Windows 和原生 macOS 上同一引擎修订运行。只解析的
构建不符合要求：必须按 §6.3 保存、发射、应用、重新打开并保留布局。

---

## 8. 未来 MADQL 方向与未决决定

本节是未来设计方向，不是当前缺口的描述。本文件描述的 MADQL 1 实验性语法不是兼容
承诺：即将推出的语言将称为 MADQL，不要求接受实验性查询文本。在新定义落地前，已实现
代码仍是当前行为和保留保证的参考。

| # | 决定 | 当前实验性状态 | 未来方向 |
| --- | --- | --- | --- |
| 1 | 叶投影 | 独立配置显式有序输出；编辑叶列出每个架构字段 | 定义一种存储叶投影表示、唯一键和稳定顺序 |
| 2 | 创建与 ID | `madql save` 以存储分配 ID 创建新文档；`apply` 不能创建/删除查询 | 决定未来程序是否创建查询，还是保持现有文档编辑 |
| 3 | 分组与呈现分组 | 独立配置 `GROUP BY`/`ORDER BY` 和聚合；编辑拒绝并保留布局分组 | 仅在节创建/删除安全后把分组映射到布局分组/节 |
| 4 | 联接类型 | 程序支持 `INNER`、`LEFT`、`RIGHT`、`FULL`；其他存储类型 emit 时降级为 `INNER` | 决定存储的 `EQUI`/`NATURAL`/`CROSS` 是拒绝还是显式表示 |
| 5 | SQL 输入来源 | `apply` 原样保留 `sqlSourceText` 且不报告 | 选择更改时清理、标记过期或拒绝，并在结果中报告 |
| 6 | 字面量类型、NULL 和排序规则 | 存储将谓词值保持为字符串；无 `NULL`/`IS NULL` 或排序规则覆盖 | 在声称一致性前固定类型化字面量、NULL 和逐驱动转换规则 |
| 7 | 架构和目录限定 | 捕获架构保存表/字段名；点名是捕获名 | 定义限定名拼写，而不是发明第二套语法 |
| 8 | 布局交换 | 布局不在 MADQL 中；存在独立布局命令 | 保持查询与布局规范分离并保护每次往返 |
| 9 | 跨驱动相等 | 组合比较使用本地 SQLite；不忠实比较失败 `E_TYPE` | 保持显式失败；不静默转换 |
| 10 | 语言与文档命名 | `MADQL 1` 程序版本独立于引擎和格式版本 | 为机器可读契约版本化，并以 `E_VERSION` 拒绝未知语言版本 |
| 11 | 公共架构界面 | 独立配置公开输出；文档公开活跃加必需列 | 定义稳定公共架构及 `describe`/`node-result`/导出的报告方式 |
| 12 | 投影模式选择加入 | 编辑叶始终使用布局驱动的全字段查询 | 决定逐查询标志或显式声明，要求有意选择加入和迁移 |
| 13 | 源绑定与授权 | 绑定文件或 `--against` 加独立凭据模式；秘密留在外 | 在每个界面中保持绑定和授权在程序文本之外 |
| 14 | 无文档执行 | 执行器在隔离 SQLite 中物化中间查询并返回类型化结果 | 考虑流式处理而不改变结果语义或缓存行为 |
| 15 | 保存到 `.mad` | `madql save` 创建带生成表布局的文档；需要绑定和架构 | 在未来语言中定义无布局或提供布局的保存 |

---

## 9. 交接摘要

- **此查询公开哪些数据？** 在独立配置中，程序的显式有序输出；调用者无需文档或布局
  即可获得类型化列、行和行数。在编辑配置中，叶的运行时列是文档的活跃加必需字段；
  `node-result` 或节点导出是权威读取，而不是 `describe` 或程序文本。组合查询公开其
  有序输出键。
- **编辑和重新应用后保留什么？** `emit` 读取文档而不更改它。`apply` 写出新文档，
  保留查询 ID、未针对查询、表、别名、字段标识、链接、输出键与顺序、布局元素与绑定、
  分组与分组节、源行、端点、凭据、纸张、缩略图、元数据和 `sqlSourceText`。它替换
  目标查询的谓词和一个排序；结构变更为 `E_UNSUPPORTED`；被拒绝的编辑不写任何内容
  并保持输入和目标不变；新文档在刷新前没有缓存。
- **从空目录创作需要什么？** 提供源绑定和捕获架构时，`madql save` 已能从程序创建
  报表并生成可编辑表布局。布局创作是独立的布局命令；布局交换、无布局报表、参数和
  最终 MADQL 语法仍是未来设计（§8）。

---

## 10. 参考资料

- [`docs/developers/cli.md`](cli.html) — 当前 CLI 命令、选项、示例和编辑配置限制。
- [`docs/developers/cli-spec.md`](cli-spec.html) — 命令、进程、输出、凭据、布局和平台
  契约。
- [`docs/developers/sql-entry.md`](sql-entry.html) — MADQL 编辑配置不用于替换的独立
  SQL 输入解析器/编译器。
- [`docs/developers/data-object.md`](data-object.html) — 定义、架构和结果集契约；活跃
  字段与单查询事实。
- [Composition Reports](../composition.html) — 每个节点都是报表；根是默认节点。
- [`docs/developers/data-sources.md`](data-sources.html) — 源标识、端点规范化与凭据绑定。
- `MAD/Source/rptq/store/MADStoreSchema.m` — 查询图实体；编辑配置保留这些行。
- `MAD/Source/MADQueryFull.m` — 叶与组合查询编译器；
  `MAD/Source/MADQueryActiveQueryFields.m` — 活跃字段规则；
  `MAD/Source/MADOperationRefresh.m` — 父节点对叶施加的必需字段。
- `CLI/Source/Authoring/MADCLIEditingProfile.h` 和 `.m` — 编辑配置诊断、save 降低、
  规范 emit 与 apply/保留。
- `CLI/Source/Commands/MADCLIAuthoringCommands.m` 和
  `CLI/Source/Commands/MADCLIQueryCommands.m` — `check --for-save`、`madql save|emit|apply`
  以及独立命令注册。
- `MAD/Source/MADQL/` — 程序解析器、检查器、执行器和结果模型；
  `MAD/MADTests/MADQLTests.m` — 语法、检查器和执行器测试。
- `CLI/Tests/run-cli-tests.sh` 和 `CLI/Tests/run-authoring-tests.sh` — 独立 MADQL 与
  创作/编辑界面的进程测试。
