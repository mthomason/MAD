---
layout: default
lang: zh-CN
---

## 9. 验证

§§2–5 中的主张是可复现的（从仓库根目录运行）：

```sh
tar tjf MADDesigner/Resources/Assets/Samples.xcassets/Reports/Music.dataset/Music.mad
mkdir -p /tmp/mad && tar xjf … -C /tmp/mad
plutil -p /tmp/mad/meta.plist
file /tmp/mad/StoreContent/analyitics
```

§5 中的主张可以从设备或模拟器容器中复现：

```sh
ls -la ~/Library/Developer/CoreSimulator/Devices/<UDID>/data/Library/Caches/<dataTableIdHash>/
```

任何对格式的更改都必须扩展 `docs/developers/cli.md` §6 中描述的往返测试夹具，使本文件中的定义由测试而不是由这段文字来固定。容器的测试夹具自 2026-10-16 起存在
（`../Linux/Tests/MADArchiveManagerTests.m`：解包、重新打包、再次解包，成员列表和字节保持不变），而 §7.2 的检查点标志位由设置它的写入器（`mad write`）固定。写入器的*可复现模式*——固定的成员时间、所有者 0、排序遍历——是两个平台文档相等的原因；它是可选的，因此普通归档仍会记录文件系统的元数据，而且它不是格式版本（无论哪种方式文件都是 v1）。

修订版本 5 和容器 1.1 的夹具由 `MAD/MADTests/MADQLDocumentPersistenceTests.m`
及其相同的 Linux 和 Windows 副本固定。它们覆盖修订版本 2/3/4 的打开与保存
保留（没有扩展表、`user_version` 不变、没有归档重写）；事务式修订版本 5
迁移/写入与回滚（包括只读拒绝）；缺失/重复标记、缺失扩展表、未知格式/语言
版本、格式错误的摘要/根以及版本矛盾的拒绝；高于可读最大值的修订版本作为
不支持被拒绝；容器 1.1 `requirements.plist` 能力（`query-composition` 和
`madql-definition`）、没有 requirements 成员的普通 1.0 归档以及未知能力拒绝；
规范往返、结构权威性与摘要验证；精确小数、`WITH`/共享节点重用、联接与参数；
创作别名/重排/谓词/布局保留；以及刷新发布/参数验证失败。进程级生命周期夹具
`CLI/Tests/run-madql-document-tests.sh` 和 `CLI/Tests/run-modern-payroll-tests.py`
增加了容器/存储检查、规范 emit/apply 稳定性以及参数/脱敏检查。
§5 是目前没有此类夹具的部分——这里的伴随文件是根据测量描述的，如果测量不再成立，也不会有任何测试失败。

Stage 3D 增加了共享 MADQL 检查，覆盖直接跨源 JOIN、复合查询（`UNION ALL`、`UNION`、`INTERSECT`、`EXCEPT`）、标量函数、`CAST` 和余数；针对修订 5 语言版本 2 扩展行和旧读者能力拒绝的持久化测试；基于可移植 SQLite 夹具的进程验收 `CLI/Tests/run-madql-stage3d-tests.py`；以及 A、B、C1 场景在 SQL Server 2022、PostgreSQL 17 和 MySQL 8.4 上的实时验收证据，可丢弃的测试专用数据库和角色随后删除。
