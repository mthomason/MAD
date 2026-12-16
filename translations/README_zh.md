[English](../README.md) | **简体中文** | [日本語](README_ja.md) | [Português (Brasil)](README_pt-BR.md) | [Deutsch](README_de.md) | [Español](README_es.md)

# <a href="../StaticResources/Images/icons/document/Designer%20Icon@3x.png"><img src="../docs/assets/mad-designer-macos-icon-256.png" alt="MAD Designer 图标" width="44" height="44" align="absmiddle" /></a> MAD（Mobile Analytics Document，移动分析文档）

[![Linux 验证](https://github.com/mthomason/MAD/actions/workflows/linux.yml/badge.svg)](https://github.com/mthomason/MAD/actions/workflows/linux.yml) [![Windows 验证](https://github.com/mthomason/MAD/actions/workflows/windows.yml/badge.svg)](https://github.com/mthomason/MAD/actions/workflows/windows.yml) [![macOS 验证](https://github.com/mthomason/MAD/actions/workflows/macos.yml/badge.svg)](https://github.com/mthomason/MAD/actions/workflows/macos.yml)

[![MIT 许可证](https://img.shields.io/github/license/mthomason/MAD?label=%E8%AE%B8%E5%8F%AF%E8%AF%81)](../LICENSE) [![最新版本](https://img.shields.io/github/v/release/mthomason/MAD?label=%E6%9C%80%E6%96%B0%E7%89%88%E6%9C%AC)](https://github.com/mthomason/MAD/releases/latest)

**面向关系型报表的开放格式与可嵌入引擎——每一份报表都是一个可移植的查询图、一张物化的 SQLite 表和一套参数化布局，而组合报表把来自不同数据库的多份报表联接进一个文档。**

## MAD 是什么

一个 `.mad` 文件把报表的完整定义——数据库架构快照、关系查询图（表、连接、谓词、分组）以及带区布局树——保存在一个可移植容器中，并与它所展示的数据清晰分离。它不是静态打印件，也不是行数据转储：它是一个声明式文档，任何能够识别 `.mad` 的运行时都可以打开、检查、编译为 SQL、刷新并渲染它。该容器是一个 bzip2 tar 归档内带版本管理的 SQLite 存储，通常远小于 100 KB；打开它不需要任何 Apple 框架，也不需要报表服务器。

刷新时，引擎会根据文档的架构快照校验查询图，为目标数据库编译确定性 SQL，并把结果集一次性读入本地 SQLite 表（`MADDataTableFast`）。分组、排序键以及页眉/页脚聚合（`SUM`、`COUNT`、`AVG`、`MIN`、`MAX`）都在该表上分两趟计算，因此重新渲染和重新分页永远不会重新查询远程数据库——一部手机或一个小容器无需把数据集常驻内存，就能对十万行级别的报表进行分页。

一份**组合报表**把其他报表合并进一个文档。每个源都是一份完整的报表——查询、布局和数据行——以自己的凭据针对自己的数据库执行；结果在本地 SQLite 中联接各物化表。一个可移植的 `.mad` 文件可以横跨 MySQL、PostgreSQL、SQL Server 和 SQLite，而无需联邦服务器、无需共享数据仓库，也无需维护第二套 SQL 方言。组合功能已包含在适用于 macOS 和 Windows 的 MAD Designer 中；iOS 应用尚不能创作组合。

## 一分钟上手

* **macOS**（12.0+，Apple Silicon）——应用 0.8.0：`brew install --cask mthomason/tap/mad-designer`，或下载 [DMG](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.dmg) / [ZIP](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.zip)。直接下载的话，复制到 `/Applications` 后执行一次 `xattr -cr "/Applications/MAD Designer.app"`。参见 [macOS 指南](../docs/zh/macos.md)。
* **Windows**（10 1903+、11，64 位）——应用 0.8.0：下载 [ZIP](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-Windows-0.8.0.zip)。它未签名，因此 SmartScreen 会提示——选择“更多信息”→“仍要运行”。自包含；无需安装 .NET。参见 [Windows 指南](../docs/zh/windows.md)。
* **示例报表**——[MAD-Samples-0.8.0.zip](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Samples-0.8.0.zip)，或仓库中签入的 [`Samples/Reports/`](../Samples/README.md)。
* **Linux CLI**（amd64，Docker）——下载 [mad-linux-amd64.tar.gz](https://github.com/mthomason/MAD/releases/download/v0.8.0/mad-linux-amd64.tar.gz)，然后加载并运行镜像：

	```sh
	docker load -i mad-linux-amd64.tar.gz
	docker run --rm -v "$PWD:/docs:ro" mad-cli:0.8.0 mad inspect /docs/Samples/Reports/Chinook-Standard.mad
	```

在 MAD Designer 中打开 `Samples/Reports/Chinook-Standard.mad` 并按下 **Refresh**。SQLite 示例不需要数据库服务器，也不需要凭据。已发布的下载是应用 0.8.0 / 引擎 9.1 (r5164)。

**平台。** 应用运行于 macOS、Windows 和 iOS（iOS 正处于发布间隔期，将在 2027 年初回归）。无头引擎和 `mad` CLI 支持 Linux 和 Windows。在 macOS 上，`./Mac/build.sh --cli` 在 `Mac/build/mad-cli` 中构建原生 `mad`（macOS 12+，arm64），打包后的应用在 `MAD Designer.app/Contents/MacOS/mad` 携带同一个二进制；较早的 iOS 模拟器开发者构建（`CLI/build.sh`）保留用于依赖测试。

## 看看效果

适用于 macOS 的 MAD Designer：查询设计器和报表设计器。点击缩略图可查看完整尺寸的图片。

<table>
<tr>
<td><a href="../docs/assets/macos-native-mad-query-zh-CN.webp"><img src="../docs/assets/macos-native-mad-query-zh-CN.webp" width="250" alt="原生 macOS 应用中的 MAD Query 查询设计器"></a></td>
<td><a href="../docs/assets/macos-native-mad-designer-zh-CN.webp"><img src="../docs/assets/macos-native-mad-designer-zh-CN.webp" width="250" alt="原生 macOS 应用中的 MAD Designer 报表设计器"></a></td>
</tr>
</table>

**适用于 iOS 的 MAD Designer**——从选择数据源到在 MAD Viewer 中阅读完成的报表（28 秒）：

<a href="https://docs.everydayapps.com/assets/app-preview.mp4"><img src="../docs/assets/app-preview-poster.png" width="180" alt="MAD Designer for iOS 应用预览视频"></a>

**同一引擎在 Linux 上以无头方式运行**——通过 `mad` CLI 执行 `inspect`、`schema`、`query`、`refresh` 和 `export`，无需报表服务器：

<img src="../docs/assets/mad-cli-demo.gif" width="640" alt="mad CLI 正在检查、查询、刷新并导出一个 .mad 文档">

阅读[组合指南](../docs/zh/composition.md)，了解模型、工作流和当前限制。

## 基于它构建

引擎是一个嵌入接口：一个链接了 `MAD`、某个数据库驱动和 `MADSqlite3` 的应用，无需服务器参与即可获得关系型报表能力。`mad` CLI 就是穿上命令行的该引擎——`inspect`、`schema`、`query`、`refresh`、`export`、`write`，以及 `serve` JSON 协议。驱动和导出格式会自注册（`MADDatabaseDriverRegistry`、`MADReportExporterRegistry`），因此添加数据源或输出格式是写一个子类，而不是分叉；组合文档通过 `MADOperationRefreshComposed` 刷新，这与各应用使用的路径相同。十三个框架中有十二个不依赖 UIKit 并可无头构建，Linux 测试套件运行 132 个套件和 1,414 个测试。

从[开发者中心](../docs/zh/developers/)开始，然后阅读 [CLI 指南](../docs/zh/developers/cli.md)、[驱动编写教程](../docs/zh/tutorials/driver-authoring.md)和[数据对象设计](../docs/zh/developers/data-object.md)。

## 参与贡献

MAD 由一位维护者和一个开放的开发流程支撑；任何规模的贡献都欢迎。适合上手的领域：

* **文档**——一处更正、一个更清晰的示例，或一个翻译修正。
* **测试**——一个钉住真实缺陷的测试，并在修复前理解其失败。
* **一个导出器**——通过 `MADReportExporterRegistry` 添加一种新的输出格式。
* **一处驱动修复**——对现有 MySQL、SQL Server、PostgreSQL 或 SQLite 驱动的改进。全新驱动是一项更大的任务；[教程](../docs/zh/tutorials/driver-authoring.md)会带你完成。

寻找 [`good first issue`](https://github.com/mthomason/MAD/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22) 标签，在 [Discussions](https://github.com/mthomason/MAD/discussions) 中提问，并在第一个拉取请求之前阅读 [CONTRIBUTING.md](CONTRIBUTING_zh.md)。智能体请从 [AGENTS.md](../AGENTS.md) 和仓库技能开始：[`mad-verify`](../.claude/skills/mad-verify/SKILL.md) 把一项改动路由到能够因它而通过或失败的最廉价验证，而 [`mad-headless-port`](../.claude/skills/mad-headless-port/SKILL.md) 把源文件移植进无头引擎。其他仓库技能：[`mad-performance`](../.claude/skills/mad-performance/SKILL.md)、[`mad-pr-workflow`](../.claude/skills/mad-pr-workflow/SKILL.md) 和 [`mad-docs`](../.claude/skills/mad-docs/SKILL.md)。

## 支持与许可证

MAD 是自由软件并将保持自由，由一位维护者维护。如果它为你的团队节省了时间，请[赞助这项工作](https://github.com/sponsors/mthomason)——无论是否赞助，都谢谢你。

MIT——参见 [LICENSE](../LICENSE)。许可证覆盖软件；“MAD”“MAD Designer”和“MAD Viewer”这些名称、应用图标和其他产品美术资源，以及应用预览媒体，归作者所有且不在许可证范围内（参见 [NOTICE](../NOTICE)）。

文档站点是 <https://docs.everydayapps.com>。要了解本页省略的深度内容，请阅读 [`.mad` 规范](../docs/zh/README.md)、[架构记录](../docs/zh/developers/)、[Linux](../docs/zh/developers/build/linux.md) 和 [Windows](../docs/zh/developers/build/windows.md) 构建指南、[隐私政策](https://mad.everydayapps.com/privacy.html)以及[愿景](../docs/zh/vision.md)；[macOS](../docs/zh/macos.md) 和 [Windows](../docs/zh/windows.md) 应用指南已在上文链接。
