[English](../SECURITY.md) | **简体中文** | [日本語](SECURITY_ja.md) | [Português (Brasil)](SECURITY_pt-BR.md) | [Deutsch](SECURITY_de.md) | [Español](SECURITY_es.md)

# 安全政策

## 支持的版本

只有最新版本会获得安全修复。最新版本是 **0.8.0**；任何更早的版本都不受支持，用户应升级。

| 版本 | 支持 |
|---|---|
| 0.8.0（最新版本） | :white_check_mark: |
| 更早的所有版本 | :x: |

## 范围

* 引擎及其框架：`.mad` 读取器和写入器、查询编译器和组合、渲染器、四个数据库驱动（MySQL、SQL Server、PostgreSQL 和 SQLite）以及 `mad` CLI。
* 应用，MAD Designer 和 MAD Viewer，在 macOS、Windows 和 iOS 上，针对可从文档或连接触达的部分：文档解析、凭据存储、组合，以及任何以服务器应答或文件作为输入的部分。
* Linux 和 Windows 上的无头引擎和 CLI。

请记住信任模型：`.mad` 文档包含一个查询，打开它就等于选择运行一份报表——该格式是定义，不是沙箱代码，文档内的任何代码都不会被执行。

## 报告漏洞

**不要开公开 issue。** 请通过 GitHub 的 **Report a vulnerability** 流程（**Security → Advisories → Report a vulnerability**）私下报告。它会保密报告，并在修复落地时发布致谢你的公告。

如果可能，请包括：受影响的组件和版本、最小复现器或触发它的文档/查询，以及你预期的影响。你会在一周内收到确认，并尽快收到修复或书面评估。

## 期望

没有漏洞赏金。项目是单人维护者的努力；你得到的是快速、带致谢的修复和书面公告。默认遵循负责任的披露（报告在修复发布前保持私密），公告会列出希望被点名的报告者。

## 已知且接受的权衡

这些是设计决策，不是可报告的缺陷——它们记录在规范和缺陷登记册中，更改它们是产品决策：

* 发布容器带有 8 字节的 `MADFILE\0` 魔数，因此读取器可以通过内容验证它，但在魔数之前写入的文档（v0）没有文件头，读取器会回退到它们。“无魔数”风险（[`docs/06-hazards.md`](../docs/zh/06-hazards.md) 中的 H1）描述了那段 v0 历史；[`docs/README.md`](../docs/zh/README.md) 中的格式状态说明记录了该历史以及规范性的 v1 目标，而完整的规范重写仍是单独的任务。
* 渲染缓存以文件名和页面大小而不是内容为键（[`docs/05-companion-files.md`](../docs/zh/05-companion-files.md) §5.3），因此以相同名称编辑文档可能会提供过期页面，直到缓存文件被删除。
* 测试套件的数据库凭据在 [`docs/project/build/DEVELOPER.md`](../docs/project/build/DEVELOPER.md) 中是本地 Docker 的一次性凭据，不是生产秘密。
