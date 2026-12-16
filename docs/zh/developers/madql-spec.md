---
layout: default
title: "MADQL（当前实现）"
description: "已实现的 MADQL 候选 2 独立配置与修订版本 5 文档配置：语法、类型化参数、持久化、规范文本，以及旧版 MADQL 1 编辑边界。"
lang: zh-CN
---

# MADQL（当前实现）

**Stage 3C 实现说明。** 当前 `master` 以三种配置实现 MADQL：
**独立配置**（§0），由 `mad run`、`mad check`、`mad plan`、
`madql run|check|plan` 别名、`mad sources list|show|test|schema` 和 `mad demo` 执行；
**现代文档配置**，把现代候选 2 程序（`SELECT`/`WITH`/`PARAMETER`）持久化为
**修订版本 5** `.mad` 文档，并支撑 `check --for-save`、`madql save`、`madql emit`、
`madql apply`、文档 `refresh`/`export`、`describe`、`query` 和 `validate`；以及
**旧版编辑配置**，仍仅为 `madql save|emit|apply` 和 `check --for-save` 接受历史
`MADQL 1;` 文本。现代文档配置对支持的候选 2 构造无损，并对不支持的形状以带代码的
诊断拒绝，而不是近似处理。独立程序以及现代文档 `refresh`/`export` 均实现了类型化
参数；值会在凭据、连接、发布或产物创建之前验证，并且绝不存储在 `.mad`、缓存、
收据或日志中。能力 `madql-definition` 声明容器依赖（§2.1）。

**Stage 3A/3B 基础。** 现代语法支持嵌套 `SELECT` 关系、`WITH` 定义、作用域别名、
表达式、联接、分组、聚合、`DISTINCT`、报表分组键、带 `NULLS FIRST`/`NULLS LAST`
的排序以及类型化参数。独立程序在隔离的私有 SQLite 工作区中物化中间查询，应用精确
小数与 NULL 语义，并按每个源查询、中间节点和最终结果（而不是跨独立叶子的总和）
强制执行 `--max-rows`/`--max-bytes`，同时在工作区上执行 `--max-temp-bytes`。历史
`MADQL 1;` 语法不被独立命令或现代文档命令接受；它仅限于旧版编辑配置（§4–§5）。

**SQLite 声明类型。** 旧版 SQLite 架构导入会把 `INT` 家族映射为 Integer，
`CHAR`/`CLOB`/`TEXT` 映射为 String，`BLOB` 或空映射为 Blob，`REAL`/`FLOA`/`DOUB`
映射为 Double，`MAD_DECIMAL` 标记映射为 Decimal。不属于任何已识别家族的声明类型——
包括 `DATE`、`DATETIME`、`TIME`、`TIMESTAMP`、`MONEY`，以及没有标记的
`NUMERIC`/`DECIMAL`——会落入 `MADDataTypeNumber`；存在刻度时保留它（例如
`NUMERIC(10,2)`），而不带括号的 `DATE`/`DATETIME`/`MONEY` 不携带时间/货币标记。
Stage 3C 有意不重新解释这些旧版映射：现有报表保持其字节和语义，显式的类型化
时间/货币语义需要单独的带版本迁移。MADQL 创作记录目录报告的内容，并拒绝不安全
的数值谓词（例如 Number 列上类似日期的字面量），而不是求值原始算术。

**最新公开稳定版本。** 标记发行版 `v0.8.0`（MAD Designer 0.8.0，引擎 9.1 r5164）
不包含 MADQL 或创作 CLI：其 `mad` 工具只检查、打印 SQL、刷新、导出并写入现有
`.mad` 文档。这里描述的实现在 `v0.8.0` 之后的当前 `master` 上存在，尚未在任何
标记稳定版本中发布。

配套文件 [`cli.md`](cli.html) 和 [`cli-spec.md`](cli-spec.html) 负责命令、进程契约、
凭据、输出封装和平台适配器；本文件负责程序、语法、静态语义、规范文本、到文档查询图
和修订版本 5 扩展的映射，以及持久化、可表示性和保留规则。`MUST` 和 `MUST NOT`
描述已实现配置所要求的行为；§8 只记录剩余限制和决定。


**Stage 3D 实现说明。** 当前 `master` 增加了与显式嵌套和 `WITH` 形式结果一致的具名源直接 JOIN、复合查询（`UNION ALL`、`UNION`/`UNION DISTINCT`、`INTERSECT`、`EXCEPT`）、精确标量函数、`CAST` 以及带符号整数余数 `%`。使用这些新构造的文档写入语言版本 2 并声明能力 `madql-extended`；仅使用语言版本 1 的程序（包括直接 JOIN、嵌套、`WITH`、聚合和参数）仍写入版本 1 与 `madql-definition`，使旧读者无需修改即可解释，并在任何写入前拒绝扩展文档。`INTERSECT ALL` 和 `EXCEPT ALL` 以 `E_UNSUPPORTED · unsupported_set_variant` 拒绝。新词为上下文相关而非保留字，既有持久化标识符保持有效。

---

## 0. 独立配置

MADQL 是一种面向具名、已配置数据源的独立关系查询语言。给定源绑定和授权，作者
可以引用可访问的关系、定义联接和中间查询，并执行程序以获得表格结果。`.mad` 文档、
既有报表图以及报表布局都是可选的：编写或运行独立程序都不需要它们。

程序为源命名；调用者把每个名称绑定到已配置的数据源并提供授权。凭据绝不出现在
程序中。程序的显式输出（而不是报表布局）决定结果列。`.mad` 可以通过
`mad run --against DOC` 可选地提供源绑定；运行并不需要它。

### 0.1 示例：两个源，无报表

下面的现代程序就是 `mad demo` 写出的那个。这里的 `billing` 和 `ledger` 是 SQLite
文件，因此示例可以离线运行；改变 `sources.json`，同一程序即可绑定到 MySQL、
PostgreSQL 或 SQL Server：

```
SELECT
    i.invoice_id,
    i.total,
    p.amount
FROM
(
    SELECT
        Invoice.InvoiceId AS invoice_id,
        Invoice.Total AS total
    FROM billing.Invoice AS Invoice
) AS i
LEFT OUTER JOIN
(
    SELECT
        Payment.InvoiceId AS invoice_id,
        Payment.Amount AS amount
    FROM ledger.Payment AS Payment
) AS p
    ON i.invoice_id = p.invoice_id
ORDER BY
    i.invoice_id ASC;
```

调用者绑定源符号：

```json
{"billing":{"driver":"sqlite3","file":"billing.sqlite3"},
 "ledger":{"driver":"sqlite3","file":"ledger.sqlite3"}}
```

并创建、运行离线 demo：

```sh
mad demo --out trial
cd trial
mad run balance.madql --bindings sources.json --json
```

Invoice 行 `(1, 40)`、`(2, 60)` 与 Payment 行 `(1, 10)`、`(1, 15)` 时，有序列是
`invoice_id`、`total`、`amount`，行是 `(1, "40.00", "10.00")`、
`(1, "40.00", "15.00")`、`(2, "60.00", NULL)`：

```json
{"ok":true,"columns":[{"key":"invoice_id","encoding":"number","name":"invoice_id","type":"Integer"},{"key":"total","encoding":"string","name":"total","type":"String"},{"key":"amount","encoding":"string","name":"amount","type":"String"}],"truncated":false,"commandContractVersion":2,"rows":[[1,"40.00","10.00"],[1,"40.00","15.00"],[2,"60.00",null]],"returned":3,"command":"run","rowCount":3}
```

CLI 负责结果封装和命令契约（[`cli-spec.md`](cli-spec.html)）。语言固定该契约：
源名称在文本之外绑定，凭据在文本之外，程序的输出决定列。`mad run` 接受路径或
`-` 作为程序，接受 `--bindings FILE` 或 `--against DOC`（互斥；两者都未给出时，
它会在程序旁查找 `sources.json`），以及单独的凭据模式。输出格式为 `table`、
`text`、`csv`、`json` 和 `ndjson`；`--json` 写出命令封装。`--param NAME=JSON`
（可重复）和 `--params FILE` 绑定声明的类型化运行时参数，并在连接任何源之前验证；
`--offset` 需要根查询中有显式的 `ORDER BY`，否则以 `E_UNSUPPORTED` 失败。`mad run`
不读取或写入文档的结果缓存。

### 0.1.1 已实现的语法

现代候选 2 语法没有 `MADQL 1;` 文件头：程序以 `PARAMETER` 声明、`WITH` 或
`SELECT` 开始。语法之外的构造会产生诊断，而不是静默近似。

```ebnf
program        = { parameter }, query, [ ";" ] ;
parameter      = "PARAMETER", name, type, [ "NULL" ], ";" ;
type           = "INTEGER" | "DECIMAL", "(", digits, ",", digits, ")"
               | "TEXT" | "BOOLEAN" | "DATE" | "TIME" | "TIMESTAMP" | "TIMESTAMPTZ" ;
query          = [ with ], union_expr, [ report_order ], [ result_order ] ;
with           = "WITH", definition, { ",", definition } ;
definition     = name, "AS", "(", query, ")" ;
union_expr     = intersect_expr, { union_op, intersect_expr } ;
union_op       = "UNION", [ "ALL" | "DISTINCT" ]
               | "EXCEPT", [ "DISTINCT" ] ;
intersect_expr = operand, { "INTERSECT", [ "DISTINCT" ], operand } ;
operand        = select_core | "(", query, ")" ;
select_core    = "SELECT", [ "DISTINCT" ], select_item, { ",", select_item },
                 "FROM", relation, { join }, [ "WHERE", expr ],
                 [ "GROUP", "BY", expr, { ",", expr } ], [ "HAVING", expr ] ;
select_item    = "*" | name, ".*" | expr, [ [ "AS" ], name ] ;
report_order   = "REPORT", "GROUP", "BY", order_key, { ",", order_key } ;
result_order   = "ORDER", "BY", order_key, { ",", order_key } ;
order_key      = table_path, [ "ASC" | "DESC" ],
                 [ "NULLS", ( "FIRST" | "LAST" ) ] ;
relation       = table_path, [ [ "AS" ], name ]
               | "(", query, ")", [ "AS" ], name
               | "(", relation, ")" ;
join           = [ "INNER" ] "JOIN", relation, "ON", expr
               | ( "LEFT" | "RIGHT" | "FULL" ), [ "OUTER" ], "JOIN", relation, "ON", expr ;
table_path     = name, { ".", name } ;
expr           = or_expr ;
or_expr        = and_expr, { "OR", and_expr } ;
and_expr       = not_expr, { "AND", not_expr } ;
not_expr       = "NOT", not_expr | predicate ;
predicate      = additive, [ comparison_op, additive
               | "IS", [ "NOT" ], "NULL"
               | [ "NOT" ], "IN", "(", expr, { ",", expr }, ")"
               | [ "NOT" ], "BETWEEN", additive, "AND", additive
               | [ "NOT" ], "LIKE", additive ] ;
additive       = multiplicative, { ( "+" | "-" ), multiplicative } ;
multiplicative = unary, { ( "*" | "/" | "%" ), unary } ;
unary          = { "+" | "-" }, primary ;
primary        = table_path | ":", parameter_name | literal | aggregate
               | coalesce | searched_case | scalar | cast
               | "(", expr, ")" ;
coalesce       = "COALESCE", "(", expr, ",", expr, { ",", expr }, ")" ;
searched_case  = "CASE", when_arm, { when_arm }, "ELSE", expr, "END" ;
when_arm       = "WHEN", expr, "THEN", expr ;
scalar         = unary_fn, "(", expr, ")"
               | "NULLIF", "(", expr, ",", expr, ")"
               | "ROUND", "(", expr, [ ",", expr ], ")"
               | "SUBSTRING", "(", expr, ",", expr, [ ",", expr ], ")" ;
unary_fn       = "ABS" | "CEILING" | "FLOOR" | "UPPER" | "LOWER" | "TRIM" | "LENGTH" ;
cast           = "CAST", "(", expr, "AS", type, ")" ;
aggregate      = "COUNT", "(", "*", ")"
               | ( "COUNT" | "SUM" | "MIN" | "MAX" | "AVG" ), "(", [ "DISTINCT" ], expr, ")" ;
literal        = "NULL" | "TRUE" | "FALSE" | integer | decimal | string
               | ( "DATE" | "TIME" | "TIMESTAMP" | "TIMESTAMPTZ" ), string ;
comparison_op  = "=" | "<>" | "<" | "<=" | ">" | ">=" ;
```

| 目标 | 允许的来源类型与检查 |
| --- | --- |
| `INTEGER` | Integer 或 Boolean（0/1）；精确整数 Decimal；有符号 64 位范围内的严格十进制文本 |
| `DECIMAL(p,s)` | Integer 或 Boolean；精确 Decimal；严格十进制文本；值必须精确满足精度与标度（仅补零，不可有损舍入） |
| `TEXT` | Text（原值）；Integer；Boolean（`TRUE`/`FALSE`）；按声明标度的 Decimal；规范 Date/Time/Timestamp 文本 |
| `BOOLEAN` | Boolean；Integer 仅 0 或 1；文本 `TRUE`/`FALSE`（ASCII 忽略大小写） |
| `DATE` | Date 原值；严格且日历有效的 `YYYY-MM-DD` 文本 |
| `TIME` | Time 原值；严格 `HH:MM:SS[.fraction]` 文本 |
| `TIMESTAMP` | 无时区偏移 Timestamp 原值；规范无偏移文本 |
| `TIMESTAMPTZ` | 带时区偏移 Timestamp 原值；规范带偏移文本 |

CAST 将 NULL 保持为带类型 NULL。近似浮点和二进制操作数绝不转换；不支持的来源/目标组合为 `E_TYPE · unsupported_cast`，无法精确表示或对目标无效的值为 `E_UNREPRESENTABLE`（`invalid_conversion` 或 `numeric_loss`）。

- 上下文相关词与复合查询。`UNION`、`ALL`、`EXCEPT`、`INTERSECT`、`CAST`、`ABS`、`CEILING`、`FLOOR`、`ROUND`、`NULLIF`、`UPPER`、`LOWER`、`TRIM`、`LENGTH`、`SUBSTRING` 按上下文识别且不加入保留字表，既有持久化标识符保持有效且规范文本不变。`UNION ALL` 连接多重集；`UNION`/`UNION DISTINCT` 与 `INTERSECT`/`EXCEPT` 返回去重行；`INTERSECT` 比 `UNION`/`EXCEPT` 结合更紧，同优先级左结合，括号优先。`INTERSECT ALL`/`EXCEPT ALL` 以 `E_UNSUPPORTED · unsupported_set_variant` 拒绝。操作数必须列数相同；输出名与键来自第一个操作数；每个位置使用公共精确类型（整数加小数成为最大精度的无损小数，NULL 字面量采用已知兼容类型，不兼容类型、全 NULL 无类型位置和不兼容的时区感知为 `E_TYPE`）。去重比较转换后的值：NULL 在集合成员比较中相等，小数按数值、文本按精确 Unicode 码点且不裁剪、不规范化、不折叠大小写。复合查询的最终 `ORDER BY` 只能引用可见输出名（`E_FIELD · unknown_output`）。
- 精确标量函数、CAST 与余数。`%` 仅适用于整数（向零截断、带符号余数、除零拒绝）。`ABS`、`CEILING`、`FLOOR`、`ROUND` 对整数/小数精确运算；`ROUND` 采用远离零的四舍五入，接受可选整数位数并保留操作数标度。`UPPER`/`LOWER` 仅折叠 ASCII，`TRIM` 仅去除 U+0020，`LENGTH` 计 Unicode 标量值，`SUBSTRING` 使用从 1 开始的标量位置与可选长度（起始 0 或负长度为 `E_TYPE`）。`NULLIF` 在精确相等（数值按值比较）时返回带类型 NULL，否则返回第一个参数。`CAST` 保持 NULL 带类型并支持公布的类型转换矩阵；部分数字解析、有损收窄、溢出、非布尔转 BOOLEAN 和无效时间文本为 `E_UNREPRESENTABLE`（`numeric_loss`/`invalid_conversion`）。`CASE` 仅计算选中结果，`COALESCE` 在第一个非 NULL 参数停止。

规则：

- UTF-8，无 BOM。空格、制表符、CR 和 LF 分隔记号；`--` 开始行注释，`/* ... */`
  开始块注释。无效 UTF-8、NUL 字节、未闭合注释或 BOM 是 `E_SYNTAX`。
- 关键字是 ASCII、不区分大小写且保留；保留集合包括 `PARAMETER`、`WITH`、`SELECT`、
  `FROM`、`WHERE`、`GROUP`、`HAVING`、`REPORT`、`ORDER`、`ASC`、`DESC`、`NULLS`、
  联接词、运算符、字面量词、`CASE`/`WHEN`/`THEN`/`ELSE`/`END`、`COALESCE` 和
  聚合名称。保留词用作名称时必须双引号。
- 裸标识符匹配 `[A-Za-z_][A-Za-z_0-9]*`。双引号标识符把内嵌引号加倍，并表示确切
  的解码序列；它不得为空，也不得包含 NUL、CR 或 LF。无引号名称匹配为 ASCII 不区分
  大小写；带引号名称精确匹配。
- 字符串用单引号，把内嵌引号加倍；禁止 NUL。整数是 ASCII 数字；小数是带小数部分的
  ASCII 数字；没有指数。
- 以 `MADQL 1;` 或其他版本头开始的程序以 `E_VERSION` 拒绝（`MADQL has no version
  header; start directly with SELECT, WITH or PARAMETER.`）。只允许一条语句。
- `PARAMETER name TYPE [NULL];` 按顺序声明类型化运行时参数；`:name` 引用它。类型为
  `INTEGER`、`DECIMAL(p, s)`、`TEXT`、`BOOLEAN`、`DATE`、`TIME`、
  `TIMESTAMP` 和 `TIMESTAMPTZ`。重复声明是 `E_DUPLICATE`。
- `WITH` 定义和派生表是词法作用域的，必须命名并通过别名引用，且可由多个父节点共享；
  共享节点每次刷新只执行一次。重复名称、未知引用和环分别是 `E_DUPLICATE`、
  `E_REFERENCE` 和 `E_CYCLE`。
- 表关系使用限定路径 `<source>.<table>`（保留额外的限定符组件）。派生关系需要别名。
  联接支持 `INNER`、`LEFT`、`RIGHT` 和 `FULL`，可选 `OUTER` 以及任意布尔 `ON`
  表达式；不支持 `NATURAL` 和 `CROSS` 联接（`E_SYNTAX`）。带括号的关系保留分组和
  显式括号。
- 表达式支持算术（`+`、`-`、`*`、`/`、一元符号）、比较、`IS [NOT] NULL`、
  `[NOT] IN`、`[NOT] BETWEEN`、`[NOT] LIKE`、`AND`、`OR`、`NOT`、至少两个参数的
  `COALESCE`、`CASE WHEN ... THEN ... ELSE ... END`（必须带 `ELSE`）、类型化字面量
  （`NULL`、`TRUE`、`FALSE`、字符串、整数、小数、`DATE`、`TIME`、`TIMESTAMP`、
  `TIMESTAMPTZ`）以及聚合 `COUNT(*)`、`COUNT([DISTINCT] expr)`、
  `SUM`/`MIN`/`MAX`/`AVG`（可选 `DISTINCT`）。一般函数调用是 `E_SYNTAX`。
- `REPORT GROUP BY` 接受排序键（字段路径，可选 `ASC`/`DESC` 和 `NULLS FIRST`/
  `NULLS LAST`）；它是呈现元数据，不执行关系分组。`ORDER BY` 控制结果行顺序。
  带聚合的 `GROUP BY` 执行关系分组；`HAVING` 过滤分组。
- `COUNT(*)` 统计行；`COUNT(field)` 统计非 NULL 输入；`SUM` 和 `AVG` 返回精确小数；
  `MIN` 和 `MAX` 保留操作数种类；`COUNT` 返回整数。聚合忽略 NULL 输入，全 NULL
  分组返回 NULL。`AVG` 舍入到六位小数。输入物化后，聚合和分组在本地以精确小数算术
  求值：输入超过 38 位有效数字、数值聚合中出现非数值、结果不可表示或溢出、非有限
  值，或值无法容纳到其输出种类，都会以 `E_UNREPRESENTABLE` 失败。SQLite 列声明的
  小数刻度是值的一部分（`NUMERIC(12,2)` 返回 `"40.00"`）。小数排序使用数值比较，
  因此 `10` 排在 `9` 之后。

**本地比较语义。** 组合/本地联接或谓词比较物化后的 SQLite 值。文本相等是精确的
Unicode 码点相等（SQLite `BINARY`），与源排序规则无关。两个操作数必须都是整数/布尔，
或都是文本/日期/时间/时间戳；精确小数、浮点或二进制操作数是 `E_TYPE`，因为 SQLite
无法无损比较它们，而种类不兼容同样是 `E_TYPE`。叶联接或谓词改为遵循其源驱动的
比较；SQLite 数值查询会降为本地物化，使旧版 Number 谓词和排序遵循本地路径。MySQL
没有 `FULL JOIN`；执行会以 `E_UNSUPPORTED` 拒绝它。检查器会警告联接键没有已证明的
唯一性，且多源读取是独立的，而不是一个事务。

语言诊断使用 `E_SYNTAX`、`E_VERSION`、`E_DUPLICATE`、`E_REFERENCE`、`E_FIELD`、
`E_TYPE`、`E_CYCLE`、`E_ROOT`、`E_BINDING`、`E_SOURCE`、`E_CREDENTIAL`、
`E_UNREPRESENTABLE`、`E_UNSUPPORTED`、`E_TIMEOUT`、`E_LIMIT`、`E_INPUT`、
`E_OUTPUT`、`E_GENERATION`、`E_STALE` 和 `E_CANCELLED`。语法或语义诊断在已知时
携带从零开始、末端不含的 UTF-8 字节跨度。CLI 创作接口面还增加 `E_SNAPSHOT`、
`E_CONFLICT`、`E_USAGE`、`E_LAYOUT` 和 `E_INTERNAL`。退出码由
[`cli-spec.md`](cli-spec.html) 负责；在本文件中，验证或配置失败退出 6，目标或
`--if-match` 冲突退出 7，用法错误退出 1，emit 自解析失败退出 9。

### 0.2 与布局无关的投影（独立配置）

独立配置实现与布局无关的投影：查询的显式输出列表（而不是报表布局）决定它暴露的
内容。叶恰好按输出键、按顺序暴露其列出的字段；组合查询暴露其有序输出。仅用于联接、
筛选或分组的字段在内部读取，但不属于公共结果。`SELECT *` 需要目录元数据：离线
`check` 以 `E_UNSUPPORTED` 拒绝它，而 `run` 或 `--live`/`--snapshot` 会把它绑定到
目录。`check`/`run` 扫描语法、符号、引用、输出和绑定（物理字段/类型仅在使用
`--live` 或快照时检查）。

现代文档配置把同样的显式有序公共输出持久化为修订版本 5（§2.2）。旧版 `MADQL 1;`
编辑配置仍要求显式列出每个捕获的架构字段，并把它们全部存储为文档的叶查询字段；该
旧版规则在 §2.2.1 和 §4–§5 中描述。

### 0.3 状态与历史

最初的提案假设叶有存储的 `SELECT` 列表。旧版存储没有：叶生成的 `SELECT` 由活跃
字段驱动，而旧版编辑配置要求叶程序命名每个存储字段。Stage 3C 增加了修订版本 5
扩展，为现代文档存储显式有序公共输出、隐藏内部字段、表达式、联接、分组、排序、
报表分组键和参数声明；`madql save|emit|apply` 和 `check --for-save` 现在为现代
候选 2 文本使用该路径，同时为现有文档保留旧版 `MADQL 1;` 路径。

| 能力 | 当前 master | 备注 |
| --- | --- | --- |
| 独立解析/检查/执行 | **已实现** | `run`/`check`/`plan`、`madql` 别名、`demo`；候选 2 语法 |
| 独立源绑定与授权 | **已实现** | 绑定文件或 `--against`；单独凭据模式 |
| 独立类型化参数、预算与精确小数 | **已实现** | `--param`/`--params`、`--max-rows`/`--max-bytes`/`--max-temp-bytes`、本地物化 |
| 现代文档持久化 | **已实现（修订版本 5）** | `madql save`、容器 1.1 `madql-definition`、规范化定义表和桥接身份 |
| 现代文档 emit/apply/check | **已实现** | 规范输出、语义输出匹配、布局保留、快照/实时 `check --for-save` |
| 文档参数与发布身份 | **已实现** | `refresh`/`export --param/--params`；收据版本 2 声明摘要和带密钥值指纹 |
| 旧版 `MADQL 1;` 编辑配置 | **已实现，狭窄** | `madql save|emit|apply`、`check --for-save`；每叶一表、全部字段、谓词和一个排序；见 §4–§6 |
| 公开稳定版本 `v0.8.0` | **不包含** | 标记发行版中没有 MADQL 或创作命令 |

长期目标不变：定义一种无需报表布局即可理解和使用的多源查询。独立配置和现代文档
配置今天已交付它；旧版配置仅作为临时的 `MADQL 1;` 边界保留。

---

## 1. MADQL 是什么，不是什么

MADQL 有三种运行配置，都已在当前 master 上实现。**独立配置**（§0）定义自己的
查询；源名称由调用者绑定到已配置数据源，显式输出决定结果；不需要 `.mad`、报表图
或布局。**现代文档配置**（§2–§3）把现代候选 2 程序持久化到修订版本 5 `.mad`
文档，从存储结构输出规范文本，在保留布局身份的同时应用兼容编辑，并在刷新时带类型化
参数执行存储的定义。**旧版编辑配置**（§4–§6）仍是历史 `MADQL 1;` 查询图的临时
文本投影：每叶一张表并包含每个捕获字段、可选谓词和一个排序，组合查询按相等条件
联接存储的子节点。当前文档命令是 `madql save`、`madql emit`、`madql apply` 和
`check --for-save`。

| 关注点 | 所有者 |
| --- | --- |
| 目标语法、源引用、投影、静态语义、规范文本、结果形状 | 本文件 |
| 独立运行、源绑定、授权、凭据、输出封装、布局交换 | [`cli.md`](cli.html) 和 [`cli-spec.md`](cli-spec.html) |
| 文档配置的查询图映射和保留规则 | 本文件 |
| 把一条粘贴的 `SELECT` 转换为一个查询 | [`sql-entry.md`](sql-entry.html) |
| 文档和存储格式、查询行身份、布局行、修订版本 5 扩展 | [`.mad` 格式规范](../README.html)、`MAD/Source/rptq/store/MADStoreSchema.m` 和 `MAD/Source/MADQL/MADQLDocumentPersistence.h` |

三条规则在每种配置中都成立：

1. **程序中没有机密或端点。** 在独立配置中，调用者把逻辑源名称绑定到已配置源并
   提供授权。在文档配置中，源符号命名存储的 `RptqDatabase` 行（或 `save` 的绑定
   文件源）；文档记录非机密端点，绝不记录凭据。程序绝不携带主机、端口、数据库、
   用户名、密码或连接字符串。
2. **程序中没有布局。** 独立程序没有布局。文档配置保留布局，把布局元素绑定到稳定
   的公共输出字段，并且绝不在程序文本中表达布局；`save` 生成表格布局，布局交换是
   单独的 CLI 接口面。
3. **输出是程序自己的事。** 现代程序要求显式输出，它们决定持久化的公共结果列；
   仅用于联接、筛选、分组或排序的字段保持私有。旧版 `MADQL 1;` 配置保留其更窄的
   全捕获字段叶规则。

文档配置保留查询身份、布局、分组、源和元数据。`save` 创建新文档；`apply` 写出
新文件，绝不就地编辑其输入。

### 1.1 已实现的配置

| 能力 | 独立配置 | 现代文档配置 | 旧版 `MADQL 1;` 编辑配置 |
| --- | --- | --- | --- |
| 基础文档 | 可选；不需要 | 由 `save` 创建；`emit`/`apply` 需要 | `emit`/`apply` 需要；`save` 创建一个 |
| 源绑定 | 调用者把逻辑名称绑定到已配置源 | 持久化的逻辑源符号位于 `RptqMADQLSource`；非机密端点位于现有 `RptqDatabase` 行 | 源符号由叶名称或文档文件名主干派生 |
| 授权 | 调用者在文本之外提供凭据 | 调用者在刷新时提供凭据；`emit`/`apply` 离线 | 调用者仅实时捕获时提供凭据；`emit`/`apply` 离线 |
| 叶投影 | 显式有序输出 | 显式有序公共输出；私有字段隐藏；`SELECT *` 绑定到目录 | 显式列出每个捕获的架构字段；键默认为字段名 |
| 表达式、联接、分组 | 完整候选 2 语法 | 持久化表达式/联接/关系/分组/排序树 | 字段与字面量上的谓词；单等值联接；拒绝聚合/`GROUP BY` |
| 参数 | 在 `run`/`check`/`plan` 上声明的类型化参数 | 声明持久化于 `RptqMADQLParameter`；在 `refresh`/`export` 提供；无默认值 | 文档没有参数声明；旧版 `check --for-save` 以 `E_UNSUPPORTED` 拒绝 `--param`/`--params` |
| 结果架构 | 由程序定义 | 根公共输出；`describe`/`query`/`validate` 报告驱动 `madql` | 活跃加必需的文档字段 |
| 持久化 | 仅文本 | 修订版本 5 规范化表加规范文本/摘要 | 旧版查询图行 |
| Apply | 不适用 | 语义输出匹配；别名/重排/谓词/联接/排序编辑保留布局和字段身份 | 替换谓词和一个排序；结构性更改被拒绝 |

现有 SQL 输入编译器不被 `madql save`/`emit`/`apply` 使用：SQL 输入通过删除并
重建来替换查询，可能使布局引用孤立。现代文档配置使用修订版本 5 扩展加上稳定的
查询/字段桥接行；旧版配置使用查询图的工厂，保留现有字段身份，并拒绝结构性更改
（`E_UNSUPPORTED`），而不是重建查询。

---

## 2. 文档表示与投影

### 2.1 存储的定义与查询图

旧版文档存储 `RptqQuery` 行图。每个查询拥有零个或多个 `RptqQueryTable` 行
（一个 `RptqDatabaseSchemaTable` 或一个 `upstreamQuery`）、每个架构字段一个
`RptqQueryField`、`RptqQueryLinks`、以 AND 连接的 `RptqQueryPredicate` 行、
`RptqQueryGroup` 行（字段、方向、权重和报表分组分区），以及
`sqlSourceText`/`override`/`overrideText`/`cachedText`。这些实体和列在
`MAD/Source/rptq/store/MADStoreSchema.m` 中声明；联接类型在
`MAD/Source/MADQueryLinkType.h`，谓词运算符在
`MAD/Source/MADPredicateOperator.h`。

**修订版本 5 现代 MADQL 文档**保留该可移植存储，并增加规范化的 `RptqMADQL*`
扩展表。`RptqMADQLProgram` 有一行标记，带有 `formatVersion`（1）、
`languageVersion`（1）、`definitionDigest`（`sha256:` 加规范文本的 64 位小写
十六进制数字）、`rootNodeID` 和保留的规范文本。规范化树存储有序的
`RptqMADQLSource` 符号（每个都指向非机密 `RptqDatabase` 行）、
`RptqMADQLParameter` 声明、带稳定节点 ID（按源顺序为 `q0`、`q1`、……）和词法
作用域的 `RptqMADQLQueryNode` 行、`RptqMADQLSelectItem`、`RptqMADQLRelation`
（带显式联接种类、ON 表达式和括号的表/派生/联接树）、
`RptqMADQLExpression`/`ExpressionArgument` 与 `RptqMADQLNamePath`，以及
`RptqMADQLOrderKey`（区分行 `ORDER BY` 与 `REPORT GROUP BY`）。`RptqMADQLOutput`
把每个节点有序的公共输出映射到稳定的 `RptqQueryField` 桥接行；每个查询节点也有一行
`RptqQuery` 桥接行。结构化行是权威来源；规范文本是次要的，从这些行重新生成，并在
每次读取时根据保留的文本和摘要验证。不存储任何凭据、运行时参数值、默认值或结果行。

容器写入次要版本 1 文件头以及声明 `madql-definition` 和 `query-composition` 的
`requirements.plist`（见[容器章节](../02-container.html)）；较旧的读取器会在打开
存储之前拒绝它。打开、验证或输出绝不重写归档。损坏、不完整、缺失、重复、未知版本
或不匹配的定义会以 `MADStoreErrorInvalidMADQLDefinition` 和 `reason`
（`missing_program_marker`、`missing_extension_table`、`unsupported_format_version`、
`unsupported_language_version`、`invalid_definition_digest`、`invalid_root_node`、
`contradictory_store_version`、`secondary_text_mismatch`、`digest_mismatch`、悬空/
环/映射错误）失败；不会回退到旧版查询图。

### 2.2 叶输出、活跃字段与存储投影

旧版叶查询没有存储的 `SELECT` 列表。其生成的 `SELECT` 是报表数据元素、聚合元素、
条码元素、链接、分组和下游消费者所需的字段集合——`MADQueryActiveQueryFields`——
列名是生成的 `"<queryAlias>"."<schemaField>"` 别名，按别名排序
（`MADQuerySelectExpressionActiveFields`）。全字段形式是设计器预览；刷新使用活跃
集合。每个字段行上都有 `outputKey`/`outputIndex` 列，但旧版叶编译器忽略它们。
旧版组合查询使用 `orderedOutputFieldsWithError:`（具有非空 `outputKey` 的字段按
`outputIndex` 排序）。

现代修订版本 5 查询节点存储 `projectionMode = 1`（显式公共输出）。其有序
`RptqMADQLOutput` 行按书写顺序定义公共结果列，带有稳定键；绑定和
`RptqMADQLSelectItem` 行保留别名和投影顺序。仅用于联接、筛选、分组、排序或子输出
的字段保持为内部节点输出（私有/隐藏字段），除非显式选择，否则绝不作为根输出或布局
字段暴露。布局元素、分组、排序、链接、谓词和公式绑定到公共根输出的稳定
`RptqQueryField` 身份；元素不能绑定到隐藏或内部字段。没有公共输出的根无效。

#### 2.2.1 MADQL 1 中的叶投影

旧版 `MADQL 1;` 配置不接受 `SELECT *`：解析器以 `E_UNSUPPORTED` 拒绝它。它要求
叶程序恰好一次列出每个捕获的架构字段（顺序任意）；`save` 为每个架构字段存储一个
`RptqQueryField`，`emit` 按规范字段名顺序写出它们。已保存旧版文档的运行时列仍是
§2.2 的活跃加必需字段，而不是书写的程序顺序：生成的表格布局按程序输出顺序从左到右
绑定输出字段，刷新选择布局、链接、分组和父节点所需的字段。叶输出别名被 `save`、
带快照的 `check --for-save`、`apply` 和 `emit` 以 `E_UNREPRESENTABLE` 拒绝。

现代候选 2 程序可以使用 `SELECT *`（根据目录解析并存储为星号项，绝不展开为隐藏
列）、显式输出别名、子集投影、有序输出、表达式、`DISTINCT`、分组以及动态
`WITH`/派生关系。`madql save` 把这些输出持久化为公共投影；`madql apply` 按语义
身份而不是仅按序号匹配输出。

#### 2.2.2 带布局、分组和父节点要求的叶

取一个旧版 `Customer` 叶，字段为 `CustomerID`、`CompanyName`、`City`、`Phone`
和 `Country`；其布局显示 `CompanyName`，查询按 `City` 分组，组合父节点按
`CustomerID` 联接。引擎选择 `CompanyName`（元素）、`City`（分组）和
`CustomerID`（父节点必需字段），生成按完整别名排序的别名
`"Customer0"."City"`、`"Customer0"."CompanyName"` 和 `"Customer0"."CustomerID"`。
`Phone` 和 `Country` 不活跃。添加 `Phone` 标签会把它追加到活跃集合；移除引用会
丢弃字段，除非另一个元素、链接、分组或父节点需要它们。没有布局、分组、链接或父节点
要求时，活跃集合为空，旧版刷新以代码 5774 失败。在现代修订版本 5 文档中，布局仅
绑定到显式公共输出；添加输出需要编辑并重新应用程序，被布局引用的输出不能被删除。

#### 2.2.3 字段选择模式

| 模式 | 选择什么 | 用在哪里 | 消费者可寻址 |
| --- | --- | --- | --- |
| 活跃加必需（旧版刷新） | 元素、链接、分组和下游必需字段 | `MADQueryFull` 带 `onlyActiveFields:YES`；旧版刷新 | 叶结果中每个所选列 |
| 全字段 | 每个查询表的每个字段 | 设计器预览；`serve` `query` 回退；`SQLOnlyActiveFields:NO` | 否；它不是刷新结果 |
| 显式有序公共输出（独立与修订版本 5） | 公共输出；内部/私有字段保持隐藏 | 独立执行器；现代文档刷新、布局和导出 | 仅公共输出 |

#### 2.2.4 查找有效架构

旧版叶的有效列取决于文档上下文：其布局元素、链接、分组以及父节点的必需字段。
修订版本 5 节点的公共列是其存储的有序输出。

| 表面 | 报告什么 | 它是有效架构吗？ |
| --- | --- | --- |
| 单次 `mad describe` | 旧版叶的编译活跃字段列/输出键；组合或修订版本 5 节点的有序公共输出；修订版本 5 文档报告 `driver: "madql"` | 对修订版本 5/组合节点的公共输出是；旧版叶输出是活跃投影，不是保留的结果架构 |
| `serve` `describe` 带 `query` | 叶的每个逐表字段（使用存储别名键），或组合节点的有序输出；刷新前也可用 | 对叶否；它是候选字段列表，不是结果列 |
| `layout-model --query N` | 分区、元素、字段绑定 | 否；它显示布局选择哪些字段 |
| `node-result --query N` | 保留结果的实际 `columns` 和 `rows` | 是，刷新之后；对叶和节点是权威的 |
| `export --query N --format json` | 节点的实际列和行 | 是；`json-report` 仅限根 |
| 单次 `mad query` | 旧版/组合查询的生成 SQL；修订版本 5 文档的规范 MADQL 文本带 `driver: "madql"` | SQL 或规范程序，不是架构 |
| `serve` `query` | 优先全字段 SQL，回退活跃 SQL | 否；回退是预览，不是刷新查询 |

单次 `mad describe` 从编译活跃字段查询派生旧版叶列，并报告生成的查询别名键；
`serve` `describe` 用存储别名键报告叶查询表的每个字段。修订版本 5 文档报告
`driver: "madql"` 及其有序公共输出，并从 `tables` 中省略合成的输出表；
`mad validate` 验证存储定义（标记、版本、摘要、树、桥接和规范文本），带 `--live`
时与实时目录绑定。对修订版本 5 文档运行 `mad query` 会打印规范 MADQL 文本，并在
`--json` 中包括桥接图。`mad inspect` 为修订版本 5 文档列出存储的查询桥接行，并且
绝不重写归档。`node-result` 或节点导出仍是实际结果列和顺序的权威读取。

#### 2.2.5 公共架构契约（修订版本 5 已实现）

修订版本 5 为现代文档解决了早先的公共架构问题。每个节点存储投影模式 1：其有序
公共输出是唯一向外可见的列；内部字段、联接键、筛选/分组/排序表达式和子输出是
私有节点状态，除非被选择，否则不在根暴露。旧版修订版本 2–4 文档保持活跃加必需
行为不变，且绝不会隐式迁移。

| 设计 | 公共架构 | 联接键 | 状态 |
| --- | --- | --- | --- |
| A. 仅输出 | 按 `outputIndex` 顺序的 `outputKey` 字段 | 父联接键必须是输出 | 修订版本 5 由 B 取代 |
| B. 输出加隐藏键 | 显式公共输出加内部/私有字段 | 私有字段可被节点使用但不向外暴露 | 现代修订版本 5 文档已实现（投影模式 1） |
| C. 活跃加必需 | 整个活跃加必需结果 | 任意架构字段 | 旧版修订版本 2–4 文档保留 |

### 2.3 表别名、源与输入名称

旧版 `RptqQueryTable` 携带存储的别名；SQL 输入计算别名，生成的 SQL 使用携带索引
的单独查询别名。旧版编辑配置接受每个输入上的可选 `AS` 别名，存储并输出它；叶的
输入别名默认是其表名。`apply` 要求旧版叶程序的表名和别名等于存储值，并拒绝更改。
现代程序在 `RptqMADQLSource` 中持久化逻辑源符号，独立于查询名和别名；多个源符号
可以解析到同一个 `RptqDatabase` 行（例如共享一个 SQLite 文件的 `employees` 和
`periods`），限定表路径持久化在 `RptqMADQLNamePath` 中，带有解码组件和引号标志。
源符号、物理表绑定和根/嵌套结构在现代 `apply` 中是结构性的：增加、删除或重新
绑定它们会以 `E_UNSUPPORTED`（`source_binding_change`/`structural_change`）拒绝。

现代查询的输入是表路径（`<source>.<table> [AS alias]`）、派生表
（`(query) AS alias`）或 `WITH` 名称；引用通过别名限定，并且必须在词法作用域内
解析。输入别名在查询内唯一；重复别名视情况为 `E_DUPLICATE`/`E_SYNTAX`。规范打印器
总是为表关系和派生关系输出显式 `AS` 别名。

### 2.4 联接与谓词

旧版存储持有 `INNER`、`EQUI`、`NATURAL`、`CROSS`、`LEFT OUTER`、`RIGHT OUTER`
和 `FULL OUTER` 链接。在旧版编辑配置中，程序只接受 `INNER`、`LEFT`、`RIGHT` 和
`FULL`，每个带一个 `ON` 等值（可选 `OUTER`）；其他联接词是语法错误。存储的
`INNER` 和 `EQUI` 读作内联接；存储的 `NATURAL` 和 `CROSS` 链接以
`E_UNREPRESENTABLE` 拒绝，而不是静默输出为 `INNER JOIN`。旧版叶恰好读取一张表，
没有联接；组合查询用一个等值连接每个输入。

旧版谓词有一个运算符（`=`、`<>`、`>`、`>=`、`<`、`<=`）、一个左字段，以及一个
右字段或存储值字符串；谓词按书写顺序以 AND 连接。旧版语法中没有 `OR`、`IN`、
`LIKE`、`BETWEEN`、函数、子查询、`NOT`、`IS NULL` 或 `NULL` 字面量。包含反斜杠
的字符串字面量是 `E_UNREPRESENTABLE`。存储的谓词只保留解码后的字符串；输出根据
左字段的驱动类型选择引号。与数值类型左字段比较的值必须是安全的 SQL 数值字面量
（`[+-]?` 加 ASCII 数字和可选小数点；没有空白、指数、引号或 SQL 语法）；否则
save/check/apply/emit 以 `E_UNREPRESENTABLE` 拒绝，而不是不加引号地注入。非数值
左字段总是输出单引号字面量，即使值看起来像数字。左侧为值会被拒绝
（`E_UNREPRESENTABLE`）。

现代修订版本 5 程序存储完整表达式树：带 `INNER`、`LEFT`、`RIGHT`、`FULL`
（可选 `OUTER`）的联接关系、任意 `ON` 表达式、带括号的联接树以及每个关系的显式
别名；谓词和表达式保留字面量种类、整数/小数字文本和精确刻度、布尔、`NULL`、
时间字面量种类和时区文本、运算符、`CASE` 分支、`COALESCE` 参数、聚合（带
`DISTINCT` 和 `*`）以及参数引用。`NATURAL` 和 `CROSS` 联接不在现代语法中
（`E_SYNTAX`）。规范输出打印显式 `AS`、无歧义的联接、必要的括号和确切的字面量
拼写；结构（而不是文本）是权威来源。本地比较使用 §0.1.1 的语义；MySQL 以
`E_UNSUPPORTED` 拒绝 `FULL JOIN`。

### 2.5 分组既是呈现也是定义

旧版 `RptqQueryGroup` 既是查询级排序键，也是报表分组页眉/页脚分区的所有者。旧版
SQL 生成器从不输出 `GROUP BY`；分组和聚合在物化 SQLite 表上计算。旧版编辑配置对
带 `GROUP BY` 和聚合输出的程序以 `E_UNREPRESENTABLE` 拒绝（“使用布局分组带”）；
`emit` 省略分组，`apply` 保留每个分组及其分区。

现代程序区分三个单独存储并输出的子句：关系 `GROUP BY`（可选 `HAVING` 和聚合
输出）减少物化结果中的行；`REPORT GROUP BY` 是持久化的呈现元数据，用于报表分组
键（排序键，不是聚合分组子句），并在 emit/apply 中保留；`ORDER BY` 控制持久化的
结果行顺序，包括方向和 `NULLS FIRST`/`LAST`（规范输出写出 `ASC`/`DESC`，仅当显式
时写出 `NULLS FIRST`；`NULLS LAST` 是默认值并被省略）。行排序和报表分组键保持
分离；`REPORT GROUP BY` 键不意味着关系分组，也不覆盖 `ORDER BY`。报表呈现分组和
聚合元素继续在物化结果上运行。

### 2.6 组合与逐节点报表

组合中的每个节点都是完整报表，拥有自己的查询和布局；根是文档的默认节点，而不是
唯一报表（[组合报表](../composition.html)）。不在根上游的非根节点仍是合法、可查看
的报表。一个节点可以被多个查询以任意有限深度消费；图必须无环。现代修订版本 5
文档按稳定节点 ID 只存储一次共享的中间/`WITH` 节点，并在每次刷新时执行一次。
`madql emit` 打印存储的结构化定义；`madql apply` 拒绝增加、删除或重排查询块、
`WITH` 定义或派生关系（`structural_change`），同时保留未触动的节点及其桥接/布局
身份。

---

## 3. 文档持久化与创作配置

现代文档配置在当前 master 上由 `check --for-save`、`madql save`、`madql emit` 和
`madql apply` 实现，后端是 `MADQLDocumentPersistence`、`MADQLDocumentAuthoring`、
`MADQLDocumentRefresh` 和修订版本 5 存储扩展。程序文本不含存储 ID，也没有 `ID`
关键字：源、查询和输出由程序局部符号和别名命名。`save` 分配存储身份并写出修订
版本 5 新文档；`emit` 读取现有文档；`apply` 从基础文档写出新文档。

### 3.1 程序示例

保存到 `sales.mad` 的现代单源程序为：

```
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
ORDER BY s.id;
```

`madql emit sales.mad` 从存储结构重新生成规范文本：

```
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
ORDER BY
    s.id ASC;
```

规范打印器使用四空格缩进，把多项 `SELECT` 列表和单键 `ORDER BY` 展开为每行一个
项/键，写出显式 `AS` 别名、大写关键字，并仅在需要时引用所有标识符；它以分号和
一个最终 LF 结尾，绝不包括输入中的注释、跨度或空白。它按声明顺序先输出
`PARAMETER` 声明；`GROUP BY`、`HAVING`、`REPORT GROUP BY` 和 `ORDER BY` 按该
顺序出现；联接打印 `INNER JOIN`/`LEFT OUTER JOIN`/`RIGHT OUTER JOIN`/
`FULL OUTER JOIN`；字面量保留精确整数/小数拼写和时间关键字（`DATE`/`TIME`/
`TIMESTAMP`/`TIMESTAMPTZ` 字符串用单引号）。重新解析规范文本并重新输出，逐字节
相同。

从命令行保存并刷新的带参数程序：

```
PARAMETER minimum INTEGER;
SELECT
    r.InvoiceId AS InvoiceId,
    r.Product AS Product,
    r.Amount AS Amount
FROM sales.InvoiceRows AS r
WHERE r.Quantity >= :minimum
ORDER BY
    r.InvoiceRowId ASC;
```

存储的定义保留声明顺序、类型以及精度/刻度/可空性；绝不存储运行时值。
`mad refresh parameter.mad --param minimum=1` 在凭据或源连接之前绑定并验证值；
`mad export parameter.mad --format csv --param minimum=1 --out rows.csv` 对实时
导出做同样的事。省略已声明参数、提供未知或重复值、类型不匹配、为不可空声明提供
null，或小数超出其精度/刻度，都会在打开任何源之前失败；先前的发布被保留。

旧版 `MADQL 1;` 编辑配置仍可供旧版文档使用。其狭窄形状见 §4–§6：叶列出每个捕获
的架构字段，谓词把字段与值或字段比较，组合查询按相等条件联接子节点。

### 3.2 范围与可表示性限制

现代文档可表示性（修订版本 5）覆盖 §0.1.1 允许并由规范化扩展持久化的候选 2
构造：`PARAMETER` 声明与引用；`WITH`/嵌套派生查询与共享节点；有序公共输出、别名、
`SELECT *`、`DISTINCT`；表达式、`CASE`、`COALESCE`、聚合、`GROUP BY`、
`HAVING`、`REPORT GROUP BY`；类型化字面量；带任意 `ON` 的 `INNER`/`LEFT`/
`RIGHT`/`FULL` 联接；带 `NULLS FIRST`/`LAST` 的 `ORDER BY`；以及多个源符号。
`save` 需要源绑定，以及来自 `--snapshot` 或实时捕获的架构；生成的文档是带有
`madql-definition` 和 `query-composition` 的容器 1.1、存储修订版本 5。扩展拒绝
计划没有绑定物理源表的程序（`missing_source`）、表达式/字面量/类型无法精确表示的
程序，或存储结构无法通过回读绑定的程序，而不是写出有损文档。`apply` 需要现有
修订版本 5 文档，并拒绝源符号或物理绑定更改、增加/删除/重排查询块、`WITH` 定义
或派生关系、有歧义的输出匹配、删除被布局引用的输出（`removed_field_referenced`，
带依赖的元素/分组/公式/排序/链接/谓词标识符），以及更改被布局引用输出的种类或
小数刻度（`incompatible_type_change`）。公式元素存储源文本，本构建不对其求值或
渲染：在 `apply` 期间，输出引用依据公式元素所属的查询或布局作用域从原始公式记号
解析，并在输出别名更改时同时替换，保留重复、限定、裸以及带引号/转义的方括号、
花括号、美元花括号、反引号和双引号引用形式，同时保持字面量、注释、标题、元数据和
无关节点不变。语法或引用无法安全解析，或其新名称无法以原始记号形式表示的公式，
会在发布前以 `E_UNSUPPORTED` 和受影响的公式元素 ID 拒绝。

物化的 SQLite 缓存值遵循精确值策略：非有限浮点值、类型化浮点列中的负零（SQLite
`REAL`/`NUMERIC` 亲和性会规范化其符号）、非整数或超出范围的整数（包括无符号溢出）、
格式错误或超出范围的精确小数、无法编码为 UTF-8 的文本，以及超过 SQLite 字节限制的
BLOB，都会在绑定/物化期间以 `E_UNREPRESENTABLE` 拒绝，而不会变成 `NULL` 或近似值。
空文本、嵌入 NUL 的文本、零字节 BLOB 和 SQL `NULL` 保持区别。失败的刷新不会发布
部分行，并保留先前的代。

旧版 `MADQL 1;` 可表示性保持不变：

| 构造 | 结果 | 备注 |
| --- | --- | --- |
| 叶读取的不是恰好一张表 | `E_UNREPRESENTABLE` | 按表拆分为多个查询，并在组合查询中联接 |
| 叶遗漏或重复捕获字段 | `E_UNREPRESENTABLE` | 缺失字段按排序顺序命名 |
| 旧版查询中的聚合输出或 `GROUP BY` | `E_UNREPRESENTABLE` | 文档聚合使用布局元素和分组带 |
| 超过一个排序 | `E_UNREPRESENTABLE` | 旧版存储查询有一个排序字段 |
| 叶输出别名 | `E_UNREPRESENTABLE` | 旧版叶暴露其字段名；使用组合投影 |
| 重复输出键 | `E_SYNTAX` | 编辑配置诊断 |
| 包含反斜杠的字符串字面量 | `E_UNREPRESENTABLE` | 可移植旧版谓词值无法安全存储它 |
| 重复组合输入别名 | `E_UNREPRESENTABLE` | 旧版组合查询无法自联接同一输入 |
| 组合联接数不等于输入数减一 | `E_UNREPRESENTABLE` | 每个被联接输入一个等值 |
| `NATURAL`、`CROSS`、`EQUI` 联接词 | `E_SYNTAX` | 不在旧版编辑语法中 |
| 应用结构性更改 | `E_UNSUPPORTED` | 表、别名、字段、联接、输入或输出绑定更改 |

保存旧版程序会创建源行、架构、查询图、非根节点的结构分区，以及根的可编辑生成表格
布局：报表页眉标题标签、页面页眉列标题，以及按根程序输出顺序排列的明细数据字段。
`save` 总是写出 `"layout": true`；它不创建无布局报表。

---

## 4. 旧版 `MADQL 1;` 编辑配置的具体语法

现代语法是 §0.1.1。本节记录仅由旧版编辑配置（`MADQLProgram`/`MADQLCheck` 和
`MADCLIEditingProfile`）保留的历史 `MADQL 1;` 语法。它不增加 `ID` 关键字，也没有
存储标识符产生式。其关键字包括 `MADQL`、`SOURCE`、`QUERY`、`ON`、`AS`、
`SELECT`、`FROM`、联接词（`INNER`、`LEFT`、`RIGHT`、`FULL`、`OUTER`、`JOIN`）、
`WHERE`、`AND`、`GROUP`、`BY`、`ORDER`、`ASC`、`DESC`、`ROOT`、`COUNT`、`SUM`、
`MIN`、`MAX`、`AVG`。

具体形式是：

- `MADQL version ;` 必须作为程序开始；版本不是 `1` 是 `E_VERSION`。现代
  `SELECT`/`WITH`/`PARAMETER` 程序不是旧版语法：创作命令把它路由到现代路径，
  旧版解析器本身也不接受它。
- `SOURCE name ;` 声明源符号；`QUERY name [ON source] AS SELECT ... FROM ...
  [joins] [WHERE ...] [GROUP BY ...] [ORDER BY ...];` 声明每个查询；`ROOT name;`
  命名返回的查询。带 `ON` 的查询是读取该源物理表的叶；不带 `ON` 的查询是对查询
  符号的组合。
- 输入接受可选 `AS` 别名；联接有一个 `field = field` 等值；谓词把左字段与右字段、
  字符串或整数比较并以 AND 连接；排序在旧版配置中至多一个键；叶必须是单个查询，
  多个查询需要组合根。聚合、`GROUP BY`、超过一项的排序项、`SELECT *`、表达式、
  `OR`、`IN`、`LIKE`、`BETWEEN`、`DISTINCT`、子查询和参数都在旧版配置或语法
  之外。
- 带引号名称用双引号并加倍引号；字符串用单引号并加倍引号；整数是可选 `-` 加 ASCII
  数字，没有指数。字符串字面量中的反斜杠是 `E_UNREPRESENTABLE`。
- 旧版编辑器在解析时拒绝现代语法；现代命令不接受 `MADQL 1;` 程序，并返回
  `E_VERSION`。

---

## 5. 旧版编辑配置的静态语义

现代检查器（`MADQLChecker`/`MADQLBinder`）产生 `E_SYNTAX`、`E_DUPLICATE`、
`E_REFERENCE`、`E_FIELD`、`E_TYPE`、`E_CYCLE`、`E_ROOT`、`E_BINDING`、`E_SOURCE`、
`E_UNSUPPORTED` 和 `E_LIMIT` 诊断，带有从零开始、末端不含的 UTF-8 字节跨度。
旧版编辑配置的诊断来自 `MADCLIEditingProfile`，使用 `E_UNREPRESENTABLE`、
`E_BINDING`、`E_SYNTAX` 和 `E_SNAPSHOT`，诊断对象携带 `code`、`message`、可选
`query`、可选 `field`、可选 `reason` 和 `span`（`startByte`/`endByte`，或
`null`）。`check --for-save` 把现代候选 2 程序路由到共享检查器/绑定器，并根据快照
或实时目录验证 `saveable`；旧版 `MADQL 1;` 程序使用编辑配置的可表示性检查。

### 5.1 命名空间、身份与成员关系

1. 源符号和查询符号是程序局部名称。每个查询符号必须唯一（旧版编辑配置中
   `E_SYNTAX`；现代检查器中 `E_DUPLICATE`）。源符号和查询符号是分离的命名空间。
   现代程序通过限定表路径引用源，通过别名引用派生/`WITH` 名称；旧版规范输出的
   查询符号是存储的查询名、单个无名报表查询的 `main`，或在多查询文档中无名时的
   `q<queryID>`，重复时带 `_2`、`_3`、……后缀；旧版源符号在组合中是叶查询名，在
   单叶报表中是文档文件主名。
2. 文档配置程序中不出现存储 ID。旧版 `apply` 按存储的 `RptqQuery.name` 把每个
   程序查询匹配到现有查询（单个无名叶按位置匹配）；不匹配任何现有查询的程序查询是
   `E_BINDING`。现代 `apply` 按结构以及源/表绑定匹配存储的查询节点；它不能创建或
   删除查询块，也不能改变根/嵌套结构。
3. 声明的源符号必须可解析：`save` 需要每个已使用源的绑定和捕获架构（来自快照文件
   或实时捕获）；`check --for-save` 需要 `--bindings` 加 `--live` 或 `--snapshot`；
   `apply` 要求文档拥有该源，或对于现代文档要求相同的源符号集合和物理表绑定。未知
   源是 `E_BINDING`；缺失、不完整或不匹配的快照是 `E_SNAPSHOT`（不可读快照文件为
   `E_INPUT`）。
4. 现代 `WITH` 名称和派生别名是词法作用域的；同一作用域中的重复名称是
   `E_DUPLICATE`，未解析引用是 `E_REFERENCE`，环是 `E_CYCLE`。共享节点存储一次并
   被每个父节点重用。
5. 在语法允许之处，前向引用是合法的；依赖顺序在执行前解析。环在旧版配置中是
   `E_SYNTAX`，在现代检查器中是 `E_CYCLE`。

### 5.2 输入与别名

1. 在现代查询中，表关系是 `<source>.<table>`（可带额外组件），派生关系是
   `(query) AS alias`，`WITH`/派生引用使用其名称或别名；绑定器根据目录验证物理
   表/字段，并按词法解析别名。旧版叶的单个输入是查询所声明源的物理表，根据该源的
   捕获架构解析；带引号名称精确匹配。
2. 在旧版组合查询中，每个输入是已声明查询符号，不是该查询本身且不产生环（未声明
   子节点为 `E_BINDING`，环为 `E_SYNTAX`）。叶输入和查询输入不能共享同一条
   `FROM`/联接链。
3. 输入别名默认为输入名称；显式 `AS <name>` 被存储。旧版叶的表名和别名在 `apply`
   中是结构性的：更改任一项是 `E_UNSUPPORTED`。旧版组合输入的别名必须在查询内
   唯一；重复别名是 `E_UNREPRESENTABLE`。现代别名在其作用域内必须唯一。
4. 需要时，每个字段引用都由输入别名限定（或从单输入作用域解析）。引用不在作用域
   中的别名是 `E_BINDING`（旧版）或 `E_REFERENCE`（现代）；字段不在该输入的架构
   或输出列表中是 `E_BINDING`（旧版）或 `E_FIELD`（现代）。

### 5.3 投影

1. 旧版叶的输出列表必须恰好包含每个捕获的架构字段一次。缺失字段是
   `E_UNREPRESENTABLE`，按排序顺序命名；多次选择字段是 `E_UNREPRESENTABLE`。
   聚合输出是 `E_UNREPRESENTABLE`。
2. 旧版叶输出的键是其显式 `AS` 名称或字段名；重复键是 `E_SYNTAX`。叶输出别名被
   `save`、带快照的 `check --for-save`、`apply` 和 `emit` 拒绝
   （`E_UNREPRESENTABLE`）；存储的叶使用架构字段名。
3. 旧版组合查询的投影必须是非空输出列表；每个输出是
   `<input>.<childOutputKey> AS <key>`（显式键或子输出键）。输入别名和子输出键必须
   可解析（`E_BINDING`）；重复键是 `E_SYNTAX`；聚合输出是 `E_UNREPRESENTABLE`。
4. 现代选择项是 `*`、`name.*` 或带可选显式或隐式别名的表达式。输出顺序就是书写
   顺序，成为节点有序公共输出以及 `RptqQueryField` 输出键/索引。`SELECT *` 存储为
   星号项，绝不展开为隐藏列；它在绑定时根据目录解析。仅用于联接、筛选、分组、排序
   或子输出的字段是内部/私有的，不是公共根输出。
5. 旧版叶的规范 `emit` 先按架构字段名、再按查询字段标识符排序字段；旧版组合查询
   按 `outputIndex` 排序输出。现代输出文档保留存储的公共输出顺序和显式 `AS` 别名。

### 5.4 联接

1. 旧版叶没有联接：在一个叶中联接两张表是 `E_UNREPRESENTABLE`。旧版组合查询在
   第一个输入之后每个输入必须恰好一个联接（`joins.count + 1 == inputs.count`）；
   否则是 `E_UNREPRESENTABLE`。
2. 旧版联接恰好一个等值 `left = right`；两侧都是字段，并且都解析到子输出键。联接
   种类是 `INNER`、`LEFT`、`RIGHT` 和 `FULL`；`OUTER` 在 `LEFT`、`RIGHT` 或
   `FULL` 之后接受，旧版 `emit` 省略它。
3. 其他类型的存储链接（`EQUI`、`NATURAL`、`CROSS`）在旧版配置之外：`EQUI` 读作
   内联接；`NATURAL` 和 `CROSS` 以 `E_UNREPRESENTABLE` 拒绝，旧版 `emit` 不会将它们
   降低为 `INNER JOIN`。图必须无环；环是 `E_SYNTAX`（旧版）或 `E_CYCLE`（现代）。
4. 现代联接使用完整联接树，带任意布尔 `ON` 表达式和可选括号；`NATURAL` 和
   `CROSS` 是 `E_SYNTAX`，MySQL 在执行时以 `E_UNSUPPORTED` 拒绝 `FULL JOIN`。
   `apply` 拒绝更改源符号、物理表绑定和查询块结构。

### 5.5 谓词

1. 旧版谓词是 `field operator (field | literal)`；左字段和右字段分别根据输入别名和
   架构字段（叶）或子输出键（组合）解析。字面量是字符串或数字；其存储形式是解码后
   的字符串。包含反斜杠的字符串字面量是 `E_UNREPRESENTABLE`。
2. 旧版谓词按书写顺序以 AND 连接；重复谓词是冗余的，不是错误。旧版语法中没有
   `OR`、`IN`、`LIKE`、`BETWEEN`、函数、子查询、`NOT`、`IS NULL` 或 `NULL`
   字面量。现代谓词是任意布尔表达式，使用 §0.1.1 的运算符和字面量。
3. 操作数无法忠实比较的旧版谓词在组合查询中是 `E_TYPE`；叶谓词遵循其驱动的比较。
   旧版 `apply` 替换每个已编辑查询的全部谓词，并把它们绑定到现有字段行。与数值
   类型左字段比较的值必须是安全的 SQL 数值字面量；不安全值被 `save`、
   `check --for-save`、`apply` 和 `emit` 以 `E_UNREPRESENTABLE` 拒绝，而不是不加
   引号地输出。非数值字段总是给字面量加引号，即使它看起来像数字。
4. 旧版配置中的 `ORDER BY` 至多接受一个排序；更多是 `E_UNREPRESENTABLE`。其字段
   必须解析到捕获字段（叶）或子输出键（组合），否则是 `E_BINDING`。`ASC` 是默认值；
   旧版 `emit` 总是写出 `ASC` 或 `DESC`。现代 `ORDER BY` 接受带方向和 `NULLS FIRST`/
   `LAST` 的多个排序键；`REPORT GROUP BY` 键单独存储。
5. 旧版 `emit` 写出不带括号的谓词，并根据左字段类型选择引号；输出可自解析并重新
   输出为相同内容。左侧为值、右侧操作数缺失、运算符未知，或字段不在查询中的谓词
   会被 `E_UNREPRESENTABLE` 拒绝，且不写出部分文本。

### 5.6 根与可达性

1. 要求恰好一个根查询：旧版语法中为 `ROOT <query symbol>;`，现代文本中为单个顶层
   查询（在可选 `WITH`/`PARAMETER` 之后）。未知旧版根是 `E_BINDING`；现代根诊断
   使用 `E_ROOT`。
2. 单查询旧版程序必须是叶（`QUERY ... ON ...`）；单个组合查询是
   `E_UNREPRESENTABLE`。多查询程序必须有组合根；多查询中的叶根是
   `E_UNREPRESENTABLE`。现代程序使用嵌套 `SELECT`/`WITH` 关系，而不是顶层
   `QUERY` 块。
3. 不在根上游的查询在旧版组合中是合法的，且可独立查看；`emit` 声明它，`apply`
   可以像其他查询一样以它为目标或保留它。一个查询可以供给多个消费者；图必须无环。
   现代共享/`WITH` 节点执行一次；每个存储节点都必须从根可达，环、重复 ID 和无效
   作用域父节点会被拒绝。
4. 在标准旧版单查询报表中，没有存储的根行；`emit` 把默认叶查询命名为
   `ROOT main;`，`apply` 保留无根状态。修订版本 5 文档总是存储其根节点和桥接查询；
   打开、验证或输出绝不改变它。

### 5.7 离线与绑定检查

| 命令 | 读取 | 写入 | 检查与连接 |
| --- | --- | --- | --- |
| `run` / `madql run` | 程序、绑定或文档 | 行或文件 | 语法、符号、引用、输出、实时字段/类型、凭据、参数；会连接 |
| `check` / `madql check` | 程序、可选绑定/文档 | 无 | 图/文档检查；`--live` 或快照增加目录检查；`--for-save` 需要 `--bindings` 加 `--live` 或 `--snapshot`，验证可保存性并报告 `saveable`/`saveDiagnostics` |
| `plan` / `madql plan` | 程序、绑定或文档 | 无 | 执行阶段和 SQL；无行；`--live` 可选 |
| `madql save` | 程序、绑定、快照或实时元数据 | 新 `.mad` | 现代：修订版本 5 持久化、规范文本/摘要、桥接/布局；旧版：编辑配置诊断和生成布局；密码源的实时捕获会连接 |
| `madql emit` | `.mad` | 文本到标准输出或 `--out` | 离线；现代：根据存储摘要验证重新生成的规范文本；旧版：配置/形状和规范自解析；无凭据 |
| `madql apply` | 程序、基础 `.mad` | 新 `.mad` | 离线；现代：语义输出匹配、布局/类型/源拒绝、事务式暂存写入；旧版：文档架构、配置和结构检查；可选 `--if-match`；无凭据或绑定 |

`check --for-save` 报告 `saveable`、`saveDiagnostics`，并把 `save-profile` 加入
`checksPerformed`。现代程序根据提供的快照（离线，无 AUTH/`--live`/TLS 选项）或
实时目录验证；`--live` 和 `--snapshot` 互斥。没有绑定物理源表的现代程序以
`E_UNREPRESENTABLE`（`missing_source`）拒绝；保存配置检查失败时，命令退出 6 且
`saveable` 为 false。旧版程序根据捕获架构评估保存配置可表示性，并以
`E_UNSUPPORTED` 拒绝 `--param`/`--params`。没有 `--bindings` 或 `--against` 时，
`check` 报告 `level: "graph"`；有绑定但没有目录时报告 `documentChecks: "pending"`。
快照模式是离线的，拒绝 auth、`--live` 和 TLS 选项；快照 `logicalName` 必须匹配
一个源，而没有 `logicalName` 的单源快照继承程序的唯一源符号。`apply` 针对文档
执行同样的检查，且没有强制模式。

---

## 6. 序列化、apply 与保留

`emit` 和 `apply` 是文档配置的序列化操作。它们离线；两者都不连接源。`save` 是
反向操作：把已检查程序降为新文档，带有源、架构、定义、分区和生成的表格布局。

### 6.1 规范文本与 emit

`madql emit DOC [--out PATH]` 写出一个 UTF-8 程序，以最终 LF 结尾且无 BOM。
对于修订版本 5 文档，它从规范化行重新生成规范文本，并在读取时验证保留文本和
`sha256:` 摘要；不匹配是完整性拒绝，绝不是回退或修复。对于旧版文档，它输出
`MADQL 1;` 规范形式。`--out PATH` 原子写入文件并替换现有路径；没有 `--out` 或
`--out -` 写到标准输出；`--json` 需要 `--out PATH` 并报告 `path` 和 `bytes`
（否则用法错误 `E_USAGE`）。`emit` 只读取文档，绝不刷新或写入缓存。

现代文档的规范规则：

1. `PARAMETER name TYPE [NULL];` 声明按声明顺序最先出现，每行一个，存在声明时后跟
   一个空行；根查询随后。
2. 查询以书写顺序的可选 `WITH` 定义开始（`WITH name AS` 后跟带括号查询，定义之间
   用逗号），然后是 `SELECT [DISTINCT]`、有序选择项、`FROM` 和联接树，再依次是
   `WHERE`、`GROUP BY`、`HAVING`、`REPORT GROUP BY` 和 `ORDER BY`。
3. 关键字大写；缩进为四空格，嵌套关系缩进；多项选择列表或单键 `ORDER BY` 展开为
   每行一个项/键；总是打印显式 `AS` 别名；联接打印 `INNER JOIN`、
   `LEFT OUTER JOIN`、`RIGHT OUTER JOIN` 或 `FULL OUTER JOIN`；`ON` 表达式在其
   联接下缩进。
4. 标识符若匹配 `[A-Za-z_][A-Za-z_0-9]*`、不是保留词且不带点，则为裸标识符；否则
   用双引号并加倍引号（原先带引号时也如此）；表路径保留其解码组件和引号。字符串用
   单引号并加倍引号；整数和小数保留确切字面量文本；布尔为 `TRUE`/`FALSE`；`NULL`
   为 `NULL`；时间字面量为 `DATE '...'`、`TIME '...'`、`TIMESTAMP '...'` 或
   `TIMESTAMPTZ '...'`；参数为 `:name`。
5. 表达式按优先级以最少必要括号打印；比较打印 `=`、`<>`、`<`、`<=`、`>`、`>=`；
   `IS [NOT] NULL`、`[NOT] IN`、`[NOT] BETWEEN`、`[NOT] LIKE`、`AND`、`OR`、`NOT`、
   `CASE WHEN ... THEN ... ELSE ... END`、`COALESCE(...)` 和聚合以规范大写打印，
   按存储保留 `DISTINCT`/`*`。排序键总是打印 `ASC` 或 `DESC`，显式时打印
   `NULLS FIRST`；`NULLS LAST` 被省略。最后一行加上 `;`，后跟单个最终 LF。
6. 输出的文本可重新解析、根据文档架构重新绑定，并逐字节相同地重新输出。注释、
   跨度、空白和布局状态不被输出。
7. `emit` 忽略布局分区、元素、分组、源端点、凭据、运行时参数值和其他元数据：
   它只写出定义。

旧版 `MADQL 1;` emit 保留其历史规范规则（源声明、依赖顺序、`QUERY`/`ROOT` 块、
叶上的规范字段名顺序、`ASC`/`DESC` 以及谓词周围无括号）；它以
`E_UNREPRESENTABLE` 拒绝不可表示形状，且不写出部分文本。

### 6.2 Apply

`madql apply PROGRAM --against DOC --out NEW [--if-match SHA256]`：

1. 解析程序，离线打开 `DOC`，从文档派生源描述符和架构（无 `--bindings`、凭据或
   连接），并验证程序。
2. 拒绝 `--out` 等于 `--against`（用法错误）、已存在的 `NEW`（`E_CONFLICT`），以及
   不匹配的输入字节 `--if-match` SHA-256（`E_CONFLICT`）。输入绝不就地修改。
3. 对于现代程序，要求 `DOC` 是修订版本 5 MADQL 文档（否则 `E_UNSUPPORTED`），
   验证存储定义并把程序绑定到文档的架构和参数声明。输出按节点结构键和规范化绑定
   表达式签名匹配，绝不只按序号；重命名会更新字段名/outputKey，同时保留
   `RptqQueryField` 身份、布局引用和公式引用——公式源依赖从所属查询作用域中的原始
   记号解析并同时重写，并保留字面量、注释、标题和无关元数据；不支持的公式语法/
   绑定或不可表示的重写会在发布前失败，并给出受影响的公式元素 ID；投影重排改变结果
   顺序而不移动字段身份。谓词、
   联接条件和排序编辑会被应用。源符号集合、物理表绑定、查询块/`WITH`/派生关系的
   增加、删除或重排、根/嵌套结构更改、有歧义的输出匹配、删除被布局元素/分组/排序/
   链接/谓词/公式引用的输出（`removed_field_referenced`），以及更改被布局引用输出
   的种类或小数刻度（`incompatible_type_change`）都会连同依赖标识符一起被拒绝。
   拒绝时不写出任何内容，输入和任何现有目标保持不变。
4. 对于旧版程序，按存储名称匹配查询（单个无名叶按位置），检查结构身份（叶表/别名/
   字段/输入计数/输出键；组合输入/联接/输出绑定），并以 `E_UNSUPPORTED` 拒绝更改；
   然后替换目标查询上的谓词和单个排序，并绑定到现有 `RptqQueryField` 行。它不删除
   或重建查询、表、字段、链接、分区、分组或源。
5. 在 `NEW` 旁写出暂存临时文档，验证回读（现代文档包括存储定义/规范摘要），并以
   不替换的原子重命名发布。任何失败时 `NEW` 保持不变，`DOC` 也不变。命令不刷新；
   新文件没有缓存（在 `mad refresh` 之前，之后的 `result` 以退出 4 和 `E_NO_RESULT`
   失败）。
6. 使用 `--json` 时，成功体包含 `path`、`bytes` 和 `queries`（现代文档还有
   `madql: true`）；旧版 `apply` 报告程序的查询数，现代 `apply` 报告存储的查询节点
   数。它不报告差异或来源判断。

旧版 apply 限制保持不变：叶输出别名是结构不匹配（`E_UNSUPPORTED`）；组合查询的
存储比较包括每个子字段行，因此对省略某个子输出的已输出组合执行无变化 apply 会失败；
只命名部分查询的程序会为那些查询成功，并让其余查询保持不变。

### 6.3 保留

对于现代修订版本 5 文档，`apply` 保留：

- 每个查询节点的稳定节点 ID、桥接 `RptqQuery` 行、有序公共输出、幸存的
  `RptqQueryField` 身份和布局绑定；只在程序更改它们的地方更新别名和输出顺序；
- 每个布局分区、行、元素、排版、几何、分组、排序、链接和谓词；公式元素的名称、标题、
  位置和无关元数据保持不变，而输出引用基于所属查询作用域中的原始公式源同时重写；
  会使引用孤立的更改会连同依赖的元素/分组/公式标识符一起被拒绝，而不安全的公式
  语法/绑定或不可表示的重写会连同公式元素 ID 一起被拒绝；
- 每个源的 `RptqMADQLSource` 逻辑符号和 `RptqDatabase`/`RptqDatabaseCredentals`
  行（端点、驱动 id、用户名提示）；凭据绝不复制到程序、扩展或输出文本中；
- 参数声明顺序、名称、类型、精度/刻度和可空性；不存储任何运行时值、默认值、凭据或
  结果行；
- 文档行、纸张大小、元数据 plist、缩略图、容器 1.1 文件头和 `requirements.plist`
  能力、`user_version` 5 以及所有幸存扩展行；
- 未被程序作为目标的每个查询及其未触动行；仅布局的保存保留修订版本 5 扩展、定义
  摘要和 `madql-definition` 能力；
- `sqlSourceText` 和其他旧版查询元数据；`apply` 既不清理也不将其标记为过期。

对于旧版文档，`apply` 保留布局元素/分组/分区/字段身份、源行、端点、凭据、纸张、
缩略图、元数据和 `sqlSourceText`；它拒绝可能使布局引用孤立的性结构更改。无操作
`apply` 保留身份，且文档在其他方面等价时 `mad diff --scope all --exit-code` 报告
`identical`。暂存写入绝不部分更新目标。

### 6.4 拒绝与不可表示形状

| 条件 | 代码 | 接口面与行为 |
| --- | --- | --- |
| 更新的存储 `user_version`（>5）或更新的容器次要版本 | `MADStoreErrorUnsupportedVersion` / `MADFileFormatErrorDomain` | 在解包/架构写入之前拒绝；升级错误 |
| 缺失/重复/部分/未知版本的修订版本 5 定义、无效摘要/根、悬空引用、损坏桥接或规范文本不匹配 | `MADStoreErrorInvalidMADQLDefinition`（userInfo `reason`：`missing_program_marker`、`missing_extension_table`、`unsupported_format_version`、`unsupported_language_version`、`invalid_definition_digest`、`invalid_root_node`、`contradictory_store_version`、`secondary_text_mismatch`、`digest_mismatch`、……） | 打开/验证/读取拒绝；不回退到旧版图；归档不变 |
| 1.1 上未知、缺失或格式错误的所需能力 | `MADFileFormatErrorDomain`（missing/malformed/unknown） | 在打开/安装解包文档之前拒绝；升级错误 |
| 旧版叶读取的不是恰好一张表或有联接；叶遗漏/重复字段；聚合/`GROUP BY`；超过一个排序；叶输出别名；重复别名；组合联接 != 输入 - 1 | `E_UNREPRESENTABLE` | 旧版 save/check/apply/emit；不写出输出 |
| 现代 `check` 中离线 `SELECT *`；旧版 `SELECT *`；`NATURAL`/`CROSS` 联接；现代命令中的 `MADQL 1;` 或旧版命令中的现代 `SELECT` | `E_UNSUPPORTED` / `E_VERSION` / `E_UNREPRESENTABLE` | 解析器/检查器拒绝；不写出输出 |
| 精确小数/二进制/不匹配种类的本地比较；参数类型不匹配或为不可空声明提供 null | `E_TYPE`（`type_mismatch`、`null_not_allowed`、……） | 尽可能在源 I/O 之前验证/执行拒绝 |
| 缺失/未知/重复参数或绑定；未知源/表/字段/查询 | `E_BINDING`（`missing_parameter`、`unknown_parameter`、`duplicate_parameter`、`invalid_parameter_binding`、……） | 在凭据/连接之前验证；不回退到通配符 |
| 数值参数精度/刻度溢出或不安全数值字面量；更改被布局引用的类型/刻度；删除被引用输出；输出映射有歧义；无绑定源表 | `E_UNREPRESENTABLE`（`numeric_loss`、`incompatible_type_change`、`removed_field_referenced`、`ambiguous_output_mapping`、`missing_source`、……） | 现代 save/apply/check/refresh/export；无部分输出或发布 |
| 现代 apply 源符号/绑定或结构性更改；旧版 apply 结构性更改；`not_madql_document`；未知驱动 | `E_UNSUPPORTED`（`source_binding_change`、`structural_change`、`not_madql_document`、`unsupported_driver`） | 不写出输出；输入不变 |
| 缺失快照/架构、错误的快照逻辑名称、重复快照数据 | `E_SNAPSHOT` / `E_INPUT` / `E_BINDING` | 在输出前验证快照 |
| 缺失/格式错误的布局分区或布局引用；布局验证失败 | `E_LAYOUT` | 无部分输出 |
| 现有目标或过期 `--if-match` | `E_CONFLICT`（`output_exists`、`if_match`） | 退出 7；输入和目标不变 |
| 收据缺失/格式错误/不一致、错误版本、参数密钥或指纹缺失/不匹配 | `E_GENERATION` | 缓存读取/导出失败关闭；需要刷新 |
| 定义在发布之后变化，或发布早于最大年龄 | `E_STALE` | 失败关闭；绝不替换另一代 |
| 预算/超时/取消 | `E_LIMIT` / `E_TIMEOUT` / `E_CANCELLED` | 无成功记录；清理 |

### 6.5 实际 save -> emit -> apply、谓词和参数示例

用现代 MADQL 创建离线 SQLite fixture：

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
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
ORDER BY s.id;
EOF
```

捕获架构并运行完整 save -> emit -> apply 流程：

```sh
mad sources capture --bindings sources.json --source sales --out sales.schema.json --json
mad check sales.madql --bindings sources.json --snapshot sales.schema.json --for-save --json
mad madql save sales.madql --bindings sources.json --snapshot sales.schema.json --out sales.mad --json
mad madql emit sales.mad --out emitted.madql
mad madql apply emitted.madql --against sales.mad --out applied.mad --json
```

预期行为：`sources capture` 以 `complete: true` 退出 0；`check --for-save` 以
`saveable: true`、空 `saveDiagnostics` 和 `checksPerformed` 中的 `save-profile`
退出 0；`save` 以 `madql: true`、`layout: true`、`liveValidation: "pending"` 和
`outputs: ["id", "region", "amount"]` 退出 0；`sales.mad` 是容器 1.1，其
`requirements.plist` 声明 `madql-definition` 和 `query-composition`，存储
`user_version` 为 5 并带有规范化扩展行；`emitted.madql` 包含：

```
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
ORDER BY
    s.id ASC;
```

原样应用该文本退出 0；`diff sales.mad applied.mad --scope all --exit-code` 打印
`identical`，布局分区和元素 id 不变，且在刷新之前 `mad result applied.mad` 以退出
4 和 `E_NO_RESULT` 结束。

现在应用一次谓词编辑：

```
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
WHERE s.region = 'North'
ORDER BY
    s.amount DESC;
```

`mad madql apply filtered.madql --against sales.mad --out filtered.mad --json` 退出 0；
布局 id 和字段身份被保留；`mad refresh filtered.mad --json` 发布两行，
`mad result filtered.mad --json` 返回列 `id`、`region`、`amount`，行按存储的
`ORDER BY` 顺序排列：`[1, "North", "40.00"]` 和 `[3, "North", "20.00"]`。
`mad madql emit filtered.mad --out filtered.madql` 成功，其输出再次应用为无操作；
早先的旧版谓词输出失败不再适用于修订版本 5 文档。

带参数的文档使用声明和绑定引用：

```
PARAMETER minimum INTEGER;
SELECT
    r.InvoiceId AS InvoiceId,
    r.Product AS Product,
    r.Amount AS Amount
FROM sales.InvoiceRows AS r
WHERE r.Quantity >= :minimum
ORDER BY
    r.InvoiceRowId ASC;
```

`mad madql save parameter.madql --bindings bindings.json --live --out parameter.mad --json`
成功；不带值运行 `mad refresh parameter.mad --json` 以退出 6、`E_BINDING` 原因
`missing_parameter` 结束并保留文档；`mad refresh parameter.mad --param
minimum=1 --json` 发布一代，其版本 2 收据记录声明摘要和带密钥值指纹（绝不记录值），
`mad result parameter.mad --json` 读取它；`mad export parameter.mad --format csv
--param minimum=1 --out rows.csv` 渲染相同的带参数实时刷新；更改为 `minimum=3`
并刷新会发布带有不同指纹的一行新代。运行时参数值绝不出现在 `.mad`、恢复快照、
缓存、收据、遥测或日志中。

被拒绝的现代 apply（删除被布局引用的输出）以退出 6、`E_UNREPRESENTABLE` 和
`reason: "removed_field_referenced"` 结束，并命名依赖元素，且不创建文件；带过期
`--if-match` 的被拒绝现代 apply 以退出 7 和 `E_CONFLICT` 结束，输入和现有目标逐
字节不变。旧版 `MADQL 1;` 程序保留自己的拒绝示例：叶输出别名、存储的
`NATURAL`/`CROSS` 链接、更改叶源绑定、不完整的叶投影、数值字段字符串谓词和结构性
apply 更改都会在输出之前被拒绝（见 §4–§6.4）。

编辑不是重建。`save` 根据已验证程序、绑定和捕获架构创建新文档，带有存储分配的 id、
生成的表格布局，以及（对于现代程序）规范化修订版本 5 定义。`apply` 写出保留基础
文档布局、分组、源、元数据和幸存身份的新文件。更改源端点或凭据是 CLI/运行时操作，
不是 MADQL 编辑；重建现有文档的布局或更改架构不是程序操作。

---

## 7. 验收语料库

`Checked-in test` 行由具名的签入测试执行。`Built mad binary` 行已针对当前 master 上
构建的 `mad` 二进制手动验证，尚无专门的签入进程断言。`Remaining` 行记录限制，
而不是已实现主张。

| 案例 | 覆盖 | 依据 |
| --- | --- | --- |
| 双源 demo 程序、精确列和行、JSON 封装 | `CLI/Tests/run-cli-tests.sh`（子串检查）和构建的 `mad` 二进制（完整封装） | 签入测试 + 手动验证 |
| 解析器/检查器诊断：`E_VERSION`、离线 `SELECT *` 的 `E_UNSUPPORTED`、`E_DUPLICATE`、`E_CYCLE`、`E_ROOT`、`E_FIELD`、分组 `E_SYNTAX`、UTF-8 跨度 | `MAD/MADTests/MADQLTests.m` | 签入测试 |
| 精确小数 `SUM`/`AVG`/`MIN`/`MAX`、声明刻度、38 位/溢出/非有限/非整数 `E_UNREPRESENTABLE`、NULL 聚合 | `MAD/MADTests/MADQLTests.m` | 签入测试 |
| 本地比较 `E_TYPE`、联接唯一性警告、独立源警告、行上限 `E_LIMIT`、分页 | `MAD/MADTests/MADQLTests.m`（行上限、分页、非零警告）和构建的 `mad` 二进制（`E_TYPE`、警告文本） | 签入测试 + 手动验证 |
| 缺失绑定 `E_SOURCE`、错误语法 `E_SYNTAX`、无根 `ORDER BY` 的偏移 `E_UNSUPPORTED` | `CLI/Tests/run-cli-tests.sh` | 签入测试 |
| 类型化运行时参数（所有类型）、连接前验证、本地/源绑定、跟踪脱敏 | `CLI/Tests/run-madql-select-tests.sh` 和 `MAD/MADTests/MADQLTests.m` | 签入测试 |
| 修订版本 2/3/4 打开/保存保留、事务式修订版本 5 迁移与回滚、标记/版本/摘要/结构/规范文本拒绝、归档 1.1 能力和未知能力拒绝、规范往返、创作别名/重排/谓词/布局保留、刷新/参数失败 | `MAD/MADTests/MADQLDocumentPersistenceTests.m`（相同的 Linux/Windows 副本） | 签入测试（Apple/Linux/Windows） |
| 两个 SQLite 源上的完整现代文档生命周期：check/save/容器-存储检查、validate/describe/query/inspect、refresh/result oracle、HTML/CSV 导出、规范 emit/apply/re-emit、保留布局的别名/重排/谓词编辑、破坏性/类型/源拒绝、`--if-match`/冲突、报表分组、共享 `WITH` + 关系 `GROUP BY`、类型化参数和脱敏扫描 | `CLI/Tests/run-madql-document-tests.sh` | 签入测试 |
| 四个现代工资单报表族和六源/四层账本：独立/文档结果相等、精确 1,000 行合计、分组报表、规范 apply、迁移到含空格/Unicode 的路径、分发旧版样本刷新/验证/导出 | `CLI/Tests/run-modern-payroll-tests.py` | 签入测试 |
| 旧版 `MADQL 1;` 创作往返、拒绝、布局身份和无输出原子性 | `CLI/Tests/run-authoring-tests.sh`、`run-sales-first-report-tests.sh` | 签入测试 |
| 带参数文档刷新/导出收据身份（`parameterDeclarationDigest`、带密钥 `parameterValueFingerprint`、版本 2 拒绝、缺失/不匹配密钥、无明文值） | 发布完整性套件和 `CLI/Tests/run-madql-document-tests.sh` | 签入测试 / Stage 3C 证据 |
| 单次 `mad describe` 活跃列对比 `serve` `describe` 逐表列、节点导出对比结果 | 构建的 `mad` 二进制 | 手动验证（无专门签入测试） |
| 旧版谓词输出、叶别名拒绝、存储的 `EQUI`/`NATURAL`/`CROSS`、结构性 apply 限制 | 构建的 `mad` 二进制和旧版创作套件 | 签入测试 / 手动验证 |
| Stage 3D 直接/嵌套/`WITH` JOIN、复合查询、标量/`CAST`/余数矩阵、C1 参数、可移植文档与旧读者拒绝 | `MAD/MADTests/MADQLTests.m`、`CLI/Tests/run-madql-stage3d-tests.py`、共享持久化测试 | 签入测试 |
| 跨平台实时 MySQL/PostgreSQL/SQL Server 执行和排序规则对等；物理 iOS 性能 | Stage 3C 证据 / 剩余验证 | 剩余 |

文档语料库在构建引擎的 Linux、Windows 和原生 macOS 上运行同一引擎修订版本。只
解析的构建不符合规范：它必须如 §6.3 要求那样保存、输出、应用、重新打开、验证并
保留布局。

---

## 8. 决定与剩余限制

| # | 决定 | 当前状态 | 备注 |
| --- | --- | --- | --- |
| 1 | 叶投影 | 修订版本 5 已解决 | 显式有序公共输出；内部字段隐藏；布局绑定到公共输出；旧版修订版本 2–4 保持活跃加必需 |
| 2 | 创建与 id | 已解决 | `madql save` 创建带存储分配 id 的文档；现代 apply 编辑兼容结构，旧版 apply 不能创建/删除查询 |
| 3 | 分组与呈现分组 | 修订版本 5 已解决 | 带聚合的关系 `GROUP BY`/`HAVING` 与 `REPORT GROUP BY` 呈现键和 `ORDER BY` 行顺序分开存储 |
| 4 | 联接类型 | 已解决 | 现代语法有带任意 `ON` 的 `INNER`/`LEFT`/`RIGHT`/`FULL`；旧版存储 `EQUI` 读作内联接，`NATURAL`/`CROSS` 被拒绝 |
| 5 | SQL 输入来源 | 保留 | `apply` 保持 `sqlSourceText` 不变，且不报告来源更改 |
| 6 | 字面量类型、NULL、排序规则 | 现代文档已解决 | 类型化字面量、NULL、IN/BETWEEN/LIKE、表达式、CASE/COALESCE 和时间形式都可往返；本地比较拒绝有损种类 |
| 7 | 架构与目录限定 | 已解决 | 限定源/表路径及解码组件/引号标志持久化在 `RptqMADQLNamePath`；SQLite 旧版声明类型保持文档所述 |
| 8 | 布局交换 | 分离 | 布局留在 MADQL 之外；布局交换保护字段身份并拒绝孤立引用 |
| 9 | 跨驱动相等 | 显式失败 | 本地比较使用物化 SQLite 值，并拒绝精确小数/二进制有损比较；实时驱动对等仍有待验证 |
| 10 | 语言/版本命名 | 已解决 | 修订版本 5 扩展携带格式 1/语言 1；未知值被拒绝；`MADQL 1;` 仍是仅旧版语法 |
| 11 | 公共架构接口面 | 修订版本 5 已解决 | 仅公共输出；describe/query/validate/result 报告公共架构或实际结果；隐藏字段不可寻址 |
| 12 | 投影模式选择加入 | 已解决 | 修订版本 5 每个节点存储投影模式 1；旧版文档保持其修订版本，且绝不隐式迁移 |
| 13 | 源绑定与授权 | 已解决 | 绑定和凭据在每个接口上都留在程序文本之外；源符号独立于查询名持久化 |
| 14 | 无文档执行 | 已实现 | 独立执行器在隔离 SQLite 工作区物化中间查询；保留流式/有界内存语义 |
| 15 | 保存到 `.mad` | 已实现 | `madql save` 把现代程序持久化为修订版本 5，或把旧版程序存入旧版配置；生成表格布局；无布局报表仍是未来工作 |

剩余限制和开放产品决定：在旧版创作覆盖迁移后退役 `MADQL 1;`；显式类型化
时间/货币 SQLite 架构迁移；面向 SQLite 源本地 SQL 的类型感知精确小数下推；跨驱动
实时排序规则/填充/类型等价性证据；serve 将现代 MADQL 持久化或参数暴露为会话方法；
以及物理 iOS 性能测量。

---

**Stage 3D 边界。** 直接跨源 JOIN、复合查询（`UNION ALL`、`UNION`/`UNION DISTINCT`、`INTERSECT`、`EXCEPT`）、精确标量函数、`CAST` 和 `%` 已在独立和修订 5 文档配置中实现并测试。这些构造保存在文档语言版本 2（能力 `madql-extended`）中；语言版本 1 文档与旧读者保持兼容，旧读者在任何写入前拒绝版本 2 文档。`INTERSECT ALL`/`EXCEPT ALL` 继续拒绝。公式元素仍为存储文本：兼容应用时保留/重写引用，算术仅由 MADQL 查询求值，打印时求值属于 Stage 3E。MySQL/SQL Server 单源查询的源本地排序因 NULL 位置等价性仍保守拒绝；跨源、复合和派生查询在本地排序。网络文档不持久化传输或信任降级；调用级传输覆盖仅限会话且永不发布。递归 CTE、窗口函数、相关子查询、DML、存储过程、可执行用户函数、ODBC、调度和 MCP 仍不在范围内。

## 9. 交接摘要

- **这个查询暴露什么数据？** 在独立配置中，是程序的显式有序输出。在现代修订版本 5
  文档中，是根节点的有序公共输出；内部联接/筛选/排序/分组/子字段是私有的，不能
  由布局绑定。在旧版配置中，叶的运行时列是其活跃加必需的文档字段；`node-result`
  或节点导出是权威读取，而不是 `describe` 或程序文本。
- **编辑并重新应用后保留什么？** `emit` 读取文档而不更改它。现代 `apply` 写出新的
  修订版本 5 文档，保留稳定节点 ID、桥接行、幸存的查询字段身份、布局元素/分组/
  分区、源、端点、凭据（文档之外）、参数声明、元数据、纸张、缩略图、容器能力和
  摘要，同时应用兼容的谓词/联接/排序编辑；不兼容更改会在写入前连同依赖标识符一起
  被拒绝。旧版 `apply` 保留其既定身份和 `sqlSourceText`，同时替换谓词和一个排序。
  被拒绝的编辑不写出任何内容；新文档在刷新前没有缓存。
- **从空目录开始创作需要什么？** 提供源绑定和捕获架构（快照或实时）时，
  `madql save` 从程序创建报表，包括带参数、`WITH`/嵌套查询、联接、分组和聚合的
  现代程序。布局创作是单独的布局命令；布局交换、无布局报表、旧版退役和剩余实时
  驱动证据留在 §8。

---

## 10. 参考资料

- [`docs/developers/cli.md`](cli.html)——当前 CLI 命令、选项、参数、代收据和限制。
- [`docs/developers/cli-spec.md`](cli-spec.html)——命令、进程、输出、凭据、布局和
  平台契约。
- [`docs/developers/sql-entry.md`](sql-entry.html)——MADQL 不用于替换的独立 SQL
  输入解析器/编译器。
- [`docs/developers/data-object.md`](data-object.html)——定义、架构和结果集契约。
- [组合报表](../composition.html)——每个节点都是报表；根是默认节点。
- [`docs/developers/data-sources.md`](data-sources.html)——源身份、端点规范化与
  凭据绑定。
- `MAD/Source/rptq/store/MADStoreSchema.m`——存储修订版本和查询图实体；
  `MAD/Source/rptq/store/MADStore.m`——读取器优先的版本检查和事务。
- `MAD/Source/MADQL/MADQLDocumentPersistence.h` 和 `.m`——修订版本 5 架构、标记、
  验证、结构化行、规范文本/摘要和桥接身份。
- `MAD/Source/MADQL/MADQLDocumentAuthoring.h` 和 `.m`——`madql save`/`emit`/`apply`
  文档创作、语义输出匹配和布局保留。
- `MAD/Source/MADQL/MADQLDocumentRefresh.h` 和 `.m`——文档执行、暂存缓存发布和
  参数验证。
- `MAD/Source/MADQL/MADQLStatement.m`、`MADQLBinding.m`、`MADQLCheck.m`、
  `MADQLExecutor.m`——候选 2 词法分析器/解析器、规范打印器、绑定器、检查器、执行器
  和参数验证；`MAD/MADTests/MADQLTests.m` 和 `MAD/MADTests/MADQLDocumentPersistenceTests.m`
  ——语法、执行、持久化和归档测试。
- `CLI/Source/Commands/MADCLIAuthoringCommands.m`、`MADCLIQueryCommands.m`、
  `MADCLIReportCommands.m`、`MADCLIQueryCommands.h`——现代/旧版 save/emit/apply、
  `check --for-save`、refresh/export 参数、describe/query/validate 和 inspect。
- `CLI/Tests/run-cli-tests.sh`、`run-madql-document-tests.sh`、
  `run-modern-payroll-tests.py`、`run-madql-select-tests.sh` 和
  `run-authoring-tests.sh`——独立 MADQL、现代文档持久化/刷新、参数和旧版创作的
  进程测试。
