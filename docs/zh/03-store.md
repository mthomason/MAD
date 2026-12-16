---
layout: default
lang: zh-CN
---

## 3. 存储

`StoreContent/analyitics` 是一个普通的 SQLite 数据库：

```
StoreContent/analyitics: SQLite 3.x database, last written using SQLite version 3043002,
  writer version 2, read version 2, file counter 52, database pages 126, cookie 0x6e,
  schema 4, largest root page 113, UTF-8, vacuum mode 1, version-valid-for 52
```

它保存**文档定义**：查询、其表与连接、报表的节区和元素，以及数据库架构快照。Core Data 模型是
`MAD/MAD.xcdatamodel`；其所有实体都带 `Rptq` 前缀（`RptqDocument`、
`RptqQuery`、`RptqDocumentElement`、`RptqDocumentSection` 等）。

下面描述的两个属性针对的是历史上迁移前的 Core Data 存储；当前文档使用 §3.1
中描述的可移植存储（`docs/project/design/MAD_STORE_MIGRATION.md`）。

这个存储有两个属性对可移植性至关重要：

1. **它以 WAL 模式写入。** `-wal` 和 `-shm` 与主数据库一起打包在归档中。只解出 `analyitics` 而忽略
   WAL 的读取器，读到的数据库最多会落后一个检查点。在 `Music` 示例中，
   WAL 是 **313 KB，而主文件为 516 KB**——这不是理论风险。
2. **它是 Core Data 存储**，因此其架构是 Core Data 的，而不是我们的。不依赖 Core Data 读取它，
   意味着读取 Core Data 自己的表。这可行——它就是 SQLite，映射关系是稳定的——但这是本格式中
   把读取器绑定到 Core Data 的部分，也是迁离 Core Data 在这里比任何其他地方都更重要的原因。

### 3.1 可移植存储（存储迁移之后）

自存储迁移（`docs/project/design/MAD_STORE_MIGRATION.md`）以来，文档定义存放在我们自己设计的可移植 SQLite 存储中。
其架构由手工维护的 `MADStoreSchema` 描述符（`MAD/Source/rptq/store/`）描述，由
`-createSchemaSQL` 生成，并由 `MADStoreTests` 与编译后的模型交叉校验。
存储在 `PRAGMA user_version` 中记录架构修订版本；阶梯如下：

| 修订版本 | 含义 |
|---|---|
| 1（缺失或 0） | 随版本发布的架构 |
| 2（`MADStoreCurrentVersion`） | 增加 `RptqQuery.sqlSourceText`，即用户粘贴的 SQL，按原样保存（`docs/developers/sql-entry.md` §8）；普通报表以该修订版本写入 |
| 3 | 增加组合字段（`name`、`rootQuery`、`upstreamQuery`、`outputIndex`/`outputKey`） |
| 4（`MADStoreCompositionVersion`） | 增加逐节点布局归属（`RptqDocumentSection.ownerQuery`）；组合文档以该修订版本写入 |
| 5（`MADStoreMADQLVersion`） | 增加结构化 MADQL 定义扩展；带有现代 MADQL 程序的文档以该修订版本写入 |

`MADStoreMaximumReadableVersion` 为 5。`MADStore` 读取 `PRAGMA user_version`，
并在任何日志模式设置、架构创建、解包或迁移写入之前，以
`MADStoreErrorUnsupportedVersion` 拒绝高于 5 的值。修订版本 2–4 与之前完全一样
打开，且不携带修订版本 5 的表；打开、保存、验证或刷新旧文档会保持其修订版本
和扩展表的缺失状态不变。修订版本 5 仅由显式的事务式 MADQL 迁移/写入
（2→3→4→5 或 4→5）创建；写入失败或只读连接会回滚扩展表和版本戳。组合写入
显式标记修订版本 4，绝不把旧存储提升到 5，也不会降低现有修订版本 5。每个描述符
都在 `MAD/Source/rptq/store/MADStoreSchema.m` 中用 `introducedInVersion` 标记引入
它的修订版本。

组合在修订版本 3 中增加了：

| 新增项 | 用途 |
|---|---|
| `RptqQuery.name` | 图中报表的人类可读名称。 |
| `RptqDocument.rootQuery` | 文档的默认报表（结果）。 |
| `RptqQueryTable.upstreamQuery` | 来源是另一个查询而非远程架构表的表。 |
| `RptqQueryField.outputIndex`、`RptqQueryField.outputKey` | 组合报表输出列的稳定名称和顺序。 |

修订版本 4 增加 `RptqDocumentSection.ownerQuery`：每个查询可以拥有自己的布局
节区和元素，因此组合中的每份报表都有自己的带区和字段
绑定。读取器必须应用直到文档 `user_version` 的每一个步骤；较旧的
读取器会拒绝较新的文档，而不是读取不完整的架构。修订版本 4 的存储
绝不会声称自己带有并不存在的修订版本 5 MADQL 扩展。

**修订版本 5：结构化 MADQL 定义。** 由现代候选 2 MADQL 程序（`madql save`）
保存的文档以修订版本 5 写入。该扩展在 `RptqMADQL` 前缀下增加规范化表：
`RptqMADQLProgram`（一行标记，携带 `formatVersion`、`languageVersion`、
`definitionDigest`、`rootNodeID` 和规范文本）、有序的 `Source`、`Parameter`、
`QueryNode`、`SelectItem`、`Relation`、`OrderKey` 和 `Output` 行，以及
`Expression`/`ExpressionArgument` 与 `NamePath` 引用行。结构化行是权威来源；
规范 MADQL 仅作为可重新生成的次要文本保留，其 `sha256:` 摘要会在每次读取时
验证。修订版本 5 的读取会校验唯一的程序标记、格式/语言版本对（均为 1）、摘要、
树完整性、引用、桥接身份和规范文本；缺失、重复、不完整、未知版本或不匹配的
定义会以 `MADStoreErrorInvalidMADQLDefinition` 失败，绝不回退到旧查询图。
扩展中不存储任何凭据、机密材料、运行时参数值、默认值或结果行。每个查询节点都
有稳定的桥接 `RptqQuery` 行，每个公共输出都有带 `outputKey`/`outputIndex` 的
桥接 `RptqQueryField` 行；布局元素、分组和排序继续绑定到这些稳定的字段身份。
仅布局的保存会保留已有的扩展行、定义摘要和 `madql-definition` 能力；兼容编辑会原子地重写经过验证的扩展行和规范文本摘要，同时保留存续的桥接/布局身份和能力。

`RptqQuery` 表的字段：

| 列 | 类型 | 说明 |
|---|---|---|
| `identifier` | INTEGER | 行键 |
| `cachedText` | TEXT | |
| `override` | INTEGER | |
| `overrideText` | TEXT | |
| `sqlSourceText` | TEXT | 最近一次成功应用的粘贴语句，按原样保存；否则为 NULL |
| `inDatabase_identifier` | INTEGER | 指向 `RptqDatabase` 的外键 |

这些列在修订版本 5 中保持不变：桥接行照旧使用它们。`sqlSourceText` 仍然是
粘贴 SQL 输入语句的来源记录，与存储的 MADQL 定义无关。

**Stage 3D 语言版本。** 修订 5 接受 `languageVersion` 1 或 2。版本 2 增加 `RptqMADQLQueryExtension`（集合运算符与操作数边）和 `RptqMADQLExpressionExtension`（标量函数与 `CAST` 元数据），仅版本 2 文档需要，并通过能力 `madql-extended` 声明；版本 1 文档没有扩展行；修订 5 写入器会为版本 1 将两个新扩展表创建为空表（旧读者容忍这些空表），并保留规范文本预期。声明版本 1 或缺少必需扩展表的版本 2 结构以 `MADStoreErrorInvalidMADQLDefinition` 失败，而不是部分打开。复合节点将操作数保存在查询扩展中，并让分支节点作为作用域子节点。
