---
layout: default
title: 文档
description: >-
  面向关系型报表的开放格式与可嵌入引擎——适用于原生 macOS（AppKit）、Windows 与 iOS 的 MAD Designer 和 MAD Viewer、面向 Linux 与 Windows 的无头 mad CLI，以及开放的 .mad 规范。
image: /assets/og-card.png
lang: zh-CN
---

<div class="home-hero">
<h1>面向关系型报表的开放格式与可嵌入引擎</h1>
<p>每一份报表都是一个可移植的查询图、一张物化的 SQLite 表和一套参数化布局。</p>
</div>

MAD 是一个用于即席查询、报表与设计的嵌入式关系型报表平台：适用于 macOS（原生 `AppKit`）、Windows 和 iOS 的 **MAD Designer** 与 **MAD Viewer** 应用，适用于 Linux 和 Windows 的无头引擎与 `mad` CLI，以及开放的 `.mad` 文档格式。一个 `.mad` 文件把报表的完整定义——数据库架构快照、查询图（表、连接、谓词、分组）以及各元素的带区布局——保存在不到 100 KB 的体积内，并与它在刷新时生成的物化 SQLite 表（`.maddb` + `.mdcache`）清晰分离。一份**组合报表**把多份报表——每份都保留自己的查询、布局和数据——合并到一个文档中，联接 MySQL、PostgreSQL、SQL Server 和 SQLite，而无需联邦服务器。

代码位于 [github.com/mthomason/MAD](https://github.com/mthomason/MAD)，采用 MIT 许可证；项目名称与应用美术资源不在该许可证的覆盖范围内（参见 [NOTICE](https://github.com/mthomason/MAD/blob/master/NOTICE)）。

**平台。** 应用运行于 macOS、Windows 和 iOS（iOS 正处于发布间隔期，将在 2027 年初回归）。无头引擎和 `mad` CLI 支持 Linux 和 Windows。在 macOS 上，`./Mac/build.sh --cli` 在 `Mac/build/mad-cli` 中构建原生 `mad`（macOS 12+，arm64），打包后的应用在 `MAD Designer.app/Contents/MacOS/mad` 携带同一个二进制；较早的 iOS 模拟器开发者构建（`CLI/build.sh`）保留用于依赖测试。

## 一分钟上手

* **macOS**（12.0+，Apple Silicon）——`brew install --cask mthomason/tap/mad-designer`，或下载 [DMG]({{ site.data.versions.release_base_url }}/MAD-Designer-macOS.dmg) / [ZIP]({{ site.data.versions.release_base_url }}/MAD-Designer-macOS.zip)。直接下载的话，复制到 `/Applications` 后执行一次 `xattr -cr "/Applications/MAD Designer.app"`。参见 [macOS 指南](macos.html)。
* **Windows**（10 1903+、11，64 位）——下载 [ZIP]({{ site.data.versions.release_base_url }}/MAD-Designer-Windows-{{ site.data.versions.release_tag | remove_first: "v" }}.zip)。它未签名，因此 SmartScreen 会提示：选择“更多信息”→“仍要运行”。自包含；无需安装 .NET。参见 [Windows 指南](windows.html)。
* **Linux CLI**（amd64，Docker）——下载 [mad-linux-amd64.tar.gz]({{ site.data.versions.release_base_url }}/mad-linux-amd64.tar.gz)，然后加载并运行镜像：

  ```sh
  docker load -i mad-linux-amd64.tar.gz
  docker run --rm -v "$PWD:/docs:ro" mad-cli:{{ site.data.versions.release_tag | remove_first: "v" }} mad inspect /docs/Samples/Reports/Chinook-Standard.mad
  ```

* **示例报表**——在 MAD Designer 中打开 [`Samples/Reports/Chinook-Standard.mad`](https://github.com/mthomason/MAD/tree/master/Samples/Reports) 并按下 **Refresh**。SQLite 示例不需要数据库服务器，也不需要凭据。

已发布的版本是应用 {{ site.data.versions.release_tag | remove_first: "v" }} / 引擎 {{ site.data.versions.engine_version }} ({{ site.data.versions.engine_revision }})。

**语言。** 应用界面提供英语、简体中文、日语、巴西葡萄牙语、德语和拉丁美洲西班牙语。翻译由机器辅助完成，可能包含错误；请在 <https://github.com/mthomason/MAD/issues> 报告。

## 帮助 MAD 成长

<div class="cta">
<p><strong>MAD 今天就能用。</strong>如果它能在你的技术栈中占有一席之地，在 GitHub 上加一颗星能帮助更多开发者发现它，也为下一个版本的开发争取支持。用一个你熟悉的数据库试一试；如果遇到阻碍，请告诉我们。这些反馈会决定接下来的方向。</p>
<p class="cta-actions"><a class="cta-primary" href="https://github.com/mthomason/MAD"><span aria-hidden="true">⭐️</span> 为仓库加星</a><a class="cta-secondary" href="https://mad.everydayapps.com/">试用 MAD Designer</a><a class="cta-link" href="https://github.com/mthomason/MAD/issues">报告问题</a></p>
</div>

## 看看效果

适用于 macOS 的 MAD Designer：查询设计器和报表设计器。点击缩略图可查看完整尺寸的图片。

<div class="shot-grid shot-grid--two">
<figure class="shot-card">
<a href="../assets/macos-native-mad-query-zh-CN.webp"><img src="../assets/macos-native-mad-query-zh-CN.webp" width="250" height="150" alt="原生 macOS 应用中的 MAD Query 查询设计器"></a>
<figcaption>macOS — 查询设计器</figcaption>
</figure>
<figure class="shot-card">
<a href="../assets/macos-native-mad-designer-zh-CN.webp"><img src="../assets/macos-native-mad-designer-zh-CN.webp" width="250" height="150" alt="原生 macOS 应用中的 MAD Designer 报表设计器"></a>
<figcaption>macOS — 报表设计器</figcaption>
</figure>
</div>

阅读[组合指南](composition.html)，了解模型、工作流和当前限制。

**适用于 iOS 的 MAD Designer**，从选择数据源到在 MAD Viewer 中阅读完成的报表：

<video controls playsinline preload="metadata" width="220"
  poster="../assets/app-preview-poster.png">
  <source src="../assets/app-preview.mp4" type="video/mp4">
  你的浏览器不支持 video 元素；<a href="../assets/app-preview.mp4">应用预览</a>是一个普通 MP4 文件。
</video>

**同一引擎在 Linux 上以无头方式运行**：此处展示通过 `mad` CLI 执行 `inspect`、`schema`、`query`、`refresh` 和 `export`，无需数据库服务器，也无需凭据：

<img src="../assets/mad-cli-demo.gif" width="640" alt="mad CLI 正在检查、查询、刷新并导出一个 .mad 文档">

录像中[导出的报表](../assets/london.html)是纯 HTML，可在任意浏览器中打开。

## 基于它构建

引擎是一个嵌入接口：一个链接了 `MAD` 框架、某个数据库驱动（`MADMySQL`、`MADPostgres`、`MADTdsClient` 或内置的 SQLite 驱动）以及用于本地行缓存的 `MADSqlite3` 的应用，无需服务器参与即可获得关系型报表能力。`mad` CLI 就是穿上命令行的该引擎——`inspect`、`schema`、`query`、`refresh`、`export`、`write`，以及 `serve` JSON 协议。稳定版 v0.8.0 拥有原有的八个命令（`inspect`、`schema`、`query`、`refresh`、`export`、`write`、`serve`、`version`）；尚未发布的当前 `master` 还增加了发现命令、带有现代修订版本 5 文档持久化和类型化参数的独立 MADQL（`run`/`check`/`plan`、`madql save|emit|apply`、`check --for-save`、`refresh`/`export --param/--params`）以及剩余的旧版 `MADQL 1;` 编辑边界，还有 Stage 2 编写（`create`、`layout`、`labels`、`sources`、`compose`、`diff`）。驱动和导出格式会自注册（`MADDatabaseDriverRegistry`、`MADReportExporterRegistry`），因此添加数据源或输出格式是写一个子类，而不是分叉；组合文档通过 `MADOperationRefreshComposed` 刷新，这与各应用使用的路径相同。十三个框架中有十二个不依赖 UIKit 并可无头构建，Linux 套件在 Docker 中以无头方式运行。

从[开发者中心](developers/)开始，了解嵌入接口和[构建与验证](developers/)命令，然后阅读 [CLI 指南](developers/cli.html)、[驱动编写教程](tutorials/driver-authoring.html)和[数据对象设计](developers/data-object.html)。仓库 [README](https://github.com/mthomason/MAD/blob/master/translations/README_zh.md) 载有一分钟快速开始，而 [`mad-action`](https://github.com/mthomason/mad-action) 在 GitHub Actions 中运行签入的 `.mad`。

## 参与贡献

MAD 由一位维护者和一个开放的开发流程支撑；任何规模的贡献都欢迎。适合上手的领域：

* **文档**——一处更正、一个更清晰的示例，或一个翻译修正。
* **测试**——一个钉住真实缺陷的测试，并在修复前理解其失败。
* **一个导出器**——通过 `MADReportExporterRegistry` 添加一种新的输出格式。
* **一处驱动修复**——对现有 MySQL、SQL Server、PostgreSQL 或 SQLite 驱动的改进。全新驱动是一项更大的任务；[教程](tutorials/driver-authoring.html)会带你完成。

寻找 [`good first issue`](https://github.com/mthomason/MAD/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22) 标签，在 [Discussions](https://github.com/mthomason/MAD/discussions) 中提问，并在第一个拉取请求之前阅读 [CONTRIBUTING.md](https://github.com/mthomason/MAD/blob/master/CONTRIBUTING.md)。

## 面向智能体

AI 智能体应从 [AGENTS.md](https://github.com/mthomason/MAD/blob/master/AGENTS.md) 和仓库技能开始：[`mad-verify`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-verify/SKILL.md) 为一项改动选择能够因它而通过或失败的最廉价验证，而 [`mad-headless-port`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-headless-port/SKILL.md) 把源文件移植进无头引擎。适合上手的任务就是上面的人类领域：一处文档更正、一个钉住缺陷的测试，或一个小型导出器。其他仓库技能：[`mad-performance`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-performance/SKILL.md)、[`mad-pr-workflow`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-pr-workflow/SKILL.md) 和 [`mad-docs`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-docs/SKILL.md)。

## 为什么选择 MAD

* **通过契约实现互操作。** 一个 `.mad` 文件把架构契约、查询 AST 和呈现布局打包成一个可检查、可 diff 的产物，在 Apple、Windows 和 Linux 上生成逐字节一致的 SQL 和导出结果。
* **自研，而非拼装。** SQL 生成、SQL 解析器、数据表引擎、存储、布局模型和渲染器都是十三个框架中自研的 Objective-C 代码。第三方代码严格限于通信链路——MariaDB Connector/C、FreeTDS、`libpq`、SQLite——以及用于条形码的 `libarchive`/`bzip2` 和 `zint`。
* **移动优先、可嵌入且可移植。** 一次刷新会把结果集一次性读入 SQLite 行缓存（`MADDataTableFast`），并在其中计算分组和聚合，因此分页渲染在手机上依然很快；十三个框架中有十二个不依赖 UIKit，并在 Docker 中的 Linux 上运行其套件。

## `.mad` 格式

先阅读[规范简介](README.html)，或直接跳到某一章：

[文档是什么](01-document.html) ·
[容器](02-container.html) ·
[存储](03-store.html) ·
[读取与写入](04-reading-writing.html) ·
[伴随文件](05-companion-files.html) ·
[风险](06-hazards.html) ·
[规范性 `v1`](07-normative.html) ·
[开放问题](08-open-questions.html) ·
[验证](09-verification.html)

## 方向

[愿景](vision.html)——从报表到可组合的数据对象，到本地物化的多源查询，到嵌入式与无头引擎，到超越纸面范式的呈现，以及由 AI 编写、可编辑的文档。

---

构建于该引擎之上的报表设计器 **MAD Designer** 应用有自己的站点：[mad.everydayapps.com](https://mad.everydayapps.com/)。
