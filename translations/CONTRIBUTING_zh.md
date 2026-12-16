[English](../CONTRIBUTING.md) | **简体中文** | [日本語](CONTRIBUTING_ja.md) | [Português (Brasil)](CONTRIBUTING_pt-BR.md) | [Deutsch](CONTRIBUTING_de.md) | [Español](CONTRIBUTING_es.md)

# 为 MAD 做贡献

感谢你的到来。MAD（Mobile Analytics Document，移动分析文档）是一个面向关系型报表的开放格式与可嵌入引擎：`.mad` 文档、负责刷新和渲染它的引擎、MAD Designer 和 MAD Viewer 应用，以及 `mad` CLI。应用运行于 macOS、Windows 和 iOS（iOS 正处于发布间隔期，将在 2027 年初回归）；无头引擎和 CLI 运行于 Linux 和 Windows，在 macOS 上 `./Mac/build.sh --cli` 构建原生 `mad`（较早的 iOS 模拟器开发者构建 `CLI/build.sh` 保留用于依赖测试）。仓库由十三个框架组成——其中十二个既为 iOS 也为 macOS 构建，十二个在 Linux 和 Windows 上无头编译。

这由一位维护者和一个开放的开发流程支撑；任何规模的贡献都欢迎，评审是精确的，而最好的第一个改动是小改动。本页是入门指南，[`AGENTS.md`](../AGENTS.md) 是面向 AI 智能体的地图。

## 第一次改动之前

Fork 仓库，克隆你的 fork，并在改动任何东西之前先构建和测试，这样你才知道绿色是什么样子。共享的 DerivedData 路径不是可选项：各框架通过 `BUILT_PRODUCTS_DIR` 相互引用。

| 需求 | 用途 | 备注 |
| --- | --- | --- |
| 装有 Xcode 的 macOS | macOS 和 iOS 应用，以及 Apple 框架 | iOS 15+ 和原生 macOS 12.0+；Objective-C |
| Docker | 无头 Linux 构建 | 首次运行会从源码构建 libobjc2/GNUstep 工具链 |
| 可选：MySQL、SQL Server、PostgreSQL | 实时驱动测试套件 | 没有可达服务器时套件会跳过；[`DEVELOPER.md`](../docs/project/build/DEVELOPER.md) 提供了容器 |

```sh
# iOS — any framework's suite; pick a simulator by id from the list
xcrun simctl list devices available
xcodebuild test -workspace Reports.xcworkspace -scheme MADFoundation \
    -destination 'platform=iOS Simulator,id=<device-udid>' \
    -derivedDataPath ~/Library/Developer/Xcode/DerivedData/Reports-shared

# macOS — the app and its end-to-end smoke suite
./Mac/build.sh --smoke-test

# Linux — the headless engine: 132 suites, 1,414 tests
./Linux/build.sh
```

[`docs/project/build/DEVELOPER.md`](../docs/project/build/DEVELOPER.md) 有完整的命令矩阵、库构建和测试数据库设置。

## 选择一个初始任务

这里的一切都从绿色基线和有边界的改动开始。以下领域适合第一个拉取请求：

* **一处文档更正。** 一个错误的命令、一个过时的事实、一个失效的链接，或一个更清晰的示例。更正不会新增公共页面：文档有六种语言和 45 份公共文档——35 个站点页面，10 份根目录及文件夹文档（其中 4 份在仓库根目录）——而新增页面必须同时翻译成其他五种语言。
* **一个钉住已知缺陷的测试。** 一个指出缺陷的开放 issue 是等待被写下的见证：先让失败可复现，然后修复它。
* **一个小型导出器。** 通过 `MADReportExporterRegistry` 添加一种新的输出格式；注册表接受一个子类，而不是分叉。
* **一处有范围的现有驱动修复。** 对 MySQL、SQL Server、PostgreSQL 或 SQLite 驱动的一处更正或小幅改进。

全新的数据库驱动是一项高级贡献，而不是预期的第一个贡献：每个驱动都是自己的框架，有自己的 C 客户端库、实时测试服务器和无头源文件清单。[驱动编写教程](../docs/zh/tutorials/driver-authoring.md)会在你准备好时带你完成。

寻找 [`good first issue`](https://github.com/mthomason/MAD/labels/good%20first%20issue) 标签，如果范围不明确，在 [Discussions](https://github.com/mthomason/MAD/discussions) 中提问。要认领一个 issue，评论说明你要接手；该评论就是认领，没有单独的分配步骤。

## 测试先行规则

**先写失败的测试。** 这是项目的文化，不是建议：测试在代码存在之前就把行为固定下来，而修复就是让它变绿的那次改动。对于格式或数据工作，请对变更前的夹具做快照，而不是用新代码生成期望值——夹具是行为曾经真实的见证。

循环按顺序进行：

1. 添加一个失败的测试，说明你打算实现的行为。
2. 运行它；看着它因为正确的原因失败。
3. 实现，然后让它变绿。
4. 运行你改动所涉及的整个套件——受影响框架的 iOS 和 macOS 目标、应用改动的 macOS 冒烟套件，以及当无头构建会编译该文件时的 `./Linux/build.sh`（`Linux/cmake/*Sources.cmake`、`Windows/Engine/cmake/*Sources.cmake`）。每个提交都必须让每个套件保持绿色。

Linux 套件把已知的平台差异记录为 `NEED` 行，而不是静默跳过——新的 `NEED` 必须带有原因，而既未修复也未记录的差异就是一次失败的改动。

## 风格与 DCO

* 用制表符，不用空格。注释只在值得的地方出现，而不是到处都是。
* 新文件带有单行头部，`Copyright © 2012-2026 Michael Thomason.
  SPDX-License-Identifier: MIT`（源码用 `//`，脚本用 `#`）。
* 有意不用的代码在声明处用 clang 的 `unused` 属性标记——未标记的未使用警告意味着该代码是死代码。

贡献在 MIT 许可证下进行（参见 [`LICENSE`](../LICENSE)），并要求 DCO 签署而不是 CLA。每个提交必须以以下内容结尾：

    Signed-off-by: Name <email>

`git commit -s` 会添加它。添加该行即表示你依据 [developercertificate.org](https://developercertificate.org) 证明你编写了该改动或有权贡献它。DCO 检查会在每个拉取请求上运行。

## 拉取请求

在 `master` 之外的分支上工作，并针对 `master` 打开拉取请求。

* 每个 PR 只做一件事。保持提交可评审；项目历史是一份记录，而不是草稿纸。
* 填写 [PR 模板](../.github/PULL_REQUEST_TEMPLATE.md)——测试先行清单是给评审者看的，在属实时填写“不适用”是可以的。
* 展示测试证据：指出失败的测试，说明它证明了什么，并报告整个套件为绿色。触及无头构建的 PR 必须展示其自身分支上的 `./Linux/build.sh` 为绿色。
* 评审是精确的，维护者会评审每个 PR。小而专注的 diff 落地最快；请预期会有关于失败测试和范围的问题。

**合并即发布。** PR 合并到 `master` 后，一次成功的 `Linux verification` 运行会自动将运行时镜像公开发布到 `ghcr.io/mthomason/mad`，标签为 `latest` 和提交 SHA 的前 8 个字符，针对 `linux/amd64` 构建；如果 `Linux verification` 失败或 `master` 已越过该提交，发布会跳过，拉取请求从不发布。仓库是公开的，因此合并决策涵盖该发布。参见 [`docs/developers/cli.md`](../docs/developers/cli.md) §5.5 和 [`.github/workflows/linux.yml`](../.github/workflows/linux.yml)。

## 如果你是智能体

从 [`AGENTS.md`](../AGENTS.md) 开始。在声称一项改动完成之前，使用 [`mad-verify`](../.claude/skills/mad-verify/SKILL.md) 技能把它路由到实际可能失败的最廉价验证；当在十二个无头框架之一中添加、移动或删除源文件时，使用 [`mad-headless-port`](../.claude/skills/mad-headless-port/SKILL.md)。 对性能敏感的工作使用 [`mad-performance`](../.claude/skills/mad-performance/SKILL.md)，提交和 PR 使用 [`mad-pr-workflow`](../.claude/skills/mad-pr-workflow/SKILL.md)，文档和登记册使用 [`mad-docs`](../.claude/skills/mad-docs/SKILL.md)。

批准门槛适用：设计或架构变更、公共 API、文档或存储格式、新增或移除的功能和依赖，以及重写、重命名和删除，都要在分支推送之前向维护者说明并在聊天中获得批准。仓库是公开的；推送的分支对所有人可见。

## 帮助

[Discussions](https://github.com/mthomason/MAD/discussions) 是在你投入时间之前提出疑问、想法和“这在范围内吗？”的地方。缺陷和驱动提案属于 issue，使用 [`.github/ISSUE_TEMPLATE/`](../.github/ISSUE_TEMPLATE/) 下的模板。安全报告通过 [`SECURITY.md`](SECURITY_zh.md) 中的私密渠道进行，绝不要开公开 issue。

**维护者说明。** 发布标识（[`Versions.yml`](../Versions.yml)；目前是应用 0.8.0 / 引擎 9.1 (r5164)）、`docs/project/registers/` 下的缺陷与修复登记册，以及 `good first issue` 列表由维护者维护；贡献者提交 issue 并发送拉取请求。
