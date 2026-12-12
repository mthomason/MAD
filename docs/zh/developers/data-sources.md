---
layout: default
lang: zh-CN
title: "数据源、连接与凭据"
description: "MAD 文档如何标识数据源、存储其连接，并在刷新时获取凭据。"
---

# 数据源、连接与凭据

本页是报表源连接的最终规范。它有两半。前半记录 MAD 今天存储和执行的实际情况，已在提交 `2f77939d8161e55d711d6f6c1541f88221230db8`（2026-12-01）的源码中验证，并于 2026-12-03 检查。后半是下一版本约定的契约；它是设计，不是实现。标记为**下一版本**的内容尚不存在。

该契约精确回答两个问题，足以实现一个无界面连接解析器：`.mad` 文档存储了关于其源的什么信息，以及每个运行时从哪里取得打开它的秘密。它不涉及 MADQL 语法、布局或一般权限模型。

## 1. 契约一览

报表将连接存储为一小行可移植字段和一个单独的驱动标识符，而不是连接字符串；MAD 从这些字段重建活动连接，由驱动决定它们的含义。`RptqDatabaseCredentals.key` 可能包含先前 `connectionString` 的快照，但它不是连接定义。连接秘密从不进入文档。

| 问题 | 答案 | 所在位置 |
| --- | --- | --- |
| 什么选择驱动？ | 文本标识符 `MySQL`、`TDS`、`PostgreSQL` 或 `Sqlite 3`。 | 存储中的 `RptqDatabaseCredentals.driverID` |
| 什么定位源？ | `host`、`port` 和 `dbname`；`server` 是 SQL Server 实例（对其他服务器驱动则是主机的副本）。 | `RptqDatabaseCredentals` |
| 什么为人们命名源？ | 组合源使用 `RptqQuery.name`；普通报表使用文档文件名。 | `RptqQuery.name` 或 `.mad` 文件名 |
| 什么是秘密？ | `.mad` 中没有连接秘密。用户名、密码、API 密钥和令牌由运行时提供。 | 钥匙串、凭据管理器或调用方 |
| 什么是稳定的？ | `RptqDatabase` 和 `RptqQuery` 的行标识符。 | 存储主键 |

在本页中，“秘密”指连接凭据。报表数据、文本和布局本身可能敏感；本契约不对它们分类。

## 2. MAD 今天存储的内容

### 2.1 一个源背后的两行

一个源是两行一对一联接的存储记录：`RptqDatabase`（驱动、导入的架构、查询）和 `RptqDatabaseCredentals`（连接字段）。`RptqDatabaseCredentals.inDatabase_identifier` 指向数据库。查询挂在数据库下，因此组合叶是（数据库行，查询行）这一对。存储架构在 `MAD/Source/rptq/store/MADStoreSchema.m:439` 和 `:453` 中声明；读取器和写入器是这些行之上的普通对象。

MAD 从 `driverID`、`host`、`port`、`server` 和 `dbname` 重建活动连接。`RptqDatabaseCredentals.key` 可能包含先前 `connectionString` 的快照，但它不是连接定义，打开报表也从不需要它。

### 2.2 逐字段存储矩阵

| 存储列 | 类型 | 写入者 | 读取者 | 含义 |
| --- | --- | --- | --- | --- |
| `RptqDatabase.identifier` | INTEGER，主键 | 存储 | 图标识 | 文档内稳定的源标识 |
| `RptqDatabase.databaseDriverType` | TEXT | 创建/导入写入器 | 导出和 `document-info` 显示 | 驱动显示字符串；不用于构建连接 |
| `RptqDatabase.databaseDriverTypeEnum` | INTEGER | 两个写入器 | `-[RptqDatabase databaseType]` | 数值驱动类型；某些夹具中为 NULL 或 0 |
| `RptqDatabaseCredentals.driverID` | TEXT | 两个写入器 | `-databaseType`，然后是连接构建器 | 权威驱动标识符 |
| `RptqDatabaseCredentals.host` | TEXT | 两个写入器 | SQLite 解析器；服务器驱动构造器 | 主机名，或 SQLite 文件路径 |
| `RptqDatabaseCredentals.port` | INTEGER | 两个写入器 | 服务器驱动构造器 | 数值端口；0 表示驱动默认值 |
| `RptqDatabaseCredentals.server` | TEXT | 两个写入器 | 仅 TDS 构造器 | SQL Server 实例；其他情况下是主机副本；SQLite 从不读取 |
| `RptqDatabaseCredentals.dbname` | TEXT | 两个写入器 | 所有驱动构造器 | 数据库名，或 SQLite 文件基名 |
| `RptqDatabaseCredentals.domain` | TEXT | 示例和工具写入器 | `document-info` 的 `usernameHint`；macOS 预填 | 非秘密账户提示 |
| `RptqDatabaseCredentals.key` | TEXT | 两个写入器 | macOS 凭据解析器（旧版） | `connectionString` 的快照；从不是秘密 |
| `RptqDatabaseCredentals.url` | TEXT | 从不 | 从不 | 未使用的槽位 |
| `RptqDatabaseCredentals.inUse` | INTEGER | 从不 | 从不 | 未使用的槽位 |
| `RptqQuery.name` | TEXT，修订版 3 及以后 | 组合写入器 | 界面、错误、`document-info` | 每个源的昵称 |
| `RptqQuery.identifier` | INTEGER，主键 | 存储 | 组合凭据映射 | 运行时凭据的源标识 |

“两个写入器”指 `-[RptqDocument storeDatabaseConnectionDefination:forManagedObjectContext:]`（`MAD/Source/rptq/RptqDocument+Extras.m:376`）和 `-[MADHeadlessDocument applyDatabaseConnection:toDatabase:]`（`MAD/Source/MADHeadlessDocument.m:462`）。创建写入器从驱动类设置 `databaseDriverType`；重连写入器更新 `driverID` 和枚举，但保留过时的文本字段。因此文本字段仅用于显示，`driverID` 才是契约。

这些类别不可互换。界面字段是连接表上的控件；只有当写入器将其复制到上面的行中时，它才会被序列化。内存属性是为一次运行构建的 `MADDatabaseConnection` 上的值。运行时参数是传递给引擎的标志或每源映射（`--host`、`--credentials`、`sourceCredentials`）。操作系统凭据存储条目是钥匙串或凭据管理器中的项目，以序列化连接为键，从不属于 `.mad`。表只记录序列化的列；§2.7 中的运行时记录其余部分。

### 2.3 驱动标识

三个持久化信号描述驱动：`RptqDatabase.databaseDriverType`（文本）、`RptqDatabase.databaseDriverTypeEnum`（整数）和 `RptqDatabaseCredentals.driverID`（文本）。重新打开时，连接构建器通过 `-[RptqDatabaseCredentals databaseType]`（`MAD/Source/rptq/RptqDatabaseCredentals+MADDatabaseConnection.m:16`）读取 `driverID`，并分派到为该类型注册的驱动（`MADAPI/Source/MADDatabaseDriverRegistry.h`）。构建连接时不查询枚举和文本字段。该方法将未知或缺失的 `driverID` 映射为 `MADDatabaseTypeSqlite3`；这是危险，不是有效默认值。

### 2.4 按驱动映射字段

| 驱动 | `driverID` | `host` | `port` | `server` | `dbname` | `requiresCredentials` | 默认端口 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| MySQL | `MySQL` | 主机名 | 数值 | 主机副本；读取器忽略 | 数据库名 | YES | 3306 |
| PostgreSQL | `PostgreSQL` | 主机名 | 数值 | 主机副本；读取器忽略 | 数据库名 | YES | 5432 |
| SQL Server（TDS） | `TDS` | 主机名 | 数值 | 实例名或主机 | 数据库名 | YES | 1433 |
| SQLite | `Sqlite 3` | 绝对文件路径 | 0 或 NULL；忽略 | NULL；忽略 | 文件基名 | NO | 无 |

每个驱动还计算一个 `connectionString`。它不单独存储；`RptqDatabaseCredentals.key` 可能保存旧快照。格式是 Apple 钥匙串键和组合连接字符串映射键：

- MySQL：`(MySQL)[host:port]database`
- PostgreSQL：`(PostgreSQL)[host:port]database`
- SQL Server：`(TDS)[host:server:port]database`
- SQLite：`(Sqlite 3)[<file URL description>]`

端口是数字，不是字符串。存储的 0 表示“驱动默认值”：PostgreSQL 在其描述符中将其解析为 5432，MySQL 将其传给客户端库，SQL Server 在其服务器字符串中省略端口。界面在创建连接时写入有效默认值（3306、5432 或 1433）。

### 2.5 SQLite：权威规则

SQLite 是文件，不是服务器。驱动只消费一个值：解析后的文件 URL。解析器是 `+[MADDatabaseConnectionSqlite3 resolvedDatabaseURLForCredentials:documentURL:]`（`MADSqlite3/Source/MADDatabaseConnectionSqlite3.m:96`）。它按以下顺序处理：

1. `host`，当它是绝对路径且指向一个存在的非空文件时。
2. `dbname`，当它是绝对路径且指向一个存在的非空文件时。
3. 令 `name` 为 `dbname` 的最后一个路径组件；若为空，则为 `host` 的最后一个路径组件。
4. `.mad` 文档的同级文件 `name`，当它是存在的非空文件时。
5. 名为 `name` 的 Application Support 文件：先是组容器，然后是应用目录，当它是存在的非空文件时。
6. 名为 `name` 的应用包资源，当它是存在的非空文件时。
7. 错误回退：`host` 或 `dbname` 的第一个绝对路径，否则文档同级，否则 Application Support，否则默认 Application Support 目录。

0 字节文件会被删除并视为缺失。SQLite 从不读取 `server`。如果 `host` 和 `dbname` 都已填充且不同，第一个存在的绝对路径获胜，因此 `host` 优先于 `dbname`；如果 `host` 指向一个存在的文件，不同的 `dbname` 基名不会覆盖它。兼容的写入规则正是已发布写入器使用的规则：`host` 是绝对路径，`dbname` 是最后一个路径组件，`server` 为 NULL，`port` 为 0 或未设置。写入器可以省略 `host` 而只写基名；`CLI/Fixtures/London.portable.mad` 正是这样做的，读取器仍会按基名找到文件。绝对路径本身不可移植；基名加同级规则让文档及其数据库一起移动。

外部 SQLite 源是驱动为 `Sqlite 3` 的 `RptqDatabase`。`.maddb` 结果缓存不是源：它是 `.mad` 之外的伴随文件，由 `MADDataTableFast` 为报表的行写入；组合的叶物化按查询标识符寻址，而不是按 `RptqDatabaseCredentals`。只有作为显式文件选择，SQLite 源才可能指向 `.maddb`，文档从不嵌入这两个文件中的任何一个。

### 2.6 已发布文件包含的内容

这些值是在解压 `StoreContent/store.sqlite` 后，用 `sqlite3` 从已发布夹具中读取的。它们展示了读取器必须接受的字段组合。

| 夹具 | 存储修订版 | `driverID` | `host` | `port` | `server` | `dbname` | `domain` |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `Samples/Reports/Chinook-Standard.mad` | 2 | `Sqlite 3` | 绝对路径 | NULL | NULL | `chinook.sqlite3` | NULL |
| `Samples/Reports/Chinook-Composition.mad` | 4 | `Sqlite 3`（两行） | 绝对路径 | NULL | NULL | `chinook.sqlite3` | NULL |
| `Samples/Reports/Composition-MySQL-PostgreSQL-SQLServer.mad` | 4 | `MySQL`、`PostgreSQL`、`TDS` | `127.0.0.1` | 13306、5432、1433 | `127.0.0.1` | `employees`、`chinook`、`AdventureWorksLT2022` | `root`、`mad`、`sa` |
| `Samples/Reports/PostgreSQL-Chinook.mad` | 2 | `PostgreSQL` | `127.0.0.1` | 5432 | `127.0.0.1` | `chinook` | `mad` |
| `CLI/Fixtures/MySQL.employees.mad` | 0 | `MySQL` | `mac` | 13306 | NULL | `employees` | NULL |
| `CLI/Fixtures/Postgres.chinook.mad` | 2 | `PostgreSQL` | `mac` | 5432 | NULL | `chinook` | NULL |
| `CLI/Fixtures/TDS.AdventureWorksLT2022.mad` | 0 | `TDS` | `mac` | 1433 | `mac` | `AdventureWorksLT2022` | NULL |
| `CLI/Fixtures/London.portable.mad` | 0 | `Sqlite 3` | NULL | 0 | NULL | `chinook.sqlite3` | NULL |

组合夹具有四个查询：`Result`（根）、`MySQL`、`PostgreSQL` 和 `SQL Server`。每个叶源都有自己的 `RptqDatabase` 行、自己的凭据行和自己的查询标识符。两个源可以使用同一驱动，两个 SQLite 组合源指向同一文件；这些行仍然不同。存储将 `PRAGMA user_version` 0 视为修订版 1（`MADStore.openWithError:`），因此表中的 CLI 夹具可按修订版 1 读取。

### 2.7 凭据所在的位置

引擎没有自己的凭据存储。应用程序解析凭据，并通过 `MADOperationHoldsCredentialsProtocol`（`MAD/Source/MADOperationHoldsCredentialsProtocol.h`）将其注入刷新操作。各运行时的存储如下：

| 运行时 | 存储与名称 | 键 | 缺少凭据时 |
| --- | --- | --- | --- |
| macOS 和 iOS 应用 | Apple 钥匙串通用密码；用户名为服务 `u:<key>`，密码为服务 `p:<key>`；账户为 `Client Database Username` 或 `Client Database Password` | `connectionString`；macOS 还会尝试存储的 `key` 和驱动标识符 | iOS 提示输入；macOS 报告错误并提示 |
| Windows 应用 | Windows 凭据管理器通用凭据；目标为 `MAD/<driver>:<host>:<port>/<database>` | 该目标，例如 `MAD/mysql:127.0.0.1:13306/employees` | 应用会为组合源提示输入；连接窗口提供普通报表的凭据 |
| `mad` CLI（Stage 1） | 原生：macOS 使用 Apple 钥匙串，Windows 使用 Windows 凭据管理器；Linux 没有原生存储。服务映射：只读信封文件。 | 原生：索引中的配置文件 ID 和版本。服务映射：配置文件的 `secretRef`。 | 仅当有效端点与绑定和配置文件匹配时才释放；否则刷新在连接前失败。 |
| `mad serve` | 无；调用方按请求提供秘密。 | 不适用。 | 刷新失败并指明源。 |
| 文档自身的会话 | 内存中的 `MADCredential`，按连接字符串或查询标识符键控 | 不持久化 | 不适用 |

Stage 1 CLI 不保存明文密码数据库。原生配置文件记录规范化端点和秘密版本；绑定记录存储作用域、类型、规范路径、源键和预期端点。秘密信封保存在钥匙串或凭据管理器中，绝不在索引中。Linux 不编译原生提供程序（`--store user` 报告 `libsecret_absent`），因此无头路径是服务映射和一次性输入。已保存的凭据仅在有效端点仍与绑定和配置文件匹配时才释放。`--credentials USER:PASS` 仅保留在 `refresh` 和 `export` 的旧式形式中；Stage 1 命令会拒绝它。

CLI 的原生提供程序使用自己的命名空间：钥匙串服务 `com.everydayapps.mad.cli`，账户 `<profileId>/<versionId>`；凭据管理器目标 `MAD/v2/<profile>/<version>`。下面描述的应用存储是独立的。

应用的钥匙串名称是 `MADKeyChainUsernameAccountDesc` 和 `MADKeyChainPasswordAccountDesc`，其服务位于 `MADFoundation/Source/MADKeyChain.m:30`（`u:` 和 `p:` 前缀）。应用的 Windows 存储是 `WindowsCredentialStore`（`Windows/App/Mad.Designer.Windows/Infrastructure/WindowsCredentialStore.cs:10`），它对目标以 `MAD/` 开头的通用凭据调用 `CredRead`、`CredWrite` 和 `CredDelete`。Windows 目标使用 `serve` 的线协议标记（`mysql`、`sqlserver`、`postgres`），而不是存储的 `driverID`（`MySQL`、`TDS`、`PostgreSQL`）。当前的 Windows 目标省略了 SQL Server 实例（`server`）；Apple 的 `connectionString` 包含它。这两个名称不可互换，也都不属于 `.mad` 格式。

`RptqDatabaseCredentals.domain` 是文档可以携带的唯一账户信息。它是非秘密用户名提示：示例文档在那里存储 `root`、`mad` 和 `sa`，`document-info` 将其公开为 `usernameHint`，Windows 连接表会预填它。它从不是密码，也从不作为查找键。

### 2.8 今天使用的解析顺序

1. 读取源的 `RptqDatabase` 和 `RptqDatabaseCredentals` 行。
2. 将 `driverID` 映射为 `MADDatabaseType`；未知或缺失的值目前回退到 SQLite。
3. 构建连接描述符。SQLite 按 §2.5 的规则解析文件路径；服务器驱动复制 `host`、`port`、`server` 和 `dbname`。
4. 如果连接需要凭据，找到一份。组合刷新优先使用按 `RptqQuery.identifier` 键控的映射，然后是按 `connectionString` 键控的映射，最后是依赖项提供的单一凭据（`-[MADOperationRefreshComposed credentialForQueryIdentifier:connectionString:fallbackCredential:]`，`MAD/Source/MADOperationRefresh.m:593`）。普通刷新使用依赖项的凭据；macOS 应用从会话和钥匙串解析（`-[MADMacDocument resolvedCredentialsForDatabaseConnection:query:allowGlobalSession:]`，`Mac/Source/MADMacDocument.m:766`），依次尝试当前 `connectionString`、`credRow.key`、裸驱动标识符（`MADMacDocument.m:790`）；iOS 应用读取钥匙串并提示（`MADDesigner/Source/MADOperationGetCredentials.m`）；Windows 应用读取凭据管理器，组合刷新会为每个缺失的源提示输入。
5. 如果需要凭据但找不到，刷新会在连接前失败，错误域为 `com.everydayapps.operation.refresh`，代码为 3。组合刷新会在 `MADOperationRefreshSourceNameKey`、`MADOperationRefreshSourceConnectionStringKey` 和 `MADOperationRefreshSourceQueryIdentifierKey` 中命名源。
6. 连接、执行并物化。组合文档自底向上运行其叶，附加其物化，并在根中联接它们。

两条端到端路径：

- 普通报表：`-[MADMacConnectionWindowController buildConnectionWithCredentials:error:]` 创建连接，`+[MADHeadlessDocument createDocumentAtURL:withDatabaseConnection:credentials:error:]` 通过 `-[RptqDocument storeDatabaseConnectionDefination:forManagedObjectContext:]` 存储它，`-[MADHeadlessDocument writeToURL:reproducible:error:]` 写入文档。重新打开时，`-[MADHeadlessDocument database]` 从凭据行构建连接，并通过 `MADOperationRefresh` 刷新。
- 组合报表：`-[MADMacDocument addSourceQueryNamed:withConnection:credentials:error:]` 添加源数据库并命名其查询，`-[MADMacDocument addRootQueryNamed:error:]` 和 `addChildQuery:error:` 构建图，`saveComposed:` 写入存储修订版 4。重新打开时运行 `MADOperationRefreshComposed`，它解析每个叶的凭据，运行叶并联接结果。

### 2.9 现有说明中的不一致

- 源昵称不是独立字段。唯一的每源名称是 `RptqQuery.name`，它只存在于存储修订版 3 及以后，由组合流程写入。连接界面的 **Report Name** 字段命名文档文件（`MADDesigner/Source/MADDriverSelectorController.m:155`），而不是源。
- SQLite 不把路径放在 `server` 中。已发布写入器把绝对路径放在 `host`，把基名放在 `dbname`；`server` 为 NULL 且从不读取。`London.portable` 夹具省略 `host`，只在 `dbname` 中存储基名。
- 在所检查的提交中，`docs/developers/cli.md` 描述了 `--credentials` 的钥匙串回退，列出了 `--no-cache`，并为不可达数据库或被拒绝的凭据给出退出代码 3。代码并非如此：`MADCLIRefresh.m` 和 `MADCLIExport.m` 只从标志构建凭据，无界面构建排除了 `MADKeyChain`；`--no-keychain` 被解析但从未读取；解析器拒绝 `--no-cache`；单次 `refresh` 谓词对任何刷新失败都返回代码 4（`CLI/Source/MADCLIRefresh.m:57`）。只有 `mad serve` 的连接方法使用代码 3。修订后的 CLI 指南现在陈述这些事实，并区分单次进程退出码与引擎错误码。
- Windows 凭据键对 SQL Server 省略 `server`，而 Apple 键包含它。同一主机和端口上的两个命名实例可能共享一个凭据管理器条目。
- 存储架构注释说没有人读取 `RptqDatabaseCredentals.key`。macOS 解析器将其作为旧版钥匙串键读取（`Mac/Source/MADMacDocument.m:790`），因此注释已过时。
- 多源设计记录描述了凭据行中的 `username` 和 `password`，以及一个选项列。存储两者都没有；`domain` 是唯一的账户字段，也没有选项列。

## 3. 下一版本的契约

在本节中，**MUST** 和 **MUST NOT** 是下一版本的要求。它们不是对当前状态的描述。**SHOULD** 标记实现必须记录其违反情况的建议。

### 3.1 可移植的源定义

- 每个源 **MUST** 存储驱动标识符以及驱动定位它所需的非秘密字段：`host`、`port` 和 `dbname`，`server` 保留给 SQL Server 实例。
- 每个驱动 **MUST** 定义其源类型的含义、标签、验证、默认值和未使用字段。界面 **MAY** 将 `host` 呈现为 **Host**、**File path** 或 **Base URL**，但存储的列名不变。
- 端口 **MUST** 保持数值。存储的 0 **MUST** 表示驱动默认值；实现 **SHOULD** 在比较或存储凭据键之前将 0 规范化为有效默认值。
- SQLite **MUST** 使用 §2.5 的读取规则。写入器 **SHOULD** 将 `host` 写为绝对路径，将 `dbname` 写为基名；**MAY** 省略 `host`；**MUST NOT** 为 SQLite 写入 `server` 或非零端口。
- 未知或缺失的 `driverID` **MUST** 失败，错误应命名文档、源和标识符。**MUST NOT** 静默变成 SQLite 连接。
- 凭据 **MUST NOT** 存储在这些字段中的任何一个。`domain` **MAY** 携带非秘密用户名提示。

### 3.2 昵称与标识

昵称是用户定义的引用，不是标识符。该词有两种含义。在本契约中，它指 `RptqQuery.name`，为一个报表内的查询加标签。未来的服务端连接目录可能会给已配置的数据源一个自己的名称（例如 `accounting`），以便人员或代理在报表存在之前发现它；该目录是单独的设计，不存储在 `.mad` 中。下面的仅显示和非键规则适用于 `RptqQuery.name`，不适用于目录名称。契约在下表中区分这些概念。

| 概念 | 字段 | 范围 | 可变 | 用于查找 |
| --- | --- | --- | --- | --- |
| 驱动标识 | `RptqDatabaseCredentals.driverID` | 文档 | 否；改变它会改变驱动 | 仅选择驱动 |
| 源标识 | `RptqDatabase.identifier` | 文档 | 否 | 图标识 |
| 查询标识 | `RptqQuery.identifier` | 文档 | 否 | 是，用于每源凭据 |
| 查询昵称 | `RptqQuery.name` | 文档 | 是 | 从不 |
| 文档标识 | 文件 URL 或文件名 | 文件系统 | 是 | 用于持久绑定；从不单独使用 |

- 查询昵称（`RptqQuery.name`）**MUST** 具有文档范围、不唯一且仅用于显示。它 **MUST NOT** 成为凭据绑定或凭据键的组成部分。
- 组合报表 **MUST** 通过 `RptqQuery.identifier` 及其 `RptqQueryTable.upstreamQuery` 引用来标识每个源。使用同一驱动的两个源 **MUST** 是不同的数据库行和查询行；允许相同端点。
- 重命名 **MUST** 只更改 `RptqQuery.name`。它 **MUST NOT** 要求重新输入凭据，也 **MUST NOT** 更改凭据键。
- 冲突 **MUST** 被允许。编辑器 **SHOULD** 警告重复的非空名称，错误 **SHOULD** 同时包含昵称和查询标识符，以便失败的源明确无歧义。
- 在普通报表中，昵称 **MAY** 为空；文档名标识报表。在普通报表中存储昵称需要修订版 3 的 `RptqQuery.name` 列，而普通报表今天没有该列。本契约不要求这一更改。

### 3.3 文档之外的凭据

- 用户名、密码、API 密钥和令牌 **MUST** 留在 `.mad` 之外。可移植源定义 **MUST** 只包含非秘密连接字段以及（如果有）非秘密提示。
- 凭据 **MUST** 通过规范端点匹配：驱动标识符、主机、有效端口、数据库，以及当驱动使用 `server` 时的 SQL Server 实例。运行时 **MAY** 将该元组编码为 Apple 的 `connectionString`；Windows 目标 **MUST** 扩展，以便同一主机和端口上的两个实例不冲突。
- 持久绑定 **MUST** 记录报表的规范绝对路径、源的 `RptqQuery.identifier` 和预期端点。只有当路径和查询标识符都匹配时才 **MUST** 选中它；另一个文档中的查询 2 **MUST NOT** 选中它。
- 昵称、单独的文档路径或裸驱动标识符 **MUST NOT** 授权凭据。只有精确的端点匹配才能释放已保存的秘密。
- 单次 CLI 的持久绑定 **MUST** 通过报表的规范绝对路径和源的查询标识符选择，并在释放凭据前 **MUST** 将有效端点与存储的预期端点比较。
- 桌面客户端 **MAY** 通过经过验证的规范端点，从自己的操作系统存储解析已保存的凭据。它 **MUST NOT** 使用昵称、报表路径或裸驱动标识符作为匹配条件。
- `mad serve` **MAY** 接受调用方的每请求凭据。引擎不持久化它，也不验证其端点；调用方负责将正确的秘密发送到正确的端点。
- 当需要凭据的源没有其机制的凭据时，刷新 **MUST** 失败，错误应命名源；需要凭据的驱动没有匿名回退。
- 通过裸驱动标识符，或通过端点无法验证的已存储 `RptqDatabaseCredentals.key` 进行自动查找，**MUST** 退役。如果没有经过验证的匹配，交互式运行时 **MUST** 提示一次，并将凭据保存在规范端点下；无人值守运行时 **MUST** 在连接前失败。
- 同一端点上具有不同账户的两个源 **MUST** 具有按报表路径和查询标识符区分的独立绑定；每个绑定携带相同端点和自己的凭据。仅端点键无法区分它们。

### 3.4 更改端点或轮换秘密

- 对于单次 CLI 的持久绑定，轮换密码 **MUST** 覆盖同一报表/查询绑定中的凭据。预期端点不变，报表不被编辑。
- 对于持久绑定，更改主机、端口、数据库或 SQL Server 实例 **MUST** 使存储的预期端点与有效端点不同。绑定 **MUST** 故障关闭；操作员重新配置源，从而捕获新端点，并提供新秘密。旧秘密 **MUST NOT** 发送到新端点。任何迁移辅助 **MUST NOT** 将旧秘密发送到新端点进行测试。
- 对于桌面客户端的端点键控存储，轮换密码 **MUST** 覆盖同一规范端点下的条目。更改端点 **MUST** 创建新键，旧秘密 **MUST NOT** 被使用。
- 运行时端点覆盖（`mad refresh --host`、`--port` 或 `--database`）**MUST** 在计算有效端点之前应用。持久绑定 **MUST** 与覆盖后的端点匹配，桌面存储键 **MUST** 是覆盖后的端点，每请求调用方 **MUST** 将其自己的凭据键控到该覆盖。
- 重命名源 **MUST NOT** 影响使用查询标识符或端点（而不是名称）的绑定或键。

### 3.5 Linux 上的无人值守刷新

无界面引擎没有提示，也没有持久凭据存储。携带自身源定义的报表不应要求管理员重复每个主机、端口和数据库；操作员应只提供秘密。

绑定不能只以查询标识符为键。查询标识符是报表本地的，而查询在源重新连接到另一主机时会保留其标识符。因此绑定必须记录预期端点和它所属的报表。

`.mad` 格式没有文档 UUID：`RptqDocument` 只有 `identifier` 和 `papersize`（`MAD/Source/rptq/store/MADStoreSchema.m:588`），`meta.plist` 只携带生成器和版本（`MAD/Source/MADDocumentStore.h:36`）。本契约按报表的规范绝对路径和源的 `RptqQuery.identifier` 限定绑定。另一个文档中的查询 2 无法选中它。移动或重命名的报表具有不同路径，会故障关闭，直到重新配置。

保证正是基于路径的：不同的规范路径无法选中同一条目。写入同一路径、具有相同查询标识符和相同端点的替换报表可以选中它，因为绑定不携带文档 UUID。在同一路径上用新报表覆盖旧报表会有意复用绑定；如果其查询 2 指向同一端点，它会继承该凭据。如果不希望如此，请在新路径下配置新报表，或在部署前删除绑定。如果需要在移动时保持稳定或按内容标识绑定，向 `.mad` 添加文档 UUID 是考虑格式更改的确切原因；本契约不要求这样做。

**下一版本：** 单次 CLI 获得一个配置命令和一个凭据文件。该命令读取源的存储字段，按驱动规则规范化端点，并写入绑定。文件记录规范化后的端点；它从不只保存查询标识符。

```json
{
  "reports": {
    "/srv/reports/ledger.mad": {
      "2": {
        "endpoint": {
          "driver": "mysql",
          "host": "accounting-prod.example.com",
          "port": 3306,
          "database": "ledger"
        },
        "credential": "report_reader:s3cret-one"
      },
      "3": {
        "endpoint": {
          "driver": "postgres",
          "host": "warehouse.example.com",
          "port": 5432,
          "database": "analytics"
        },
        "credential": "warehouse_reader:s3cret-two"
      },
      "4": {
        "endpoint": {
          "driver": "mysql",
          "host": "accounting-prod.example.com",
          "port": 3306,
          "database": "ledger"
        },
        "credential": "auditor:s3cret-three"
      }
    }
  }
}
```

```sh
mad credentials add --file /etc/mad/credentials.json /srv/reports/ledger.mad --source 2 --credentials report_reader:s3cret-one
mad credentials add --file /etc/mad/credentials.json /srv/reports/ledger.mad --source 3 --credentials warehouse_reader:s3cret-two
mad credentials add --file /etc/mad/credentials.json /srv/reports/ledger.mad --source 4 --credentials auditor:s3cret-three
mad refresh --credentials-file /etc/mad/credentials.json /srv/reports/ledger.mad
```

该文件携带秘密：**MUST** 为 0600 模式，并由运行刷新的账户拥有。

刷新时，对每个需要凭据的叶源：

1. 计算报表的规范绝对路径和源的查询标识符。
2. 查找绑定。如果不存在，在连接前失败并命名源。
3. 对源字段应用运行时覆盖（`--host`、`--port`、`--database`），然后按驱动规则规范化有效端点：修剪主机，将 DNS 名称或实例名称转为小写，将端口 0 解析为驱动默认值，保留数据库字符串，并包含 SQL Server 实例。
4. 将有效端点与绑定的存储端点比较。如果任何字段不同，在连接前失败，命名源和两个端点，并且不释放凭据。
5. 如果匹配，释放该源的凭据。同一端点上的两个源可以持有不同账户，因为每个都有自己的报表/查询绑定。

轮换密码会编辑现有绑定中的凭据；预期端点不变。端点更改后重新配置会捕获新端点和新的秘密。

`mad serve` 的 `sourceCredentials` 仍然是按查询标识符键控的每请求映射。它不被持久化，也不由引擎绑定到端点；使用它的调用方负责将正确的秘密发送到正确的端点。持久凭据文件是单次 CLI 的功能，在此版本中 `mad serve` 不会查阅它。桌面客户端使用自己的操作系统存储；此处描述的文件是单次 CLI 的机制。

Linux Secret Service 提供程序是**下一版本**且可选的。它不是无人值守刷新所必需的，无论哪种情况引擎都不保留存储。

### 3.6 Web API 驱动的扩展示例

未来的驱动可以映射相同的列，而无需新的持久字段。此映射是说明性的，尚未实现。

| 现有字段 | 对 Web API 的建议含义 |
| --- | --- |
| `driverID` | 驱动注册的新标识符 |
| `host` | 基础 URL，例如 `https://api.example.com/v1` |
| `port` | 未使用；存储为 0 |
| `database`（`dbname`） | 服务工作区或数据集（如果有） |
| `server` | 未使用；存储为 NULL |
| 凭据 | 来自本地存储的 API 密钥或令牌，按基础 URL 和工作区键控 |

驱动拥有标签：它可以将 `host` 显示为 **Base URL**，将 `database` 显示为 **Workspace** 或 **Dataset**，并隐藏 `port` 和 `server`。可移植报表 **MUST** 拒绝在查询字符串中携带用户信息或秘密的基础 URL，秘密 **MUST** 位于凭据存储中，而不是 URL 中。

早先的多源设计（`docs/developers/multi-source.md` §9.2 第 6 项）记录了一个可能的单一可扩展选项字段，用于未来的通用 API 驱动。经检查的存储没有实现该字段：`RptqDatabaseCredentals` 没有选项列。本契约不添加它。对于此版本，驱动 **SHOULD** 仅在现有字段的含义与当前读取器和工具兼容时使用它。`domain` 已有消费者将其呈现为用户名提示，因此驱动 **MUST NOT** 将其改作他用。如果具体驱动需要一个现有字段无法兼容承载的非秘密值，选项字段的决定推迟到该驱动，并且需要存储修订版；它不属于本契约。

### 3.7 兼容性

所选设计不更改任何文档格式、存储修订版或能力。该表使用仓库的实际规则记录原因。

| 表面 | 更改 | 原因 |
| --- | --- | --- |
| `.mad` 容器 | 无 | 连接在存储内；不添加或删除任何成员 |
| 存储修订版 | 本契约无 | 字段已存在于修订版 1 和 2；`RptqQuery.name` 在修订版 3 中为组合而存在；组合文档已写入修订版 4 |
| 能力 | 无 | 组合文档已在 `requirements.plist` 中声明 `query-composition`（`MAD/Source/MADArchiveManager.m:285`） |
| 普通报表 | 无 | SQLite 读取规则就是已发布读取器的规则，且不要求昵称 |

存储的兼容性规则是 `MADStoreSchema` 中的版本阶梯和 `MADStore.openWithError:` 中的门控（`MAD/Source/rptq/store/MADStore.m:112`）：读取器应用直到文档 `user_version` 的每个步骤，并拒绝比 `MADStoreMaximumReadableVersion` 更新的存储。普通报表保持在修订版 2；组合报表保持在修订版 4；`query-composition` 仍是唯一要求的能力。未来普通报表的昵称或驱动特定的非秘密值将是修订版 3 或以后的写入，不属于本契约，并且需要自己的兼容性决定。Windows 凭据键必须包含 SQL Server 实例，因此现有的命名实例条目会重新输入一次；这是运行时存储的更改，不是文档格式的更改。持久绑定是 `.mad` 之外的配置；它不添加任何文档字段。按报表路径限定取决于现有的文件标识；稳定的文档 UUID 将是格式更改，本契约不需要它。

## 4. 验收场景

| 场景 | 预期结果 |
| --- | --- |
| 不同用户之间的企业共享 | 作者的 `.mad` 包含驱动和端点，但不包含秘密。每个接收者打开它，被提示，并在自己的账户下保存自己的凭据。任何接收者都无法读取他人的密码。 |
| 具有两个独立认证源的无人值守刷新 | 操作员用 `mad credentials add` 为每个源配置一次；该命令捕获报表的端点。刷新重用绑定，并且仅在有效端点匹配时释放每个凭据。同一端点上的两个源可以使用不同账户。 |
| 具有旧版字段值的 SQLite 文件 | `host` 为绝对路径的文件在其存在时使用它；只有 `dbname` 的文件使用该基名的同级文件或 Application Support 文件；`server` 被忽略；当两者都是绝对且有效时，`host` 优先于不同的 `dbname`。 |
| 密码轮换 | 新秘密替换同一报表/查询绑定中的凭据。预期端点不变，下一次刷新无需编辑 `.mad` 即可成功。 |
| 端点已更改 | 新的主机、端口、数据库或 SQL Server 实例不再匹配绑定的存储端点。刷新在连接前失败；重新配置会捕获新端点和新的秘密。 |
| 源在保留查询标识符的情况下重新连接 | 查询 2 的绑定记录 `accounting-prod`。报表重新连接到 `accounting-test`；刷新计算新端点，在报表路径和查询 2 下找到绑定，进行比较，并在连接前失败。重新配置查询 2 会捕获 `accounting-test` 和新凭据。仅重命名查询不会改变任何端点，仍然成功。 |
| 昵称冲突与重命名 | 两个名为 `Sales` 的源仍独立刷新，因为绑定使用报表路径和查询标识符。重命名一个只改变其显示名，不会使其绑定失效。 |

## 5. 决定与未决事项

1. **旧版凭据查找（已决定）。** macOS 解析器先尝试当前 `connectionString`，然后 `RptqDatabaseCredentals.key`，最后裸驱动标识符（`MADMacDocument.m:790`）；§2.8 记录了该观察到的行为。对于下一版本，§3.3 退役后两者：凭据仅对经过验证的规范端点释放；没有经过验证匹配的用户会被提示一次，并保存在该端点下。不再有维护者决定。
2. **普通报表的昵称（推迟）。** `RptqQuery.name` 列只存在于存储修订版 3，普通报表写入修订版 2。如果单源报表需要昵称，写入器必须应用组合迁移或添加新修订版；本契约不要求这样做。
3. **Linux 持久提供程序（推迟）。** 凭据文件是推荐的无人值守机制。用于交互使用的 Secret Service 提供程序是下一版本的可选工作；它不得成为无界面刷新的要求。
4. **移动稳定绑定（推迟）。** 按路径绑定在报表移动时会故障关闭。`.mad` 中的文档 UUID 会使绑定在移动时保持稳定，但这是文档格式的更改；本契约不要求这样做。重新审视的确切原因是部署无法保持报表路径稳定。

## 6. 证据

上述观察在 `master` 的 `2f77939d8161e55d711d6f6c1541f88221230db8` 上验证。主要符号是：

| 主张 | 证据 |
| --- | --- |
| 驱动标识从 `driverID` 读取 | `MAD/Source/rptq/RptqDatabaseCredentals+MADDatabaseConnection.m:16`；`MADAPI/Source/MADDatabaseDriverRegistry.h` |
| 两个连接写入器 | `MAD/Source/rptq/RptqDocument+Extras.m:376`；`MAD/Source/MADHeadlessDocument.m:462` |
| SQLite 解析顺序 | `MADSqlite3/Source/MADDatabaseConnectionSqlite3.m:96` |
| 组合凭据优先级 | `MAD/Source/MADOperationRefresh.m:593`；`CLI/Source/MADCLIServe.m:293` |
| Apple 钥匙串命名 | `MADFoundation/Source/MADKeyChain.m:30`；`Mac/Source/MADMacDocument.m:766` |
| Windows 凭据管理器命名 | `Windows/App/Mad.Designer.Windows/Infrastructure/WindowsCredentialStore.cs:10`；`Windows/App/Mad.Designer.Windows/Models/ConnectionSpec.cs:60` |
| 存储修订版与兼容性 | `MAD/Source/rptq/store/MADStoreSchema.m:13`；`MAD/Source/rptq/store/MADStore.m:112` |

§2.6 中的夹具在 16 字节 `MADFILE` 头之后用 `bzip2 -dc | tar -xf -` 解压，并用 `sqlite3` 查询；这就是确认 SQLite 字段组合和组合行的方式。该行为也由 `Mac/Tests/MADMacSmokeTest.m`（缺失和 0 字节 SQLite 文件、同级解析、重连）、`Linux/Tests/RptqStoreContextTests.m`（`dbname` 往返、按名称恢复源）、`Linux/Tests/MADDatabaseDriverDispatchTests.m`（按类型分派驱动）和 `MAD/MADTests/MADReportExporterTests.m`（按查询和按连接的凭据优先级）固定。

Windows 应用和 iOS 钥匙串提示仅通过源码检查验证；本页未构建或运行其中任何一个。未使用实时服务器。文档检查是单独运行的，记录在添加本页的更改中。
