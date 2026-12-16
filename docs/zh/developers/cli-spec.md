---
layout: default
title: "`mad` 命令接口（草稿）"
description: "无头 `mad` 命令契约的设计记录与里程碑状态：发现、场景、布局、凭据与平台可行性。"
lang: zh-CN
---

# `mad` 命令接口（草稿）

**状态（master，2026-12-16）。** 当前 master（在 v0.8.0 发布之后）实现了 CLI Stage 1、Stage 2 和 Stage 3C，包括基于注册表的命令接口面、凭据与代固定、独立 MADQL（`run`/`check`/`plan` 和 `madql` 别名）、现代修订版本 5 MADQL 文档持久化与编写（`madql save`/`emit`/`apply` 和 `check --for-save`）、容器能力 `madql-definition`、`refresh`/`export` 的文档类型化参数以及收据版本 2 参数身份。旧版 `MADQL 1;` 编辑配置仍是狭窄的现有文档边界。作业、shell 和 MCP 仍属于 Stage 3；iOS 适配器仍为提议。最新公开稳定版本 **v0.8.0**（标签 `v0.8.0`，引擎 9.1 r5164）早于这些 Stage 1/2/3C 新增内容和 MADQL：它交付最初的八个命令（`inspect`、`schema`、`query`、`refresh`、`export`、`write`、`serve`、`version`）和 `serve` 组合协议，但不包含 Stage 1/2 命令、MADQL、单次创作命令或原生 macOS CLI。已交付的命令接口面、选项和输出记录在 [`cli.md`](cli.html) 中；MADQL 语言、修订版本 5 持久化和旧版边界见 [`madql-spec.md`](madql-spec.html)。下表记录 master 上的里程碑状态；后续提案文本作为设计记录保留，被取代的陈述已就地标记。

| 里程碑 | 状态 | master 上交付的内容 |
|---|---|---|
| M1a 发现与操作 | **已发布** | `version` 新增内容，`inspect`/`describe`/`query`/`refresh`/`result` JSON，凭据，`result` 和代固定 |
| M1b 独立 MADQL | **已发布** | `run`/`check`/`plan`（`madql` 别名）、`sources list/show/test/schema`、`demo`；候选 2 语法和类型化参数 |
| M1b 现有文档查询文本 | **已发布** | `madql emit`、`madql apply`、`madql save`、`check --for-save`；现代修订版本 5 持久化和旧版狭窄编辑配置（见 [`cli.md`](cli.html) §3.12） |
| M2 以文本创作 | **已发布** | `create`、`madql save/emit/apply`、`layout emit/init/check/apply/verify/preview/kinds`、`labels extract/check`、`sources capture/compare/check/apply`、`diff`、`compose init/check/build` |
| M3 原生 macOS CLI | **已发布** | `Mac/build.sh --cli`、`--install-cli DIR`、`MAD Designer.app` 中的二进制 |
| M3 iOS 适配器 | 提议 | App Intent / Shortcuts 文档操作（Stage 3 或更晚） |
| 凭据 | **已发布** | 配置、绑定、Keychain、Credential Manager、Secret Service（Linux）、服务映射、一次性输入、端点固定；master 已移除明文 `--credentials USER:PASS` |
| 代 | **已发布** | `generation.json` 收据版本 1/2、`--generation`、`--cached`、`--max-age-seconds`；带参数 MADQL 文档的声明摘要和带密钥值指纹 |
| 刷新端点覆盖 | **已发布** | `--source`/`--host`/`--port`/`--database` 描述一次一次性连接；`--param`/`--params` 在现代 MADQL 文档上绑定声明的参数；已保存的凭据在端点不匹配时仍会失败关闭 |
| 布局、组合、作业、shell、MCP | **部分发布** | `layout`、`compose`、`labels`、`sources` 和 `diff` 已发布；`job`、`shell` 和 `mcp` 属于 Stage 3 |

**Stage 3C（master 已实现）。** 现代候选 2 MADQL 程序以存储修订版本 5 持久化，带有规范化的 `RptqMADQL*` 表、经过验证的规范文本/摘要和稳定桥接身份；包含它们的仓库声明容器 1.1 能力 `madql-definition` 和 `query-composition`。`madql save|emit|apply`、`check --for-save`、文档 `refresh`/`export` 参数以及 `describe`/`query`/`validate` 的 MADQL 分支均已实现。旧版 `MADQL 1;` 编辑配置未变，仍是狭窄边界。带参数的代使用收据版本 2；发布和固定/缓存读取会验证声明摘要和带密钥 HMAC 值指纹，而不存储明文运行时值。

§1、§8 和 §12 中的度量描述的是 Stage 1 之前的基线（`a84df882f`），其 `CLI/Source` 与稳定标签 `v0.8.0` 相同。当它们说不存在原生 macOS CLI、独立 MADQL 运行、JSON 输出或单次创作时，上表、就地取代说明和 [`cli.md`](cli.html) 取代它们。提案文本未被重写。

下文每一项主张标记为**已实现**、**提议**或**待定**；**已取代**说明标记当前 master 以不同方式或晚于预期实现的原始提案文本，**基线**标签标记 Stage 1 之前的证据。

- **已实现**表示当前 master 源码或当前 master 二进制的一次运行已经做到。除非另有说明，它不描述早于 Stage 1 和 Stage 2 的稳定版本 `v0.8.0`。
- **提议**是本草稿对某个具名里程碑（§10；通常是第一个可用版本）施加的要求。除非标记为已取代，否则它未在当前 master 或任何版本中实现（例如 Stage 3 的作业、shell 和 MCP，以及 iOS 适配器）。
- **待定**是需要维护者做出的产品或设计决定；条目记录当前 master 在何处解决了该决定。
- **已取代**标记保留作设计记录的历史提案文本；说明指出当前 master 改为实现了什么（以及在相关时，稳定版本 `v0.8.0` 仍然做什么）。

接口是按无头调用者必须完成的任务来衡量的：一个脚本或构建作业，无需应用即可
打开、编辑、运行并检查报表。这一前提不改变已实现的命令；它设定的是
衡量接口所依据的任务。

---

**Stage 3D 新增。** 使用复合查询（`UNION`、`UNION ALL`、`INTERSECT`、`EXCEPT`）、标量函数、`CAST` 或 `%` 的文档写入语言版本 2 并声明 `madql-extended`（由 `mad capabilities` 列出）；基线程序保持语言版本 1 与 `madql-definition`。`mad credentials template DOC` 派生与文档刷新相同的源标识符（包括存储的 MADQL 源符号），并像 `credentials add` 一样接受显式 `--transport`、`--server-name`、`--trust` 和 `--ca` 选项。`mad refresh` 上的调用级传输或端点覆盖仅限会话，绝不发布会话世代。

## 1. 今天已有的东西

**历史基线。** §1、§8 和 §12 记录在 `a84df882f` 上测得的八命令 CLI；该提交的 `CLI/Source` 与稳定标签 `v0.8.0` 相同。当前 master 的基于注册表的接口面记录在 [`cli.md`](cli.html) 中；下文说没有 JSON 输出、原生 macOS CLI、独立 MADQL 运行或单次创作的内容已由上表取代。

### 1.1 单次二进制

在基线上，`mad <command> [options] <document.mad>` 分发八个命令
（[`CLI/Source/main.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/main.m)、
`MADCLI.m`）。命令是第一个位置参数；第二个是文档。选项可以在命令之前或之后给出，
接受 `--name=value` 写法，每个未知的 `--` 选项都是用法错误（基线中的 `MADCLI.m:118-252`）。
当前 master 通过
[`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m)
中的注册表解析命令；最长的注册路径就是命令，选项接受 `--name value` 或 `--name=value`，
`--` 结束选项，重复的标量选项是错误，而 `--json` 选择 §5.3 的信封。

| 命令 | **基线**行为（`a84df882f`，与 `v0.8.0` 相同的 CLI 源码） | 当时的机器可读输出 |
| --- | --- | --- |
| `inspect` | 仅读取容器：格式、成员、生成器、存储、WAL、缩略图、带区/元素数量、缓存占用。 | 仅文本。 |
| `schema` | 离线打印文档中每个 `RptqDatabase` 捕获的架构。组合文档依次打印每个源的架构。 | 仅文本。 |
| `query` | 打印文档 `mainQuery` 生成的 SQL。在组合文档上，这解析的是默认源查询，而非组合根（§1.4）。 | 仅文本。 |
| `refresh` | 打开、连接、运行（组合或普通）刷新，暂存结果并发布。 | 标准错误上的摘要；任何刷新失败时退出码 4。 |
| `export` | 刷新文档，然后通过 `MADReportExporterRegistry` 写出所选格式。 | 字节写到标准输出或 `--out`；刷新失败退出 4，导出失败退出 5。 |
| `write` | 无头地重新打开文档，并将其写为 `.mad` 副本。它不编辑。 | 标准错误上的摘要；失败时退出 5。 |
| `serve` | §1.3 所述的换行分隔 JSON 进程。它是基线上唯一的编辑接口面。 | 每个请求在标准输出上一个 JSON 响应。 |
| `version` | 打印引擎标识；`--json` 打印 `protocolVersion`、`engineVersion`、`engineRevision`、`sourceCommit`、`sourceCommitShort`、`sourceDirty` 和 `capabilities`。 | 带 `--json` 时为 JSON。 |

**当前 master（Stage 2）：** 每条命令都是注册表条目，带有全局选项、JSON 信封和 §5.2 的退出词汇；`inspect`、`schema`、`describe`、`query`、`validate`、`refresh`、`result`、`export` 和 `write` 都支持 `--json`；`describe` 和 `inspect --json` 暴露图与输出；节点选择使用第二个 `NODE` 操作数或 `--query`/`--root`；`query` 报告 `mode`（`refresh` 或 `preview`）；`refresh --json` 报告 `attempt` 和 `available`；`result` 和 `export --cached`/`--generation` 离线读取已发布缓存；`version --json` 新增 `appVersion`、`commandContractVersion` 2、`madqlVersions` `[1]` 以及 Stage 1/2 能力标记。`serve` 不再是唯一的编辑接口面；单次创作命令记录在 [`cli.md`](cli.html) §3.10。

**数据顺序与渲染顺序。** 数据结果——`node-result`、CSV、JSON 和 `mad result` 读取——采用查询编译后的列别名顺序（`MADQuerySelectExpressionActiveFields.m`），因为同一顺序是生成的 SQL 和行缓存架构。渲染报表则遵循布局的元素顺序。两者相互独立且不必一致：Sales fixture 的数据行是 `amount, id, label`，而其渲染表格是 `id, label, amount`。这是已交付契约，记录在 `CLI/Tests/run-sales-first-report-tests.sh`。独立 `mad run` 遵循其显式输出顺序，`madql save` 按该顺序生成默认表格布局。**Stage 3C 更新：** 现代修订版本 5 文档持久化显式有序的公共输出，因此其结果列遵循书面投影顺序；旧版 `MADQL 1;` 已保存叶仍以 `amount, id, label` 作为其编译活跃字段顺序，而其生成布局为 `id, label, amount`。

在基线上，退出码见 [`MADCLI.h:13-20`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.h)：0 成功，
1 用法，2 文档不可读，3 数据库不可达（仅限 serve 的连接方法），
4 单次刷新/查询失败，5 导出或写出失败。单次 `refresh` 把*每一*种刷新失败都报告为 4，
包括凭据缺失和服务器不可达（`v0.8.0` 中的 `CLI/Source/MADCLIRefresh.m`）；代码 3 不被
单次路径使用。**master 已取代：** 注册表分发器使用
[`CLI/Source/Core/MADCLIKit.h`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIKit.h)
中更宽的退出词汇：0–9，10 用于 `diff --exit-code`，130 用于取消（§5.2）。代码 6、7、8 是已分配的，不是保留的。`serve` 在其 JSON 错误对象中保留基线 0–5 错误码。

在基线上 `mad export` 总是先刷新，因此没有办法在不联系源的情况下渲染上一次发布过的缓存
（`v0.8.0` 中的 `CLI/Source/MADCLIExport.m`）。这一点在 §4.4 中很重要。**master 已取代：** `mad export --cached` 和
`--generation` 在不连接的情况下渲染已发布缓存，`mad result` 离线读取它；导出器查找现在位于
[`CLI/Source/Commands/MADCLIReportCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIReportCommands.m)。

### 1.2 缓存是外部的、暂存的、发布的

刷新不会原地覆盖实时表。`beginRefreshResultWithError:` 打开一个新的暂存代，
`publishPendingResultWithError:` 只在提交点才让它成为已发布结果
（[`MADHeadlessDocument.m:565-625`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADHeadlessDocument.m)）。失败的
刷新会让上一次的已发布结果仍然可用；零行成功的刷新会发布暂存结果（它可能为空）
并取代上一次的结果。缓存目录以文档的规范路径为键
（[`MADDocumentStore.m:57-66`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentStore.m)），
因此写到新路径的文档一开始没有缓存。

### 1.3 `mad serve` 是已实现的会话接口

`mad serve` 每行读取一个 JSON 请求，每行写一个响应。它是 Windows WPF 外壳使用的
契约；[`docs/developers/build/windows.md`](build/windows.html) §6d 记录了线上格式
和方法表，[`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py)
对它进行了端到端演练。方法分为七组（恢复组是 master 新增的；基线有六组）：

| 组 | **已实现**的方法 |
| --- | --- |
| 会话 | `open`、`create`、`create-empty`、`shutdown`、`engine-info`、`document-info` |
| 恢复 | `recovery-list`、`recovery-checkpoint`、`recovery-discard`、`recovery-close`、`recovery-recover`、`recovery-adopt`（master 新增） |
| 连接 | `test-connection`、`connection`、`apply-connection`（可选 `query`） |
| 查询定义 | `query`、`query-model`、`add-table`、`remove-table`、`add-link`、`set-link-type`、`swap-link`、`delete-link`、`add-predicate`、`remove-predicate`、`add-group`、`remove-group`、`validate-sql`、`apply-sql` |
| 布局 | `layout-model`、`add-element`、`remove-elements`、`duplicate-elements`、`move-elements`、`set-element-geometry`、`set-element-content`、`set-element-typography`、`set-element-box-model`、`set-section`、`set-paper-size`、`barcode-types` |
| 组合 | `add-root`、`add-source`、`add-upstream`、`import-child`、`convert`、`set-root-outputs` |
| 数据与输出 | `refresh`（可选 `rows`、`credentials`、`sourceCredentials`）、`node-result`（可选 `query`、`summary`）、`export`（可选 `path`、`query`、`generation`）、`write` |

`export` 将提供的 `generation` 视为经审查的身份，而不是提示：它必须是指明所请求节点代的非空字符串，不可用或属于错误节点的令牌会失败且不改变数据或目标。省略该键则保持普通导出的语义。文件导出会暂存在目标旁，只有成功时才移入位置。

方法常量位于 [`MADCLIServe.m:129-180`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m)，
分发器位于 `MADCLIServe.m:4386-4505`。它们背后的操作就是 Mac 和 Windows 设计器
所调用的同一批工厂和 `MADSQLQueryDocument` 辅助方法；`add-table` 对应
`-addSchemaTableToQuery:`，`apply-sql` 运行 `MADSQLParser` →
`MADSQLStatementResolver` → `MADSQLQueryCompiler`，而 `layout-model` 读取 Designer
编辑的查询作用域布局。原草稿低估了：**智能体已经可以通过说 `serve` 的 JSON，用基线的 `mad` 二进制完成实质性编辑。**
**master 已取代：** 相同的引擎操作也可通过单次创作命令（`create`、`madql save`/`emit`/`apply`、`layout ...`、`labels ...`、`sources ...`、`compose ...`、`diff`）到达，记录在 [`cli.md`](cli.html) §3.10；`serve` 仍是应用使用的长期会话边界，并新增恢复生命周期和代字段。

`mad serve` 是有状态的：`create` 和 `create-empty` 写出初始文档，此后每次变更
都编辑已打开的文档；在 `write` 之前，任何内容都不会再次到达磁盘。在一个进程中
编辑、然后在另一个进程中运行单次动词的调用者必须先 `write`。

**每个接口何时变得充分。** 在基线上，`mad serve` 足以完成每一个编辑步骤，而单次动词不是。M1a 使发现、刷新/结果、凭据和布局检查从 shell 就足够，而不增加编辑。
M1b 增加 MADQL 查询编辑。M2 增加单次创建、布局应用和组合便利功能。§4.1 在
每一点上走过同一个 Chinook 示例；里程碑表见 §10。**master 已取代：** M1a/M1b/M2 单次动词已在 Stage 1/2 中于编辑配置内实现，独立 MADQL 运行也已实验性实现；`mad serve` 仍是应用和增量编辑的长期会话边界。原里程碑叙述保留。

### 1.4 基线发现与输出缺口

以下条目记录基线限制（`a84df882f` / `v0.8.0`）；每条都以当前 master 状态结尾：

- **基线：** `version --json` 没有命令契约或语言版本。**master 已取代：** `version --json` 报告 `commandContractVersion` 2、`madqlVersions` `[1]`、`appVersion` 以及包括 `madql-standalone-1`、`madql-core-1`、`inspect-json`、`result`、`credentials-v2`、`row-output`、`localization` 和 `generation-pin` 在内的能力标记。
- **基线：** 只有 `version` 遵循 `--json`；其他命令接受该标志但忽略它。**master 已取代：** 每条命令都遵循 `--json` 并输出 §5.3 的信封，但 `help`、`completion` 和 `serve` 例外：它们以 `E_USAGE` 拒绝 `--json`（`help` 写文本，`completion` 写脚本，`serve` 拥有标准输出用于其会话协议）；`version` 也是例外：它写出裸身份对象，而不是信封（见 §5.3）。
- **基线：** `inspect` 报告容器计数，而不是查询图、源列表、输出或布局。**master 已取代：** `inspect --json` 报告文档类型、根、每个查询的标志/名称/驱动/叶端点/`endpointSHA256`/组合输入/输出键、带区/元素计数和缓存可用性；布局通过 `describe`/`layout emit` 读取。
- **基线：** `schema` 打印源架构，但不打印哪个查询使用哪个源。**master 已取代：** `schema --json` 报告捕获的架构，`describe --json` 报告节点的驱动、表、字段、列、输出键和查询元数据；`inspect --json` 列出查询归属。
- **基线：** 在组合文档上，`query` 打印第一个源查询的 SQL（已在 `Samples/Reports/Chinook-Composition.mad` 上验证）；`serve` 的 `query` 对组合根回答 `""`，两者都不报告根的定义。**master 已取代：** `query` 接受节点（`NODE`、`--query` 或 `--root`），打印组合节点的 `inputs` 和 `graph`（其 `sql` 为空），并报告 `mode`（`refresh` 或 `preview`，后者使用 `--preview`）。
- **基线：** `refresh` 没有机器可读的行数、耗时或失败源对象。**master 已取代：** `refresh --json` 报告 `attempt`（`status`、`rowCount`、`elapsed`）、`available`（`generation`、`rowCount`、`publishedAt`）、`published`，失败时还有指明源和阶段的错误对象；见 [`cli.md`](cli.html) §3.3。
- **基线：** `export` 无法选择节点；`serve` 的 `export` 可以。**master 已取代：** `export` 接受节点、`--cached` 或 `--generation`，无需连接即可渲染已发布结果，并接受与 `refresh` 相同的仅会话端点覆盖。
- **基线：** `write` 复制文档，无法保存另一个进程所做的编辑。**当前 master：** `write` 仍是往返副本，不保存另一个进程的编辑；单次编辑由 `madql apply`、`layout apply`、`sources apply`、`compose build` 和 `create` 写入新文档（不提供原地编辑）。

公开的 CLI 指南 [`docs/developers/cli.md`](cli.html) §1 过去说
CLI“不设计文档”。即使在基线上，这对 `mad serve` 也已经错误，对当前 master 的单次创作命令同样错误；已发布的指南区分报表命令、创作命令和 `serve`。本草稿仍是剩余阶段的设计记录和前进契约。

---

## 2. 本草稿改变什么，不改变什么

**状态说明。** 当前 master 在 Stage 1/2 中实现了单一创作引擎、增量发现成员和大部分单次接口面，但未实现下面每一项兼容性细节；就地说明指出差异，稳定版本 `v0.8.0` 早于这些更改。

**提议，核心规则。** 命令接口有一个编辑引擎和三个前端：

1. 已实现的单次动词，在它们有效的地方保持不变；
2. 已实现的 `mad serve` JSON 协议，记录为稳定的机器接口面；
3. 新的单次动词，把相同的引擎操作投影成适合 shell 的形式：
   用于查询图的 `mad madql`、用于布局交换的 `mad layout`、用于创建的
   `mad create`，以及用于无人值守运行的 `mad credentials`。

任何新动词都不得包含查询编辑、布局变更、保存、刷新或导出的第二套实现。
每一个都必须调用 `serve` 所调用的同一引擎函数。如果某个 `serve` 处理器目前
内联持有逻辑，该逻辑就移到共享的引擎入口点，两个前端都调用它。

**master 已取代/已实现：** 共享的基于注册表的分发器和单次命令（`create`、`madql`、`layout`、`labels`、`sources`、`compose`、`diff`、凭据）已实现；`mad credentials` 以原生配置/服务映射/一次性输入交付，而不是 §4.4 勾画的基于文件的绑定。原规则文本保留。

**提议，兼容性——master 已取代。** 草稿保留八个基线命令的宽松旧解析器，并只对新命令应用 §5 的严格规则。Stage 1/2 用单一注册表解析器取代旧解析器：所有命令，包括七个原始报表动词，现在都把重复标量选项、未知选项和缺少选项值作为用法错误拒绝，接受 `--` 结束选项，并报告 §5.2 的退出词汇。它们仍在记录之处接受 `--name=value`、`--format` 和 `--out`（带 `-o`/`-f` 别名），但 master 移除了明文 `--credentials USER:PASS`。稳定版本 `v0.8.0` 仍使用旧的宽松解析器。

**提议，增量发现——master 已实现。** `mad version --json` 报告 `commandContractVersion` 2（草稿预测为 1）、`madqlVersions` `[1]`、`appVersion` 以及包括 `madql-core-1` 在内的能力标记。下面的 JSON 是早期版本 1 提案，作为历史保留；较旧的引擎会省略这些成员。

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

**待定——master 已解决。** 在 `version --json` 中，现有能力数组携带语言标记（`madql-standalone-1`、`madql-core-1`），同时有 `madqlVersions`；`grammarProfiles` 由 `mad capabilities --json` 输出，而不是 `version --json`，列出 `standalone-1` 和 `document-1`；其中的 `parameters` 报告已声明参数支持。基线建议是保留该数组并在其中加入 `madql-core-1`，而不是引入单独的 `languages` 对象，这也是已交付的做法。**Stage 3C：** 当构建理解修订版本 5 文档时，能力数组还会在 `query-composition` 旁携带 `madql-definition`。

**非目标。** 本草稿不增加第二查询语言（MADQL 在配套文件中）、第二 SQL 编译器
（复用现有 `MADSQLParser` 路径）、第二布局模型（`layout-model` 就是模型）、
引擎中的凭据存储或联邦引擎。它不改变 `.mad` 格式或存储修订。**Stage 3C 已取代：**
对于现代 MADQL 文档，`.mad` 格式和存储修订确实发生了变化——容器 1.1 带
`requirements.plist` 能力 `madql-definition`（以及 `query-composition`），
存储修订版本 5 带规范化的 `RptqMADQL*` 扩展，以及带参数发布的收据版本 2。
原句作为草稿的范围声明保留。

---

## 3. 提议的单次接口面

**状态说明。** 本接口面的大多数命令已在 master 的 Stage 1/2（M1a、M1b 和 M2）中交付，差异见下文并记录在 [`cli.md`](cli.html) 中。语法块是原始提案，不是已交付的选项集；请将其视为设计记录。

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
             save  PROGRAM --out NEW.mad [--bindings FILE]          # shipped on master (experimental; editing profile)
             check PROGRAM [--against BASE | --bindings FILE] [--json]
             emit  BASE [--out PATH]
             apply PROGRAM --against BASE --out NEW [--json]
mad layout   emit  DOC [--query ID] [--out PATH]                # M1a; shipped on master
             check LAYOUT --against DOC [--query ID] [--json]   # M2; shipped on master
             apply LAYOUT --against DOC [--query ID] --out NEW  # M2; shipped on master
mad credentials add --file FILE DOC --source ID --credentials USER:PASS
                list --file FILE DOC [--json]
                remove --file FILE DOC --source ID
mad serve    [--verbose]                                        # unchanged
mad version  [--json]                                           # extended
```

`DOC` 和 `BASE` 是路径。`PROGRAM` 为 `-` 表示标准输入。在 `emit` 上，`--out -`
或不给 `--out` 表示标准输出。包含空格的路径是一个 argv 元素；该工具不执行
glob 展开。

**master 已交付：** M1a/M1b/M2 命令已按 [`cli.md`](cli.html) §3.10 的选项集和信封实现。上面的语法是原始提案；特别是已交付的 `create` 形式是 `NEW (--empty | --driver TOKEN [connection])`，凭据家族使用原生配置/服务映射和一次性输入（没有 `--credentials-file` 或 `--credentials USER:PASS`），而 `madql save` 要求 `--bindings` 加上架构快照或实时目录。**Stage 3C：** `madql save|emit|apply` 接受现代候选 2 程序，并持久化/读取/更新修订版本 5 文档；`check --for-save` 要求 `--bindings` 加上 `--live` 或 `--snapshot`，并验证现代程序和旧版程序；`refresh` 和实时 `export` 对现代 MADQL 文档接受可重复的 `--param NAME=JSON` 和 `--params FILE`。`result` 和缓存导出会根据调用方的有效参数值验证带参数的代收据。

`mad madql run` 是独立工作流：它针对调用者绑定的源执行程序并返回一个表格
结果；不需要 `.mad`。`mad madql apply` 是现有文档编辑工作流：它替换基础文档中的谓词和排序，同时保留其布局、字段标识和周围状态，并以 `E_UNSUPPORTED` 拒绝结构性更改（表、别名、联接或输出绑定；不完整的叶投影是 `E_UNREPRESENTABLE`）。`run` 上的 `--against DOC` 可选地从文档的源解析
源名称；它不是必需的。**master 已取代：** `madql save` 作为从独立程序到新 `.mad` 文档的桥梁交付；现代候选 2 程序持久化为带有显式公共输出、表达式、`WITH` 关系、联接、分组和参数的修订版本 5 文档，而旧版 `MADQL 1;` 程序保留狭窄的编辑配置。它要求 `--bindings` 和架构快照（`--snapshot`）或实时捕获，在写入前以 `E_UNREPRESENTABLE` 拒绝不可表示形状，并且不替换现有目标（`E_CONFLICT`）。原草稿把 `save` 视为未来桥梁；见 [`cli.md`](cli.html) §3.10–3.12 和 [`madql-spec.md`](madql-spec.html)。

### 3.1 每个版本使什么变得充分

| 接口 | 它足以胜任什么 | Chinook 示例 |
| --- | --- | --- |
| 今天：`mad serve` | 每一个编辑和操作步骤；单次动词只读取、运行和复制 | 创建、添加表和联接、编辑标签和数据字段、刷新、导出、保存 |
| 今天：单次 | `inspect`、`schema`、`query`、`refresh`、`export`、`write` | 读取已保存的文档、刷新它、导出 CSV |
| M1a：单次发现与操作 | `inspect`/`describe`/`query`/`refresh`/`result` JSON、`layout emit`、凭据文件 | 发现已保存的图、用绑定刷新、读取先前结果、导出布局 |
| M1b：单次查询文本 | 针对现有图的 `mad madql check`/`emit`/`apply` | 在不触碰布局的情况下更改谓词或联接 |
| 独立运行（master 已交付，实验性） | 带绑定和凭据的 `mad madql run`；不需要 `.mad` | 在没有报表的情况下联接 billing 和 ledger |
| M2：单次编辑 | `mad create`、`layout check`/`apply`、组合动词、`export --query` | 从空目录创建、应用查询和布局、导出节点 |

**master 状态：** 除原始 `Today` 基线外，每一行都已实现（M1a、M1b、独立运行、M2）或在 M3 中部分实现（原生 macOS CLI 已交付；iOS 适配器提议）。Stage 3 的作业、shell 和 MCP 仍未实现。表中保留里程碑计划。

**M1a 不为布局或组合增加第二条编辑路径。** 这些任务已经通过 `mad serve` 运行；
M1a 增加发现、刷新/结果、凭据和布局检查。M1b 增加 MADQL 查询编辑。M2 增加
`mad create`、`mad layout apply` 和组合便利功能。M3 增加原生 macOS 二进制（master 已交付）和
iOS 适配器（仍为提议）。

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
| `mad madql save`（master 已交付，实验性） | 存储写入和 id 分配；编辑配置降低 | 狭窄配置：每叶一张表，投影所有已存储字段，生成表格布局；以 `E_UNREPRESENTABLE` 拒绝聚合、`GROUP BY`、多个排序和多表叶 |
| `mad layout` | `serve` 的 `layout-model` 和九个变更 | 规范 JSON 发射器；暂存、带冲突检查的应用器 |
| `mad credentials` | `docs/developers/data-sources.md` §3.3 和 §3.5 | 绑定文件和端点校验器；无引擎存储 |

**master 已取代：** 上述映射除注明外已在 Stage 1/2 中实现；“新的引擎工作”列记录提案当时预期的工作，而非剩余工作。旧版编辑配置由 `madql save`、`madql emit`、`madql apply` 和 `check --for-save` 共享，位于 [`CLI/Source/Authoring/MADCLIEditingProfile.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLIEditingProfile.m)。旧版配置有意保持狭窄：叶读取一张表并投影每个已存储字段（可选谓词和至多一个排序）；组合查询按相等联接已存储查询，投影具名输出键，可以带谓词和至多一个排序。聚合、`GROUP BY`、多个排序、多表叶和叶输出别名在写入任何字节之前以 `E_UNREPRESENTABLE` 拒绝。旧版 `madql apply` 只替换谓词和排序；结构性更改以 `E_UNSUPPORTED` 拒绝，缺失字段绑定以 `E_BINDING` 拒绝。**Stage 3C：** 现代候选 2 程序改用 `MAD/Source/MADQL/MADQLDocumentPersistence`、`MADQLDocumentAuthoring` 和 `MADQLDocumentRefresh` 以及修订版本 5 存储扩展；`save` 创建容器 1.1 修订版本 5 文档，`emit` 重新生成根据存储摘要验证的规范文本，`apply` 对兼容编辑保留布局/字段身份。见 [`cli.md`](cli.html) §3.12 和 [`madql-spec.md`](madql-spec.html)。

---

## 4. 场景

每个场景命名任务，展示在 `a84df882f`/`v0.8.0` 上记录的**基线**序列，然后是**提议**的单次形式，最后是基线记录的缺口。§12 指明时，基线序列已执行。在当前 master 上，M1a/M1b/M2 单次命令和独立 MADQL 已实验性实现（Stage 1/2），并带有下文和 [`cli.md`](cli.html) 所述编辑配置限制；原始提议序列作为设计记录保留，而不是表示它们未实现。Stage 3 的作业、shell 和 MCP 以及 iOS 适配器仍未实现。

### 4.1 从空目录到完成的报表

**任务。** 发现源的架构，创建报表，定义其查询，设计基本布局，刷新它，检查
结果，并导出一份完成的报表。

**基线已交付。** `mad serve` 已经完成这项任务。下面的序列压缩自一次针对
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

- 布局模型（`serve` 的 `layout-model`，或 `mad layout emit`，master 已交付）给出每个带区和
  元素及其字段绑定（`field`）、带区（`section`）、框架（`x`、`y`、`w`、`h`）、
  字体排版和纸张尺寸。它不需要连接。
- `export --format json-report` 给出页面遍历：
  `report.pages[].sections[].rows[].lines[]`，包含每一行的 `kind`、`frame` 和解析后的
  `text`。它证明字段到达了页面并完成渲染。它会刷新，因此需要可达的源或已发布缓存；
  在 master 上 `export --cached` 无需连接即可渲染已发布缓存，`mad result`（或进程内 `node-result`）离线读取它。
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

**master 已取代：** `mad describe`、`mad layout emit` 和 `mad create` 已在 Stage 1/2 交付；M1a/M2 标签记录原计划。

**提议，M2。** 纯文本管线：

```sh
mad create report.mad --driver sqlite3 --file ./chinook.sqlite3
mad describe report.mad --json
mad madql apply query.madql --against report.mad --out report-query.mad
mad layout apply layout.json --against report-query.mad --out report-designed.mad
mad refresh report-designed.mad --json
mad export report-designed.mad --format pdf --out report.pdf
```

**master 已取代：** 该管线已在编辑配置内实现（例如 `mad create`、`mad describe`、`mad madql apply`、`mad layout apply`、`mad refresh`、`mad export`）。编辑配置之外的程序（聚合、`GROUP BY`、多个排序、多表叶）在写入前以 `E_UNREPRESENTABLE` 拒绝。

**基线缺口与 master 状态。** (a) **基线：** 单次接口面无法创建或编辑。**master 已取代**（在编辑配置内创作：`create`、`madql save/emit/apply`、`layout init/emit/check/apply/verify/preview/kinds`、`sources ...`、`labels ...`、`compose init/check/build`、`diff`）；仍不提供对输入文档的原地编辑。(b) **基线：** `add-element` 覆盖六种——静态标签、数据字段、聚合、图片、线条、条码——而不覆盖文档模型声明的分组键、图表、公式、聚合函数列表、空白或标签链接种类（[`MADDocumentObjectType.h:14-25`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentObjectType.h)）。**当前 master：** `layout kinds --json` 为 `static-label`、`line`、`data-field`、`aggregate`、`barcode`、`image` 和 `group-key` 报告创建/编辑/渲染支持；`formula`、`chart` 和 `label-link` 仅可 emit（不创建、编辑、预览或渲染），聚合函数列表和空白元素不在交换模型中支持；`serve` `add-element` 仍只接受六种基线类型。(c) 布局模型 v1 记录元素的 `row` 编号，但 `layout apply` 将元素附加到带区的第一行且不暴露 rows 数组；向带区添加行仍不支持。(d) 除带区放置和布局顺序外仍没有 z 序原语。(e) **master 已部分取代：** `layout check` 离线验证模型，`layout verify` 遍历已发布代并报告渲染缺陷（如超出页面或空元素），`mad diff --scope layout` 按含义比较布局；只有 `export --format json-report` 证明渲染页面遍历（§7）。

**首个版本或更晚。** `mad create` 和 `mad describe` 已在 Stage 1/2 交付。缺失的元素种类和行编辑仍是未来工作，按产品需要的顺序跟进。图表、公式和标签链接元素需要渲染/编辑契约和设计器接口面，而不仅仅是一个 serve 分支（分组键现在在布局模型中渲染；公式、图表和标签链接仍是仅 emit）。在 §7 的验收测试通过之前，不要声称“布局对等”。

### 4.2 打开现有文档，发现它，改动一处，并证明其余部分未受影响

**任务。** 打开一个 `.mad`，发现其内容和能力，做一次针对性修改，保存它，并
验证不相关的报表内容未受影响。

**基线已交付。** `mad inspect` 报告容器；`mad schema` 报告每个源的架构；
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

**master 已取代：** `mad inspect --json`、`mad describe`、`mad query`、`mad result`、`mad madql emit`/`apply` 和 `mad layout emit` 已在 Stage 1/2 交付；已交付选项和信封见 [`cli.md`](cli.html) §3.3 和 §3.10。`madql apply --json` 报告 `path`、`bytes` 和 `queries`，而不是详细的节点/字段变更报告；用 `mad diff`、`madql emit` 和 `layout emit` 比较来证明保留。**Stage 3C：** 现代修订版本 5 文档支持保留字段/布局身份的别名和投影顺序编辑；`madql emit` 从存储结构重新生成规范文本；`describe`/`query`/`validate` 报告 `driver: "madql"`，并给出公共输出或规范文本。

**提议，M2。** `mad layout apply` 让布局那一半可以通过文本编辑；在此之前，
布局那一半是 `serve` 的 `layout-model` 及其变更。

**master 已取代：** `mad layout check` 和 `mad layout apply` 已在 Stage 2 交付，同时还有 `layout init`、`layout verify`、`layout preview` 和 `layout kinds`。

**基线缺口与 master 状态。** 在基线上，没有已交付的内容摘要或差异；`inspect` 无法回答“这个文档有哪些查询和输出？”；`query` 不是查询作用域的单次命令；布局模型只能通过 `serve` 获得。**master 已取代：** `mad diff` 按含义比较文档，`--if-match` 在 `apply` 命令上固定 SHA-256 摘要（不匹配时 `E_CONFLICT`）；`inspect --json` 报告图，`describe --json` 报告表、字段、列和输出键，`query` 选择节点并报告 `mode`；`layout emit` 离线写出带版本的布局模型。移动到新路径仍会创建新的缓存命名空间，因此修订后的文档即使基础文档有缓存也没有缓存行（[`MADDocumentStore.m:57-66`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentStore.m)）；验证必须比较定义，而不是缓存。

### 4.3 用不同连接上的报表构建组合

**任务。** 用不同数据库连接上的报表构建组合，检查其图和联接键，刷新它，并在
某个连接不可用时识别失败的源。

**基线已交付。** 组合编辑属于 `serve`：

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
（[`MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m)）。

**提议，M1a。** `mad inspect --json` 必须暴露同一张图：文档类型、根、每个查询的
`isRoot`/`isComposing`/名称/id、每个叶的驱动和端点（绝不含机密）、每个组合
查询的上游输入、链接和有序输出。`mad refresh --json` 在失败时必须返回失败源
对象，在成功时返回根的行数。`mad result --query N --json` 必须在不刷新的情况下
读取一个节点。

**master 已取代：** `inspect --json` 报告图（查询标志/名称、带 `endpointSHA256` 的叶端点、组合输入、输出键、带区/元素计数）；`refresh --json` 报告 `attempt`、`available`、`published` 以及指明失败源的错误；`result` 选择节点并离线读取。`describe` 和 `query` 暴露节点级定义。

**提议，M2——master 以不同方式实现。** 组合创作作为 `mad create --empty` 和清单家族 `mad compose init --input NAME=DOC... --out MANIFEST`、`mad compose check MANIFEST`、`mad compose build MANIFEST --out NEW` 交付（离线导入、联接、类型和输出）；没有 `mad import` 或 `mad compose input/outputs` 命令。见 [`cli.md`](cli.html) §3.10。

**基线缺口与 master 状态。** (a) 在基线上，没有单次组合编辑或逐节点读取/导出。**master 已部分取代：** 组合创作通过清单命令 `compose init/check/build` 和 `create --empty` 存在，逐节点 `describe`、`query`、`result`、`export` 选择节点。增量图编辑（`add-link`、`set-link-type`、`add-upstream`、`set-root-outputs`）仍是 `serve` 方法；没有单次 `mad import` 或 `mad compose input/outputs`。(b) **master 已取代：** `inspect --json` 列出每个查询及其叶驱动/端点和组合输入，`describe --query` 报告节点的表、字段、列和输出键；`schema` 单独仍打印捕获的源架构。(c) **master 已取代：** `mad query DOC --root` 或 `--query ID` 打印节点的 SQL 或组合节点的 `inputs`/`graph` 和 `mode`。(d) **master 已取代：** `refresh` 和 `export` 接受 `--source ID`/`--source NAME` 与 `--host`/`--port`/`--database`，用于一次一次性连接；多叶源文档必须指明一个源，与兄弟共享一个数据库定义的叶被拒绝而不是重定向，已保存的凭据绑定仍在端点不匹配时失败关闭，覆盖是仅会话预览（`published: false`）。基线中 `MADCLIApplyConnectionOverrides`（`v0.8.0` 中的 `MADCLI.m:254-301`）的歧义已消失；见 [`cli.md`](cli.html) §3.3。

### 4.4 无人值守地运行已保存的报表，并区分零行与失败

**任务。** 使用已建立的凭据绑定运行已保存的报表，并区分零行的成功运行与
让上一次缓存保持完好的失败刷新。

**基线已交付（稳定版本 v0.8.0）。** `mad refresh report.mad --credentials user:pass` 成功时退出 0，任何失败时退出 4；它把 `refreshed N rows in S s` 写到标准错误。因此零行成功会打印 `refreshed 0 rows` 并退出 0；失败退出 4 并打印错误。使用 `--quiet` 时，成功摘要被抑制，退出码是唯一信号。单次动词没有按源凭据映射，因此有两个独立认证源的组合无法由基线二进制无人值守运行；`serve` 的 `sourceCredentials` 映射可以。

**当前 master：** 明文 argv `--credentials USER:PASS` 已被移除。密码通过凭据模式提供（Keychain/Credential Manager/Secret Service 上的 `--store user`，带 `--credential-dir` 的 `--credential-map`，`--prompt`，`--credentials-stdin`，或带 `--expect-endpoint` 的 `--password-stdin`）；配置绑定一个规范化端点，并仅在精确匹配时释放机密。`refresh --json` 报告 `attempt`、`available` 和 `published`；`mad result` 和 `mad export --cached`/`--generation` 离线读取已发布缓存，无需连接。见 [`cli.md`](cli.html) §3.3–3.4。

§1.2 的缓存保证是真实的：失败的刷新会让上一次发布的结果保持完好。在基线上 `mad export` 总是先刷新，因此单次接口面无法在刷新失败后渲染幸存的缓存。只有 `serve` 的 `node-result` 在不刷新的情况下读取已发布结果。**master 已取代：** `mad result` 和 `mad export --cached`（或 `--generation`）离线读取已发布结果，`refresh --json` 同时报告尝试和幸存的 `available` 代。重新打开文档也会在同一路径下加载其已发布缓存；位于新路径的副本则不会。**Stage 3C：** 现代 MADQL 文档的实时刷新接受 `--param NAME=JSON` 和 `--params FILE`，并在凭据或连接之前验证值。带参数的刷新发布收据版本 2，带有 `parameterDeclarationDigest` 和带密钥的 `parameterValueFingerprint`；`result`、`export --cached` 和固定读取会根据调用方的有效值验证这些身份，并在不匹配或密钥缺失时以 `E_GENERATION` 失败关闭。明文运行时参数值不会存储在文档、缓存、收据或日志中。

**提议，M1a——master 以不同的凭据接口实现。** 契约的保证（凭据在文档外、端点绑定、不匹配时失败关闭、argv 中无机密）已交付，但不是下面勾画的 `--file FILE` 凭据文件或 `--credentials-file` 选项。当前 master 使用原生凭据配置和服务映射（`--store user`、带 `--credential-dir` 的 `--credential-map`，以及一次性输入）加上 `mad credentials` 家族（`status`、`add`、`list`、`check`、`remove`、`link`、`uses`、`rotate`、`enable`、`disable`、`delete`、`template`）。见 [`cli.md`](cli.html) §3.4 和 [`docs/developers/data-sources.md`](data-sources.html)。原始提案保留：

```sh
mad credentials add --file /etc/mad/credentials.json /srv/reports/ledger.mad \
    --source 2 --credentials report_reader:s3cret-one
mad refresh /srv/reports/ledger.mad --credentials-file /etc/mad/credentials.json --json
```

所提议的文件以报表的规范绝对路径和源的查询 id 为键，每个绑定记录规范化的端点（驱动、主机、有效端口、数据库，以及在适用时的 SQL Server 实例）。只有当有效端点与记录的端点匹配时才释放凭据；否则刷新在连接之前就失败，指明源，并打印两个端点。该文件为模式 0600，归运行者所有。**master 已取代：** `--credentials USER:PASS` 被移除而不是为兼容性保留，服务映射/原生配置接口取代了单一凭据文件；端点匹配和失败关闭规则保留。

`mad refresh --json` 报告所选查询的尝试和当前可用结果：

```json
{"ok":true,"command":"refresh","query":1,
 "attempt":{"status":"succeeded","rowCount":347,"elapsed":0.06},
 "available":{"generation":"G2","rowCount":347,"publishedAt":"2026-12-03T19:00:00Z"}}
```

**实现说明：** master 的 `refresh --json` 信封使用 `attempt.status` `"ok"` 或 `"failed"`，包含顶层 `published` 和 `commandContractVersion`，失败时把类型化 `error` 放在顶层（带失败源）；下面提议示例中的 `attempt.error` 嵌套和 `"succeeded"` 值未交付。`attempt`/`available` 区分及零行/失败行为已实现；精确形状见 [`cli.md`](cli.html) §3.3。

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
`attempt.error.source` 指明失败的叶；`query` 标识其先前结果可用的
节点。新路径没有 `available`；`mad result` 会报错并指明该查询。

**基线缺口；master 已取代。** 存在原生凭据存储和按源端点绑定（配置、Keychain/Credential Manager/Secret Service、只读服务映射），`mad result --query N` / `export --query N` 离线读取一个节点。没有单一的 `--credentials-file` 选项或 `mad credentials add --file FILE`；已交付的凭据契约见 [`cli.md`](cli.html) §3.4。`mad credentials add` 仍不需要连接：它读取存储的源字段并规范化端点；更改端点会使绑定失效，`apply --out NEW` 产生没有绑定的新路径。

**待定——master 以不同方式解决。** `mad refresh` 和 `export` 接受 `--source ID` 加上 `--host`/`--port`/`--database`，作为一次一次性连接预览，永不发布或编辑文档；已保存的凭据仍固定其存储端点并在 `endpoint_mismatch` 时失败关闭。操作员使用一次性凭据或重新供应的服务映射测试副本。见 [`cli.md`](cli.html) §3.3。

### 4.5 针对已配置源运行独立的 MADQL 程序

**任务。** 联接来自不同数据库系统、从未出现在报表中的两张表。这是 MADQL 的
目标；它不需要 `.mad`、报表图或布局。

**master 已交付（实验性）。** 独立 MADQL 在 Stage 1 实现并实验性交付：`mad run`（`madql run`）、`check` 和 `plan` 针对调用者绑定的源解析并执行 §0.1 程序，`mad demo` 创建本地双源示例。下面保留原始调用提案；已交付凭据使用凭据模式而不是 `--credentials-file`。

程序是 `madql-spec.md` 中的 §0.1 示例；`billing` 绑定到一个 MySQL 源，`ledger` 绑定到 PostgreSQL。调用者提供非机密绑定和一个单独的凭据文件：

```sh
mad madql run balance.madql --bindings sources.json \
    --credentials-file credentials.json --format json
```

已交付调用记录在 [`cli.md`](cli.html) §3.2 中；它使用相同的 `--bindings` 文件加上凭据模式（`--store user`、带 `--credential-dir` 的 `--credential-map`、`--prompt`、`--credentials-stdin`，或带 `--expect-endpoint` 的 `--password-stdin`），而不是 `--credentials-file`。

绑定文件只保存驱动和端点字段；凭据留在它之外，也留在程序之外。缺失或未经验证的绑定是验证失败（退出 6）；无法连接或拒绝凭据的源是执行失败（退出 4）。`--against report.mad` 可选地从文档的源解析名称；程序文本不变。**master 已取代：** `mad madql save` 作为把程序存入新 `.mad` 文档的桥梁交付；现代候选 2 程序以修订版本 5 文档持久化，带有经过验证的规范文本/摘要和桥接身份，而旧版 `MADQL 1;` 程序保留编辑配置。它要求 `--bindings` 加上架构快照或实时捕获，以 `E_UNREPRESENTABLE` 拒绝不可表示程序，以 `E_CONFLICT` 拒绝现有目标，并生成表格布局。它不再是未来工作；见 [`cli.md`](cli.html) §3.10–3.12 和 [`madql-spec.md`](madql-spec.html)。**Stage 3C：** 独立和文档 `refresh`/`export` 接受声明的类型化参数（`--param` `NAME=JSON`、`--params FILE`），在连接之前验证；带参数的文档使用代收据版本 2，带有声明摘要和带密钥 HMAC 值指纹。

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

**实现说明：** 已交付信封增加 `commandContractVersion`、`returned`、`truncated` 以及列 `key`/`encoding` 字段；实际输出见 [`cli.md`](cli.html) §3.2。上面的形状是设计意图（有序列、带类型的行、行数）。

`--format csv` 和 `--format text` 写出同一张表；`--out` 把它写到文件。结果是一张
表，不是 `.mad`：`apply` 是单独的编辑工作流，它接受 `--against BASE --out NEW`
并保留基础的布局、分组、源和元数据。

**状态。** 该工作流和文档配置已在 master 上交付：独立程序具有与布局无关的投影和无文档执行器；现代候选 2 程序以修订版本 5 文档持久化，带有规范化定义行、规范文本/摘要、稳定桥接身份和类型化参数；旧版 `MADQL 1;` 编辑配置仍是 [`cli.md`](cli.html) §3.12 和 [`madql-spec.md`](madql-spec.html) 中描述的狭窄可表示子集。依赖段落作为原始规划记录保留；§10 的里程碑顺序除此之外不变。

---

## 5. shell 与自动化契约

### 5.1 调用

**master 状态。** 下面的调用规则由基于注册表的解析器（[`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m)）对每条命令执行，包括七个原始报表动词；例外是 §2 的兼容性说明（旧的宽松规则在 master 上没有保留）。`help` 写文本，`completion` 写脚本，`serve` 拥有标准输出用于其会话协议；三者都以 `E_USAGE` 拒绝 `--json`。稳定版本 `v0.8.0` 早于该解析器。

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

**master 已取代：** 宽松旧解析器未被保留；单一注册表解析器对所有命令应用上述规则（包括重复选项、缺少值和未知选项错误以及 `--`）。稳定基线 `v0.8.0` 保留宽松旧解析器。

### 5.2 流与退出状态

**master 已交付。** 结果写到标准输出；进度、警告和诊断写到标准错误。`--quiet` 抑制信息性标准错误，但绝不抑制错误。`--verbose` 向标准错误增加细节，绝不向标准输出增加。命令不会隐式提示；显式凭据选项 `--prompt` 从终端读取用户名和隐藏密码，`--non-interactive` 在任何 I/O 之前拒绝提示。支持重定向的一次性输入。该约定和单一解析器实现在
[`CLI/Source/Core/MADCLIKit.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIKit.m) 和
[`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m) 中。

| 进程退出 | 含义 | 适用于 |
| --- | --- | --- |
| 0 | 成功，包括成功的零行结果 | 每个命令 |
| 1 | 用法或调用错误 | 每个命令 |
| 2 | 程序、绑定文件、基础或文档不可读；`.mad` 容器损坏 | 每个命令 |
| 3 | 保留用于 `serve` 方法语义；单次进程不使用 | `serve` JSON 错误 |
| 4 | 源、凭据、查询、限制、超时、缺少结果、过期代或代固定失败 | refresh、export、run、result 等 |
| 5 | 输出、导出或写出失败 | 每个有输出的命令 |
| 6 | 验证、不支持的语义或绑定冲突 | check、validate、创作、apply |
| 7 | 冲突，包括现有目标或过期的 `--if-match` | create、save、apply、`--no-clobber` |
| 8 | 被拒绝（`E_DENIED`） | 每个命令 |
| 9 | 内部失败（`E_INTERNAL`） | 每个命令 |
| 10 | 文档不同（`diff --exit-code`） | `diff` |
| 130 | 已取消，包括 SIGINT | 每个命令 |

**master 已取代：** 草稿把代码 6 和 7 保留为提议，并说已实现的枚举止于 5。Stage 1/2 通过 [`CLI/Source/Core/MADCLIKit.h`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIKit.h) 为每次调用（包括七个原始报表动词）分配 6 验证、7 冲突、8 拒绝、9 内部、10 差异和 130 取消。稳定版本 `v0.8.0` 只有 0–5。`serve` 的 JSON `error.code` 保留基线 0–5 词汇及其含义（1 用法，2 坏文档，3 数据库不可达，4 查询/刷新，5 导出/写出），并是与进程退出分开的词汇。命令清单由注册表（`mad capabilities --json`、`mad contract --json`）生成，而不是 §12 的基线列表。

### 5.3 JSON 输出

**master 已交付。** 使用 `--json` 时，命令恰好向标准输出写一个 UTF-8 JSON 对象，后跟一个 LF，除此之外什么都没有；诊断留在标准错误。成功信封合并命令的正文成员：`{"ok":true,"command":"...","commandContractVersion":2,"..."}`；失败添加类型化错误：`{"ok":false,"command":"...","commandContractVersion":2,"error":{"code":"E_...","message":"...","..."}}`。当 `--json` 出现在任何 `--` 之前时，解析器也会为解析失败发出该失败信封；只伴随写出人类可读的标准错误行。`help` 写文本，`completion` 写脚本，`serve` 拥有标准输出用于其会话协议；三者都以 `E_USAGE` 拒绝 `--json`。错误对象可包含 `code`、`reason`、`phase`、`message`、`messageId`、`arguments`、`retryable`、`queryId`、`source`、`field`、`element`（当单个公式或元素依赖适用时，受影响的数值元素标识符）、`publication` 以及从零开始、结束位置不包含的 UTF-8 span（`startByte`/`endByte`）。机密绝不出现于任何输出。原提案允许命令前失败只写标准错误；只要请求了 `--json`，已交付解析器就提供 JSON 失败信封。

`version --json` 是唯一 JSON 不是 `ok` 封装的命令：它保留已交付的标识对象，并增加 `appVersion`、`commandContractVersion` 2、`madqlVersions` `[1]`、`capabilities` 以及 Stage 1/2 标记。

**`check --json`（master 已实现）。** `check` 写出包含 `level`、`documentChecks`、`diagnostics`、`warnings`、`checksPerformed` 和 `checksPending` 的信封；使用 `--for-save`（要求 `--snapshot FILE` 或 `--live`，以及显式 `--bindings FILE`）时，它增加 `saveable`、`saveDiagnostics` 和 `checksPerformed` 中的 `save-profile`。对于现代候选 2 程序，共享检查器/绑定器会根据提供的快照（离线；拒绝 AUTH/`--live`/TLS 选项）或实时目录进行验证；没有绑定物理源表的程序会以 `E_UNREPRESENTABLE`（`missing_source`）被拒绝，无效/不可保存的程序以 6 和 `saveable: false` 退出。对于旧版 `MADQL 1;` 程序，编辑配置的可表示性检查需要捕获的架构（快照或实时捕获），并适用较早的狭窄规则；旧版 `--param`/`--params` 会以 `E_UNSUPPORTED` 拒绝。`--live` 和 `--snapshot` 互斥，快照模式是离线的。原提案示例为：

```json
{"ok":true,"level":"graph","documentChecks":"pending","diagnostics":[]}
```

`level` 根据检查内容为 `grammar`、`graph` 或 `document`；`documentChecks` 为 `pending`、`passed` 或 `failed`。诊断含 `code`、`message`、可选 `query`（查询符号）和 `span`（`startByte`/`endByte`，从零开始、结束位置不包含的 UTF-8 偏移）；仅文档诊断省略 span。机密绝不出现于任何输出。

键的顺序不是契约的一部分。消费者解析对象，而不是它的字节。

### 5.4 文件、覆盖与中断

**已交付。** `export` 和 `write` 写到 `--out`，可以替换现有文件；在 master 上 `export`、`result` 和 `write` 也接受 `--no-clobber`，若目标存在则以退出 7 失败。

**master 已交付。** 新命令绝不覆盖：

- 如果 `DOC` 存在，`mad create DOC` 以代码 7 失败。
- 文档和交换输出（`madql save`、`madql apply`、`layout init`、`layout apply`、`labels ...`、`sources capture/compare/check/apply`、`compose init/build`、`layout preview`）要求目标不存在；不提供原地编辑。想要原地替换的调用者写出新文件并自行替换旧文件。`madql apply` 和 `layout apply` 还拒绝 `--out` 等于输入。只读文本/模型输出 `madql emit` 和 `layout emit` 在 `--out` 指定时替换现有输出文件，与 `export` 和 `write` 一样。
- 输出暂存在目标旁的 `<destination>.tmp-<UUID>`（`madql apply` 的内部文档写入使用同级 `.mad-apply-<UUID>.mad` 文件），刷新后以不替换方式发布：POSIX 使用独占 `link(2)` 然后取消暂存名称；Windows 使用不带 `MOVEFILE_REPLACE_EXISTING` 的 `MoveFileExW`。如果竞争的写入者先创建目标，命令以代码 7 失败，并让竞争者保持原样。草稿命名为 `renameatx_np`/`renameat2`/`MOVEFILE_FAIL_IF_EXISTS`；已交付机制具有相同的不替换保证。
- 在提交点之前的任何失败或中断，目标都未受影响；当进程仍能运行清理时，暂存路径被删除。`SIGKILL` 可能在目标旁留下可识别的 `<destination>.tmp-<UUID>`（或 `.mad-apply-<UUID>.mad`/`.mad-export-<UUID>.part`，后者由 `export` 在其替换步骤前使用），而不是半个文档。
- `mad madql apply` 和 `mad layout apply` 不刷新。在 `mad refresh` 运行之前，新文档没有缓存，因为缓存以规范路径为键。对于现代修订版本 5 文档，apply 会暂存新归档，验证回读（定义、规范文本/摘要以及桥接/布局一致性），并保留容器 1.1 文件头和 requirements 记录；仅布局的保存保留修订版本 5 扩展和定义摘要。

### 5.5 诊断与稳定代码

**提议，master 以更宽的词汇实现。** 草稿为 `commandContractVersion` 1 封闭核心集合：`E_SYNTAX`、`E_VERSION`、`E_DUPLICATE`、`E_REFERENCE`、`E_FIELD`、`E_TYPE`、`E_CYCLE`、`E_ROOT`、`E_BINDING`、`E_UNREPRESENTABLE`、`E_INPUT`、`E_OUTPUT`；布局增加 `E_LAYOUT`，凭据增加 `E_CREDENTIAL` 和 `E_SOURCE`。当前 master 使用 `commandContractVersion` 2。MADQL/检查器接口面（[`MAD/Source/MADQL/MADQLError.h`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQL/MADQLError.h)）定义 `E_SYNTAX`、`E_VERSION`、`E_DUPLICATE`、`E_REFERENCE`、`E_FIELD`、`E_TYPE`、`E_CYCLE`、`E_ROOT`、`E_BINDING`、`E_SOURCE`、`E_CREDENTIAL`、`E_UNREPRESENTABLE`、`E_UNSUPPORTED`、`E_TIMEOUT`、`E_LIMIT`、`E_INPUT`、`E_OUTPUT`、`E_CANCELLED` 和 `E_INTERNAL`；CLI 和创作命令还使用 `E_USAGE`、`E_CONFLICT`、`E_SNAPSHOT`、`E_LAYOUT`、`E_DENIED`、`E_GENERATION`、`E_STALE`、`E_NO_RESULT`、`E_DELIVERY` 和 `E_QUERY`。增加或重新使用诊断代码是契约版本变更；改变代码含义是破坏性变更。人类可读消息面向人，可以改变。代码面向脚本，不可以改变。机密绝不出现于输出。

**Stage 3C 诊断类别。** 修订版本 5 存储完整性失败会在 `MADStoreErrorDomain` 中抛出 `MADStoreErrorInvalidMADQLDefinition`，并在 userInfo 中带有 `reason`（`missing_program_marker`、`missing_extension_table`、`unsupported_format_version`、`unsupported_language_version`、`invalid_definition_digest`、`invalid_root_node`、`contradictory_store_version`、`secondary_text_mismatch`、`digest_mismatch`、悬空/环/桥接映射错误）；未来存储修订版本会抛出 `MADStoreErrorUnsupportedVersion`，容器能力失败使用 `MADFileFormatErrorDomain`（缺失/格式错误/未知的所需能力）。CLI 接口面将参数失败报告为 `E_BINDING`（`missing_parameter`、`unknown_parameter`、`duplicate_parameter`、`invalid_parameter_binding`）、`E_TYPE`（`type_mismatch`、`null_not_allowed`）或 `E_UNREPRESENTABLE`（`numeric_loss`、`integer_overflow`）；现代 apply 布局拒绝为 `E_UNREPRESENTABLE`（`removed_field_referenced`、`incompatible_type_change`、`ambiguous_output_mapping`），并带依赖的元素/分组/公式标识符，以及在单个公式依赖适用时的可选数值 `element`；公式绑定/语法/重写拒绝为 `E_UNSUPPORTED`（`formula_syntax`、`formula_unresolved_reference`、`formula_scope_unknown`、`formula_rewrite_unrepresentable`、`formula_rewrite_conflict`、`formula_object_missing`），携带受影响的公式 `element`；结构性/源拒绝为 `E_UNSUPPORTED`（`source_binding_change`、`structural_change`、`not_madql_document`）；收据/参数身份失败为 `E_GENERATION`，过期定义/年龄失败为 `E_STALE`。现代 `apply` 基于每个公式在其所属查询作用域中的原始记号，同时重写对已重命名输出的引用，保留记号拼写、字面量、注释、标题和未受影响的元数据；公式元素为仅 emit，且本构建不对其求值或渲染。SQLite 缓存绑定要么精确，要么拒绝：非有限浮点值、类型化浮点列中的负零（`REAL`/`NUMERIC` 亲和性会规范化其符号）、非整数或超出范围的整数（包括无符号溢出）、格式错误或超出范围的精确小数、无法编码的文本和过大的 BLOB，都会在绑定前以 `E_UNREPRESENTABLE` 失败，而嵌入 NUL 的文本、空文本、零字节 BLOB 和 SQL `NULL` 保持区别；在已写入部分行之后失败的刷新不发布任何内容（`published: false`），并保留先前的代。这些类别不改变现有代码含义。

---

## 6. 发现与机器可读输出

**master 已交付（Stage 1/2/3C）。** 发现接口面是：

- `mad inspect [--json]`：容器事实（格式、成员、存储、WAL、缩略图）、文档类型（`standard`/`composed`）、根 id、每个查询的 `isRoot`/`isComposing`/名称/id、每个叶的驱动、非机密端点和 `endpointSHA256`、每个组合查询的 `inputs` 和 `outputKeys`、带区/元素计数以及缓存可用性。对于修订版本 5 MADQL 文档，它列出存储的查询桥接行。它绝不连接，也绝不重写归档；布局本身通过 `describe`/`layout emit` 读取。
- `mad describe [NODE] [--query ID|--root] [--json]`：驱动标记、`columns`（`key`、`name`、`table`、`type`）、`tables`（名称和字段）、`outputKeys` 和查询元数据。没有选择时描述文档的默认/主查询；叶报告自己的架构表。修订版本 5 MADQL 文档报告 `driver: "madql"` 和该节点有序的公共输出，省略合成的输出表。`--query`/`--root` 形式显式选择节点。
- `mad query [NODE] [--query ID|--root] [--json]`：叶的生成 SQL（默认用于刷新的活跃字段，`mode: "refresh"`；带 `--preview` 时设计器的 50 行预览，`mode: "preview"`），或组合节点的 `inputs`、`outputKeys` 和 `graph`，其 `sql` 为空。对于修订版本 5 MADQL 文档，它报告规范 MADQL 文本和带桥接图的 `driver: "madql"`。所选节点在 `query` 中报告。
- `mad result [NODE] [--query ID|--root] [--json]`：已发布结果（`query`、`name`、`rowCount`、`columns`、`rows`、`generation`），无需连接；`--summary` 仅返回元数据和列；支持 `--limit`、`--offset`、`--columns`、`--format`、`--out`、`--vertical`、`--width`、`--no-clobber`、`--generation` 和 `--max-age-seconds`；未刷新的节点是 `E_NO_RESULT`（退出 4）。带参数文档的缓存读取会根据调用方的有效值验证代收据的声明摘要和带密钥值指纹，并在不匹配时失败关闭。
- `mad validate [DOC] [--live] [--json]`：检查文档完整性；对于修订版本 5 MADQL 文档，它验证存储的定义（标记、版本、摘要、树、桥接身份和规范文本），`--live` 则将其与目录绑定。

这足以让智能体在不解析散文的情况下回答“这个文档里有什么、它能做什么、
上一次运行产生了什么？”已交付信封和选项见 [`cli.md`](cli.html) §3.3 和 §3.5。M1a 标签是里程碑名称；命令已实现。

---

## 7. 布局编辑与验证

导出的数据表不是一份完成的报表。`mad export --format json` 是数据契约；
`json-report` 增加渲染后的结构（页面、按绘制顺序的带区、行、带 kind/frame/text
的元素）。只有当页面遍历产生预期的带区、行和解析后的文本时，布局才是正确的。

**master 状态。** `serve` 布局组保留；单次布局交换在 Stage 1/2 作为 `mad layout emit|init|check|apply|verify|preview|kinds` 交付。布局模型是精确的；详情和选项见 [`cli.md`](cli.html) §3.10，布局模型在 [`CLI/Source/Authoring/MADCLILayoutInterchange.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLILayoutInterchange.m) 中实现。

**已交付。** `serve` 的布局组是编辑接口面。它读取查询的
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
[`MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m) 中实现。
在 master 上，`layout kinds --json` 报告每种 kind 的能力；`serve` 的 `add-element` 仍只接受六个基线 kind（`label`、`data-field`、`aggregate`、`image`、`line`、`barcode`），不接受 `group-key`。

**master 已交付（M1a）：** `mad layout emit DOC [--query ID|--root] [--out PATH]` 把带版本的布局模型写为 JSON。没有 `--out` 或 `--out -` 时把模型写到标准输出；`--json` 要求 `--out PATH`，因为模型不能与信封共享标准输出。它是只读且离线的：每次布局差异的“之前”一侧，以及 `layout check`/`apply` 的输入。

**master 已交付（M2）：** `mad layout init DOC --style table --out PATH` 生成表模型；`mad layout check LAYOUT --against DOC [NODE]` 离线验证模型；`mad layout apply LAYOUT --against DOC [NODE] --out NEW [--if-match SHA256]` 替换所选查询的布局；`mad layout verify DOC [NODE] [--generation TOKEN]` 遍历已发布代并报告渲染缺陷；`mad layout preview` 把类型化合成行渲染为带标记的 HTML 预览。已交付模型是规范化的带版本布局模型 v1，而不是原始 `serve` `layout-model` JSON，其语义与原提案不同：

- 结构带区按 `type` 匹配（其 id 稳定）；分组带区被重建。元素被整体替换：`layout apply` 分配新的存储元素 id，不要求非零元素 id 存在于基础中，也不返回分配的 id（`--json` 返回 `path`、`bytes` 和 `query`）。元素字段引用使用稳定字段键（`alias.field` 或输出键），而不是存储 id。
- 模型中缺失的元素或组被删除；分组带和组从模型替换。
- 无法针对所选查询解析的字段键是 `E_LAYOUT` 和诊断 `unknown-field`（退出 6），而不是 `E_BINDING`；整个编辑被拒绝，不写目标。（`E_BINDING` 由 `madql apply` 用于程序绑定。）引用未声明带区或组的带区或元素同样是 `E_LAYOUT`。模型记录元素的 `row` 编号，但 `layout apply` 把元素附加到带区的第一行，不暴露行数组，因此向带添加行仍不支持。
- 编辑暂存到新文档、重新打开并以不替换方式发布；`--if-match` 固定基础 SHA-256，不匹配是 `E_CONFLICT`（退出 7）。不相关的查询、文档元数据、捕获的架构、连接以及所选查询之外的文档布局不变。`layout apply` 不刷新；新文档在刷新前没有缓存。对于修订版本 5 MADQL 文档，布局字段仅绑定到根的公共输出身份；仅布局的保存保留修订版本 5 扩展、定义摘要和 `madql-definition` 能力，`madql apply` 会拒绝删除被布局引用的输出或更改其种类/刻度，并给出依赖的元素/分组标识符。

这有意是一对命令，而不是每个设计器控件一条命令。九个 `serve` 变更仍是
交互式和增量式 API；`mad layout apply` 是声明式、可差异化的形式。

**master 验收。** 把布局 `mad layout apply` 到文档；重新打开它；`mad export --format json-report`；断言页面遍历具有预期的带区、行、框架和文本，并且每个其他查询的 `layout-model` 与其之前镜像逐字节相同。`layout verify` 检查已发布代上的渲染缺陷，`mad diff --scope layout` 按含义比较布局；`export --format json-report` 仍是完整的页面遍历证明。

**待定——master 已解决。** 已交付布局模型是规范化的带版本 JSON（`version: 1`），其字段引用使用稳定键（`alias.field` 或输出键），而元素/带区 id 和查询 id 是存储 id；`document` 块记录源 SHA-256。它不是原始 `serve` `layout-model` JSON。跨文档布局可移植性仍未提供。

---

## 8. 平台可行性

问题不仅是“二进制能运行吗？”，而是“同一个引擎操作能运行吗？”引擎是共享
部分；适配器是平台工作。

**基线证据（Stage 1 之前）。** 原始评审演练的是 **iOS 模拟器**运行（iPhone 17，iOS 26.0），不是物理设备，也不是原生 macOS 二进制。Linux 和 Windows 的结论来自签入的源码和构建记录（[`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md)、[`docs/developers/build/windows.md`](build/windows.html) §6b、§6d 以及工作流）；它们没有在此处执行。**当前 master：** Stage 1（M3）交付原生 macOS CLI（`./Mac/build.sh --cli`，用 `--install-cli DIR` 安装，捆绑在 `MAD Designer.app` 中），由同一 `CLI/Source` 树在 `MADHeadlessDocument` 上构建；Linux 运行时镜像和 Windows `mad.exe` 也构建 Stage 2 CLI。稳定版本 `v0.8.0` 早于原生 macOS CLI 以及所有 Stage 1/2 CLI 增项和 MADQL。

| 平台 | 单次可执行文件 | `serve` | 通过引擎编辑 | 凭据 | 证据与状态 |
| --- | --- | --- | --- | --- | --- |
| Linux | 运行时镜像中 PATH 上的原生 `mad`（[`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md)、`Linux/verify-cli.sh`） | 是 | 是：相同的 `MADCLIServe` 和 Stage 2 源码可编译 | Secret Service（带 libsecret-1 的 `--store user`）、服务映射和一次性输入；文档内无存储 | master 已交付；`Linux/verify-cli.sh` 运行 Stage 2 进程测试套件；见 [`cli.md`](cli.html) §4.2 |
| Windows | 原生 `mad.exe`（[`docs/developers/build/windows.md`](build/windows.html) §6b、§6d） | 是；WPF 外壳使用它 | 是；打包的应用捆绑 `mad.exe`，且 Stage 2 CLI 可构建 | Windows 凭据管理器（`--store user`）、服务映射和一次性输入 | master 已交付；见 [`cli.md`](cli.html) §3.4 和 [`docs/developers/build/windows.md`](build/windows.html) §6b、§6d |
| macOS | macOS 上的原生 `mad`（`./Mac/build.sh --cli`、`--install-cli DIR`，捆绑在 `MAD Designer.app` 中；使用 `MADHeadlessDocument`） | 是 | 是：与 Linux/Windows 相同的 `MADHeadlessDocument` 路径 | 钥匙串（`--store user`）、服务映射和一次性输入 | master 已交付（M3）；稳定版本 `v0.8.0` 早于它；见 [`cli.md`](cli.html) §4.2 |
| iOS | 无进程；沙箱没有 `exec` | 作为长期进程没有意义 | 仅进程内引擎 | 钥匙串提示 / 应用内 | 未做物理设备测试；提议的产品工作（App Intent / 快捷指令适配器，Stage 3 或更晚） |

### 8.1 macOS

**master 状态：已交付（M3）。** 十二个框架为 `macosx` 构建，原生 CLI 目标像 Linux 和 Windows 构建一样在 `MADHeadlessDocument` 上链接它们。`./Mac/build.sh --cli` 构建 `Mac/build/mad-cli/mad`，`--install-cli DIR` 安装二进制、框架、模型和消息目录，`MAD Designer.app` 捆绑该二进制。稳定版本 `v0.8.0` 早于该移植。原草稿的提议选择——构建原生目标或声明 macOS 编辑仅为应用功能——已通过构建解决；实现和当前验证记录在 [`docs/developers/cli.md`](cli.html) §4.2 和 `Mac/build.sh` 中。

**原移植前清单（历史）。** 在估算移植之前，草稿列出了必须验证的内容。移植随后处理了这些；该清单作为实现满足的要求保留，而不是当前缺口：

1. 所有十二个框架都能从其 `macosx` 切片链接进一个 `macosx` CLI 目标，运行时不需要模拟器、Xcode 或 Docker。
2. Apple CLI 从 `MADocument` 切换到 `MADHeadlessDocument`，使查询作用域的 `apply-connection`、`node-result` 和 `layout-model` 操作像在 Linux/Windows 上一样工作。
3. Chinook 从创建到导出的场景和双源组合场景在干净机器上端到端运行。
4. 代码签名、公证、打包（zip/安装器）以及二进制的大小和启动对已安装工具来说可以接受。
5. 相同的 MADQL 语料库、逐字节相同的导出和布局检查在 `macosx` 上通过。

**master 已取代：** 移植已实现；把这项工作视为由签入的构建和进程套件验证，而不是待定。

### 8.2 iOS

**master 状态：已提议，未实现。** 应用被沙箱化，没有长期进程，也无法执行另一个二进制。本次评审没有测试任何物理设备上的 iOS 行为；以下内容是设计，本文件其他地方的 Apple 证据仅来自模拟器。因此有用的 iOS 适配器是文档作用域的动作，而不是 shell：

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
留在 MAD Designer；Viewer 可以运行和导出文档，但不能写出新文档。**master 状态：** 未实现的提议产品工作；iOS 应用处于两版之间，将在 2027 年初回归，此适配器是 M3 或更晚。

### 8.3 一致性

**master 状态。** `CLI/Tests/contract-conformance.py` 对照生成的 schema 和解析器要求验证实时 JSON 信封，macOS/Linux/Windows 进程套件运行 CLI 测试；下面完整的跨平台矩阵仍是未来一致性目标（Stage 3 / iOS）。Stage 3C 增加引擎持久化覆盖（Apple/Linux/Windows 上的 `MADQLDocumentPersistenceTests`）和 CLI 现代文档生命周期夹具（`run-madql-document-tests.sh`、`run-modern-payroll-tests.py`）；实时驱动对等和物理 iOS 性能仍有待验证。§5.2 的数字退出码已在 master 上固定。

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
5. 命令/serve 清单从注册表生成（`mad capabilities --json` 和 `mad contract --json`）；§5.2 的数字退出码已在 master 上分配。

---

## 9. 与已实现 JSON 契约的兼容性

**master 状态。** `mad serve` 仍是换行分隔 JSON 的会话边界；其基线方法和响应形状保留，并增加了增量字段（refresh 和 `node-result` 报告 `generation`/`publishedAt`；`export` 接受经审查的 `generation`；存在恢复方法和 `document-info` 会话状态）。提议的 `engine-info` 增项在 master 上**未实现**：`engine-info` 返回 `protocolVersion`、引擎身份和能力（包括恢复方法），但不返回 `commandContractVersion` 或 `madqlVersions`；单次调用者从 `mad version --json` 读取这些。

**提议。** `mad serve` 不被替换。其方法、参数和响应保持向后兼容。新成员是
增量的。新的可选参数被旧调用者忽略，并对旧服务器有记录的默认值。草稿提议 `engine-info` 获得与 `version --json` 相同的 `commandContractVersion` 和 `madqlVersions` 成员，使长期客户端可以一次发现它们；在 master 上该增项仍缺失（见上方状态）。

必须保留的一个现有含义：`serve` 的 `error.code` 是 CLI 的 0–5 词汇，组合
刷新的失败携带 `source` 对象。不要把它重新编号为新的进程退出码；两套词汇
按设计不同（§5.2）。这在 master 上仍成立。

**待定（master 上仍待定）。** `mad serve` 是否也应接受单行 MADQL 程序作为方法（`madql-check`、`madql-apply`），使长期客户端可以使用文本而无需生成单次进程。建议：是，但只在单次动词和共享引擎入口点存在之后；它是薄投影，不是第二解析器。master 不暴露这样的 serve 方法；MADQL 文本仅由单次命令处理。**Stage 3C：** 修订版本 5 MADQL 持久化、现代创作和文档参数身份未作为新的 serve 方法暴露；serve 通过现有协议打开文档，现代 MADQL 执行由单次/原生路径负责。

---

## 10. 里程碑

**master 状态。** M1a、M1b、M2、Stage 3C 和 M3 的 macOS 一半已实现；独立 MADQL 和现代修订版本 5 文档持久化/参数在 master 上交付，而旧版 `MADQL 1;` 编辑配置仍是狭窄边界（见 [`cli.md`](cli.html) §3.12）。iOS 适配器（M3）仍是提议；jobs、shell 和 MCP 仍是 Stage 3。稳定版本 `v0.8.0` 早于 M1a、M1b、M2、Stage 3C 和原生 macOS CLI。下表是原计划。

| 里程碑 | 交付物 | 它解锁什么 |
| --- | --- | --- |
| **M1a——发现与操作** | `version --json` 的增项；`inspect --json`；`describe --json`；`query --query/--json`；带 attempt/available 和零行/失败区分的 `refresh --json`；`result --json`；`mad credentials add/list/remove` 和 `--credentials-file`；`mad layout emit`（只读）；为投影的 `serve` 处理器提供共享引擎入口点 | 场景 1（通过 `serve` 编辑）、3（通过 `inspect --json` 获取图，通过 `refresh --json` 获取按源失败）和 4（无人值守运行和缓存读取） |
| **M1b——查询文本** | 针对现有文档的 `mad madql check/emit/apply`（仅查询图） | 场景 2（文本查询编辑加布局 emit）以及不丢失布局的针对性查询更改 |
| **M2——通过文本编辑** | `mad create`；`mad layout check/apply`；组合动词（`create --empty`、`import`、`compose input/outputs`）；`export --query`；如需可移植布局 id | §4.1 的纯文本管线和完整的单次组合编辑 |
| **M3——平台对等** | 基于 `MADHeadlessDocument` 的原生 macOS CLI 目标；iOS App Intent/快捷指令适配器；§8.3 的一致性矩阵 | 每个平台上的相同任务，经过度量，而非假设 |

M1a/M1b 有意把布局和组合编辑留在 `serve`。这不是任务中的缺口——它就是已实现的
编辑引擎——而且它避免了在文本形式设计之前构建第二套布局接口面。拆分 M1 使
低风险的发现/操作工作不必等待 MADQL 所需的图比较器。

**master 上与计划的差异：** 凭据族交付时没有 `--credentials-file`（改用原生配置和服务映射）；`madql save` 和 `check --for-save` 随 M2 编辑接口面交付，并在 Stage 3C 中把现代候选 2 程序持久化为带有容器能力 `madql-definition` 的修订版本 5 文档；还增加了 `layout init/verify/preview/kinds`、`labels`、`sources` 迁移、`compose init/check/build` 和 `diff`；现代文档 `refresh`/`export` 接受类型化参数并发布严格收据 v2 身份。

**历史规划说明（master 已取代）。** 澄清后的 MADQL 目标需要与布局无关的投影、源绑定/授权契约和无文档执行器。这些已实现：独立程序使用显式输出、绑定文件、凭据模式和无文档执行器；现代文档在修订版本 5 持久化显式公共输出和参数；旧版 `MADQL 1;` 编辑配置仍是狭窄的可表示子集。M1a/M1b/M2/M3 顺序除此之外不变。

---

## 11. 待定决定

1. **原生 macOS CLI。** 构建 `macosx` 目标，还是声明 CLI 对等仅在 Linux/Windows？
   建议：在 M3 中基于 `MADHeadlessDocument` 构建它，使 `serve` 的仅无头操作
   可用。**master 已解决：** 已构建并交付（M3）；稳定版本 `v0.8.0` 早于它。
2. **iOS 入口点。** App Intent、快捷指令动作、应用内运行器，还是都没有？
   Viewer 写文档吗？建议：仅 Designer 编辑，Viewer 读取/运行/导出。
   **master 上仍待定：** 已提议；未实现适配器。
3. **布局交换。** 交换格式是 `layout-model` JSON，还是带名称的规范化文档？
   建议：M2 用模型 JSON；名称仅用于跨文档可移植性。
   **master 已解决：** 规范化的带版本布局模型 v1，带稳定字段键和源 SHA-256；跨文档可移植性仍未提供。
4. **MADQL 创建。** 程序可以从零创建文档，还是创建仍是 CLI/`serve` 操作？
   建议：创建在 MADQL 核心 1 之外；CLI 分配 id，MADQL 编辑现有图。
   `madql-spec.md` §8 对此保持开放。**master 状态：** 语言仍没有创建文档语句；`mad madql save` 在提供绑定和架构快照或实时目录时，从独立程序构建新的 `.mad`。**Stage 3C：** 现代候选 2 程序以修订版本 5 文档持久化，带有规范化定义行和生成的表格布局；旧版 `MADQL 1;` 程序仍保留在狭窄的旧版配置中。
5. **逐节点刷新状态。** `refresh --json` 报告每个节点的计数，还是只报告根计数
   和失败源？建议：M1a 为根计数加失败源；逐节点计数来自 `result --query`，
   直到引擎能报告部分成功。**master 状态：** `refresh --json` 报告所选节点的尝试和 `available` 结果；不报告逐节点尝试计数，`result --query` 离线读取一个节点。见 [`cli.md`](cli.html) §3.3。
6. **`--credentials` argv 机密。** 为兼容性保留、在文档中弃用，还是移除？
   建议：保留、警告，并让文件成为记录的路径。**master 已解决：** `--credentials USER:PASS` 已被移除；使用一次性标准输入、提示、操作系统存储或服务映射。稳定版本 `v0.8.0` 仍接受它。
7. **退出码 6 和 7。** 在分发器清单（§12）之后冻结它们。如果未来命令需要
   不同的错误类别，它得到 8，而不是重新编号。**master 已解决：** 代码 6、7、8、9、10 和 130 已在 `MADCLIKit.h` 中分配；见 §5.2。需要新类别的未来命令得到新代码，而不是重新编号。
8. **查询作用域端点覆盖。** 组合上的 `--source` 加 `--host`/`--port`/`--database`，
   还是完全没有覆盖？建议：使用 `--source` 形式，在凭据端点比较之前应用。**master 已解决：** `refresh`/`export` 上的 `--source`（查询 id 或叶名称）加 `--host`/`--port`/`--database` 是一次性连接；多叶文档必须指明源，已保存凭据在端点不匹配时失败关闭，覆盖永不发布。见 [`cli.md`](cli.html) §3.3。
9. **独立 MADQL 运行。** 源绑定格式和授权、无文档执行器和结果物化，以及保存到
   `.mad`，是 [`madql-spec.md`](madql-spec.html) §8 决定 13–15 中的开放选择。
   本草稿负责调用、结果封装和退出码；它不选择绑定或存储设计。**master 状态：** 独立 `run`/`check`/`plan`、绑定文件、单独凭据模式、无文档执行器和 `madql save` 已实现。**Stage 3C 决议：** 现代候选在修订版本 5 持久化，带有显式输出、类型化参数和稳定桥接身份；旧版 `MADQL 1;` 配置仍是狭窄边界；无布局报表和旧版退役仍是未来决定。

---

## 12. 验证记录

**历史基线记录。** 本记录于 2026-12-03 在 **iOS 模拟器**（iPhone 17，iOS 26.0）中运行，使用从 `a84df882f` 构建的二进制（引擎 9.1，`MADBuildInfo` `r5260`；`sourceDirty` 为 `true`，因为当时草稿目录未跟踪）。该提交的 `CLI/Source` 与稳定版本 `v0.8.0` 标签相同。本次评审没有运行物理 iOS 设备、原生 macOS 二进制或 Linux/Windows 二进制。它不是对当前 master 或 Stage 1/2 命令的验证。

当前 master 验证在签入的进程套件中：`CLI/Tests/run-cli-tests.sh`、`run-authoring-tests.sh`、`run-sales-first-report-tests.sh`、`run-grouped-rendering-tests.sh`、`run-credential-offline-tests.sh`、`run-secret-service-tests.sh`、`run-output-tests.sh`、`run-localization-tests.sh`、`CLI/Tests/contract-conformance.py` 和 `CLI/serve-protocol.py`；本页不重复它们的结果。

| 检查（Stage 1 之前基线） | 结果 |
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

从源码和构建记录读取而非执行：Linux 运行时镜像和 `verify-cli.sh`；Windows 的 `mad.exe` 构建及 WPF 外壳对 `serve` 的使用；`docs/developers/data-sources.md` 中的凭据源码和存储；`MADHeadlessDocument.m` 和 `MADDocumentStore.m` 中的暂存刷新和缓存命名空间；`MADQueryFull.m` 和 `MADQueryActiveQueryFields.m` 中的查询图投影规则；SQL 录入编译器及其 `sqlSourceText` 写入（`MADSQLQueryCompiler.m`）；`MADCLIServe.m` 中的布局和组合处理器。

此处未验证：物理 iOS 设备（App Intents、安全作用域书签、钥匙串、后台限制）；原生 macOS CLI；Linux 和 Windows 二进制；实时 MySQL、PostgreSQL 或 SQL Server 服务器；竞争同一目标的并发写入者；以及超出 347 行 Chinook 运行之外的规模。在 §8.1 的检查完成之前，原生 macOS 移植的工作量未估算；这些都是历史基线声明，当前平台构建和测试在 [`cli.md`](cli.html) §4 和平台构建页面中描述。

### 参考资料

- [`docs/developers/cli.md`](cli.html)——已交付的 CLI 指南（Stage 2 和 Stage 3C）。
- [`docs/developers/data-sources.md`](data-sources.html)——源、连接和凭据契约；master 已交付的凭据命令在 [`cli.md`](cli.html) §3.4。
- [`docs/developers/build/windows.md`](build/windows.html) §6d——`serve` 方法表和 Windows 进程边界。
- [`docs/developers/sql-entry.md`](sql-entry.html)——现有 SQL 解析器、求解器、编译器及原子 apply；MADQL 的 SELECT 体复用它。
- [组合报表](../composition.html)——逐节点模型。查询作用域布局、describe、node-result 和导出契约见内部记录 `docs/project/design/MAD_COMPOSITION_NODE_VIEW.md` §3.3-3.4b。
- [`CLI/Source/MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m)——已交付的 serve 方法；[`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py)——端到端检查。
- [`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m)、[`CLI/Source/Commands/MADCLIReportCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIReportCommands.m)、[`CLI/Source/Commands/MADCLIAuthoringCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIAuthoringCommands.m)、[`CLI/Source/Authoring/MADCLIEditingProfile.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLIEditingProfile.m) 和 [`CLI/Source/Authoring/MADCLILayoutInterchange.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLILayoutInterchange.m)——当前注册表解析器、报表命令、编辑命令、编辑配置和布局交换；[`CLI/Tests/run-authoring-tests.sh`](https://github.com/mthomason/MAD/blob/master/CLI/Tests/run-authoring-tests.sh)——编辑进程测试。
- [`madql-spec.md`](madql-spec.html)——已实现的候选 2 独立语言、其文法、修订版本 5 文档持久化、类型化参数，以及带有往返语料库的旧版 `MADQL 1;` 编辑边界。

## Stage 2.1 更正（master）

这些更正记录当前 master 行为；稳定版本 `v0.8.0` 早于它们。完整的存储提升、传输最低要求、小数位数和恢复更正见 [`cli.md`](cli.html) §9。

当刷新后定义未被编辑、预览没有行数上限或覆盖、“存储为”不会改变相对 SQLite 源的解析位置，并且（对于带参数的 MADQL 文档）定义摘要、参数声明摘要、带密钥值指纹和源身份都与预期的已保存定义和参数匹配时，显式存储完整预览会通过代次收据事务将其提升。存储响应增加 `"promoted": true|false`；发布失败时保留预览并报告 `promotionError`。serve 刷新可以重复或加强会话打开时的传输策略，但较弱的模式、不同的服务器名称或不同的 CA 内容会在连接前以 `E_DENIED` 失败。声明的 SQLite 十进制小数位在执行以及 CSV/文本导出中保持不变。

## Stage 3C 更正（master）

这些更正记录当前 master 行为；稳定版本 `v0.8.0` 早于它们。已交付接口见 [`cli.md`](cli.html) 和 [`madql-spec.md`](madql-spec.html)。

现代候选 2 MADQL 文档以存储修订版本 5 持久化（`MADStoreMADQLVersion = 5`、`MADStoreMaximumReadableVersion = 5`、`MADQLDocumentFormatVersion = 1`、`MADQLDocumentLanguageVersion = 1`），带有规范化的 `RptqMADQL*` 表、由 `sha256:` 摘要验证的规范文本、稳定的查询/字段桥接行，以及容器 1.1 能力 `madql-definition` 和 `query-composition`。修订版本 2–4 仍可读取且不变；修订版本 5 迁移/写入是事务式且读取器优先的，未知能力以及缺失/格式错误的 requirements 记录会在打开存储之前被拒绝，损坏的定义会以 `MADStoreErrorInvalidMADQLDefinition` 失败而不回退。`madql save|emit|apply`、`check --for-save` 和 `describe`/`query`/`validate` 使用该结构；旧版 `MADQL 1;` 编辑配置仍是狭窄边界。

独立 `run`/`check`/`plan` 以及现代文档 `refresh`/`export`（`--param NAME=JSON`、`--params FILE`）接受类型化参数，在凭据、连接、发布或产物创建之前验证，并且绝不存储在 `.mad`、缓存、收据、遥测或日志中。带参数的代使用收据版本 2，带有 `parameterDeclarationDigest` 和确切的 `parameterValueFingerprint` 对象 `{"scheme":"MAD-PARAM-VALUES-V1","algorithm":"hmac-sha256","keyId":"<64 hex>","digest":"<64 hex>"}`，使用存储在文档和收据之外的每发布缓存密钥计算；缺失/不匹配的密钥、错误的收据版本、格式错误的指纹或更改的参数值会以 `E_GENERATION` 失败关闭，且无法重用更早的代。缓存读取、固定读取和会话预览提升会验证定义摘要、声明摘要、值指纹和源身份。SQLite 声明的 `DATE`/`DATETIME`/`MONEY` 和未标记的 `NUMERIC`/`DECIMAL` 保持旧版 `MADDataTypeNumber` 映射；类型化时间/货币语义需要单独的带版本迁移，不安全数值谓词会被拒绝。

