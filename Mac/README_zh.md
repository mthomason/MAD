[English](README.md) | **简体中文** | [日本語](README_ja.md) | [Português (Brasil)](README_pt-BR.md) | [Deutsch](README_de.md) | [Español](README_es.md)

# <a href="../StaticResources/Images/icons/document/Designer%20Icon@3x.png"><img src="../docs/assets/mad-designer-macos-icon-256.png" alt="MAD Designer 图标" width="44" height="44" align="absmiddle" /></a> Mac —— 原生 macOS（`AppKit`）应用

`Mac/` 包含 **MAD Designer** 的原生 macOS 前端（`AppKit`、`macosx` SDK、`MACOSX_DEPLOYMENT_TARGET = 12.0`），它构建在十二个多平台 MAD 框架（`MADFoundation`、`MADDataStructures`、`MADCocoaExtensions`、`MADFileManager`、`MADAPI`、`MADSqlite3`、`MADTds`、`MADTdsClient`、`MADMySQL`、`MADPostgres`、`MADBarcodes` 和 `MAD`）以及由 `Compressor` 构建的十个通用（`arm64` + `x86_64`）静态 C 库之上。

面向用户的工作区概览和截图参见 [`docs/macos.md`](../docs/zh/macos.md)。逐框架的可移植性审计和架构记录参见 [`docs/developers/build/macos.md`](../docs/zh/project/MAD_MACOS.md)。

## 安装预构建发布版

```sh
brew install --cask mthomason/tap/mad-designer
```

或者从 [`v0.8.0` 发布页](https://github.com/mthomason/MAD/releases/tag/v0.8.0) 直接下载 [**MAD-Designer-macOS.dmg**](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.dmg) / [**MAD-Designer-macOS.zip**](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.zip)。

本版本：**应用 0.8.0 / 引擎 9.1 (r5164)**。

## 从源码构建与运行

```sh
./Mac/build.sh                     # build 12 macOS frameworks + Mac/build/MAD Designer.app
./Mac/build.sh --no-frameworks     # rebuild only MAD Designer.app (fast iteration)
./Mac/build.sh --smoke-test        # build and run the end-to-end macOS smoke suite
./Mac/build.sh --package           # create Mac/build/MAD-Designer-macOS.zip and .dmg
```

你也可以直接在 Xcode 中构建、运行和调试该应用：打开 `Reports.xcworkspace`，选择 **`MAD Designer Mac`** 共享方案，并选择 **My Mac** 作为目标。

## 命令行工具

`./Mac/build.sh --cli` 从 Linux 和 Windows 构建所编译的同一个 `CLI/Source` 源码树构建原生 `mad`，链接十二个 `macosx` 框架并使用 `MADHeadlessDocument`。默认构建还会先构建框架；添加 `--no-frameworks` 可复用派生数据产品中已有的框架。

输出位于 `Mac/build/mad-cli/`：

* `mad` —— 可执行文件，带 `-rpath @executable_path/Frameworks`；
* `Frameworks/` —— 该二进制链接的十二个框架包；
* `MADBuildInfo.plist` —— `mad version` 报告的生成标识；
* `Resources/Messages.json` —— 英文消息注册表和五种翻译。

使用 `--install-cli DIR` 把它安装到一个前缀下：

```sh
./Mac/build.sh --cli --install-cli "$HOME/.local"
"$HOME/.local/bin/mad" version
```

安装会写出 `DIR/bin/mad` 和 `DIR/bin/MADBuildInfo.plist`、`DIR/lib/mad/Frameworks` 以及 `DIR/share/mad/messages/Messages.json`；`DIR/bin/Frameworks` 是指向库目录的相对符号链接，因此二进制无需环境变量即可从前缀运行。

由 `--smoke-test` 或 `--package` 构建的应用包也在 `MAD Designer.app/Contents/MacOS/mad` 携带命令行工具，消息目录位于 `Contents/Resources/Messages.json`，其标识位于 `Contents/MacOS/MADBuildInfo.plist`。应用和终端安装使用同一批 CLI 源码和同样捆绑的框架。

三个测试脚本覆盖 CLI。它们不需要模拟器，也不需要数据库服务器：

```sh
CLI/Tests/run-cli-tests.sh            # Stage 1 process checks against Mac/build/mad-cli/mad
CLI/Tests/run-output-tests.sh         # table and row-writer tests
CLI/Tests/run-localization-tests.sh   # locale selection and the message registry
```

`run-cli-tests.sh` 接受可选的 `mad` 路径，或 `MAD_BIN`；它把 `MAD_CLI_MESSAGES` 设为 `CLI/Resources/Messages.json`，除非该变量已设置，而 `MAD_TEST_DOC` 选择它复制并刷新的文档（默认是签入的 `Samples/Reports/Chinook-Standard.mad`）。

## 布局

* `Mac/Source/` —— `AppKit` 应用、`NSDocument` 架构，以及三个工作区：
  * `MADMacAppDelegate.{h,m}` —— 应用生命周期、驱动/转换器注册，以及主菜单栏（`MAD Designer`、`File`、`Edit`、`View`、`Report`、`Window`、`Help`）。
  * `MADMacAboutWindowController.{h,m}` —— 原生的 **About MAD Designer** 窗口，将引擎版本（`MADMeta.plist`）和 macOS 应用程序版本（`CFBundleShortVersionString`）显示为两个独立的值，并提供 `Overview`、`License & Notice`，以及带组件侧边栏和随附第三方许可证文本的 `Acknowledgements`。
  * `MADMacDocumentController.{h,m}` —— `NSDocumentController` 子类，配置标准打开面板，带 `.mad` `UTType` 过滤器（`com.everydayapps.productivity.mad` 和 `com.thomason.report.mad`）以及主 **New Document** 按钮。
  * `MADMacDocument.{h,m}` —— 对 `MADHeadlessDocument`、`MADDesignerLayout`（`NSUndoManager`）、`MADSectionsLayout`、异步刷新（`MADOperationQueue`）和导出的 `NSDocument` 封装。
  * `MADMacWindowController.{h,m}` —— 主文档窗口，带有居中的 **Workspace** 分段控件（`MAD Query`、`MAD Designer`、`MAD Viewer`）。
  * `MADMacConnectionWindowController.{h,m}` —— 数据库连接和架构导入助手，支持 SQLite、MySQL、Microsoft SQL Server 和 PostgreSQL，使用 `MADKeyChain` 存储凭据。
  * `MADMacQueryViewController.{h,m}` —— **MAD Query** 工作区，包含可视化表/连接画布（`MADMacQueryCanvasView`、`MADMacQueryTableCardView`、`MADMacQueryLinksOverlayView`）、过滤/分组弹出框，以及全宽 SQL 查询编辑器（`MADSQLParser` / `MADSQLQueryCompiler`）。
  * `MADMacDesignerViewController.{h,m}` & `MADMacDesignerCanvasView.{h,m}` —— **MAD Designer** 工作区，包含元素面板、交互式页面与节区缩略图（`MADMacDesignerMinimapView`）、报表带区大纲、查询字段拖放源、可缩放/带标尺的设计画布，以及双卡片式右侧检查器。
  * `MADMacViewerViewController.{h,m}` —— **MAD Viewer** 工作区，包含纸张大小选择（`MTPaper`）、刷新、缩放/页面导航、带框的 `PDFView` 渲染、状态栏、`NSPrintOperation` 打印，以及 7 种格式导出（`PDF`、`HTML`、`HTML Flow`、`CSV`、`JSON`、`JSON Report`、`Plain Text`）。
* `Mac/Resources/Info.plist` —— 捆绑包元数据以及 `.mad` 文档类型/UTI 声明。
* `Mac/Tests/MADMacSmokeTest.m` —— 端到端验证可执行文件，覆盖捆绑包结构、架构导入、可视化查询设计、SQL 输入、设计器画布/缩略图/检查器的变更、撤销/重做、数据刷新，以及全部七种导出格式。
