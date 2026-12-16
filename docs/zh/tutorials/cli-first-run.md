---
layout: default
title: "使用 `mad` 命令行的首次运行"
description: "构建或安装 `mad`，运行离线双源 demo，读取并导出结果，固定一个报表代，并使用服务映射。"
lang: zh-CN
---

# 使用 `mad` 命令行的首次运行

本教程使用当前 `master` 分支上 `mad` 二进制的 Stage 1 接口面（Stage 2 编写也已在 `master` 上实现但尚未发布；最新稳定版本 v0.8.0 早于两者），带你从构建走到一条可用的查询、一份刷新后的
报表和一次固定的导出。查询那一半使用离线演示，报表那一半使用签入的
`Chinook-Standard.mad` 样本；不需要数据库服务器。服务映射一节描述命令和操作者
提供的文件，但其最后一次运行需要绑定所命名的服务器。

下面的每条命令都由本构建实现。完整接口面见
[CLI 指南](../developers/cli.html)；语言见
[MADQL 规范](../developers/madql-spec.html)。

---

## 1. 构建或安装 `mad`

**macOS（原生）。** CLI 从与应用相同的源码构建，链接十二个 `macosx` 框架：

```sh
./Mac/build.sh --cli
Mac/build/mad-cli/mad version
```

使用 `--install-cli` 把它安装到一个前缀下：

```sh
./Mac/build.sh --cli --install-cli "$HOME/.local"
"$HOME/.local/bin/mad" version
```

打包后的应用在 `MAD Designer.app/Contents/MacOS/mad` 携带同一个二进制，因此
安装了该应用的 Mac 已经拥有这个工具。

**Linux（运行时镜像）。** `./Linux/build.sh --runtime` 构建 `mad-cli:latest`：

```sh
./Linux/build.sh --runtime
docker run --rm -v "$PWD":/work mad-cli:latest mad version
```

已发布的镜像是 `ghcr.io/mthomason/mad`；在 Apple silicon 上请显式拉取 amd64
标签：

```sh
docker run --rm --platform linux/amd64 -v "$PWD":/work \
    ghcr.io/mthomason/mad mad version
```

**Windows。** 在提升权限的 PowerShell 提示符中，引擎构建产出
`Windows\Engine\build\mad.exe`：

```powershell
pwsh -File .\Windows\Engine\build.ps1
$env:PATH = "$PWD\Windows\Engine\build;C:\GNUstep\x64\Release\bin;" + $env:PATH
mad version
```

运行安装检查。它报告构建标识、缓存目录、链接的驱动、导出器和消息目录：

```sh
mad doctor
```

---

## 2. 运行离线演示

`mad demo` 写出两个 SQLite 数据库、一个绑定文件和一个 MADQL 程序。它从不需要
服务器。

```sh
mad demo --out trial
cd trial
mad run balance.madql
```

该目录包含 `billing.sqlite3`、`ledger.sqlite3`、`sources.json` 和
`balance.madql`。`mad run` 会在程序旁找到 `sources.json`，因此不需要任何选项。
该程序把一个在 `billing` 上的叶读取与一个在 `ledger` 上的叶读取本地联接起来，
并对结果排序：

```
invoice_id  total  amount
----------  -----  ------
         1  40.00  10.00
         1  40.00  15.00
         2  60.00  NULL
3 rows
```

`NULL` 是 SQL NULL 的标记。该程序就是
[MADQL 规范](../developers/madql-spec.html) §0.1 中的那个；打开 `balance.madql`
可以看到两个 `SOURCE` 声明、两个叶查询和组合查询。

`check` 在不连接的情况下验证程序，`plan` 显示其阶段和它将运行的源 SQL：

```sh
mad check balance.madql
mad plan balance.madql
```

检查会警告联接键未被证明唯一，且两个源读取不是一个事务。两个警告都不是错误；
它们说明结果保证什么、不保证什么。

---

## 3. 请求 JSON、CSV 或更窄的分页

`--json` 写出一个命令封装。结果的列、行和计数是该对象的成员：

```sh
mad run balance.madql --json
mad run balance.madql --format csv --out balance.csv
head -2 balance.csv
```

`--format csv` 从输出键写出表头，并写出结果页中的每一行。`--columns` 选择并
排序输出键，`--limit` 和 `--offset` 对行分页：

```sh
mad run balance.madql --columns total,amount --limit 2
mad run balance.madql --format ndjson --limit 1
```

表格和文本格式默认显示 25 行；CSV、JSON 和 NDJSON 数据格式携带页面中的每一行。
`--format json` 写出裸结果对象；`--json` 写出命令封装。在 `run` 和 `result` 上，
把 `--json` 与非 JSON 的 `--format` 组合是用法错误。

---

## 4. 检查并刷新报表

在这些命令之前返回仓库根目录（从 `trial` 执行 `cd ..`）。下面的 `/tmp` 路径是
POSIX 示例；在 Windows 上请使用可写目录。仓库的样本报表存储一个 Sqlite3 源和
一个查询。这些命令都是离线的：

```sh
mad inspect Samples/Reports/Chinook-Standard.mad
mad describe Samples/Reports/Chinook-Standard.mad --json
mad query Samples/Reports/Chinook-Standard.mad
mad validate Samples/Reports/Chinook-Standard.mad
```

`inspect` 读取容器（`--json` 增加查询图和缓存状态）；`describe` 列出捕获的表、
字段和输出键；`query` 打印生成的 SQL；`validate` 为样本报告
`valid · 0 diagnostics`。

刷新前先复制样本，使签入的文件保持不变，然后发布一个结果并离线读取它：

```sh
cp Samples/Reports/Chinook-Standard.mad /tmp/chinook.mad
mad refresh /tmp/chinook.mad --json
mad result /tmp/chinook.mad --limit 5
mad result /tmp/chinook.mad --summary --json
mad export /tmp/chinook.mad --cached --format csv --out /tmp/chinook.csv
```

`refresh` 连接、运行查询并发布一个代；`--json` 同时报告尝试和可用结果。
`result` 在不连接的情况下读取已发布的缓存，`--summary` 只返回元数据和列。
`export --cached` 渲染已发布的结果，而不是再次刷新。

刷新会在行缓存旁写一个收据 `generation.json`。代令牌是不透明的；从结果中读取
一个，然后请求那次确切的发布：

```sh
mad result /tmp/chinook.mad --json --limit 1
# copy the "generation" member, then:
mad result /tmp/chinook.mad --generation "$GENERATION" --limit 5
mad export /tmp/chinook.mad --generation "$GENERATION" --format csv --out /tmp/pinned.csv
```

`--cached` 和 `--generation` 互斥。`--max-age-seconds` 拒绝早于限制的发布；
比较只使用收据的发布时间，而不是行获取的时间：

```sh
mad result /tmp/chinook.mad --max-age-seconds 3600 --summary
```

失败的刷新不改动上一代。非根节点的行也通过收据读取，这就是为什么节点结果需要
由本构建执行的刷新。`mad write` 复制文档而不编辑它：

```sh
mad write /tmp/chinook.mad --out /tmp/chinook-copy.mad --reproducible
```

`--reproducible` 固定归档的时间、所有权和成员顺序，因此同一文档在每个平台上
写出相同字节。

---

## 5. 使用服务映射的凭据

绑定文件只保存非机密端点字段。把它保存为工作目录中的 `sources.json`；它不是
demo 的绑定文件：

```json
{"billing":{"driver":"mysql","host":"billing.example.com","port":3306,"database":"billing"},
 "ledger":{"driver":"postgres","host":"ledger.example.com","port":5432,"database":"ledger"}}
```

演示程序的 `Invoice` 和 `Payment` 表必须存在于所绑定的源上；否则请使用你自己的 MADQL
程序和表名。服务映射是无头的、基于文件的凭据存储。为绑定文件中的源生成一个禁用的模板：

```sh
mad credentials template --bindings sources.json --out credentials.json
mad credentials list --bindings sources.json --credential-map credentials.json \
    --credential-dir /run/secrets
```

模板为每个带密码的源命名一个配置和一个绑定，且不含机密。操作者启用这些配置，
并按每个配置的 `secretRef` 给出的文件名，在凭据目录中提供该配置的机密信封。
提供者是只读的：它验证目录和每个文件（没有符号链接、常规文件、至多 64 KiB、
私有权限、有效用户为所有者），且从不扫描其他任何东西。

`credentials check` 在不连接的情况下预检每个必需的绑定；在信封提供之前它会
失败。运行随后提供同样的映射和目录：

```sh
mad credentials check --bindings sources.json --credential-map credentials.json \
    --credential-dir /run/secrets
mad run balance.madql --bindings sources.json --credential-map credentials.json \
    --credential-dir /run/secrets
```

在 systemd 主机上，省略 `--credential-dir` 时由 `CREDENTIALS_DIRECTORY` 提供
目录。在 macOS 和 Windows 上也可使用本机用户存储：`--store user` 选择 Keychain
或 Credential Manager，而 `mad credentials add ... --prompt`（macOS）创建一个
配置和绑定。

对于一次性凭据，密码通过标准输入到达，端点由其 SHA-256 摘要固定。用
`sources show` 读取该摘要：

```sh
mad sources show billing --bindings sources.json --json
printf '%s' "$PASSWORD" | mad run balance.madql --bindings sources.json \
    --user report_reader --password-stdin --expect-endpoint "$ENDPOINT_SHA256"
```

密码从不在 argv 中被接受。`--credentials USER:PASS` 已随旧版分发器移除；请使用一次性
输入、服务映射或本机存储。Linux 使用 `libsecret-1` 构建时使用会话 Secret Service；没有它的
构建报告 `libsecret_absent`，没有总线的会话报告 `no_session_bus`。服务映射和一次性输入在
没有桌面会话时仍可工作。

---

## 6. 把它放进脚本

CI 作业或 cron 条目使用同样的命令。这个脚本刷新 demo，仅在文件不存在时写出
CSV，并从 JSON 封装中读取行数：

```sh
#!/bin/sh
set -eu
cd "$(dirname "$0")"
mad run balance.madql --bindings sources.json --format csv \
    --out reviewed.csv --no-clobber
rows=$(mad run balance.madql --json | \
    python3 -c 'import json,sys; print(json.load(sys.stdin)["rowCount"])')
printf 'balance: %s rows\n' "$rows"
```

把它保存为 `balance.madql` 旁的 `report.sh`，使其可执行，并运行一次。第二次
运行会在 `--no-clobber` 处失败，而不是覆盖已审阅的 CSV，这是已检查产物的预期
行为。

---

## 7. 接下来去哪里

- [CLI 指南](../developers/cli.html)是完整接口面：发现、JSON
  封装和退出码、行与终端、凭据、代和限制。
- [MADQL 规范](../developers/madql-spec.html)给出语法以及本地比较和聚合语义。
- [CLI 接口草稿](../developers/cli-spec.html)是推迟的 Stage 3 接口面的向前契约：作业、shell 和 MCP。

当前 `master` 分支实现 Stage 1、Stage 2 和 Stage 3C 编写——`madql save`、`emit` 和
`apply`（现代修订版本 5 MADQL 文档持久化和旧版 `MADQL 1;` 边界）、`check --for-save`、
`layout`、`sources` 迁移、`labels`、`compose` 和 `diff`——但没有带标签的发布包含它们：
最新稳定版本 v0.8.0 早于这些阶段。作业、交互式 shell 和 MCP 仍属于 Stage 3。
独立 MADQL 命令以及针对现代修订版本 5 MADQL 文档的 `mad refresh`/`mad export` 通过
`--param NAME=JSON` 和 `--params FILE` 接受类型化运行时参数；值会在连接之前验证，
并且绝不存储在文档、缓存或日志中，而旧版 `MADQL 1;` 编辑命令仍会拒绝它们。
受管理的网络源默认使用 `verify-full`，每次刷新和导出都使用同一套受管理策略。对未保存或
临时覆盖的工作进行刷新是会话预览：它不会保存文档，也不会替换其已发布的结果。
