---
layout: default
title: 开发者
description: "嵌入 MAD 引擎、使用 mad CLI、添加驱动或导出格式、构建无头引擎，并理解 .mad 格式。"
lang: zh-CN
---

# 开发者

MAD 是一个嵌入式关系型报表引擎：一份可移植的 `.mad` 文档、一个第一方 Objective-C 引擎，以及一个在 Linux 和 Windows 上以无头方式、在 macOS 上以原生方式运行同一引擎的 `mad` 命令行工具。这些页面按你想做的事情来组织。

**参与贡献？** 阅读
[`CONTRIBUTING.md`](https://github.com/mthomason/MAD/blob/master/CONTRIBUTING.md)
了解前置条件、绿色基线和初始任务领域。**AI 智能体？** 从
[`AGENTS.md`](https://github.com/mthomason/MAD/blob/master/AGENTS.md) 和
[`.claude/skills/`](https://github.com/mthomason/MAD/tree/master/.claude/skills)
下的仓库技能开始：
[`mad-verify`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-verify/SKILL.md)、
[`mad-headless-port`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-headless-port/SKILL.md)、
[`mad-performance`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-performance/SKILL.md)、
[`mad-pr-workflow`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-pr-workflow/SKILL.md) 和
[`mad-docs`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-docs/SKILL.md)。

## 嵌入引擎

一个链接了 `MAD` 框架、某个数据库驱动（`MADMySQL`、`MADPostgres`、`MADTdsClient` 或 `MADSqlite3` 中的 SQLite 驱动）以及用于本地行缓存的 `MADSqlite3` 的应用，无需服务器参与即可获得关系型报表能力。打开一份文档，通过共享的操作链刷新它，并通过格式注册表导出它：

```objc
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADOperationRefreshInitalizeMainDataTable.h>
#import <MAD/MADOperationRefreshInitialize.h>
#import <MAD/MADOperationRefresh.h>
#import <MAD/MADReportExporterRegistry.h>
#import <MAD/MADReportExporting.h>
#import <MADFoundation/MADOperationQueue.h>

NSError *error = nil;
id <MADDocumentDataProtocol> document =
	[MADHeadlessDocument documentWithContentsOfURL: url error: &error];
if (document == nil) { /* report error */ }

MADOperationQueue *queue = [[MADOperationQueue alloc] init];
queue.maxConcurrentOperationCount = 1;

MADOperationRefreshInitializeMainDataTable *initializeTable =
	[[MADOperationRefreshInitializeMainDataTable alloc] initWithDocument: document];
MADOperationRefreshInitialize *initialize =
	[[MADOperationRefreshInitialize alloc] initWithDocument: document];
MADOperationRefresh *refresh = [[MADOperationRefresh alloc] initWithDocument: document];

[initialize addDependency: initializeTable];
[refresh addDependency: initializeTable];
[refresh addDependency: initialize];

[queue addOperation: initializeTable];
[queue addOperation: initialize];
[queue addOperation: refresh];

// The operations are asynchronous; turn the run loop until they finish, as the CLI does.
while (queue.operationCount > 0) {
	@autoreleasepool {
		[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode
								 beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
	}
}
if (refresh.errors.count > 0) { /* report refresh.errors.firstObject */ }

Class <MADReportExporting> exporterClass =
	[MADReportExporterRegistry exporterClassForFormat: @"html"];
id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
[exporter exportDocument: document
				   toURL: outURL
				 options: MADReportExportOptionsNone
				   error: &error];
```

这就是 CLI 自己的路径：
[`CLI/Source/MADCLIDocument.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIDocument.m)
构建了完全相同的链，而
[`CLI/Source/Commands/MADCLIReportCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIReportCommands.m)
按名称查找导出器，而不是指定某个类（`MADCLIExportCommand`）。源需要凭据的文档会添加一个采用
`MADOperationHoldsCredentialsProtocol` 的操作，作为刷新操作的依赖，
就像 CLI 的 `MADCLICredentialsOperation` 那样。组合文档采用
`MADOperationRefreshComposed`；`+[MADOperationRefresh documentUsesComposedRefresh:]`
是判断方法。

## 驱动 CLI

[`mad` 命令行工具](cli.html)是带动词的同一引擎。当前 master 交付 Stage 2 和 Stage 3C：
发现与自动化（`help`、`version`、`capabilities`、`contract`、`completion`、`doctor`、
`formats`、`locales`）；MADQL（`run`/`check`/`plan` 与 `madql` 别名，通过
`madql save`/`emit`/`apply` 和 `check --for-save` 实现修订版本 5 的现代候选 2 文档持久化，
独立和文档 `refresh`/`export` 的类型化参数，以及剩余的旧版 `MADQL 1;` 编辑边界）；
报表命令（`inspect`、`schema`、`describe`、`query`、`validate`、`refresh`、`result`、
`export`、`write`）；`credentials` 家族；创作命令（`create`、`layout ...`、`labels ...`、
`sources ...`、`compose ...`、`diff`）；`demo`；以及 `serve` JSON 协议。CLI 在 macOS
（`./Mac/build.sh --cli`）、Linux（运行时镜像）和 Windows（`mad.exe`）上原生构建。
[首次运行教程](../tutorials/cli-first-run.html)从 `mad demo` 走过双源联接、报表刷新、
固定导出和服务映射。

最新稳定版本 `v0.8.0` 早于这些 Stage 1/2/3C CLI 新增内容和 MADQL；它交付最初的八命令
CLI 和 `serve` 组合协议。设计记录、里程碑状态、剩余的 Stage 3 工作（`job`、`shell`、
`mcp`）以及提议的平台适配器见 [`mad` 命令接口（设计记录）](cli-spec.html)。

## 添加驱动

一个数据库驱动是两个类：一个返回架构和数据行的 `MADDatabase` 子类，
以及一个遵循 `MADDatabaseDriver` 并在 `+load` 中向
`MADDatabaseDriverRegistry` 注册的 `MADDatabaseConnection` 子类，因此
引擎无需分叉即可按类型构建它。[驱动编写教程](../tutorials/driver-authoring.html)
从头到尾走完第一个驱动。实时套件（`MADMySQLLiveTests`、
`MADTdsClientLiveTests`、`MADPostgresLiveTests`）在没有可达服务器时会跳过，
因此框架套件在没有服务器时仍保持绿色。

## 添加导出格式

一个导出格式遵循 `MADReportExporting`，并在 `+load` 中向
`MADReportExporterRegistry` 注册自身；CLI 通过 `--format`
名称请求它，其他一切不变。该协议提供格式名称、
描述、文件扩展名、输出路径要求，以及一个面向构建可能不具备的机制的
`+isAvailable` 闸门。[CLI 指南](cli.html)记录了导出接缝
（`MADReportExporterRegistry`）。

## 添加元素

一个文档元素是存储在可移植存储中、通过 `RptqDocumentElementFactory` 生成的
`RptqDocumentElement` 子类；渲染部分把它绘制为
`MADPrintPageElement`，而设计器需要为它提供一个视图。添加一个元素会
触及文档模型、设计器和渲染器，因此这是一项高级任务
而不是第一个贡献。阅读
[数据对象设计](data-object.html)了解布局在契约中的位置，
以及 [MADDataTable 架构](architecture/data-table.html)
了解数据行如何到达那里。

## 构建与验证

Apple 套件针对一个共享的派生数据路径运行（各框架
通过 `BUILT_PRODUCTS_DIR` 相互引用）；按设备 id 选择模拟器：

```sh
xcrun simctl list devices available
xcodebuild test -workspace Reports.xcworkspace -scheme MADFoundation \
	-destination 'platform=iOS Simulator,id=<device-udid>' \
	-derivedDataPath ~/Library/Developer/Xcode/DerivedData/Reports-shared
```

无头引擎有自己的构建：

* [在 Linux 上构建引擎](build/linux.html)——`./Linux/build.sh`、Docker
  镜像、十二个无头框架及其套件。
* [在 Windows 上构建引擎](build/windows.html)——锁定版本的 Clang 和
  GNUstep 工具链以及 `Windows/Engine/build.ps1`。
* [可移植性与原生 macOS 应用](build/macos.html)——框架审计和
  `AppKit` 架构；`./Mac/build.sh --smoke-test` 会构建并对应用进行冒烟测试。
* [Compressor 静态库构建](build/libraries.html)——第三方
  C 库以及 Xcode 如何访问它们。
* [无头 PDF 写出器](build/pdf.html)——Cairo、FreeType 和确定性导出。
* 应用：[适用于 macOS 的 MAD Designer](../macos.html) 和
  [适用于 Windows 的 MAD Designer](../windows.html)。仓库 README 载有
  [Linux](https://github.com/mthomason/MAD/blob/master/Linux/README.md)、
  [macOS](https://github.com/mthomason/MAD/blob/master/Mac/README.md) 和
  [Windows](https://github.com/mthomason/MAD/blob/master/Windows/README.md) 的构建与布局细节。

## 理解格式

* [`.mad` 格式规范](../README.html)——文档是什么、容器、
  存储、风险以及规范性的 `v1` 目标。
* [数据对象](data-object.html)——把报表的定义、架构和
  结果集作为同一个契约，以及组合如何实现它。
* [多源报表](multi-source.html)——把报表当作表、为
  任何返回表的来源提供驱动，以及同一文档内的组合。
* [数据源、连接与凭据](data-sources.html)——源存储什么、
  每个驱动如何读取它，以及凭据来自哪里。
* [将 SQL 粘贴到查询设计器](sql-entry.html)——支持的子集、
  解析器和应用路径。
* [MADQL](madql-spec.html)——已实现的独立与修订版本 5 文档查询配置：语法、类型化参数、持久化、规范输出、保留布局的 apply，以及剩余的旧版 `MADQL 1;` 边界；稳定版本 `v0.8.0` 早于 MADQL。
* [MADDataTable 架构](architecture/data-table.html)——横跨各框架的数据表
  类簇。
* [MADModel 层](architecture/model-layer.html)——基于 `Rptq` 实体的文档读模型。
* [MADArrayCaching](architecture/array-caching.html)——渲染缓存的磁盘支撑数组。
* [组合报表](../composition.html)和[愿景](../vision.html)——
  把报表作为可组合的数据源，并在本地物化。

## 参与贡献

MAD 由一位维护者和一个开放的开发流程支撑。适合上手的领域是
一处文档更正、一个钉住真实缺陷的测试、一个小型导出器，或对现有驱动的一处有范围
修复；新驱动或新元素是高级任务。阅读
[`CONTRIBUTING.md`](https://github.com/mthomason/MAD/blob/master/CONTRIBUTING.md)
了解前置条件、测试先行规则、DCO 签署，以及无头源文件变更时的 Linux 闸门，
寻找
[`good first issue`](https://github.com/mthomason/MAD/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22)
标签，并在 [Discussions](https://github.com/mthomason/MAD/discussions) 中提问。
[卫星仓库](satellites.html)记录了 `mad-action` 和容器镜像如何从本仓库发布。

## 面向智能体

AI 智能体应从
[`AGENTS.md`](https://github.com/mthomason/MAD/blob/master/AGENTS.md)（仓库地图和批准门槛）开始。它的技能是
[`mad-verify`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-verify/SKILL.md)，
它把一项改动路由到能够因它而通过或失败的最廉价验证；
[`mad-headless-port`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-headless-port/SKILL.md)，
它把源文件移植进无头引擎；
[`mad-performance`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-performance/SKILL.md)，
它保护经测量的性能；
[`mad-pr-workflow`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-pr-workflow/SKILL.md)，
它涵盖 PR 生命周期和证据；以及
[`mad-docs`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-docs/SKILL.md)，
它维护文档、本地化与登记册。第一批任务与人类领域相同：
一处文档更正、一个钉住缺陷的测试，或一个小型导出器。
