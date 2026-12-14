---
layout: default
title: "`mad` 命令接口（草稿）"
description: "关于拟议无头命令契约的工作草稿：发现、场景、布局、凭据与平台可行性。"
lang: zh-CN
---

# `mad` 命令接口（草稿）

**状态（2026-12-13）。** Stage 2 发布了本草稿提出的编写接口；作业、shell 和 MCP 仍属于 Stage 3。下表记录里程碑状态；
后续的提案文本作为设计记录保留。已发布的命令接口面、选项和输出记录在
[`cli.md`](cli.html) 中。

| 里程碑 | 状态 | 交付内容 |
|---|---|---|
| M1a 发现与操作 | **已发布** | `version` 新增内容，`inspect`/`describe`/`query`/`refresh`/`result` JSON，凭据，`result` 和代固定 |
| M1b 独立 MADQL | **已发布** | `run`/`check`/`plan`（`madql` 别名）、`sources list/show/test/schema`、`demo` |
| M1b 现有文档查询文本 | **已发布** | `madql emit`、`madql apply`、`madql save` |
| M2 以文本创作 | **已发布** | `create`、`layout check/apply`、组合动词 |
| M3 原生 macOS CLI | **已发布** | `Mac/build.sh --cli`、`--install-cli DIR`、`MAD Designer.app` 中的二进制 |
| M3 iOS 适配器 | 提议 | App Intent / Shortcuts 文档操作 |
| 凭据 | **已发布** | 配置、绑定、Keychain、Credential Manager、服务映射、一次性输入、端点固定 |
| 代 | **已发布** | `generation.json` 收据、`--generation`、`--cached`、`--max-age-seconds` |
| 刷新端点覆盖 | **已发布** | `--source`/`--host`/`--port`/`--database` 描述一次一次性连接；已保存的凭据在端点不匹配时仍会失败关闭 |
| 布局、组合、作业、shell、MCP | **部分发布** | `layout`、`compose`、`labels`、`sources` 和 `diff` 已发布；`job`、`shell` 和 `mcp` 属于 Stage 3 |

§1、§8 和 §12 中的度量描述的是 Stage 1 之前的基线（`a84df882f`）；当它们说
不存在原生 macOS CLI 或不存在独立 MADQL 运行时，上表和 [`cli.md`](cli.html)
取代它们。提案文本未被重写。

下文每一项主张都标记为**已实现**、**提议**或**待定**。

- **已实现**表示当前源码或当前二进制的一次运行已经做到。
- **提议**是本草稿会对某个具名里程碑（§10；通常是第一个可用版本）施加的要求。
  它有意采用确定语气，但没有任何已发布的二进制实现它。
- **待定**是需要维护者做出的产品或设计决定；本草稿列出备选方案并推荐其中一个。

接口是按无头调用者必须完成的任务来衡量的：一个脚本或构建作业，无需应用即可
打开、编辑、运行并检查报表。这一前提不改变已实现的命令；它设定的是
衡量接口所依据的任务。

---

## 1. 今天已有的东西

### 1.1 单次二进制

`mad <command> [options] <document.mad>` 分发八个命令
（[`CLI/Source/main.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/main.m)、
[`CLI/Source/MADCLI.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.m)）。命令是第一个位置
参数；第二个是文档。选项可以在命令之前或之后给出，接受 `--name=value` 写法，
每个未知的 `--` 选项都是用法错误（`MADCLI.m:118-252`）。

| 命令 | **已实现**的行为 | 机器可读输出 |
| --- | --- | --- |
| `inspect` | 仅读取容器：格式、成员、生成器、存储、WAL、缩略图、带区/元素数量、缓存占用。 | 仅文本。 |
| `schema` | 离线打印文档中每个 `RptqDatabase` 捕获的架构。组合文档依次打印每个源的架构。 | 仅文本。 |
| `query` | 打印文档 `mainQuery` 生成的 SQL。在组合文档上，这解析的是默认源查询，而非组合根（§1.4）。 | 仅文本。 |
| `refresh` | 打开、连接、运行（组合或普通）刷新，暂存结果并发布。 | 标准错误上的摘要；任何刷新失败时退出码 4。 |
| `export` | 刷新文档，然后通过 `MADReportExporterRegistry` 写出所选格式。 | 字节写到标准输出或 `--out`；刷新失败退出 4，导出失败退出 5。 |
| `write` | 无头地重新打开文档，并将其写为 `.mad` 副本。它不编辑。 | 标准错误上的摘要；失败时退出 5。 |
| `serve` | §1.3 所述的换行分隔 JSON 进程。它是唯一已实现的编辑接口面。 | 每个请求在标准输出上一个 JSON 响应。 |
| `version` | 打印引擎标识；`--json` 打印 `protocolVersion`、`engineVersion`、`engineRevision`、`sourceCommit`、`sourceCommitShort`、`sourceDirty` 和 `capabilities`。 | 带 `--json` 时为 JSON。 |

现有退出码见 [`MADCLI.h:13-20`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.h)：0 成功，
1 用法，2 文档不可读，3 数据库不可达（仅限 serve 的连接方法），
4 单次刷新/查询失败，5 导出或写出失败。单次 `refresh` 把*每一*种刷新失败都报告为 4，
包括凭据缺失和服务器不可达
（[`MADCLIRefresh.m:55-58`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIRefresh.m)）；代码 3 不被
单次路径使用。

`mad export` 总是先刷新，因此已实现的接口面没有办法在不联系源的情况下渲染
上一次发布过的缓存
（[`MADCLIExport.m:24-66`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIExport.m)）。这一点在 §4.4 中很重要。

### 1.2 缓存是外部的、暂存的、发布的

刷新不会原地覆盖实时表。`beginRefreshResultWithError:` 打开一个新的暂存代，
`publishPendingResultWithError:` 只在提交点才让它成为已发布结果
（[`MADHeadlessDocument.m:565-625`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADHeadlessDocument.m)）。失败的
刷新会让上一次的已发布结果仍然可用；零行成功的刷新会发布暂存结果（它可能为空）
并取代上一次的结果。缓存目录以文档的规范路径为键
（[`MADDocumentStore.m:57-66`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentStore.m)），
因此写到新路径的文档一开始没有缓存。

### 1.3 `mad serve` 是已实现的编辑接口

`mad serve` 每行读取一个 JSON 请求，每行写一个响应。它是 Windows WPF 外壳使用的
契约；[`docs/developers/build/windows.md`](build/windows.html) §6d 记录了线上格式
和方法表，[`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py)
对它进行了端到端演练。方法分为五组：

| 组 | **已实现**的方法 |
| --- | --- |
| 会话 | `open`、`create`、`create-empty`、`shutdown`、`engine-info`、`document-info` |
| 连接 | `test-connection`、`connection`、`apply-connection`（可选 `query`） |
| 查询定义 | `query`、`query-model`、`add-table`、`remove-table`、`add-link`、`set-link-type`、`swap-link`、`delete-link`、`add-predicate`、`remove-predicate`、`add-group`、`remove-group`、`validate-sql`、`apply-sql` |
| 布局 | `layout-model`、`add-element`、`remove-elements`、`duplicate-elements`、`move-elements`、`set-element-geometry`、`set-element-content`、`set-element-typography`、`set-element-box-model`、`set-section`、`set-paper-size`、`barcode-types` |
| 组合 | `add-root`、`add-source`、`add-upstream`、`import-child`、`convert`、`set-root-outputs` |
| 数据与输出 | `refresh`（可选 `rows`、`credentials`、`sourceCredentials`）、`node-result`（可选 `query`）、`export`（可选 `path`、`query`）、`write` |

方法常量位于 [`MADCLIServe.m:119-164`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m)，
分发器位于 `MADCLIServe.m:3084-3180`。它们背后的操作就是 Mac 和 Windows 设计器
所调用的同一批工厂和 `MADSQLQueryDocument` 辅助方法；`add-table` 对应
`-addSchemaTableToQuery:`，`apply-sql` 运行 `MADSQLParser` →
`MADSQLStatementResolver` → `MADSQLQueryCompiler`，而 `layout-model` 读取 Designer
编辑的查询作用域布局。这是原草稿低估的事实：**智能体已经可以通过说 `serve` 的
JSON，用已实现的 `mad` 二进制完成实质性编辑。** 单次动词只是其上的
读取/运行/复制便利。

`mad serve` 是有状态的：`create` 和 `create-empty` 写出初始文档，此后每次变更
都编辑已打开的文档；在 `write` 之前，任何内容都不会再次到达磁盘。在一个进程中
编辑、然后在另一个进程中运行单次动词的调用者必须先 `write`。

**每个接口何时变得充分。** `mad serve` 今天足以完成每一个编辑步骤；单次动词则
不是。M1a 使发现、刷新/结果、凭据和布局检查从 shell 就足够，而不增加编辑。
M1b 增加 MADQL 查询编辑。M2 增加单次创建、布局应用和组合便利功能。§4.1 在
每一点上走过同一个 Chinook 示例；里程碑表见 §10。

### 1.4 已实现接口面中的发现与输出缺口

以下是无头调用者今天会遇到的具体限制：

- `version --json` 没有命令契约或语言版本。调用者无法在不试探并失败的情况下
  询问“这个构建理解 MADQL 吗？”
- 只有 `version` 遵循 `--json`。`inspect`、`schema`、`query` 和 `refresh` 接受该
  标志——解析器接受任意位置的任何 `--` 选项——但会忽略它。它们的输出是散文。
- `inspect` 报告容器计数，而不是查询图、源列表、输出或布局。
- `schema` 打印源架构，但不打印哪个查询使用哪个源。
- 在组合文档上，`query` 打印第一个源查询的 SQL（已在
  `Samples/Reports/Chinook-Composition.mad` 上验证）；`serve` 的 `query` 对组合
  根回答 `""`。两者都不报告根的定义。
- `refresh` 没有机器可读的行数、耗时或失败源对象；当引擎提供源时，文本消息
  会指明它。
- `export` 无法选择节点；`serve` 的 `export` 可以。
- `write` 复制文档；它无法保存另一个进程所做的编辑。

公开的 CLI 指南 [`docs/developers/cli.md`](cli.html) §1 过去说
CLI“不设计文档”。对 `mad serve` 而言这是错误的，因为它创建文档、
编辑查询图和布局，并创作组合；已发布的指南现在区分单次动词和
`serve` 编辑模式。本草稿仍是未来的契约。

---

## 2. 本草稿改变什么，不改变什么

**提议，核心规则。** 命令接口有一个编辑引擎和三个前端：

1. 已实现的单次动词，在它们有效的地方保持不变；
2. 已实现的 `mad serve` JSON 协议，记录为稳定的机器接口面；
3. 新的单次动词，把相同的引擎操作投影成适合 shell 的形式：
   用于查询图的 `mad madql`、用于布局交换的 `mad layout`、用于创建的
   `mad create`，以及用于无人值守运行的 `mad credentials`。

任何新动词都不得包含查询编辑、布局变更、保存、刷新或导出的第二套实现。
每一个都必须调用 `serve` 所调用的同一引擎函数。如果某个 `serve` 处理器目前
内联持有逻辑，该逻辑就移到共享的引擎入口点，两个前端都调用它。

**提议，兼容性。** 八个已实现的命令保留其名称、参数、默认值、输出文本和退出码。
它们的选项保持宽松：重复选项仍以最后一个为准，`--format` 和 `--out` 在今天的
所有位置仍被接受。§5 的新规则（拒绝重复选项、`--` 结束选项、不替换输出）只适用于
新命令，因此现有脚本不会被本草稿破坏。

**提议，增量发现。** `mad version --json` 增加两个成员和一个能力标记。较旧的
引擎会省略它们；缺失意味着“此构建不实现该契约”。

```json
{
  "commandContractVersion": 1,
  "madqlVersions": [1],
  "capabilities": ["open", "describe", "query", "refresh", "export", "write",
                   "query-model", "layout-model", "sql-entry", "node-result",
                   "engine-info", "query-composition", "madql-core-1"]
}
```

`commandContractVersion` 为本文件中的命令和输出契约设定版本，而不是引擎或
文档格式。`madqlVersions` 指明此构建可以解析的程序版本；`madql-core-1` 宣告
必需的 MADQL 检查和编辑通过 `madql-spec.md` §7 中的语料库。程序中的版本标记是
语言的版本，不是引擎的版本。

**待定。** 现有能力数组是否应携带语言标记。该数组已经把文档能力
（`query-composition`）与引擎接口面（`node-result`）混在一起。另一种做法是
单独的 `languages` 对象。建议：保持该数组已实现的样子，并在其中加入
`madql-core-1`；不要为一个标记引入第二套发现机制。

**非目标。** 本草稿不增加第二查询语言（MADQL 在配套文件中）、第二 SQL 编译器
（复用现有 `MADSQLParser` 路径）、第二布局模型（`layout-model` 就是模型）、
引擎中的凭据存储或联邦引擎。它不改变 `.mad` 格式或存储修订。

---

## 3. 提议的单次接口面

新命令按其操作对象分组。每一个都是某个 `serve` 方法或引擎调用的投影；
映射见 §3.2。

```
mad create   DOC --driver TOKEN (--file PATH | --host H --port N --database D)
             [--server INSTANCE] [--credentials USER:PASS] [--json]
mad describe DOC [--query ID] [--json]
mad inspect  DOC [--json]
mad query    DOC [--query ID] [--json]
mad refresh  DOC [--query ID] [--json]
             [--credentials USER:PASS | --credentials-file FILE]
             [--rows N] [--host H] [--port N] [--database D] [--source ID]
mad result   DOC [--query ID] [--json]
mad export   DOC --format NAME [--query ID] [--out PATH] [--deterministic]
mad write    DOC --out PATH [--reproducible]                    # unchanged
mad madql    run   PROGRAM [--bindings FILE] [--credentials-file FILE]
                   [--against DOC] [--format json|csv|text] [--out PATH] [--json]
             save  PROGRAM --out NEW.mad [--bindings FILE]          # future
             check PROGRAM [--against BASE | --bindings FILE] [--json]
             emit  BASE [--out PATH]
             apply PROGRAM --against BASE --out NEW [--json]
mad layout   emit  DOC [--query ID] [--out PATH]                # M1a
             check LAYOUT --against DOC [--query ID] [--json]   # M2
             apply LAYOUT --against DOC [--query ID] --out NEW  # M2
mad credentials add --file FILE DOC --source ID --credentials USER:PASS
                list --file FILE DOC [--json]
                remove --file FILE DOC --source ID
mad serve    [--verbose]                                        # unchanged
mad version  [--json]                                           # extended
```

`DOC` 和 `BASE` 是路径。`PROGRAM` 为 `-` 表示标准输入。在 `emit` 上，`--out -`
或不给 `--out` 表示标准输出。包含空格的路径是一个 argv 元素；该工具不执行
glob 展开。

`mad madql run` 是目标独立工作流：它针对调用者绑定的源执行程序并返回一个表格
结果；不需要 `.mad`。`mad madql apply` 是现有文档编辑工作流：它编辑一个基础
文档并保留其布局和周围状态。`run` 上的 `--against DOC` 可选地从文档的源解析
源名称；它不是必需的。`save` 是从独立程序到 `.mad` 的未来桥梁，不属于首个
交付物。

### 3.1 每个版本使什么变得充分

| 接口 | 它足以胜任什么 | Chinook 示例 |
| --- | --- | --- |
| 今天：`mad serve` | 每一个编辑和操作步骤；单次动词只读取、运行和复制 | 创建、添加表和联接、编辑标签和数据字段、刷新、导出、保存 |
| 今天：单次 | `inspect`、`schema`、`query`、`refresh`、`export`、`write` | 读取已保存的文档、刷新它、导出 CSV |
| M1a：单次发现与操作 | `inspect`/`describe`/`query`/`refresh`/`result` JSON、`layout emit`、凭据文件 | 发现已保存的图、用绑定刷新、读取先前结果、导出布局 |
| M1b：单次查询文本 | 针对现有图的 `mad madql check`/`emit`/`apply` | 在不触碰布局的情况下更改谓词或联接 |
| 目标：独立运行 | 带绑定和凭据的 `mad madql run`；不需要 `.mad` | 在没有报表的情况下联接 billing 和 ledger |
| M2：单次编辑 | `mad create`、`layout check`/`apply`、组合动词、`export --query` | 从空目录创建、应用查询和布局、导出节点 |

**M1a 不为布局或组合增加第二条编辑路径。** 这些任务已经通过 `mad serve` 运行；
M1a 增加发现、刷新/结果、凭据和布局检查。M1b 增加 MADQL 查询编辑。M2 增加
`mad create`、`mad layout apply` 和组合便利功能。M3 增加原生 macOS 二进制和
iOS 适配器。

### 3.2 到已实现引擎的映射

| 新命令 | 复用的**已实现**接缝 | 新的引擎工作 |
| --- | --- | --- |
| `mad create` | `serve` 的 `create`；`MADHeadlessDocument createDocumentAtURL:withDatabaseConnection:credentials:error:` | 除提取处理器外无 |
| `mad describe` | `serve` 的 `describe`；`MADCLIServeColumns` / `MADCLIServeTables` | 查询作用域的 describe 已存在 |
| `mad inspect --json` | `inspect` 容器读取器；`serve` 的 `document-info`；`RptqDocument` 读模型 | 对现有读取的 JSON 投影 |
| `mad query --query ID` | `serve` 的 `query`；`MADQueryFull` | 解析所选查询而不是 `mainQuery` |
| `mad refresh --json` | `serve` 的 `refresh`；`MADOperationRefresh` / `MADOperationRefreshComposed` | 带行数和源状态的结果对象 |
| `mad result` | `serve` 的 `node-result`；`MADDocumentDataProtocol` | 不刷新即读取已发布缓存 |
| `mad export --query ID` | `serve` 的 `export`；`MADReportExporterRegistry` | 仅单次管线 |
| `mad madql run` | `MADQueryFull` 和数据库驱动；无文档 | 无文档执行器、源绑定/授权和结果对象 |
| `mad madql check`/`emit`/`apply` | SELECT 体用 `MADSQLParser`/`MADSQLStatementResolver`；编辑程序用 `Rptq` 图 | 程序解析器、发射器、图比较器和暂存应用（见 `madql-spec.md` §2 和 §6） |
| `mad madql save`（未来） | 存储写入和 id 分配 | 独立定义的保存桥 |
| `mad layout` | `serve` 的 `layout-model` 和九个变更 | 规范 JSON 发射器；暂存、带冲突检查的应用器 |
| `mad credentials` | `docs/developers/data-sources.md` §3.3 和 §3.5 | 绑定文件和端点校验器；无引擎存储 |

查询文本和布局文本工作是唯一实质性的新引擎接口面。其他一切都是投影。

---

## 4. 场景

每个场景命名任务，展示**已实现**的序列（今天运行的内容），然后是
**提议**的单次形式，最后是缺口。§12 指明时，已实现的序列已针对当前构建
执行；提议的序列尚未实现。

### 4.1 从空目录到完成的报表

**任务。** 发现源的架构，创建报表，定义其查询，设计基本布局，刷新它，检查
结果，并导出一份完成的报表。

**已实现。** `mad serve` 已经完成这项任务。下面的序列压缩自一次针对
`Samples/Reports/chinook.sqlite3` 的运行；方括号中的结果是实际结果。

```jsonc
{"method":"create","params":{"path":"/tmp/fresh.mad","driver":"sqlite3",
                             "file":".../chinook.sqlite3"}}
// {"handle":0,"filename":"fresh.mad","driver":"Sqlite 3"}

{"method":"describe","params":{"handle":0}}
// {"driver":"sqlite3","columns":[],"tables":[{"name":"Album",...},...]}

{"method":"add-table","params":{"handle":0,"table":"Artist"}}
{"method":"add-table","params":{"handle":0,"table":"Album"}}
{"method":"add-link","params":{"handle":0,"leftField":5,"rightField":1}}
{"method":"set-link-type","params":{"handle":0,"link":1,"type":4}}   // left outer
{"method":"layout-model","params":{"handle":0}}
// {"paperSize":0,"sections":[{"id":5,"title":"Report Detail",...}],"elements":[],...}

{"method":"add-element","params":{"handle":0,"section":1,"kind":"label"}}
{"method":"set-element-content","params":{"handle":0,"element":2,
                                          "content":{"text":"Album List"}}}
{"method":"add-element","params":{"handle":0,"section":5,"kind":"data-field","x":0,"y":0}}
{"method":"set-element-content","params":{"handle":0,"element":3,
                                          "content":{"field":4}}}    // Album.Title
{"method":"set-element-geometry","params":{"handle":0,"elements":[3],
                                            "x":0,"y":0,"w":160,"h":20}}
// Two more data fields were added and bound to Artist.Name and Album.ArtistId;
// the three fields plus the join make four active columns.
{"method":"refresh","params":{"handle":0}}
// {"elapsed":0.055,"rowCount":347,"published":true,"generation":"G2"}

{"method":"node-result","params":{"handle":0}}
// {"rowCount":347,"columns":[...],"rows":[[1,"For Those...",1,"AC/DC"],...],
//  "generation":"G2","publishedAt":"2026-12-13T22:58:40Z"}

{"method":"export","params":{"handle":0,"format":"json","path":"/tmp/out.json",
                             "deterministic":true}}
// {"path":"/tmp/out.json","format":"json","bytes":59274}
{"method":"write","params":{"handle":0,"out":"/tmp/fresh.mad"}}
```

报表的引用才是让字段活跃的原因。查询表为每个架构字段携带一个
`RptqQueryField`，但生成的 SELECT 是报表元素、链接和分组所引用的字段
（[`MADQueryActiveQueryFields.m:37-97`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryActiveQueryFields.m)）。
在上面的运行中，数据字段元素加上联接产生了四列；只添加表会生成一个
报表并未选择的查询。

#### 4.1.1 已保存的报表是否仍具有设计的字段和放置？

行数和 CSV 证明的是**数据结果**。它们不证明已保存的**布局**。布局由查询作用域的
布局模型加上渲染后的页面遍历来证明，在重新打开前后进行比较：

- 布局模型（`serve` 的 `layout-model`，或 M1a 的 `mad layout emit`）给出每个带区和
  元素及其字段绑定（`field`）、带区（`section`）、框架（`x`、`y`、`w`、`h`）、
  字体排版和纸张尺寸。它不需要连接。
- `export --format json-report` 给出页面遍历：
  `report.pages[].sections[].rows[].lines[]`，包含每一行的 `kind`、`frame` 和解析后的
  `text`。它证明字段到达了页面并完成渲染。它会刷新，因此需要可达的源或已发布缓存
  （同一进程内为 `node-result`；单次为 M1a 的 `mad result`）。
- 在新进程中重新打开写出的文档并重复两者。布局模型应完全相同；页面遍历应具有
  相同的带区、框架和文本。缓存代可能不同；比较布局和报表，而不是缓存。

今天通过 `serve`，检查是：

```jsonc
{"method":"open","params":{"path":"/tmp/fresh.mad"}}
{"method":"layout-model","params":{"handle":0}}
{"method":"export","params":{"handle":0,"format":"json-report","path":"/tmp/fresh.report.json"}}
```

在组合文档上，把 `query` 传给 `layout-model`，并使用带 `query` 的 `export` 和
节点作用域的格式（在已实现契约中 `json-report` 仅限根）。断言是具体的：
Report Detail 仍有标签“Album List”；数据字段仍绑定到
`Album.Title`、`Artist.Name` 和 `Album.ArtistId`；它们的框架仍是编辑时的
`x`/`y`/`w`/`h`；页面遍历仍解析出专辑标题和艺术家名。在 Chinook 运行中，
这些字段产生了四列和 347 行；布局检查才是证明这四列仍按设计放置的依据。

**提议，M1a。** 这项任务不需要新的编辑动词。`mad serve` 仍然是编辑的答案。增加
`mad describe` 和 `mad layout emit`，使发现和布局检查不需要 JSON 请求；M2 增加
`mad create`。在文本接口面落地之前，把查询和布局编辑留给 `serve`。

**提议，M2。** 纯文本管线：

```sh
mad create report.mad --driver sqlite3 --file ./chinook.sqlite3
mad describe report.mad --json
mad madql apply query.madql --against report.mad --out report-query.mad
mad layout apply layout.json --against report-query.mad --out report-designed.mad
mad refresh report-designed.mad --json
mad export report-designed.mad --format pdf --out report.pdf
```

**缺口。** (a) 单次接口面无法创建或编辑。(b) `add-element` 覆盖六种
——静态标签、数据字段、聚合、图片、线条、条码——而不覆盖文档模型声明的
图表、公式、分组键、聚合函数列表、空白或标签链接种类
（[`MADDocumentObjectType.h:14-25`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentObjectType.h)）。
(c) 布局模型暴露带区和元素，而不是行：智能体可以在同一行中以不同 `y` 偏移放置
多个元素，但无法向带区添加行。(d) 除带区放置外没有 z 序原语。(e) 成功的布局
只能通过渲染来验证；见 §7。

**首个版本或更晚。** `mad create` 和 `mad describe` 属于 M1a/M2；缺失的元素种类
和行编辑可以随后按产品需要的顺序跟进。图表元素、公式元素和分组键元素各自
需要渲染器契约和设计器接口面，而不仅仅是一个 serve 分支。在 §7 的验收测试
通过之前，不要声称“布局对等”。

### 4.2 打开现有文档，发现它，改动一处，并证明其余部分未受影响

**任务。** 打开一个 `.mad`，发现其内容和能力，做一次针对性修改，保存它，并
验证不相关的报表内容未受影响。

**已实现。** `mad inspect` 报告容器；`mad schema` 报告每个源的架构；
`mad query` 报告一条生成的语句；`mad serve` 报告定义：

```jsonc
{"method":"open","params":{"path":"Samples/Reports/Chinook-Composition.mad"}}
{"method":"document-info","params":{"handle":0}}
// {"composed":true,"rootQuery":1,"queries":[
//   {"id":1,"name":"Result","isRoot":true,"isComposing":true},
//   {"id":2,"name":"Albums","isRoot":false,"isComposing":false,
//    "connection":{"driver":"sqlite3","file":".../chinook.sqlite3",...}}, ...]}

{"method":"query-model","params":{"handle":0,"query":1}}
// {"isRoot":1,"isComposing":true,"tables":[
//   {"name":"Albums","upstreamQuery":2,"fields":[{"name":"AlbumId",
//     "outputKey":"album_id","outputIndex":0}, ...]},
//   {"name":"Artists","upstreamQuery":3, ...}],
//  "links":[{"id":1,"leftField":6,"rightField":9,"type":0}], ...}

{"method":"layout-model","params":{"handle":0,"query":2}}
// {"paperSize":0,"sections":[...],"elements":[...],"fields":[...]}
```

针对性修改是一次变更：`set-link-type`、`set-element-content`、
`set-element-geometry`、`add-predicate`/`remove-predicate`，等等。`write` 把
实时会话序列化到新路径。随后调用者重新打开新文档，并把 `document-info`、
`query-model` 和 `layout-model` 与原始版本比较。

**提议，M1a。** 增加 `mad inspect --json` 和 `mad describe --query ID --json`，
使前两项发现变成单次且离线。为查询图编辑增加 `mad madql emit`/`apply`。
验证三件套是：

```sh
mad inspect base.mad --json            > before.json
mad madql emit base.mad                > before.madql
mad layout emit base.mad --query 2     > before.layout.json
mad madql apply change.madql --against base.mad --out revised.mad --json
mad madql emit revised.mad             > after.madql
mad layout emit revised.mad --query 2  > after.layout.json
diff before.layout.json after.layout.json       # must be empty
```

`mad madql apply --json` 必须报告而不是仅仅执行改动：新增、删除或编辑的节点；
保留的字段标识；检查过的布局绑定；以及未受影响的文档部分。“命令成功”
并不是无关内容得以保留的证据。

**提议，M2。** `mad layout apply` 让布局那一半可以通过文本编辑；在此之前，
布局那一半是 `serve` 的 `layout-model` 及其变更。

**缺口。** 没有已实现的内容摘要或差异。`inspect` 无法回答“这个文档有哪些
查询和输出？”`query` 不是查询作用域的单次命令。布局模型只能通过 `serve`
获得。移动到新路径会创建新的缓存命名空间，因此修订后的文档即使基础文档有
缓存也没有缓存行
（[`MADDocumentStore.m:57-66`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentStore.m)）；验证必须
比较定义，而不是缓存。

### 4.3 用不同连接上的报表构建组合

**任务。** 用不同数据库连接上的报表构建组合，检查其图和联接键，刷新它，并在
某个连接不可用时识别失败的源。

**已实现。** 组合编辑属于 `serve`：

1. `create-empty` 创建一个没有源的文档。
2. `import-child` **离线**打开另一个 `.mad`，导入其查询图、架构和布局；
   `add-source` 是连接实时服务器并导入其架构的替代方案。
3. `add-upstream` 把一个子查询添加为组合根的输入。
4. `add-link` 联接根的输入；`set-link-type` 选择联接类型。
5. `set-root-outputs` 选择并排序根的输出列；每一列都成为根字段上的一个
   `outputKey`/`outputIndex`。
6. `document-info` 列出查询、它们的根/组合标志，以及每个叶的非机密连接；
   `query-model` 显示 `upstreamQuery`、链接和输出。
7. `refresh` 每个节点运行一次；`node-result --query N` 读取一个节点；
   `export --query N` 导出一个节点。

失败的源会在错误中指明。以下是把 `MySQL.employees.mad` 导入新组合并在
没有凭据的情况下刷新的实际输出：

```json
{"ok":false,"error":{"code":4,
 "message":"The source 'employees' requires credentials and none were supplied.",
 "source":{"name":"employees","queryId":1,
           "connectionString":"(MySQL)[mac:13306]employees"}}}
```

提供凭据并让服务器保持关闭，产生了相同形状：
`"The source 'employees' could not connect: Can't connect to server on 'mac' (36)"`。
`MADOperationRefreshComposed` 填充 `MADOperationRefreshSourceNameKey`、
`...SourceQueryIdentifierKey` 和 `...SourceConnectionStringKey`，`serve` 将它们投影出来
（[`MADCLIServe.m:817-878`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m)）。

**提议，M1a。** `mad inspect --json` 必须暴露同一张图：文档类型、根、每个查询的
`isRoot`/`isComposing`/名称/id、每个叶的驱动和端点（绝不含机密）、每个组合
查询的上游输入、链接和有序输出。`mad refresh --json` 在失败时必须返回失败源
对象，在成功时返回根的行数。`mad result --query N --json` 必须在不刷新的情况下
读取一个节点。

**提议，M2。** 一个小型组合命令族，使 shell 脚本无需说 JSON-RPC：
`mad create --empty`、`mad import DOC --report CHILD.mad [--name N]`、
`mad compose input DOC --query ID`，以及 `mad compose outputs DOC --query ID ...`。
这些是 `create-empty`、`import-child`、`add-upstream` 和 `set-root-outputs` 的投影。

**缺口。** (a) 没有单次组合编辑或逐节点读取/导出。(b) `mad schema` 打印架构，
但不打印哪个查询使用哪个。(c) 单次 `query` 解析的是源，而不是根。
(d) 端点在组合上有歧义：`MADCLIApplyConnectionOverrides` 从
`model.hasDatabaseSchemas.anyObject`——一个无序集合——推导新连接，并用
`updateDatabaseWithConnection:` 把它应用到文档级数据库，而不是某个具名叶。
按源刷新不能可靠地收到它，因此覆盖可能从一个源推导出来，却没有任何源使用它
（[`MADCLI.m:254-301`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.m)）。**提议：** 这些覆盖
是为单源报表定义的；在组合上，除非 `--source ID` 选择叶，否则它们是用法错误，
并且 `--source` 只应用于该叶。这仅对有歧义的情况改变行为，没有正确的脚本
可以依赖该情况。

### 4.4 无人值守地运行已保存的报表，并区分零行与失败

**任务。** 使用已建立的凭据绑定运行已保存的报表，并区分零行的成功运行与
让上一次缓存保持完好的失败刷新。

**已实现。** `mad refresh report.mad --credentials user:pass` 成功时退出 0，任何
失败时退出 4；它把 `refreshed N rows in S s` 写到标准错误。因此零行成功会打印
`refreshed 0 rows` 并退出 0；失败退出 4 并打印错误。使用 `--quiet` 时，成功摘要
被抑制，退出码是唯一信号。单次动词没有按源凭据映射，因此有两个独立认证源的
组合无法由已实现的二进制无人值守运行；`serve` 的 `sourceCredentials` 映射可以。

§1.2 的缓存保证是真实的：失败的刷新会让上一次发布的结果保持完好。但
`mad export` 总是先刷新，因此已实现的单次接口面无法在刷新失败后渲染幸存的
缓存。只有 `serve` 的 `node-result` 在不刷新的情况下读取已发布结果。重新打开
文档也会在同一路径下加载其已发布缓存；位于新路径的副本则不会。

**提议，M1a。** 采用 [`docs/developers/data-sources.md`](data-sources.html) §3.3 和 §3.5
中已经写好的凭据契约，而不是发明一个：

```sh
mad credentials add --file /etc/mad/credentials.json /srv/reports/ledger.mad \
    --source 2 --credentials report_reader:s3cret-one
mad refresh /srv/reports/ledger.mad --credentials-file /etc/mad/credentials.json --json
```

该文件以报表的规范绝对路径和源的查询 id 为键，每个绑定记录规范化的端点
（驱动、主机、有效端口、数据库，以及在适用时的 SQL Server 实例）。只有当
有效端点与记录的端点匹配时才释放凭据；否则刷新在连接之前就失败，指明源，
并打印两个端点。该文件为模式 0600，归运行者所有。`--credentials` 为兼容性
保留，但本草稿推荐文件，因为 argv 中的机密在进程列表中可见。

`mad refresh --json` 报告所选查询的尝试和当前可用结果：

```json
{"ok":true,"command":"refresh","query":1,
 "attempt":{"status":"succeeded","rowCount":347,"elapsed":0.06},
 "available":{"generation":"G2","rowCount":347,"publishedAt":"2026-12-03T19:00:00Z"}}
```

#### 4.4.1 零行、失败与幸存的结果

刷新是整文档的；`--query ID` 选择报告哪个节点的 `available` 结果（省略时为根）。
`attempt` 只描述本次调用；`available` 描述最后一次成功发布的结果。零行成功和
失败刷新在 `ok` 和退出状态上不同，也在 `available.generation` 是否改变上不同：
仅凭 `rowCount` 有歧义，因为零是有效的成功，而失败保留先前的行。

成功刷新，零行：

```json
{"ok":true,"command":"refresh","query":1,
 "attempt":{"status":"succeeded","rowCount":0,"elapsed":0.04},
 "available":{"generation":"G2","rowCount":0,"publishedAt":"2026-12-03T19:00:00Z"}}
```

`ok:true` 且退出 0；`available.generation` 是新的；`mad result --query 1 --json`
读取零行。

刷新失败，先前缓存幸存：

```json
{"ok":false,"command":"refresh","query":1,
 "attempt":{"status":"failed","error":{"code":"E_SOURCE",
   "message":"The source 'employees' could not connect: ...",
   "source":{"name":"employees","queryId":1,"connectionString":"..."}}},
 "available":{"generation":"G1","rowCount":347,"publishedAt":"2026-12-03T18:00:00Z"}}
```

退出 4。`available` 是先前成功的代；`mad result --query 1 --json` 读取它：

```json
{"ok":true,"command":"result","query":1,"rowCount":347,
 "columns":[...],"rows":[...],"generation":"G1"}
```

调用者不得把 `available.rowCount` 读作本次尝试的结果。
`attempt.error.source` 指明失败的叶；`available.query` 标识其先前结果可用的
节点。新路径没有 `available`；`mad result` 会报错并指明该查询。

**缺口。** 凭据文件、按源绑定和单次逐节点读取都不存在。`mad credentials add`
必须不需要连接：它读取存储的源字段并规范化端点。更改端点会使绑定失效；
`apply --out NEW` 产生新路径，按设计不继承任何绑定。

**待定。** `mad refresh --credentials-file` 是否也应接受在命令行上按源覆盖
端点（当前的 `--host` 等在组合上有歧义）。建议：`--source ID` 加上
`--host/--port/--database`，在端点比较之前应用于该叶，使操作员可以测试副本
而无需编辑文档。

### 4.5 针对已配置源运行独立的 MADQL 程序

**任务。** 联接来自不同数据库系统、从未出现在报表中的两张表。这是 MADQL 的
目标；它不需要 `.mad`、报表图或布局。

**提议的调用。** 程序是 `madql-spec.md` 中的 §0.1 示例；`billing` 绑定到一个
MySQL 源，`ledger` 绑定到 PostgreSQL。调用者提供非机密绑定和一个单独的凭据
文件：

```sh
mad madql run balance.madql --bindings sources.json \
    --credentials-file credentials.json --format json
```

绑定文件只保存驱动和端点字段；凭据留在它之外，也留在程序之外。缺失或未经验证
的绑定是 `E_SOURCE`（退出 6）；无法连接或拒绝凭据的源是查询失败（退出 4）。
`--against report.mad` 可选地从文档的源解析名称；程序文本不变。
`mad madql save balance.madql --out balance.mad` 是把定义存储到文档中的未来
桥梁；它不属于首个交付物。

**预期结果。** 调用者收到程序的有序列、带类型的行和行数，而不是一份渲染后的
报表：

```json
{"ok":true,"command":"madql run",
 "columns":[{"name":"invoice_id","type":"Integer"},
            {"name":"customer_id","type":"Integer"},
            {"name":"total","type":"Number"},
            {"name":"amount","type":"Number"}],
 "rows":[[1,100,40,10],[1,100,40,15],[2,200,60,null]],
 "rowCount":3}
```

`--format csv` 和 `--format text` 写出同一张表；`--out` 把它写到文件。结果是一张
表，不是 `.mad`：`apply` 是单独的编辑工作流，它接受 `--against BASE --out NEW`
并保留基础的布局、分组、源和元数据。

**依赖。** 此工作流是澄清后的目标，需要目标的与布局无关投影、源绑定/授权契约
以及无文档执行器。M1b 仍是现有文档编辑；独立运行在它之后。§10 中的里程碑
顺序除此之外不变。

---

## 5. shell 与自动化契约

### 5.1 调用

**提议。** 语法是 `mad <command> [<subcommand>] [options] [operands]`。

- `mad help`、`mad help <command>`、`mad help <command> <subcommand>` 和
  `mad <command> --help` 把用法写到标准输出并退出 0。用法错误把简短消息写到
  标准错误并退出 1。
- `--` 结束选项解析。它之后的一切都是操作数。
- 新命令中重复的选项是用法错误。选项缺少值是用法错误，而不是静默默认值。
  未知选项是用法错误。
- `-` 对 `PROGRAM` 表示标准输入，对 `--out` 在命令定义的地方表示标准输出。
  它绝不是名为 `-` 的文件。
- 文件操作数按字面采用；该工具不执行 glob 展开。

已实现命令保留已实现解析器的宽松规则（§2）。

### 5.2 流与退出状态

**提议。** 结果写到标准输出；进度、警告和诊断写到标准错误。这已经是
已实现的约定（[`MADCLI.m:352-376`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.m)）。
`--quiet` 抑制信息性标准错误，但绝不抑制错误。`--verbose` 向标准错误增加
细节，绝不向标准输出增加。没有命令从终端读取；没有命令提示。

| 进程退出 | 含义 | 适用于 |
| --- | --- | --- |
| 0 | 成功，包括成功的零行刷新 | 每个命令 |
| 1 | 用法或调用错误 | 每个命令 |
| 2 | 程序、基础或文档不可读；`.mad` 容器损坏 | 每个命令 |
| 3 | 数据库不可达（保留；`serve` 在其 JSON 错误码中使用） | `serve` 方法 |
| 4 | 刷新或查询失败 | `refresh`、`export` |
| 5 | 导出或写出失败 | `export`、`write` |
| 6 | 无效的 MADQL、不支持的语义或绑定冲突 | `madql`、`layout` |
| 7 | 目标已存在，或暂存发布失败 | `create`、`madql apply`、`layout apply` |

代码 6 和 7 是**提议**保留。已实现的枚举止于 5，没有分发器使用 6 或 7
（已在 [`MADCLI.h:13-20`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.h) 验证）；`serve` 的
`error.code` 是相同的 0–5 词汇，并保持其含义。只有在 §12 的分发器清单被捕获
并对照检查之后，且在 `commandContractVersion` 1 公布任一代码之前，才冻结
这些数字。

### 5.3 JSON 输出

**提议。** `--json` 恰好向标准输出写一个 UTF-8 JSON 对象，后跟一个 LF，
除此之外什么都没有。诊断留在标准错误。对于格式良好的调用，失败仍会写出
对象；在命令被识别之前就失败的调用（例如未知选项）可以只带一条标准错误
消息退出 1。这是 `serve` 的形状，不是新形状：
`{"ok":true,"command":"...","..."}` 或
`{"ok":false,"error":{"code":"E_...","message":"...","..."}}`。

`version --json` 保持已实现的形状，只增加 §2 中的成员；它是唯一一个 JSON
不是 `ok` 封装的命令。

`check --json` 写出：

```json
{"ok":true,"level":"graph","documentChecks":"pending","diagnostics":[]}
```

`level` 根据是否提供基础而为 `graph` 或 `document`。
`documentChecks` 为 `pending`、`passed` 或 `failed`。失败至少有一条诊断，
含 `code`、`message`、可空的 `queryId` 和可空的 `span`；文本 span 是
`startByte`/`endByte`，从零开始、结束位置不包含的 UTF-8 偏移。仅文档诊断的
span 使用 `null`。机密绝不出现于任何输出。

键的顺序不是契约的一部分。消费者解析对象，而不是它的字节。

### 5.4 文件、覆盖与中断

**已实现。** `export` 和 `write` 写到 `--out`，可以替换现有文件。它们的行为
被保留。

**提议。** 新命令绝不覆盖：

- 如果 `DOC` 存在，`mad create DOC` 以代码 7 失败。
- `mad madql apply` 和 `mad layout apply` 要求 `--out NEW` 不存在。不提供原地
  编辑；想要它的调用者写出新文件，并自行替换旧文件。
- `mad layout` 和 `mad madql` 的输出暂存在目标文件系统上，重新打开并验证，
  然后用不替换的原子重命名发布（macOS 上 `renameatx_np(RENAME_EXCL)`，
  Linux 上 `renameat2(RENAME_NOREPLACE)`，Windows 上
  `MoveFileEx(MOVEFILE_FAIL_IF_EXISTS)`）。如果竞争的写入者先创建了目标，
  命令以代码 7 失败，并让竞争者保持原样。
- 在提交点之前的任何失败或中断，目标都未受影响；当进程仍能运行清理时，
  暂存路径被删除。暂存名称会被记录，因此 `SIGKILL` 留下的是可识别的临时
  文件，而不是半个文档。
- `mad madql apply` 和 `mad layout apply` 不刷新。在 `mad refresh` 运行之前，
  新文档没有缓存，因为缓存以规范路径为键。

### 5.5 诊断与稳定代码

**提议。** 核心 MADQL 代码对 `commandContractVersion` 1 是封闭的：
`E_SYNTAX`、`E_VERSION`、`E_DUPLICATE`、`E_REFERENCE`、`E_FIELD`、`E_TYPE`、
`E_CYCLE`、`E_ROOT`、`E_BINDING`、`E_UNREPRESENTABLE`、`E_INPUT`、`E_OUTPUT`。
布局为格式错误的布局文档增加 `E_LAYOUT`，并对不再解析的字段或带区引用复用
`E_BINDING`。凭据为缺失或不匹配的绑定增加 `E_CREDENTIAL`，为无名或未知源
增加 `E_SOURCE`。增加代码是契约版本变更；改变代码的含义是破坏性变更。

人类可读消息面向人，可以改变。代码面向脚本，不可以改变。

---

## 6. 发现与机器可读输出

**提议。** M1a 发现接口面是一小组稳定内容：

- `mad inspect --json`：容器事实（格式、成员、生成器、存储修订、WAL、
  缩略图）、文档类型（`standard`/`composed`）、根 id、每个查询及其
  `isRoot`/`isComposing`/名称、每个叶的驱动和非机密端点、每个组合查询的
  上游 id 和输出列，以及带区/元素计数。它绝不连接。
- `mad describe [--query ID] --json`：驱动标记、`columns`（`key`、`name`、
  `table`、`type`）和 `tables`（名称和字段）。没有 `--query` 时，保留已实现的
  全数据库行为。有 `--query` 时，叶报告自己的架构表，组合节点报告 `[]`。
- `mad query [--query ID] [--json]`：叶的生成 SQL；对于组合根，`sql` 为 `""`，
  JSON 携带上游图和输出，与 `serve` 一致。单次调用与 `serve` 预览今天不同：
  单次调用打印刷新所用的活跃字段 SQL（没有活跃字段的叶会失败），而 `serve`
  先尝试全字段预览，再回退到活跃。提议的 `--json` 对象必须说明它报告哪一种
  形式（`mode: "refresh"` 或 `"preview"`），而 `--preview` 选项应请求全字段
  形式。这是本次评审发现的唯一一处 CLI/MADQL 跨文档不一致。
- `mad result [--query ID] [--json]`：已发布结果（`query`、`name`、`rowCount`、
  `columns`、`rows`），无需连接；未刷新的节点是错误，并指明它。

这足以让智能体在不解析散文的情况下回答“这个文档里有什么、它能做什么、
上一次运行产生了什么？”

---

## 7. 布局编辑与验证

导出的数据表不是一份完成的报表。`mad export --format json` 是数据契约；
`json-report` 增加渲染后的结构（页面、按绘制顺序的带区、行、带 kind/frame/text
的元素）。只有当页面遍历产生预期的带区、行和解析后的文本时，布局才是正确的。

**已实现。** `serve` 的布局组是编辑接口面。它读取查询的
`{paperSize, sections[], elements[], fields[]}`，并用以下变更修改它：

| 变更 | 它改变什么 |
| --- | --- |
| `add-element` | 插入 `label`、`data-field`、`aggregate`、`image`、`line`、`barcode` 之一 |
| `set-element-content` | 标签文本；数据字段绑定；聚合函数/作用域/字段；图片 PNG；条码类型/字段/文本 |
| `set-element-typography` | 字体、字号、粗体、斜体、下划线、删除线、对齐 |
| `set-element-geometry` | `x`、`y`、`w`、`h`（参数是 `elements`，一个数组） |
| `set-element-box-model` | 边框、内边距、外边距 |
| `move-elements` / `duplicate-elements` / `remove-elements` | 带区移动、复制、删除 |
| `set-section` | 高度、分页符、可见性 |
| `set-paper-size` | 文档级纸张 |

布局是查询作用域的：标准报表的文档布局省略 `query`，节点则传入查询 id。
来自另一个查询的带区或元素 id 会被拒绝。逐节点模型在
[组合报表](../composition.html) 中描述；内部记录
`docs/project/design/MAD_COMPOSITION_NODE_VIEW.md` §3.3-3.4b 给出查询作用域的
serve 契约，变更在
[`MADCLIServe.m:2407-2900`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m) 中实现。

**提议，M1a。** `mad layout emit DOC [--query ID] [--out PATH]` 把查询作用域的
布局模型写为规范 JSON。它是只读且离线的。它是每次布局差异的“之前”一侧，
也是未来 apply 的输入。

**提议，M2。** `mad layout check` 和 `mad layout apply` 接受该文档回来。Apply
是对所选查询布局的完整替换，而不是逐控件的 RPC：

- 带非零 id 的带区或元素必须存在于基础中，且属于所选查询；其标识被保留。
- 零 id 创建新带区或元素；结果返回分配的 id。
- 文档中缺失的元素被删除；删除带区会删除其元素。
- 字段绑定针对所选查询解析；缺失字段是 `E_BINDING`，整个编辑被拒绝。
- 编辑被暂存、重新打开并原子发布；不相关的查询、文档元数据、捕获的架构、
  连接和整个文档布局保持不变。

这有意是一对命令，而不是每个设计器控件一条命令。九个 `serve` 变更仍是
交互式和增量式 API；`mad layout apply` 是声明式、可差异化的形式。

**验收。** 把布局 `mad layout apply` 到文档；重新打开它；
`mad export --format json-report`；断言页面遍历具有预期的带区、行、框架和
文本，并且每个其他查询的 `layout-model` 与其之前镜像逐字节相同。

**待定。** 布局文档是逐字的 `layout-model` JSON，还是用稳定名称代替存储 id
的规范化形式。建议：从逐字模型开始（id 在文档内稳定），只在需要跨文档布局
可移植性时增加基于名称的形式。跨文档布局可移植性不在本草稿中。

---

## 8. 平台可行性

问题不仅是“二进制能运行吗？”，而是“同一个引擎操作能运行吗？”引擎是共享
部分；适配器是平台工作。

**证据。** 本次评审中演练的 Apple 运行时是 **iOS 模拟器**运行（iPhone 17，
iOS 26.0），不是物理设备，也不是原生 macOS 二进制。Linux 和 Windows 的结论
来自签入的源码和构建记录（[`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md)、
[`docs/developers/build/windows.md`](build/windows.html) §6b、§6d 以及工作流）；
它们没有在此处执行。原生 macOS CLI 是提议的移植，不是现有产物。

| 平台 | 单次可执行文件 | `serve` | 通过引擎编辑 | 凭据 | 证据与状态 |
| --- | --- | --- | --- | --- | --- |
| Linux | 运行时镜像中 PATH 上的原生 `mad`（[`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md)、`Linux/verify-cli.sh`） | 是 | 是：相同的 `MADCLIServe` 源码可编译 | 调用者提供；无存储 | 源码和构建记录；M1a 完整 |
| Windows | 原生 `mad.exe`（[`docs/developers/build/windows.md`](build/windows.html) §6b、§6d） | 是；WPF 外壳使用它 | 是；打包的应用捆绑 `mad.exe` | 应用使用 Windows 凭据管理器；`mad` 由调用者提供 | 源码和构建记录；M1a 完整 |
| macOS | **无原生 CLI。** `CLI/build.sh` 为 iOS 模拟器构建，并通过 `xcrun simctl spawn` 运行（[`docs/developers/cli.md`](cli.html) §4.2）。 | 是，通过模拟器开发者构建 | 是，但在 Apple 上通过 `MADocument`（一个 `UIDocument`）；仅无头的查询作用域 `apply-connection` 被拒绝（“requires a headless document”） | 调用者提供 | 仅模拟器运行；提议原生移植 |
| iOS | 无进程；沙箱没有 `exec` | 作为长期进程没有意义 | 仅进程内引擎 | 钥匙串提示 / 应用内 | 未做物理设备测试；产品工作 |

### 8.1 macOS

十二个框架已经为 `macosx` 构建；原生应用就是这样。缺失的是一片 CLI 目标，
它链接它们并使用 `MADHeadlessDocument`，像 Linux 和 Windows 构建那样，而不是
应用的 `MADocument`。已实现的 macOS 开发者构建不是可安装命令，原草稿的
“每次安装都附带原生可执行文件”要求是产品决定，不是事实陈述。

**提议。** 要么构建原生目标，要么声明 macOS 编辑是应用功能，不声称 CLI 对等。
建议：在 M3 中构建它；在此之前，模拟器构建是开发者工具。

**在估算移植之前必须验证什么。** 机械路径是 CLI 源码的 `macosx` 配置、Apple 上的
`MADHeadlessDocument`、代码签名产物，以及 `Mac/build.sh` 中的 `--smoke-test`。
在这些检查完成之前，估算并不诚实：

1. 所有十二个框架都能从其 `macosx` 切片链接进一个 `macosx` CLI 目标，运行时不需要
   模拟器、Xcode 或 Docker。
2. Apple CLI 从 `MADocument` 切换到 `MADHeadlessDocument`，使查询作用域的
   `apply-connection`、`node-result` 和 `layout-model` 操作像在 Linux/Windows 上
   一样工作。
3. Chinook 从创建到导出的场景和双源组合场景在干净机器上端到端运行。
4. 代码签名、公证、打包（zip/安装器）以及二进制的大小和启动对已安装工具来说
   可以接受。
5. 相同的 MADQL 语料库、逐字节相同的导出和布局检查在 `macosx` 上通过。

在这些测量存在之前，把这项工作视为未估算。

### 8.2 iOS

应用被沙箱化，没有长期进程，也无法执行另一个二进制。本次评审没有测试任何
物理设备上的 iOS 行为；以下内容是设计，本文件其他地方的 Apple 证据仅来自
模拟器。因此有用的 iOS 适配器是文档作用域的动作，而不是 shell：

- **调用。** App Intent / 快捷指令动作，或应用内“运行”面板，接收一个 argv
  数组加上由人选择的安全作用域文件句柄。它在进程内运行相同的引擎操作，
  并返回标准输出字节、标准错误字节、退出码和任何输出文档。
- **合理的能力。** 针对所选文档的 `inspect`、`describe`、`query`、`refresh`
  （使用钥匙串解析的凭据或提示）、`export`、`madql check/emit/apply` 和
  `layout emit/apply`。没有 `serve`，没有任意路径，没有持久凭据文件，没有
  超出系统预算的后台刷新。
- **所需工作。** App Intents/快捷指令集成、带安全作用域书签的文档选择器、
  钥匙串凭据解析器和提示、刷新的后台任务处理，以及输出文档的分享/导出路径。
  这是产品工作，不是构建标志。

**待定。** iOS 入口点，以及单独品牌的 Viewer 是否可以产生新文档。建议：编辑
留在 MAD Designer；Viewer 可以运行和导出文档，但不能写出新文档。iOS 应用
处于两版之间，将在 2027 年初回归；此适配器是 M3 或更晚。

### 8.3 一致性

**提议。** 平台只有在运行相同引擎修订、并产生与参考构建相同的规范字节、
诊断和退出状态时，才声称支持某条命令：

1. Linux、Windows、原生 macOS 和 iOS 动作上的 MADQL 语料库
   （`madql-spec.md` §7）：规范字节、诊断、架构、行包和幸存的布局绑定。
2. 驱动调用插桩：emit、两种检查模式和 apply 都建立零个源连接。注入源、
   解析、暂存保存和发布失败；比较之前和之后的基础与目标字节。
3. 已安装二进制测试，包括含空格的路径和 UTF-8 标识符：创建、发现、编辑、
   apply、重新打开、刷新、导出和凭据绑定。
4. 签入的普通、组合、旧式和 SQL 录入文档，独立于生成的 fixture。忠实导出
   或指定的 `E_UNREPRESENTABLE`；每个主机上的 GUI 到文本和文本到 GUI 编辑。
5. 从已编译分发器捕获的命令/serve 清单，在冻结任一数字保留（§5.2）之前，
   与 fixture 断言匹配。

---

## 9. 与已实现 JSON 契约的兼容性

**提议。** `mad serve` 不被替换。其方法、参数和响应保持向后兼容。新成员是
增量的。新的可选参数被旧调用者忽略，并对旧服务器有记录的默认值。
`engine-info` 获得与 `version --json` 相同的 `commandContractVersion` 和
`madqlVersions` 成员，使长期客户端可以一次发现它们。

必须保留的一个现有含义：`serve` 的 `error.code` 是 CLI 的 0–5 词汇，组合
刷新的失败携带 `source` 对象。不要把它重新编号为新的进程退出码；两套词汇
按设计不同（§5.2）。

**待定。** `mad serve` 是否也应接受单行 MADQL 程序作为方法
（`madql-check`、`madql-apply`），使长期客户端可以使用文本而无需生成单次
进程。建议：是，但只在单次动词和共享引擎入口点存在之后；它是薄投影，
不是第二解析器。

---

## 10. 里程碑

| 里程碑 | 交付物 | 它解锁什么 |
| --- | --- | --- |
| **M1a——发现与操作** | `version --json` 的增项；`inspect --json`；`describe --json`；`query --query/--json`；带 attempt/available 和零行/失败区分的 `refresh --json`；`result --json`；`mad credentials add/list/remove` 和 `--credentials-file`；`mad layout emit`（只读）；为投影的 `serve` 处理器提供共享引擎入口点 | 场景 1（通过 `serve` 编辑）、3（通过 `inspect --json` 获取图，通过 `refresh --json` 获取按源失败）和 4（无人值守运行和缓存读取） |
| **M1b——查询文本** | 针对现有文档的 `mad madql check/emit/apply`（仅查询图） | 场景 2（文本查询编辑加布局 emit）以及不丢失布局的针对性查询更改 |
| **M2——通过文本编辑** | `mad create`；`mad layout check/apply`；组合动词（`create --empty`、`import`、`compose input/outputs`）；`export --query`；如需可移植布局 id | §4.1 的纯文本管线和完整的单次组合编辑 |
| **M3——平台对等** | 基于 `MADHeadlessDocument` 的原生 macOS CLI 目标；iOS App Intent/快捷指令适配器；§8.3 的一致性矩阵 | 每个平台上的相同任务，经过度量，而非假设 |

M1a/M1b 有意把布局和组合编辑留在 `serve`。这不是任务中的缺口——它就是已实现的
编辑引擎——而且它避免了在文本形式设计之前构建第二套布局接口面。拆分 M1 使
低风险的发现/操作工作不必等待 MADQL 所需的图比较器。

澄清后的 MADQL 目标增加了一项真实依赖：`mad madql run` 需要与布局无关的投影、
源绑定/授权契约以及无文档执行器。它不是 M1b；M1b 仍是现有文档编辑。独立运行
在 M1b 之后，而 M1a/M1b/M2/M3 的顺序除此之外不变。

---

## 11. 待定决定

1. **原生 macOS CLI。** 构建 `macosx` 目标，还是声明 CLI 对等仅在 Linux/Windows？
   建议：在 M3 中基于 `MADHeadlessDocument` 构建它，使 `serve` 的仅无头操作
   可用。
2. **iOS 入口点。** App Intent、快捷指令动作、应用内运行器，还是都没有？
   Viewer 写文档吗？建议：仅 Designer 编辑，Viewer 读取/运行/导出。
3. **布局交换。** 交换格式是 `layout-model` JSON，还是带名称的规范化文档？
   建议：M2 用模型 JSON；名称仅用于跨文档可移植性。
4. **MADQL 创建。** 程序可以从零创建文档，还是创建仍是 CLI/`serve` 操作？
   建议：创建在 MADQL 核心 1 之外；CLI 分配 id，MADQL 编辑现有图。
   `madql-spec.md` §8 对此保持开放。
5. **逐节点刷新状态。** `refresh --json` 报告每个节点的计数，还是只报告根计数
   和失败源？建议：M1a 为根计数加失败源；逐节点计数来自 `result --query`，
   直到引擎能报告部分成功。
6. **`--credentials` argv 机密。** 为兼容性保留、在文档中弃用，还是移除？
   建议：保留、警告，并让文件成为记录的路径。
7. **退出码 6 和 7。** 在分发器清单（§12）之后冻结它们。如果未来命令需要
   不同的错误类别，它得到 8，而不是重新编号。
8. **查询作用域端点覆盖。** 组合上的 `--source` 加 `--host`/`--port`/`--database`，
   还是完全没有覆盖？建议：使用 `--source` 形式，在凭据端点比较之前应用。
9. **独立 MADQL 运行。** 源绑定格式和授权、无文档执行器和结果物化，以及保存到
   `.mad`，是 [`madql-spec.md`](madql-spec.html) §8 决定 13–15 中的开放选择。
   本草稿负责调用、结果封装和退出码；它不选择绑定或存储设计。

---

## 12. 验证记录

于 2026-12-03 在 **iOS 模拟器**（iPhone 17，iOS 26.0）中，使用从 `a84df882f`
构建的二进制（引擎 9.1，`MADBuildInfo` `r5260`；`sourceDirty` 为 `true`，因为本
草稿目录未跟踪）运行。本次评审没有运行物理 iOS 设备、原生 macOS 二进制或
Linux/Windows 二进制。

| 检查 | 结果 |
| --- | --- |
| `mad help`、`mad version --json` | 帮助列出八个命令和格式；版本 JSON 没有 `commandContractVersion` 或 `madqlVersions` |
| 对 `CLI/Fixtures/London.portable.mad` 运行 `mad inspect` | v1 容器，四个成员，41 个带区，25 个元素 |
| 对 `Samples/Reports/Chinook-Composition.mad` 运行 `mad schema` | 两个 `Sqlite 3` 架构，各 11 张表 |
| 对同一组合运行 `mad query` | 打印第一个源查询的 SQL，而不是根 |
| 对 `Samples/Reports/chinook.sqlite3` 运行 `mad serve` 的 `create` | 创建了文档，导入了 11 张表 |
| `mad serve` 的 `add-table` ×2、`add-link`、`set-link-type` | 添加元素后查询模型有四列活跃列 |
| `mad serve` 的 `layout-model`、`add-element`、`set-element-content` | 添加了一个标签和三个数据字段；布局模型报告了它们 |
| `mad serve` 的 `refresh` | `rowCount` 347，`elapsed` 0.055 s |
| `mad serve` 的 `node-result` | 347 行，四列 |
| `mad serve` 的 `export` `json`、`json-report`、`csv` | 写出 59,274 / 183,691 / 17,605 字节 |
| `mad serve` 的 `write`，然后单次 `inspect`/`query` | 保存的文档可重新打开；查询显示该联接 |
| `mad serve` 的 `create-empty` + `import-child` 导入 `MySQL.employees.mad`，无凭据 | 刷新失败，代码 4，带 `source {name, queryId, connectionString}` |
| 同上，带 `sourceCredentials` 且无服务器 | 刷新失败，代码 4，“could not connect”，相同的 source 对象 |
| 对保存的已导入组合运行单次 `mad refresh` | 文本错误指明 `'employees'`；退出码是刷新失败 4 |
| 对 `Samples/Reports/Chinook-Composition.mad` 运行 `mad refresh` | 347 行，退出 0 |
| 在此处对 `CLI/Fixtures/London.portable.mad` 运行 `mad refresh` | 退出 4：此模拟器中未安装 SQLite 文件，因此这是环境失败，不是查询结果 |

从源码读取而非执行：Linux 运行时镜像和 `verify-cli.sh`；Windows 的 `mad.exe`
构建及 WPF 外壳对 `serve` 的使用；`docs/developers/data-sources.md` 中的凭据
源码和存储；`MADHeadlessDocument.m` 和 `MADDocumentStore.m` 中的暂存刷新和
缓存命名空间；`MADQueryFull.m` 和 `MADQueryActiveQueryFields.m` 中的查询图
投影规则；SQL 录入编译器及其 `sqlSourceText` 写入（`MADSQLQueryCompiler.m`）；
`MADCLIServe.m` 中的布局和组合处理器。

此处未验证：物理 iOS 设备（App Intents、安全作用域书签、钥匙串、后台限制）；
原生 macOS CLI；Linux 和 Windows 二进制；实时 MySQL、PostgreSQL 或 SQL Server
服务器；竞争同一目标的并发写入者；以及超出 347 行 Chinook 运行之外的规模。
在 §8.1 的检查完成之前，原生 macOS 移植的工作量未估算。

### 参考资料

- [`docs/developers/cli.md`](cli.html)——已实现的 CLI 指南。
- [`docs/developers/data-sources.md`](data-sources.html)——源、连接和凭据
  契约；§3.5 是本草稿采用的无人值守绑定。
- [`docs/developers/build/windows.md`](build/windows.html) §6d——
  `serve` 方法表和 Windows 进程边界。
- [`docs/developers/sql-entry.md`](sql-entry.html)——现有 SQL 解析器、
  求解器、编译器及原子 apply；MADQL 的 SELECT 体复用它。
- [组合报表](../composition.html)——逐节点模型。查询作用域
  布局、describe、node-result 和导出契约见内部记录
  `docs/project/design/MAD_COMPOSITION_NODE_VIEW.md` §3.3-3.4b。
- [`CLI/Source/MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m)——已实现的编辑
  方法；[`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py)——端到端检查。
- [`madql-spec.md`](madql-spec.html)——查询定义语言及其可表示性
  规则。

## Stage 2.1 更正

当刷新后定义未被编辑、预览没有行数上限或覆盖，并且“存储为”不会改变相对 SQLite 源的解析位置时，显式存储完整预览会通过代次收据事务将其提升。存储响应增加 `"promoted": true|false`；发布失败时保留预览并报告 `promotionError`。serve 刷新可以重复或加强会话打开时的传输策略，但较弱的模式、不同的服务器名称或不同的 CA 内容会在连接前以 `E_DENIED` 失败。声明的 SQLite 十进制小数位在执行以及 CSV/文本导出中保持不变。

