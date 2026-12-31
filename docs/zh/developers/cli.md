---
layout: default
title: "`mad` 命令行工具"
description: "无需界面即可查询数据库，并检查、刷新和导出 `.mad` 报表。"
lang: zh-CN
---

# `mad`——MAD Designer 命令行界面

本页介绍当前 `master` 分支上的 Stage 2 和 Stage 3C `mad` 命令行工具（尚未进入带标签的发布版本；最新发布版本 v0.8.0 早于它）：引擎的嵌入接口，也是无需应用即可查询数据库、编写或编辑 `.mad` 文档或试用报表的最快方式。Stage 3C 增加了存储修订版本 5 的现代 MADQL 文档持久化、容器能力 `madql-definition`、文档 `refresh`/`export` 的类型化参数，以及严格的代收据参数身份；旧版 `MADQL 1;` 编辑边界仍然保留。如果你对容器和存储还不熟悉，请先阅读格式规范。

同一个 `CLI/Source` 源码树构建原生 macOS 二进制（`./Mac/build.sh --cli`）、Linux 运行时镜像和 Windows `mad.exe`。数据路径——打开文档、运行查询、填充缓存、渲染报表——几乎完全摆脱了 UIKit，这正是 CLI 具备可移植性的原因。该二进制也捆绑在 `MAD Designer.app/Contents/MacOS/mad` 中。

---

**Stage 3D 新增。** 使用复合查询（`UNION`、`UNION ALL`、`INTERSECT`、`EXCEPT`）、标量函数、`CAST` 或 `%` 的文档写入语言版本 2 并声明 `madql-extended`（由 `mad capabilities` 列出）；基线程序保持语言版本 1 与 `madql-definition`。`mad credentials template DOC` 派生与文档刷新相同的源标识符（包括存储的 MADQL 源符号），并像 `credentials add` 一样接受显式 `--transport`、`--server-name`、`--trust` 和 `--ca` 选项。`mad refresh` 上的调用级传输或端点覆盖仅限会话，绝不发布会话世代。

## 1. 范围

**`master` 上的 Stage 2 和 Stage 3C。** 一个二进制文件 `mad`，带有一个由注册表支持的命令接口：

- 发现与自动化：`help`、`version`、`capabilities`、`contract`、`completion`、`doctor`、`formats list|show`、`locales list`；
- 独立 MADQL：`run`（`madql run`）、`check`（`madql check`）、`plan`（`madql plan`）、`sources list|show|test|schema`，以及离线 `demo`；带类型化参数的现代候选 2 语法；
- 现有报表：`inspect`、`schema`、`describe`、`query`、`validate`、`refresh`、`result`、`export`、`write`；修订版本 5 MADQL 文档通过其存储的定义执行，并在 `describe`/`query` 中报告驱动 `madql`；
- 编写：`create`、`madql save|emit|apply`（现代修订版本 5 持久化和旧版 `MADQL 1;`）、`layout emit|init|check|apply|verify|preview|kinds`、`labels extract|check`、`sources capture|compare|check|apply`、`diff`、`compose init|check|build`；
- 凭据：`credentials status|add|list|check|remove|link|uses|rotate|enable|disable|delete|template`。

现代候选 2 程序保存为修订版本 5 文档，带有容器能力 `madql-definition`（以及 `query-composition`）、规范化定义表、经过验证的规范文本/摘要和稳定的查询/字段桥接身份。`madql emit` 打印重新生成的规范文本；`madql apply` 写出新的修订版本 5 文档，对兼容编辑保留布局和字段身份，并在写入之前拒绝结构性、源绑定或使布局孤立的更改。旧版 `MADQL 1;` 程序继续使用狭窄的现有文档编辑配置。

这些命令是一个注册表（`MADCLICommandRegistry`）中的条目，`help`、`capabilities`、`contract` 和 `completion` 都从它生成。不在注册表中的命令无法运行。

**刻意推迟。** 作业与投递（`job check|run|status|retry`）、交互式 `shell` 以及 `mcp` 属于 Stage 3。它们尚未实现，也不会被 `capabilities` 或 `contract` 公布。

**也属于注册表。** `mad serve` 保留其换行分隔的 JSON 协议，这是 Windows 外壳使用的机器契约（见 §3.9）。它是普通的注册表命令（效果 `session`），因此 `help`、`capabilities`、`contract` 和 `completion` 都包含它；`contract serve` 的成功架构是协议描述符（`x-envelope: false`），而不是命令封装，因为协议拥有标准输出；`serve --json` 会在读取任何请求之前作为用法错误失败。

---

## 2. 为什么先做 CLI

| | CLI | Mac 应用 |
|---|---|---|
| 需要 UI 工具包 | 否 | AppKit（重写）或 Catalyst（已否决） |
| 需要框架可移植 | **是** | 是 |
| 需要行缓存可移植 | **是** | 是 |
| 需要 `.mad` 被定义 | **是** | 是 |
| 交付你要求的东西 | 是 | 是 |
| 格式变化时被丢弃的工作 | 无 | UI |

Mac 应用为了存在所需的一切——可移植的框架、已定义的文件格式、为不止一个平台构建的库——
CLI 都需要先具备。先做 UI 移植会是以昂贵的方式发现同样的问题。Mac 应用仍是
另行做出的决定，稍后进行，届时框架已经可移植。

---

## 3. 命令接口

```
mad <command> [subcommand] [options] [operands]
```

命令是 `MADCLICommandRegistry` 中注册的最长路径。选项接受 `--name value` 和 `--name=value`，可以位于操作数之前或之后；`--` 结束选项解析；重复的标量选项是用法错误；未知选项是用法错误。`-o` 和 `-f` 分别被接受为 `--out` 和 `--format`。`mad <command> --help` 写出该命令的帮助并以 0 退出。

全局选项：

| 选项 | 含义 |
|---|---|
| `--json` | 向标准输出恰好写一个 JSON 对象和一个 LF。 |
| `--quiet` | 抑制信息性 stderr；错误仍会打印。 |
| `--verbose` | 向 stderr 增加细节。 |
| `--non-interactive` | 在任何 I/O 之前拒绝提示和交互式输入。 |
| `--locale TAG` | 选择人类语言：en、zh-Hans、ja、pt-BR、de、es。 |
| `--color MODE` | `auto`、`always` 或 `never`；`NO_COLOR` 会被遵守。 |
| `--no-color` | 与 `--color never` 相同。 |
| `--help` | 打印此命令的帮助并以 0 退出。 |

面向机器的文本保持不变：命令名、标志、MADQL 关键字、JSON 键、错误代码、类型标签、退出码和 CSV 键不会随 `--locale` 改变。人类可读的帮助、带目录消息 ID 的诊断、提示和表头会改变。

### 3.1 发现与自动化

```
$ mad help run
$ mad version --json
$ mad capabilities --json
$ mad contract run --json
$ mad completion zsh
$ mad doctor
$ mad formats list
$ mad formats show csv
$ mad locales list
$ mad demo --out trial
```

- `help [TOPIC...]` 打印一般帮助或某个命令的用法、选项和示例。
- `version` 打印应用标识、引擎版本与修订、提交和命令契约行；`--json` 打印 `protocolVersion`、`engineVersion`、`engineRevision`、`sourceCommit`、`sourceCommitShort`、`sourceDirty`、`appVersion`、`commandContractVersion`、`madqlVersions` 和 `capabilities`（包括容器能力 `query-composition` 和 `madql-definition`，以及 `madql-standalone-1`、`madql-core-1`、`inspect-json`、`result` 和 `generation-pin` 等特性记号）。
- `capabilities` 列出命令、驱动记号（及其存储标识符）、文档导出器、行格式、限制、MADQL 版本、语法配置、区域设置和别名；`--json` 是机器形式。
- `contract [COMMAND...]` 为每个命令的输入、成功封装和失败封装打印一个 JSON Schema。
- `completion bash|zsh|fish|powershell` 打印从注册表生成的补全脚本。
- `doctor [DOC]` 检查构建标识、缓存目录、链接的驱动、导出器和消息目录；带文档时，它还会检查该文档的就绪状态。
- `formats list|show` 区分文档导出器与行格式。
- `locales list` 报告选中的目录和每个已安装的语言。
- `demo [--out DIR]` 写出两个 SQLite 数据库、一个绑定文件和一个可运行的 MADQL 程序。没有 `--out` 时，它在一个临时目录中运行该程序并将其删除；有 `--out` 时，该目录必须不存在。

### 3.2 运行 MADQL 程序

`run PROGRAM` 解析整个程序、检查它、连接到查询读取的每个源，并返回根的行。`PROGRAM` 是一个路径，或 `-` 表示标准输入。源名称由 `--bindings FILE` 绑定；`--against DOC` 改为从文档的叶查询解析它们，这两个选项互斥。两者都未给出时，`mad run` 会在程序旁查找 `sources.json`。

凭据与绑定是分开的：绑定文件只保存驱动和端点字段。选择一种凭据模式（§3.4）：`--store user`、带 `--credential-dir` 的 `--credential-map`、`--prompt`、`--credentials-stdin`，或带 `--password-stdin` 的 `--user`。重定向的一次性输入还需要 `--expect-endpoint`。CLI 在打开第一个连接之前解析每个带密码的源。

```
$ mad demo --out trial
Created /path/to/trial
  billing.sqlite3  ledger.sqlite3  sources.json  balance.madql
Next: cd /path/to/trial && mad run balance.madql
$ cd trial
$ mad run balance.madql
invoice_id  total  amount
----------  -----  ------
         1  40.00  10.00
         1  40.00  15.00
         2  60.00  NULL
3 rows
$ mad run balance.madql --json
{"ok":true,"command":"run","commandContractVersion":2,"columns":[{"key":"invoice_id","name":"invoice_id","type":"Integer","encoding":"number"},{"key":"total","name":"total","type":"String","encoding":"string"},{"key":"amount","name":"amount","type":"String","encoding":"string"}],"rows":[[1,"40.00","10.00"],[1,"40.00","15.00"],[2,"60.00",null]],"rowCount":3,"returned":3,"truncated":false}
$ mad run balance.madql --format csv --out balance.csv
```

`check PROGRAM` 执行语法、符号、引用和输出检查，以及在提供绑定或 `--against` 时的绑定检查。`plan PROGRAM` 打印执行阶段和生成的源 SQL，不读取行。两者都接受 `--live`，它会读取已授权的目录元数据以检查物理字段和类型；除非给出 `--live`，否则两者都不连接。

`check` 还接受 `--for-save` 和可重复的 `--snapshot FILE`（用于离线检查的已捕获目录快照）；保存检查或快照检查需要显式的 `--bindings FILE`，并且 `--snapshot` 与 `--live` 互斥。现代候选 2 程序使用共享解析器、绑定器和执行器：`check --for-save` 会根据提供的快照（离线模式拒绝 AUTH、`--live` 和 TLS 选项）或实时目录进行验证，把 `save-profile` 加入 `checksPerformed`，并报告 `saveable` 和 `saveDiagnostics`；没有绑定物理源表的程序会以 `E_UNREPRESENTABLE`（`missing_source`）被拒绝，保存配置检查失败时退出 6。旧版 `MADQL 1;` 程序保留现有文档编辑配置行为，并以 `E_UNSUPPORTED` 拒绝 `--param` 和 `--params`。独立 MADQL 命令通过可重复的 `--param NAME=JSON` 和 `--params FILE` 接受类型化运行时参数，值会在连接任何源之前验证；`mad refresh` 和 `mad export` 对现代 MADQL 文档接受同样的选项。

资源限制是 `--timeout-ms`、`--max-rows`、`--max-bytes` 和 `--max-temp-bytes`；越过其中一项会取消读取并失败，不返回成功记录。`capabilities` 报告构建的默认值。`--limit` 和 `--offset` 对返回的行分页，`--columns` 选择输出键并排序。对于 CSV、JSON 和 NDJSON 数据格式，偏移量需要根查询中有显式的 `ORDER BY`；要在每种格式中获得稳定的分页，请使用它。

执行器只读取每个叶查询一次。普通叶的投影、联接、谓词和排序会下推到其源；聚合叶读取其引用的字段并在本地聚合。组合查询、分组和聚合在一个隔离的临时 SQLite 数据库上运行（目录模式 0700，数据库模式 0600），每条退出路径都会删除它。SQLite 数值查询会降为本地路径，使声明刻度与旧版 Number 比较匹配本地语义。不会向报表缓存写入任何内容，且各源是独立的读取，而不是一个事务：结果不是跨源的一致快照。修订版本 5 MADQL 文档刷新会通过同一执行器运行存储的定义，在凭据或连接之前验证声明的参数，并通过文档的分阶段结果契约发布。

### 3.3 处理报表

```
$ mad inspect report.mad
$ mad inspect report.mad --json
$ mad describe report.mad --query 2 --json
$ mad query report.mad --query 2
$ mad validate report.mad
$ mad refresh report.mad --json
$ mad refresh report.mad --source 2 --host replica.example.com --json
$ mad result report.mad --limit 20
$ mad result report.mad --summary --json
$ mad export report.mad --format csv --cached --out rows.csv
$ mad write report.mad --out copy.mad --reproducible
```

- `inspect --json` 读取容器并报告组合图、源和缓存状态；修订版本 5 MADQL 文档会列出其存储的查询桥接行。它从不连接，也从不重写归档。`mad inspect DOC` 以文本写出同一份报告。
- `schema` 离线打印文档中每个源捕获的架构。
- `describe` 列出捕获的表、字段和查询的输出键；对于修订版本 5 MADQL 文档，它报告 `driver: "madql"` 和该节点有序的公共输出，省略合成的输出表。带 `--query ID` 或 `--root` 的 `query` 打印节点生成的 SQL、组合节点的上游图，或对于修订版本 5 文档打印其规范 MADQL 文本并带上 `driver: "madql"`；未作选择时，它打印主查询/根查询。
- `validate` 检查文档完整性；对于修订版本 5 MADQL 文档，它验证标记、版本、摘要、结构、桥接身份和规范文本，带 `--live` 时还会把存储的定义与实时目录绑定。
- 节点通过第二个 `NODE` 操作数、`--query ID`（十进制查询标识符）或 `--root` 选择；这些形式互斥。未选择时，使用文档的主查询或默认查询。

`refresh` 连接到源，运行刷新并发布一个新结果。对于现代 MADQL 文档，`--param NAME=JSON`（可重复）和 `--params FILE` 提供声明的类型化参数；值会在凭据或连接之前按声明的名称/类型/精度/刻度/可空性/顺序验证，缺失、未知、重复、不匹配或越界的值会以可操作的方式失败。参数值绝不会写入文档、缓存、收据、遥测或日志。`--json` 同时报告尝试和当前可用的结果：

```
{"ok":true,"command":"refresh","commandContractVersion":2,"attempt":{"status":"ok","rowCount":275,"elapsed":0.06},"available":{"generation":"G2","rowCount":275,"publishedAt":"2026-12-12T21:53:28Z"},"published":true}
```

**端点覆盖。** `mad refresh` 还接受 `--source ID`、`--host H`、`--port N`（1-65535）和 `--database D`，用于一次一次性连接。`--source` 是查询标识符或叶源名称，必须与端点或传输选项一起使用；只有一个叶源的文档可以省略它，有多个叶源的文档必须指定一个。覆盖仅限本次会话：它既不会编辑文档，也不会重写凭据绑定，已保存的配置文件或服务映射绑定仍固定其存储的端点，因此会以 `endpoint_mismatch` 失败关闭。使用覆盖的刷新是预览，而不是发布：它把行暂存在私有的会话缓存中，退出时不替换已保存文档的代（`"published": false`）。请将覆盖与 `--prompt`、`--credentials-stdin`/`--password-stdin` 加 `--expect-endpoint` 配合使用，或为新端点重新配置服务映射。SQLite 源会以 `E_USAGE` 拒绝 `--host`、`--port`、`--database` 和传输选项。`mad export` 在其实时刷新中接受同样的选项，并渲染预览而不发布；`--cached` 和 `--generation` 拒绝它们。

**传输。** 网络源默认使用 `verify-full`；不存在隐式降级。`--transport` 接受 `verify-full`、`verify-ca`、`require`、`prefer`、`allow` 或 `disable`；`--server-name` 指定证书身份，`--trust system` 是唯一被接受的信任策略，`--ca PATH` 提供 CA 证书包。MySQL 和 PostgreSQL 对 `verify-full` 强制证书链和服务器名称验证，对 `verify-ca` 强制证书链验证，对 `require` 强制加密。MySQL 在认证之前建立所需的加密：没有 TLS 的服务器会在发送密码之前被拒绝，连接后的密码套件检查保留作为验证。捆绑的 MariaDB 客户端无法验证回环主机名，因此在 `localhost`、`127.0.0.1` 或 `::1` 上使用 MySQL `verify-full` 会返回 `E_UNSUPPORTED`；`prefer` 请求 TLS 并接受无法提供 TLS 的服务器，而 `allow` 和 `disable` 保持明文。FreeTDS db-lib 无法要求加密或验证证书链或名称，因此 SQL Server 的 `require`、`verify-full` 和 `verify-ca` 会在发送密码之前返回 `E_UNSUPPORTED`；只有显式的非托管模式 `prefer`、`allow` 和 `disable` 会连接。为未托管测试容器选择的 `--transport` 值在创建托管绑定时也必须使用，因为它是端点摘要的一部分；之后使用不同值刷新会以 `endpoint_mismatch` 失败，而不是削弱已存储的配置。

通过 `--ca`（或绑定文件中的 `ca`）提供的 CA 按内容而不是按路径成为端点身份的一部分。`sources show`、绑定和秘密信封都比较 `MAD-ENDPOINT-V2` 摘要，其中包含 CA 证书包的 SHA-256；位于另一个路径的同一证书包是同一个端点，而不同的证书包是不同的端点。现有的系统信任指纹保留其精确的 `MAD-ENDPOINT-V1` 值，因此在此更改之前写入的记录仍然有效。`--expect-endpoint` 也会固定 CA，因此可以与 `--ca` 组合使用。连接时，MySQL 和 PostgreSQL 驱动会再次读取该证书包，若其内容不再与授权它的身份匹配就拒绝它，并把已验证字节的一份仅所有者可访问的私有副本交给各自的 TLS 层；因此，被替换的文件无法替换成另一个信任锚。

刷新从不保存工作定义。带有未保存编辑的会话，或使用仅限会话的端点的刷新，会把行暂存在私有缓存中，并保持已保存文档的发布不变；结果中的 `published` 成员说明发生了哪一种情况。没有覆盖的干净文档会正常发布。原生 `serve` 会话遵循同样的规则：对脏工作定义的刷新是预览，显式 `write` 是唯一的保存。

**预览限制。** `--rows N`（N > 0）将刷新限制为 N 行。与端点覆盖一样，受限刷新是会话预览：它报告受限的行数并带有 `"published": false`，并且不改变已保存文档的代。之后的 `result` 仍读取上一次完整发布。

零行的成功会发布一个零行的新代并以 0 退出。失败的刷新不改动上一代，并在 `available` 下报告它。

`result` 读取已发布的缓存而不连接。`--summary` 返回元数据和列，但不返回行；`--limit`、`--offset`、`--columns`、`--format`、`--out` 和 `--vertical` 的用法与运行时相同。未刷新的文档是 `E_NO_RESULT`，退出码为 4。对于带参数的 MADQL 文档，`result`（以及 `export --cached`/`--generation`）接受 `--param NAME=JSON` 和 `--params FILE`，验证声明的参数，并在返回行之前验证收据版本 2 的参数身份；省略、无效或不匹配的值会失败，而不会复用为另一组参数发布的结果。

`inspect --json`、`result --summary --json` 和 `serve` 的 `node-result`（包括完整读取）会添加一个 `verification` 对象：`structure` 为 `verified`、`legacy`、`session`、`invalid`、`unavailable` 或 `none`；`rows` 为 `read` 或 `not-read`；`content` 始终为 `not-checked`。架构或结构失败绝不会报告 `available: true` 或可用的 `rowCount`；行转换失败会以 `E_OUTPUT` 拒绝。现有输出字段和命令契约版本保持不变；不声称内容完整性。

**代。** 一次刷新是一个发布事务。它持有每文档锁，对先前的稳定映射和收据做快照，刷新到暂存文件，复制每个保留的映射，写入并验证 `generation.json`，刷新它，然后才报告成功。收据命名根节点和每个非根节点的代、其发布时间、文档定义指纹、保留的列映射和行文件，以及列和源表。无参数文档发出并读取收据**版本 1**；声明了参数的文档使用收据**版本 2**，在方案 `MAD-PARAM-VALUES-V1` 下增加 `parameterDeclarationDigest` 和 `parameterValueFingerprint`（对规范类型化值和声明做 HMAC-SHA256，密钥为每发布缓存秘密，并记录其 SHA-256 `keyId`；任何地方都不写入明文运行时值）。更改参数值会改变指纹，且无法重用或发布更早的代；缓存读取和导出会根据调用方的有效值验证声明摘要和带密钥指纹，并在不匹配时失败关闭。在定义摘要、声明摘要、值指纹和源身份都与预期的已保存定义和参数匹配之前，带参数的会话预览不是已保存文档的已验证发布。存在但格式错误、不受支持、不完整或不一致的回执会以 `E_GENERATION` 失败。完全没有回执的缓存只有在它是真正的旧发行版缓存时才可读取：没有 `publication-format.json` 标记，也没有保留的代映射。现代发布会在其提交点写入持久的格式标记。缺少必需回执的现代缓存、被中断的首次发布，以及稳定映射已变化但没有已提交回执的缓存，都会以 `E_GENERATION` 失败关闭；指向未发生变化的旧版稳定映射的待定标记，是唯一仍可回退到旧版仅最新形式的过渡情形。发布提交后，当前回执或紧邻的上一回执未引用的代行、映射和遥测文件会被清理，因此缓存最多保留两次发布；对已清理代的固定读取会以 `E_GENERATION` 失败关闭。

如果引擎已写入行后收据仍无法提交，则恢复先前的稳定映射和收据，并删除未被引用的代文件。如果回滚本身失败，错误会报告可能已提交的代以及回滚是否失败，而不是声称刷新没有发生。并发发布者在锁上串行化。读取器安装收据中不可变的保留映射，因此读取之后开始的发布无法把其元数据与读取器的行混合。

`--generation TOKEN` 读取那次确切的发布，并以 `E_GENERATION` 失败，而不是替换为更新的一次；该令牌必须属于所选节点，而定义在发布之后发生变化的文档是 `E_STALE`。代离开当前收据后的保留是可选的：其代不再可用的固定读取会失败关闭。`--cached` 读取最新的兼容代，不连接任何东西。`--cached` 和 `--generation` 互斥。

`--max-age-seconds N` 只把当前时间与收据的发布时间比较——不与行获取时间或文件修改时间比较——当发布早于 N 秒时以 `E_STALE` 失败。缺少收据，或发布时间比当前时间超前五分钟以上，也会失败。在收据存在之前写出的缓存可作为最新代读取；对它进行固定读取会失败，并要求在此构建下刷新。

非根节点的行不会在进程重启后保留。`result --query N`（以及 `export --query N --cached`）安装收据命名的节点代，这就是为什么节点结果需要由本构建执行的刷新（旧版或 Stage 1）。没有收据时，只有根的最新缓存可读。

### 3.4 凭据

```
$ mad credentials status
$ mad credentials list --bindings sources.json
$ mad credentials check --bindings sources.json
$ mad credentials template --bindings sources.json --out credentials.json
$ mad run balance.madql --bindings sources.json \
    --credential-map credentials.json --credential-dir /run/secrets
$ printf '%s' "$PASSWORD" | mad run balance.madql --bindings sources.json \
    --user report_reader --password-stdin --expect-endpoint "$ENDPOINT_SHA256"
```

- `status` 报告存储路径、修订和提供者，而不解锁它。
- `add` 创建一个本机配置并将其绑定到一个源；它接受与运行相同的一次性输入模式。
- `list` 和 `check` 显示经过脱敏的绑定状态，并在不连接的情况下预检每个必需的绑定。两者都读取本机存储或服务映射。
- `remove`、`link`、`uses`、`rotate`、`enable`、`disable` 和 `delete` 管理一个确切的配置或绑定。
- `rotate` 保留配置的端点身份。绑定到 CA 证书包的配置需要再次用 `--ca PATH` 提供同一个证书包；另一个证书包是 `endpoint_mismatch`，新密码不会被存储。
- `template` 为文档或绑定文件中的源写出一个禁用的服务映射；它从不包含机密。

每个命令选择一种凭据模式，且仅一种。`--store user` 选择操作系统用户存储。`--credential-map FILE` 选择服务映射，并需要 `--credential-dir DIR` 或 systemd 的 `CREDENTIALS_DIRECTORY`。`--prompt` 从控制终端读取用户名和隐藏密码，`--credentials-stdin` 读取一个 JSON `{user,password}`，而 `--user` 提供名称时 `--password-stdin` 只读取密码。`--non-interactive` 在任何 I/O 之前拒绝 `--prompt`。密码从不在 argv 中被接受。

| 提供者 | 选择方式 | 存储 |
|---|---|---|
| Apple Keychain | macOS 上的 `--store user` | 通用密码项，仅设备，不同步 |
| Windows Credential Manager | Windows 上的 `--store user` | `MAD/v2/<profile>/<version>` 下的 `CRED_TYPE_GENERIC` |
| 服务映射 | `--credential-map` | 凭据目录中的只读机密信封文件 |
| Secret Service（Linux） | 使用 libsecret-1 构建的 Linux 上的 `--store user` | 以随机配置文件/版本 ID 为键的 `com.everydayapps.mad.credential` 项，通用标签 `MAD credential` |
| 无本机存储 | 未使用 libsecret-1 构建的 `--store user` | 不可用，以稳定原因 `libsecret_absent` 报告 |

在 Linux 上，当 `libsecret-1` 可用时会编译 Secret Service 提供程序；`-DMAD_WITH_LIBSECRET=OFF` 会将其省略。可用性和每个操作都会探测 `org.freedesktop.secrets`，不会自动启动提供程序，并带有截止时间。非交互读取绝不会解锁集合。`status`、`doctor` 和 `capabilities` 报告提供程序的可用性原因（`no_session_bus`、`provider_absent`、`timeout`、`access_denied`、`cancelled`，或没有提供程序的构建中的 `libsecret_absent`）；`credentials list`/`check` 和受保护操作报告 `store_locked`、`ambiguous_item`、`invalid_envelope`、`secret_too_large` 以及相同的可用性原因。匹配多个项时为 `ambiguous_item`，测试、检查或查找会失败关闭而不是选择一个。

本机配置记录规范化端点、其传输模式、服务器名称和受信任 CA 摘要，以及机密版本；绑定记录存储作用域、种类、规范路径、源键和预期端点。只有当有效端点仍与绑定和配置匹配时，凭据才会被释放。`sources show` 打印端点指纹，重定向的一次性输入上的 `--expect-endpoint` 要求该 SHA-256 摘要。该摘要是比较的辅助；受保护的绑定才是权威。托管网络访问要求证书链和服务器名称验证：配置的传输字段来自受信任配置，可移植源无法削弱它们。受管理的配置可以指定 CA；其 SHA-256 是配置端点身份的一部分，因此使用配置时必须提供同一个 CA，否则端点比较会失败关闭。可移植源指定了绑定未授权的 CA 时是 `endpoint_mismatch`，而不是信任扩展。MySQL 和 PostgreSQL 会强制所请求的策略，FreeTDS 对无法验证的 verify-full/verify-ca 返回 `E_UNSUPPORTED`，不会静默降级。网络源默认使用 `verify-full`。

密码从不在 argv 中被接受。`--credentials USER:PASS` 已随旧版分发器移除；请使用 `--credentials-stdin`、`--password-stdin`、`--prompt`、`--store user` 或 `--credential-map`。Windows 构建没有交互式提示；请使用服务映射或一次性输入。Linux 使用 `libsecret-1` 构建时使用会话 Secret Service（没有它的构建报告 `libsecret_absent`，没有总线的会话报告 `no_session_bus`）；服务映射和一次性输入在没有桌面会话时也能工作。安全与精度保证：刷新是一次包含锁、快照、分阶段发布和持久化已验证回执的事务；提交前失败会恢复先前的发布，读取方绝不会把元数据与其他发布的行混合。存在但格式错误或不一致的回执是 `E_GENERATION`；完全没有回执的缓存只有在真正的旧发行版缓存时才可读取。精确小数支持 38 位有效数字；无法表示的值以 `E_UNREPRESENTABLE` 失败；`AVG` 返回六位小数。PostgreSQL 时间戳保留小数秒和偏移。服务映射只打开一次，并拒绝符号链接、额外硬链接、非所有者、非私有权限、超大文件以及 Windows 重解析点/DACL。

### 3.5 终端上的行

```
$ mad result report.mad --format csv --out rows.csv
$ mad run balance.madql --format ndjson
$ mad run balance.madql --columns total,amount --limit 2
$ mad result report.mad --vertical --limit 1
```

| 格式 | 写出 | 行 |
|---|---|---|
| `table` | 对齐的终端表；数字列右对齐 | 默认前 25 行 |
| `text` | 相同布局，但不带 ANSI 颜色 | 默认前 25 行 |
| `csv` | RFC 4180，表头来自输出键，NULL 为空 | 页面中的每一行 |
| `json` | 带类型的结果对象：columns、rows、rowCount、returned、truncated | 页面中的每一行 |
| `ndjson` | 架构、行和结束记录 | 页面中的每一行 |

表格和文本格式从不询问终端大小：默认宽度是 120 个单元格，`--width` 可设置另一个值。单元格以显示单元格度量，因此 CJK、组合标记和 emoji 保持对齐；过宽的单元格在字素边界处用省略号截断。NULL 是标记 `NULL`，空字符串是 `""`，零和 false 分别是 `0` 和 `false`。除非 `--limit` 另有说明，表格或文本页面显示 25 行；显式的 `--limit 0` 只显示列。结束行报告总数以及显示了行还是存在可用行。`--vertical` 为每条记录写一个 `key: value` 块。

CSV、JSON 和 NDJSON 是数据格式：它们携带结果页中的每一行，其值保持不变（精确小数和不安全整数作为字符串，二进制作为 base64，时刻作为 RFC 3339，NULL 作为 null）。Integer 列声明 `encoding: "number"`，但超出精确 JSON 整数范围的值仍以字符串输出。`--format json` 写出裸结果对象；`--json` 写出命令封装。在 `run` 和 `result` 上，把 `--json` 与非 JSON 的 `--format` 组合是用法错误；`export --json` 只在产物有自己的 `--out` 时才写出封装。输出是 UTF-8，除非给出 `--color always`，否则从不着色，并且被管道传输时也相同。

### 3.6 JSON 封装与退出码

使用 `--json` 时，命令向标准输出写一个对象和一个 LF。诊断留在 stderr 上。成功封装会合并命令的主体：

```
{"ok":true,"command":"validate","commandContractVersion":2,"valid":true,"diagnostics":[],"warnings":[]}
```

失败保留相同的封装并加入一个带类型的错误：

```
{"ok":false,"command":"check","commandContractVersion":2,"error":{"code":"E_SOURCE","phase":"check","message":"The source 'billing' has no binding.","retryable":false,"span":{"startByte":9,"endByte":16}}}
```

`version --json` 是唯一一个其 JSON 不是 `ok` 封装的命令：它保留其已发布的标识对象，并以附加方式获得 Stage 1 成员。错误对象在命令知道它们时可以携带 `reason`、`phase`、`messageId`、`arguments`、`queryId`、`source`、`field` 和一个从零开始、末端不含的 UTF-8 `span`。命令名、代码、键和退出状态是稳定的；人类可读消息可以改变。

| 退出 | 含义 |
|---|---|
| 0 | 成功，包括零行结果 |
| 1 | 用法或调用错误 |
| 2 | 程序、绑定文件或文档不可读 |
| 3 | 保留给 `serve` 方法语义；单次进程不使用 |
| 4 | 源、凭据、查询、限制、超时、缺少结果、陈旧代或代固定失败 |
| 5 | 输出、导出或写入失败 |
| 6 | 验证、不支持的语义或绑定冲突 |
| 7 | 冲突，包括 `--no-clobber` 下已存在的目标 |
| 8 | 被拒绝 |
| 9 | 内部失败 |
| 130 | 已取消（包括 SIGINT） |

每次调用（包括七个已发布的报表动词）都报告这些退出状态；不存在第二套词汇。

### 3.7 导出格式与 `write`

`mad export` 刷新文档，除非 `--cached` 或 `--generation` 选择已发布的结果。对于现代 MADQL 文档，实时刷新路径接受 `--param NAME=JSON` 和 `--params FILE`；`--cached`/`--generation` 读取会验证收据的参数身份，并拒绝不匹配，而不是重用另一组参数。在刷新之前，它会解析格式、检查可用性和必需选项、拒绝以文档本身、目录或指向文档的硬链接作为目标、创建父目录并验证其可以接受文件。因此，目标失败不会改动先前的代。然后它通过导出器注册表写出（§5.3）：每种格式都是一个向 `MADReportExporterRegistry` 注册的类，用法文本会列出构建中已有的格式。

**直接结果导出的资格。** `mad export --cached`/`--generation`、`mad result` 和 `serve export` 绝不会隐式刷新。从未成功执行的报表没有可导出的结果：这些直接导出会在产生有效负载或替换目标文件之前拒绝，并返回 `E_NO_RESULT`（`reason` 为 `not_refreshed`；`serve` 返回退出码 5、`reason: "not_refreshed"` 以及可操作的刷新指引）。成功执行但返回零行是有效结果，会正常导出其投影列、表头、空表示和渲染布局。没有保留结果的非根节点会以 `E_NO_RESULT` 拒绝（`serve` 的 `reason` 为 `node_not_refreshed`）；无法导出特定节点的格式（`json-report`）会先保留节点限制（`serve` 的 `reason` 为 `node_unsupported`），而不是报告缺少结果。这些直接导出不会连接源，也不会请求凭据。不带 `--cached`/`--generation` 的 `mad export` 仍会先刷新，原生查看器的“导出”在应用显式刷新的地方也是如此。

| 格式 | 写出内容 | 运行位置 |
|---|---|---|
| `pdf` | 渲染后的报表（页面，已绘制） | Apple：Core Graphics；Linux 和 Windows：Cairo 和 FreeType；写出器缺失时说明原因 |
| `html` | 渲染后的报表作为单个 HTML 文件，每页一个页面框，从浏览器打印 | 每个平台 |
| `html-flow` | 渲染后的报表作为可重排 HTML，每个带区一张表 | 每个平台 |
| `text` | 行作为定宽表 | 每个平台 |
| `csv` | 行作为 RFC 4180 CSV | 每个平台 |
| `json` | 架构和行作为 JSON | 每个平台 |
| `json-report` | `json` 加上渲染后报表的各带区 | 每个平台 |

对 Foundation 格式而言 `--out` 是可选的——缺省或 `-` 写出标准输出——而对 `pdf` 是必需的。同一文档在 Apple、Linux 和 Windows 上，Foundation 格式写出相同字节（`Linux/README.md`；各平台对 London fixture 的导出按摘要比较相等）。

**已定义的顺序。** 导出的分组顺序是契约的一部分，因此它是已定义的顺序，而非平台的顺序：文本键不区分大小写比较，然后按 UTF-8 字节上的码点顺序。大小写折叠是 Unicode 17.0.0 的简单（一对一）大小写折叠，保存为签入的表（`MADFoundation/Source/NSString+Comparison.m` 中的 `MADStringOrderingTable`，由 UCD 的 `CaseFolding.txt` status-C/S 条目生成）——ASCII 和表中映射的每一对 Unicode 都会折叠；其他一切，包括变音符号，都按其自身码点比较。由于折叠把每个字母送入小写区，而小写区位于每个 ASCII 标点字节之后，以标点开头的键（`[1997] Black Light Syndrome`）会排在以单词开头的键（`Core`）之前——与 SQLite 的 `NOCASE` 放置它的位置相同。UTF-8 保持码点顺序，因此字节比较就是码点比较。一个比较器（`-[NSString mad_orderedCompare:]` 及其 C 核心 `MADStringOrderedCompareUTF8`）驱动全部三个位置：缓存的 `LSASC` 排序规则、内存排序描述符（`MADDataTypeSelectorForSorting`）以及报表格式化器的分组边界比较。该顺序跨平台、操作系统版本和区域设置都是确定性的；它于 2026-10-25 从本地化顺序改变，因此该日期之前的导出与之后的导出比较不相等。

**`json-report`** 是同一架构，外加渲染后的报表作为 `report` 成员：页面、每页按绘制顺序的带区（类型、分组级别、可见性）、每个带区的行，以及每行元素的种类、框架和解析后的文本。它是测试和渲染器所读取的内容，也是渲染器自身的结构——未绘制任何东西的页面遍历——因此它不会偏离 PDF 所显示的内容。框架是行**在页面上**的位置（元素的框架按其带区偏移），这是渲染器或浏览器所需要的。渲染那一半现在已在 Linux 和 Windows 上编译，因此该格式在三个平台上都能运行。

**`html`** 是浏览器打印的页面形态产物：每个已遍历页面一个 CSS 页面框，每个元素绝对定位在其框架处，其解析后的文本使用元素自身的字体、字号、字重、倾斜、装饰和对齐。换行规则是渲染器的（`NSLineBreakByTruncatingTail` -> `white-space: pre; overflow: hidden; text-overflow: ellipsis`）。它是一个 UTF-8 文件，内嵌样式块且无脚本。**`html-flow`** 是去掉页面的同一份报表：每个报表带区一个 `<section>`，每个带区一张 `<table>`，每个元素一个 `<td>`，页面装饰只发出一次，每个不同的元素样式生成一个类。它是阅读视图；`json` 是数据契约。两者都不携带颜色（存储的颜色列目前在任一平台上都没有读取者），在 Linux 和 Windows 上也不携带图片（Apple 路径从 `UIImage` 绘制它们；无头导出放置空框）。

渲染为 PDF 在 Apple 上经由 `MADPrintPageRenderer`；分享面板包装器 `MADActivityItemProviderPdf` 是它的另一个调用者，`MADActivityItemProviderDelegate.h` 是它与之对话的协议。三者都位于 `MAD` 框架中，而非应用中。无头写出器是 `MADReportExporterPDFCairo`，它用 Cairo 和 FreeType 从捆绑的 Liberation 字体绘制同样的已遍历页面。

### `mad write <doc.mad> --out <copy.mad>`

把文档写为 `.mad`——一份*副本*：文档被读入的 guts 目录，再次
用 v1 头归档。它不会编辑它所读取的文档，
CLI 仍然不设计文档（§1）；这个动词的用途是
字节一致性要求——在两个平台上写出的同一份文档必须是
同一个文件——以及 §6.1 的往返 fixture，它需要一个脚本能运行的写出器。

```
$ mad write London.portable.mad --out copy.mad --reproducible
wrote /tmp/copy.mad (16261 bytes, reproducible)
```

`--reproducible` 固定了时钟和文件系统原本会盖入
归档的内容：固定的修改时间（2001-01-12T00:00:00Z，即 PDF 导出
固定其日期的时刻）、所有者和组为 0，以及排序的成员遍历
（`MADArchiveManager.reproducible`）。没有它，则写出普通保存，使用
成员的真实元数据。文档在两个平台上都无头打开
（`MADHeadlessDocument`），因此比较的两侧运行同一个写出器，
同一份文档在那里写出相同字节（London fixture 上为 16,261 字节，
`Linux/README.md`）。

**精确值（`--exact`）。** `mad export --format json|json-report --exact` 写入附加的 `mad.report/2` 契约：每列声明 `encoding`（`decimal-string`、`integer`、`number`、`boolean`、`base64`、`string`）；精确小数是按其声明小数位的规范不变字符串；超出 ±9007199254740991（安全整数的连续范围；±2^53 虽然单独可精确表示但超出该范围，因此也将加引号；包括有符号 64 位极值）的整数为规范字符串，而安全整数仍为 JSON 数字；二进制为 base64（空 blob 为 `""`，SQL NULL 为 `null`）；布尔值为 JSON 布尔值；文本绝不会被重新解释为数字。不支持精确值的格式在写入前以 `E_UNSUPPORTED` 拒绝。不带 `--exact` 时，旧版 `mad.report/1` 字节保持不变，现有消费者可继续工作。`mad serve` 通过其 `exact-values` 能力协商同样的精确值；`node-result` 和 `export` 接受可选的布尔值 `exact`，精确节点结果增加 `valueEncoding: "exact"` 以及每列的 `encoding`。

### 3.8 本地化

CLI 附带一个消息注册表 `CLI/Resources/Messages.json`，其中为每个已编目的面向人类的字符串提供 ID、英文文本、译者注和按语言的变体。没有目录条目的诊断细节回退为英文；机器通过稳定的错误代码和 `messageId` 识别它。`--locale` 优先于 `MAD_LOCALE`，后者优先于平台偏好，然后是 `en`；精确标签只回退到受支持的父标签。目录从 `MAD_CLI_MESSAGES`、可执行文件的 `Resources` 目录、`../share/mad/messages` 或构建树加载，英文注册表文本是最后的回退。显式不受支持的标签会在工作之前失败。`locales list` 报告已安装的内容。报表呈现标志（`--report-locale`、`--labels`、`--time-zone`）选择报表语言、已检查的标签目录和呈现时区；`export` 将它们应用到所渲染的固定生成。

### 3.9 单一分发器与 `serve`

每个命令（包括七个已发布的报表动词）都由同一个注册表解析和验证。不存在调用形态检测、第二解析器、旧版输出路径或兼容性专用的凭据或传输规则。`mad refresh DOC`、`mad refresh DOC --json`、一个别名和脚本的拼写都会到达同一个操作、同一套验证以及同一套凭据和传输策略；只有呈现方式不同。已移除的旧式拼写及其替代项列在仓库内部 Stage 1.2 设计记录的迁移表中。

`version --json` 保留其已发布的标识对象并获得成员。`serve` 是普通的注册表命令：它每行读取一个 JSON 请求并每行写出一个响应，它是 Windows WPF 外壳使用的进程边界。它在整个运行期间拥有标准输出，因此 `--json` 是用法错误。它的 `open` 和 `refresh` 请求接受可选的 `transport`、`serverName`、`trust` 和 `ca`；提供时，该策略应用于会话中的每个网络源，无法强制执行它的文档会被拒绝。未提供时，应用驱动文档化的默认值（prefer），由原生应用做出选择；单次 `refresh`/`export` 接口面默认使用 `verify-full`。它在 [Windows 构建记录](build/windows.html) §6d 中有记录。

### 3.10 编写、编辑与组合

```
$ mad create report.mad --driver sqlite3 --file data.sqlite3
$ mad create empty.mad --empty
$ mad madql save program.madql --out report.mad --bindings sources.json
$ mad madql emit report.mad
$ mad layout init report.mad --style table --out layout.json
$ mad layout check layout.json --against report.mad --json
$ mad layout apply layout.json --against report.mad --out edited.mad --if-match SHA256
$ mad layout preview report.mad --fixture rows.json --out preview.html
$ mad sources capture --bindings sources.json --source report --out catalog.json
$ mad sources compare report.mad --source report --bindings sources.json --snapshot catalog.json --out plan.json
$ mad sources check plan.json --against report.mad --bindings sources.json --snapshot catalog.json
$ mad sources apply plan.json --against report.mad --bindings sources.json --snapshot catalog.json --out migrated.mad
$ mad labels extract report.mad --report-locale de-DE --out labels.json
$ mad labels check labels.json --against report.mad --strict
$ mad compose init --input invoices=invoices.mad --input customers=customers.mad --out composition.json
$ mad compose build composition.json --out composed.mad
$ mad diff before.mad after.mad --scope all --exit-code
```

- `create` 写入空文档，或从实时数据源捕获架构的文档；`--empty` 跳过快照捕获。
- `madql save` 将已检查的 MADQL 程序写入带源、架构、生成的表格布局和存储定义的新文档。现代候选 2 程序持久化为修订版本 5 文档（容器 1.1，声明 `madql-definition` 和 `query-composition`），带有规范化关系树、规范文本/摘要和稳定的查询/字段桥接行；`madql emit` 从该结构重新生成并打印规范文本；`madql apply` 将兼容程序应用到现有修订版本 5 文档，按语义身份匹配输出，使别名和投影重排保留字段/布局绑定，应用谓词/联接/排序编辑，并在写入之前拒绝源符号、结构性、匹配歧义、删除被引用输出或不兼容的类型/刻度更改。公式元素保留其标题、元数据和记号拼写：对已重命名输出的引用依据公式所属的查询或布局作用域从原始公式记号解析，并同时替换，包括重复、限定以及带引号/转义的方括号、花括号和美元花括号引用；字面量和注释保持原样。公式语法或无法安全绑定的引用会在发布前以 `E_UNSUPPORTED` 和受影响的公式元素 ID 拒绝，而无法在引用的记号形式中表示的重新命名会以 `formula_rewrite_unrepresentable` 拒绝。公式元素仍为仅 emit，且本构建不对其求值。旧版 `MADQL 1;` 程序保留现有文档编辑配置行为：它替换谓词和一个排序，同时保留身份；对不可表示形状以 `E_UNREPRESENTABLE`、对结构性更改以 `E_UNSUPPORTED`、对未知引用以 `E_BINDING` 拒绝，均在写出任何输出之前。
- `layout emit|init` 写出带版本的布局模型；`layout check` 根据文档验证模型；`layout apply` 替换布局；`layout verify` 遍历一次发布并报告越界或空元素；对于带参数的修订版本 5 文档，它接受 `--param NAME=JSON` 和 `--params FILE`，并在发布锁下验证收据的参数身份；`layout kinds` 列出元素类型以及编写可编辑的类型；`layout preview` 将类型化合成行渲染为带标记的 HTML 预览，不连接数据源。
- `sources capture` 将实时目录记录为带版本的快照；`sources compare` 写出可审核的更改计划；`sources check` 离线验证该计划；`sources apply` 在新文档中重新绑定已重命名的表和字段。
- `labels extract` 以稳定的元素身份收集可翻译的静态标签文本和标签链接文本；`labels check` 验证翻译目录；`--strict` 将缺失翻译视为错误。
- `compose init` 为每个输入写出带候选连接键的清单；`compose check` 验证导入、连接、类型和输出；`compose build` 离线导入已保存文档并写出一个组合文档。
- `diff` 按语义比较两个文档，忽略标识符和时间戳；`--scope` 将比较限制为 `query`、`layout` 或 `sources`；`--exit-code` 在存在差异时以 10 退出。

**现代持久化要么无损，要么拒绝。** 对于现代候选 2 程序，`madql save` 将支持的定义持久化为修订版本 5，`madql apply` 保留输出身份和布局；修订版本 5 架构无法精确表示的程序形状会以带代码的诊断（`E_UNREPRESENTABLE`/`E_UNSUPPORTED`）拒绝，且不写出任何输出。旧版 `MADQL 1;` 程序使用更窄的编辑配置：叶读取一张表并恰好一次投影每个捕获字段，组合查询在相等条件上联接存储的查询，拒绝聚合/`GROUP BY`/多重排序/多表叶节点/叶输出别名，拒绝存储的 `NATURAL`/`CROSS` 链接，`apply` 替换谓词和一个排序同时保留身份。被拒绝的命令不写出部分文件，无操作的 `emit`/`apply` 不改变任何内容。

**输入文档绝不会被就地编辑。** 每个更改文档的编写命令都写出新文件；`--if-match` 固定预期的输入摘要，过期的计划或并发更改的输入在输出之前以 `E_CONFLICT` 失败。交换文件是严格的带版本 JSON：重复键、尾随数据、BOM 和未知字段都会被拒绝。

**布局模型版本 2。** `mad layout emit` 写入版本 2，每个元素带有可选的 `numericFormat` 对象 `{enabled, decimalCount (0–38), locale?}` 或 `null`。`layout check` 和 `layout apply` 接受版本 1 和 2；显式对象设置格式，`null` 重置格式，遗留版本 1 载荷中省略该成员时保留现有元素已存储的格式。未知版本或成员在写入任何输出前被拒绝。数字格式仅改变渲染显示；原始结果、CSV 导出、排序和分组成员关系保持不变。

### 3.11 恢复与工作会话

macOS 应用和 `serve` 进程将未保存的工作保存在由编辑会话而非已保存文档拥有的持久恢复会话中。空闲编辑五秒后或连续编辑每六十秒写入一次检查点；在 64 MiB 预算内保留最新两个检查点。自动存储到原文件默认关闭，是“文件”菜单中针对有名称且可写文稿的单独选择加入偏好设置；除此之外，保存是显式的，恢复绝不会覆盖已保存文件：意外终止后，应用提供“恢复”“丢弃”或“稍后决定”，采纳检查点会将文档标记为已修改而不是保存它。

会话携带所有者租约（进程、主机、更新时间和每个句柄的所有者令牌），因此列表可以区分活动编辑器与被放弃的会话。在此主机上，仍然存在的进程无论租约多旧或机器休眠多久都是活动所有者；只有已终止的进程才会被视为已放弃。检查点在提交前会验证为可重新打开的 MAD 归档，其文件顺序由存储分配，而不是取自进程内的编辑计数器。恢复检查点会启动一个不同的工作会话；源会话会保留到替换检查点持久化，然后以原子方式从可认领集合中移除。损坏的元数据会从最新的有效检查点重建，较旧的有效检查点在最新的检查点损坏后仍会保留。认领和丢弃在会话锁下串行化：丢弃会在删除目录前写入墓碑，因此竞争的认领者要么赢得活动会话，要么被拒绝，绝不会两者兼得。`serve` 通过 `recovery-list`、`recovery-checkpoint`、`recovery-recover`、`recovery-adopt`、`recovery-discard` 和 `recovery-close` 暴露生命周期，`document-info` 报告会话、其修订、其持久序列、其源系谱和任何失败。显式保存会退役其取代的会话，并启动跟随新文件的干净会话。`MAD_RECOVERY_DIR` 为测试和嵌入方隔离存储；默认是用户应用存储，绝不是可清除的缓存。

### 3.12 当前限制

- 现代修订版本 5 文档编写覆盖支持的候选 2 形状（包括 `WITH`/嵌套查询、表达式、联接、分组、聚合、报表分组键、排序和类型化参数），并拒绝不支持的形状，而不是近似处理。旧版 `MADQL 1;` 编写仍限于狭窄的编辑配置：聚合、`GROUP BY`、多重排序、多表叶节点和叶输出别名会被拒绝。`madql apply` 不能增加、删除、重排或重新绑定源符号、查询块、`WITH` 定义或派生关系；它会拒绝删除被布局引用的输出或更改其种类/刻度，并给出依赖的元素/分组/公式标识符，同时从原始记号在其所属查询作用域中更新公式源引用。`layout apply` 编辑分区、元素、样式和分组；公式、图表和标签链接元素会发出并检查（其结构不会被编辑；公式源引用跟随输出别名），且公式仍为仅 emit，不求值也不渲染。`sources apply` 重新绑定架构字段、连接、谓词、分组、聚合、标签、条码、组合投影，以及按类型化查询字段标识可无歧义解析的公式源令牌；标签链接没有类型化字段绑定，因此原样保留并给出限制警告。过期计划、不支持的表达式、有歧义或悬空的引用，以及对被引用字段的弃用，都会在产生任何输出前被拒绝。
- SQLite 缓存物化要么精确，要么失败：非有限浮点值、类型化浮点列中的负零（SQLite `REAL`/`NUMERIC` 亲和性不保留其符号）、非整数或超出范围的整数（包括无符号溢出）、格式错误或超出范围的精确小数、无法编码为 UTF-8 的文本和超过 SQLite 字节限制的 BLOB，都会在绑定前以 `E_UNREPRESENTABLE` 拒绝。空文本、嵌入 NUL 的文本、零字节 BLOB 和 SQL `NULL` 保持区别。在部分行之后失败的刷新报告 `published: false`，并使先前的发布及其收据保持完好。
- 无作业、交互式 shell 或智能体宿主：`job check|run|status|retry`、`shell` 和 `mcp` 未实现。
- 运行时参数：独立 `mad run|check|plan` 以及针对现代修订版本 5 MADQL 文档的 `mad result`/`mad refresh`/`mad export` 通过 `--param NAME=JSON` 和 `--params FILE` 绑定已声明的类型化参数；值会在凭据、连接、发布或产物创建之前验证，并且绝不存储在 `.mad`、缓存、收据或日志中。带参数的代使用收据版本 2，带有声明摘要和带密钥的值指纹；更改值需要新的刷新，缓存读取/导出在身份不匹配时失败关闭。旧版 `MADQL 1;` 文档没有参数声明，旧版 `check --for-save` 会以 `E_UNSUPPORTED` 拒绝 `--param`/`--params`；参数选项仅适用于现代修订版本 5 的 MADQL 文档。
- SQLite 声明类型：旧版架构导入会把 `DATE`、`DATETIME`、`TIME`、`TIMESTAMP`、`MONEY`，以及没有 `MAD_DECIMAL` 标记的 `NUMERIC`/`DECIMAL` 映射为 `MADDataTypeNumber`（存在声明刻度时保留它）；此类 Number 列上类似日期的字面量会被拒绝，而不是按算术求值。显式的类型化时间/货币语义需要单独的带版本迁移。
- iOS 模拟器开发者构建（`CLI/build.sh`）使用 `MADocument`，无法安装传输策略或隔离的会话缓存；其中的网络文档刷新返回 `E_UNSUPPORTED`，且 `serve` 无法保存带未保存更改的内存应用文档。原生 macOS CLI 和 Linux/Windows 无头引擎使用 `MADHeadlessDocument` 并强制该策略。
- SQL Server 无法通过 FreeTDS 要求加密或验证证书链或服务器名称；托管的 `require`、`verify-full` 和 `verify-ca` 返回 `E_UNSUPPORTED`。MySQL 的 `verify-full` 也会拒绝回环主机名，因为捆绑客户端在那里跳过主机名验证；请使用带可信证书的非回环名称。
- 非根节点结果需要本构建写出的代收据；没有它，只有根的最新缓存可读。
- 报表呈现（`--report-locale`、`--labels`、`--time-zone`）在导出时应用；呈现时区目前仅接受 UTC，标签目录必须是针对该文档检查过的目录。
- CLI 帮助标题和命令摘要已翻译；个别选项说明和未编目的诊断回退为英文，等待母语者审校。
- 当某个叶查询与另一个叶查询共享同一个数据库定义时，刷新端点覆盖会被拒绝，因为重定向该行也会重定向兄弟连接，而其绑定仍固定旧端点。MySQL 没有 `FULL JOIN`；该连接会被拒绝，而不是模拟。
- 当所有身份都能证明相等时（定义摘要、参数声明摘要、带密钥的值指纹和源身份；见 §9），显式存储会把完整预览提升为发布；有上限、被覆盖或在刷新后被编辑的预览不会被提升，下一次按已保存定义进行的刷新会发布它。

---

## 4. CLI 构建之前必须具备什么

数据路径已经几乎不依赖 UIKit。这是实测的，不是估计的：

| 框架 | 导入 UIKit 的文件 | CLI 是否需要 |
|---|---|---|
| `MADDataStructures` | 0 / 37 | 是 |
| `MADFileManager` | 0 / 31 | 是 |
| `MADSqlite3` | 0 / 65 | 是 |
| `MADMySQL` | 0 / 42 | 是 |
| `MADTds` / `MADTdsClient` | 0 / 3、0 / 9 | 是 |
| `MADFoundation` | 4 / 66 | 是 |
| `MADAPI` | 3 / 34 | 部分 |
| `MAD` | 28 / 464 | 部分 |

`MADFoundation` 中的四个文件承载了基础框架的全部 UIKit 依赖：

| 文件 | UIKit 用途 | 处置 |
|---|---|---|
| `MADApplication.{h,m}` | 一个 `UIApplication` 包装器 | 已包含；AppDelegate 返回 nil，UIKit 的使用受保护 |
| `MADURLFactory.m:32` | `UIScreen.mainScreen.scale > 1.0` | 一处调用；非 iOS 返回 2.0 |
| `MADOperation.m:550-563` | `beginBackgroundTaskWithName:` | 一项功能，由 `#if TARGET_OS_IPHONE` 保护 |

作者已经在 `MADOperation.m:21` 标记了最后一项：*"Wish I didn't have to
import UIApplication here, but it's really the cleanest way."* 对于无头构建，
它不是最干净的方式，而这也是基础框架中唯一如此的地方。

`MADAPI` 的三个 UIKit 文件是连接*视图控制器*，完全不
属于无头目标。

### 4.1 刷新核心必须迁移

唯一实质性的工作就是这一点。刷新编排**位于应用
目标中，而不是框架中**：

| 文件 | 行数 | UIKit 符号 | 角色 |
|---|---|---|---|
| `MADDesigner/Source/MADOperationRefresh.m` | 131 | **0** | 构建 SQL、运行它、写入缓存 |
| `MADDesigner/Source/MADOperationRefreshReload.m` | 196 | 3 | UI 侧重载 |
| `MADDesigner/Source/MADRefreshOperationReload.m` | 132 | 1 | UI 侧重载 |

`MADOperationRefresh.m` 只导入 `MADAPI`、`MADFoundation` 和 `MAD`，不触碰
任何 UIKit。它已经是 CLI 的刷新动词；只是位于错误的目标中。它
移到 `MAD` 框架，两个 `Reload` 操作留在应用中，
这正是它们的名字一直以来所表达的意思。

### 4.2 无头目标

一个 `MADFoundation`、`MADAPI` 和 `MAD` 的构建配置，可在无
UIKit 的情况下编译，再加上 CLI 目标本身。从机制上说，这就是扩展
`SUPPORTED_PLATFORMS` 加入 `macosx`、`LIBRARIES.md` §6 中的按 SDK 库搜索路径，
以及上面的三处文件级排除。

**已于 2026-10-16 在 Linux 上完成**（`MAD_LINUX.md` §9 Phase D），方式如下：
无头目标是由 `Linux/CMakeLists.txt` 针对 GNUstep 编译的十二个框架，
CLI 是它们旁边的一个目标。§4.1 交给 `MAD`
框架的部分——刷新链——已移到那里，而它未预见到的部分——
`MADocument`，一个 `UIDocument`，`MADCLIDocument` 曾建于其上——由
`MADDocumentDataProtocol` 背后的 `MADHeadlessDocument` 回答：同样的数据那一半，没有
文档生命周期，也没有任何要渲染的东西。`inspect`、`schema`、`query` 和 `refresh`
在每个平台上都是同样的源码；`export` 在各处都位于接缝上。原生 macOS
目标随 Stage 1 发布：`./Mac/build.sh --cli` 从同一批源码构建
`Mac/build/mad-cli/mad`，链接十二个 `macosx` 框架，应用包在
`MAD Designer.app/Contents/MacOS/mad` 携带同一个二进制。

---

## 5. 设计

### 5.1 一个二进制文件，没有框架挡路

`mad` 直接链接无头框架。它不加载应用
包，也绝不能要求在构建阶段存在 Core Data 模型——
测试套件已经撞上过这一约束（参见项目记忆中关于
`MADTestReportFormatter` 的注释）。

### 5.2 刷新动词复用已度量的路径

`mad refresh` 必须调用应用所调用的同一份代码：
`MADOperationRefresh` → `MADDatabase executeSQL:fieldKeys:onConnection:intoResultTable:`
→ `<MADDataTableWriting>`。它绝不能重新实现它。在
`MADDataTableFastBenchmarkTests` 中添加的基准在 200,000 行时正是度量这条路径
（1.16 秒摄入，2.5 MB 瞬时内存），因此使其退化的 CLI 会表现为
失败的测试，而不是用户投诉。

### 5.3 导出是协议，不是 switch

`MAD_FORMAT.md` 描述文档；文档包含报表元素。导出应该
是一个可扩展点，符合项目所声明的目标——开发者“创建新的
文档导出格式（例如导出为 PDF 和 JSON）”。定义
`<MADReportExporting>` 及一个方法并注册实现，这样 `--format json`
就是一个新类，而不是 switch 中的一个新分支。

**已于 2026-10-16 完成**，形式与 §5.1 的驱动注册表已有的一致：`MADReportExporting.h` 是
协议（格式名、扩展名、是否需要 `--out`、此构建能否
产出它，以及一个导出方法），`MADReportExporterRegistry` 是查找表，每个
导出器在 `+load` 中注册自身——因此一个进程有哪些格式取决于它链接了什么，
而 CLI 按名称请求其中一个。`text`、`csv` 和 `json` 是框架自有的
（`MADReportExporterText/CSV/JSON`，纯 Foundation，每个平台）；
`MADReportExportSource` 是把文档作为列和行读取的唯一位置，因此各
格式不能对“文档是什么”有分歧；`MADReportExportWriter` 是字节到达文件或标准输出的
唯一位置。CLI 已没有本地导出分支；每个格式，包括 `pdf`，都在注册表中查找。

### 5.4 凭据

Stage 1 模型在 §3.4：只选择一种模式，配置和绑定位于平台存储或服务映射中，自动化
使用一次性输入，并在释放机密之前固定端点。CLI 从不把密码放入 argv。旧版 `--credentials` 选项已随
旧版分发器移除；仍提供它的调用方会收到一个用法错误，该错误会点明该选项，但绝不回显其值。
macOS 和 Windows 应用保留自己的凭据 UI；CLI 的本机存储是 Keychain 或 Credential Manager（或使用 `libsecret-1` 构建的 Linux 上的会话 Secret Service），而不是应用的钥匙串架构；
没有 `libsecret-1` 的 Linux 构建报告 `libsecret_absent`。

### 5.5 运行它：Linux 镜像

`Linux/build.sh --runtime` 构建 `mad-cli:latest`，一个仅运行时层，其中包含
PATH 上的 CLI、它链接的共享库、Sqlite3 样本数据库，以及位于
`/usr/local/share/mad/messages/Messages.json` 的消息目录——没有
编译器、源码或测试二进制文件（磁盘上 283 MB；`Linux/README.md` 有
内容清单）。文档是挂载的，不是存储的：

	docker run --rm -v "$PWD/CLI/Fixtures":/docs:ro mad-cli:latest \
		mad inspect /docs/London.portable.mad
	docker run --rm -v "$PWD/CLI/Fixtures":/docs:ro mad-cli:latest \
		printf '%s' "$PASSWORD" | mad refresh /docs/MySQL.employees.mad \
			--user root --password-stdin --expect-endpoint "$ENDPOINT_SHA256" --rows 50

Stage 1 和 Stage 2 命令在同一镜像中运行：`mad demo`、`mad run --bindings`、
`mad check`、`mad plan`、`sources list`、`result` 以及 §3 的其余部分。运行时镜像带有
链接 libsecret 的提供程序，但不包含桌面钥匙串守护程序：没有会话总线时 `--store user`
报告 `no_session_bus`，而使用 `-DMAD_WITH_LIBSECRET=OFF` 构建时报告 `libsecret_absent`。
无头调用者可在没有总线时通过 `--credential-map`/`--credential-dir` 或一次性输入提供凭据。

该镜像已发布（2026-10-26，推翻了早先不发布的
决定），名称为 `ghcr.io/mthomason/mad`，标签为 `latest` 和提交的短
SHA（前 8 个十六进制字符），发布发生在推送到 `master` 且其 `Linux
verification` 运行成功之后：`.github/workflows/linux.yml` 仅在
`Linux verification` 作业通过后才运行其 `publish-image` 作业，而该作业调用
可复用的 `.github/workflows/publish-image.yml`。如果 `master` 已越过已验证的提交，
发布会跳过（`require_tip`），因此 `:latest` 只会为已验证的顶端向前移动；拉取请求
从不发布，也可手动 `workflow_dispatch` `publish-image.yml`，此时 `require_tip`
默认关闭。已发布的标签是 **linux/amd64**，由
CI 在 ubuntu-24.04 上构建；Mac 本地的 `mad-cli:latest` 是 arm64，在
Apple silicon 上使用已发布标签需要 `--platform linux/amd64`（在
模拟下运行；不加该标志拉取会失败并提示 `no matching manifest`）。
通过已发布镜像执行同样的动词：

	docker run --rm --platform linux/amd64 -v "$PWD/CLI/Fixtures":/docs:ro \
		ghcr.io/mthomason/mad mad inspect /docs/London.portable.mad

Sqlite3 文档会针对每用户
Application Support 目录解析其存储的数据库名，在镜像中该目录是
`/root/GNUstep/Library/ApplicationSupport`；`chinook.sqlite3` 就在那里，
因此 London 和 Music fixture 无需设置即可刷新。行缓存
位于同一主目录下且每容器独立；干净的导出会刷新并
发布文档的行，因此缓存无需在运行之间持久化。已发布镜像中的 LGPL
组件要求提供重新链接要约；`ThirdParty/Licenses/README.md` 中的书面要约
点明了该镜像（`THIRD_PARTY_LICENSES.md`
§9 是登记条目）。

`Linux/build.sh --verify` 重建镜像并运行可重复检查：对 fixture 执行全部
六个动词、每个格式的锁定摘要、`pdf` 的结构检查、写出器的字节
和退出码，外加 Stage 1 和 Stage 2 进程套件（`CLI/Tests/run-cli-tests.sh` 和
`CLI/Tests/run-authoring-tests.sh`；`--live` 增加三个实时数据库）。

---

## 6. 测试

格式和 CLI 由**往返 fixture** 锁定，而非依赖文字叙述：

1. **容器保真。** 解包 `Music.mad` 和 `London.mad`，重新打包，并
   断言成员列表和每个成员的字节不变。这锁定
   `MAD_FORMAT.md` §2 并立即捕获 H4（隐藏文件）。**已于
   2026-10-16 落地**，即 `Linux/Tests/MADArchiveManagerTests.m` 的往返——`mad write`
   现在在两个平台上写出容器——其中可复现模式的字节
   与 Mac 的锁定。
2. **v0 可读性。** 对两个随附样本执行 `mad inspect` 必须成功并报告
   `MAD_FORMAT.md` §2 中的值——包括未检查点的 WAL，这正是
   证明 WAL 隐患被报告而非被忽略的断言。
3. **无缓存往返。** 打开文档、刷新、导出、关闭、重新打开。第二次
   打开必须不需要网络。这锁定格式文档的 §5——即
   缓存是派生的且外部的。
4. **规模。** 针对本地 SQLite 来源执行 `mad refresh --rows 200000`，断言
   基准所用的同样上限，因此 CLI 无法悄悄变成
   慢路径。
5. **退出码。** 针对文档化退出类别的覆盖，由刻意破坏的
   输入驱动。

进程级套件位于 CLI 旁：`CLI/Tests/run-cli-tests.sh` 针对已构建的二进制
驱动发现、离线 demo、run/check/plan、sources、行格式、报表检查和一次缓存读取；
`run-output-tests.sh` 固定表格和行写出器；`run-localization-tests.sh` 固定区域设置选择
和消息注册表；`run-authoring-tests.sh` 驱动 create、MADQL save/emit/apply、layout
init/check/apply/verify/preview、labels、sources 迁移、compose 和 diff，包括无输出失败
和 `--if-match` 冲突路径。`run-madql-document-tests.sh` 和
`run-modern-payroll-tests.py` 驱动现代修订版本 5 文档生命周期：容器 1.1/存储修订版本 5
检查、规范 emit/apply 往返、保留布局的谓词/别名/重排编辑、拒绝、报表分组、
共享 `WITH`、类型化参数和脱敏扫描。引擎级持久化由
`MAD/MADTests/MADQLDocumentPersistenceTests.m` 及其 Linux/Windows 副本覆盖。
`run-secret-service-tests.sh` 在私有 D-Bus 会话上练习 Linux
凭据提供程序，包括元数据脱敏、锁定集合、歧义和稳定失败原因；`run-credential-offline-tests.sh`
覆盖有和无 libsecret 构建在没有总线时的 SQLite、服务映射和一次性路径。`CLI/serve-protocol.py` 固定 serve 协议，包括恢复生命周期。在 macOS 上，
进程套件针对 `Mac/build/mad-cli/mad` 运行；在 Linux 镜像中，它们在
`Linux/verify-cli.sh` 内运行。

fixture 与它们所测试的样本放在一起。需要实时 MySQL、SQL Server
或 PostgreSQL 服务器的测试在不可达时会**跳过**，遵循
`MADMySQLLiveTests.m`、`MADTdsClientLiveTests.m` 和
`MADPostgresLiveTests.m` 中的既有约定。

---

## 7. 分阶段

| 阶段 | 交付物 | 依赖 |
|---|---|---|
| 0 | `MAD_FORMAT.md`、`MAD_CLI.md`、`LIBRARIES.md` | -- |
| 1 | 库构建系统，固定 sqlite 标志 | Phase 0 |
| 2 | 按 SDK 搜索路径；接线 macOS 切片 | Phase 1 |
| 3 | 无头子集；`MADOperationRefresh` 移到 `MAD` | Phase 2 |
| 4 | `mad` 目标：`inspect`、`schema`、`query` | Phase 3 |
| 5 | `mad refresh` | Phase 4 |
| 6 | `mad export`（先 PDF） | Phase 5 |
| 7 | 将往返 fixture 接入测试矩阵 | Phase 6 |

Phase 4-6 按依赖排序，而非按难度：`inspect` 只需要
容器，`query` 需要文档模型，而 `refresh` 需要数据库
连接。Stage 1（注册表接口面、MADQL、凭据、代和原生 macOS 构建）
分层于同样的阶段之上，且不改变格式。

---

## 8. 未决问题

1. **CLI 会发布吗，还是开发者工具？** macOS 已作答：CLI 由
   `Mac/build.sh --cli` 构建，由 `--install-cli DIR` 安装，并捆绑在
   `MAD Designer.app` 中；代码签名和公证仍是打包决定。
2. **`mad` 是否应接受来自外部文件的行缓存？** 打包的 `.mad`
   （格式文档 §8.3）将使离线导出可移植。Stage 1 读取已发布的缓存和
   保留的代，而不是外部缓存文件。
3. **JSON 导出形态是什么？——已于 2026-10-16 回答：两者都要，报表那一半作为
   自己的格式。** `--format json` 是数据契约，`--format json-report`
   把渲染后的报表作为额外成员加入。形态在
   `MADReportExporterJSON.h`，由 `MADReportExporterJSON`（数据那一半，
   每个平台）和 `MADReportExporterJSONReport`（报表成员，即
   渲染那一半所在）实现。其列就是查询自身的列，按 SELECT
   列表定义的顺序——列别名，排序后（`BUGS.md`，SELECT 列表条目）——
   而值保留其 JSON 类型：数字是数字，NULL 是 `null`，日期是
   ISO 8601，二进制是 base64。

## 9. Stage 2.1 更正

当所有身份都能证明相等时，显式存储可以提升完整预览：刷新后没有再次编辑工作定义，没有行数上限、端点覆盖或传输覆盖，“存储为”不会把相对 SQLite 源移到另一个目录，并且对于带参数的 MADQL 文档，定义摘要、参数声明摘要、带密钥的值指纹和源身份都与预期的已保存定义和参数匹配。行和列映射通过同一收据事务复制到共享缓存，不会再次读取源；存储结果报告 `"promoted": true`。否则存储成功但 `"promoted"` 为 false，预览仍是会话结果，必须刷新才能发布。有上限或被覆盖的预览绝不会被提升。

打开 serve 会话时接受的传输策略是可信最低值。后续刷新可以重复或加强它；较弱的模式、不同的服务器名称或不同的 CA 内容会在任何连接或凭据释放之前以 `E_DENIED` 拒绝。请求省略策略时，使用会话策略。

SQLite 列声明的十进制小数位是值的一部分。无论 SQLite 将值存为整数还是实数，`NUMERIC(12,2)` 列都返回 `"40.00"` 和 `"1234.50"`，`run`、结果 JSON 以及 CSV/文本导出都保留这些精确字符串。非有限值仍以 `E_UNREPRESENTABLE` 拒绝。

**Stage 3C 更正。** 现代候选 2 文档以修订版本 5 持久化，带有容器 1.1 `madql-definition`（组合时还有 `query-composition`）；`madql save|emit|apply` 和 `check --for-save` 使用该结构，旧版 `MADQL 1;` 仍是狭窄的编辑配置。声明参数的文档使用代收据版本 2：`parameterDeclarationDigest` 是规范声明行的全小写 SHA-256，`parameterValueFingerprint` 是一个确切的 `{"scheme":"MAD-PARAM-VALUES-V1","algorithm":"hmac-sha256","keyId":"<64 hex>","digest":"<64 hex>"}` 对象，使用每发布缓存密钥对声明身份和规范类型化值计算；密钥位于文档和收据之外，且不存储任何明文值。缺失/不匹配的密钥、格式错误或版本错误的收据，以及参数值不匹配，都会以 `E_GENERATION` 失败关闭。SQLite 声明的 `DATE`/`DATETIME`/`MONEY` 和未标记的 `NUMERIC`/`DECIMAL` 仍保持旧版 `MADDataTypeNumber` 映射；显式的类型化时间/货币语义需要单独的带版本迁移，不安全数值谓词会被拒绝。

恢复检查点在提交前会验证为可重新打开的 MAD 归档。活动进程只要存在就一直是所有者，无论其租约多旧或机器休眠多久；只有已终止的进程才会被视为已放弃。恢复和采用会独占认领会话，损坏的会话元数据会从最新的有效检查点重建，较旧的有效检查点在最新的检查点损坏后仍会保留。macOS 应用的空闲计时器独立于已清空的 `hasChanges` 状态跟踪工作修订，因此普通编辑现在会创建检查点；应用在休眠和停用时也会创建。自动存储到原文件默认仍关闭，是“文件”菜单中的单独偏好设置，仅限有名称且可写的文稿，并在外部更改或存储失败时暂停。

恢复检查点在提交前会验证为可重新打开的 MAD 归档。活动进程只要存在就一直是所有者，无论其租约多旧或机器休眠多久；只有已终止的进程才会被视为已放弃。恢复和采用会独占认领会话，损坏的会话元数据会从最新的有效检查点重建，较旧的有效检查点在最新的检查点损坏后仍会保留。macOS 应用的空闲计时器独立于已清空的 `hasChanges` 状态跟踪工作修订，因此普通编辑现在会创建检查点；应用在休眠和停用时也会创建。自动存储到原文件默认仍关闭，是“文件”菜单中的单独偏好设置，仅限有名称且可写的文稿，并在外部更改或存储失败时暂停。

