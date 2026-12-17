---
layout: default
lang: zh-CN
---

## 2. 容器

```
$ file Music.mad
Music.mad: bzip2 compressed data, block size = 900k
```

写入器位于 `MADArchiveManager.m:86-100`：

| 属性 | 值 | 位置 |
|---|---|---|
| 归档格式 | `pax restricted` | `MADArchiveManager.m:88` |
| 压缩过滤器 | bzip2 | `MADArchiveManager.m:95` |
| 隐藏文件 | **跳过** | `MADArchiveManager.m:111` |
| 成员路径 | 相对于归档根目录 | `MADArchiveManager.m:124-130` |

`pax restricted` 指带 ustar 已覆盖扩展的 POSIX pax，因此任何 tar 实现都能读取该归档。bzip2 存在于每个平台的每个包管理器中。**容器中没有任何 Apple 专有的东西。** `.mad` 文件在 macOS、Linux 和 Windows 上都能用 `tar xjf` 解包。

### 成员

两份已发布的示例都恰好包含以下六个条目，顺序如下：

```
AdditionalContent/
StoreContent/
StoreContent/analyitics-wal
StoreContent/analyitics-shm
StoreContent/analyitics
meta.plist
```

`AdditionalContent/` 在两份示例中都存在但为空。它是文档用来存放缩略图的目录：`MADocument.m:571-583` 从中读取
`thumbnail@2x.png` 存入 `extraInformation`，`MADURLFactory.m:58-68` 构造该路径。它由
`-writeAdditionalContent:toURL:…`（`MADocument.m:617-648`）作为
`UIManagedDocument` 附加内容协议的一部分写入。

`StoreContent/` 是 Core Data 持久化存储，由
`+persistentStoreName`（`MADocument.m:650`）命名，它返回 `@"analyitics"`。

> 这个名字拼错了，而且是在**磁盘上、在已发布的文档中**拼错的。
> 它不是注释里可以改正的笔误：重命名会改变存储文件名，并破坏每一个现有的 `.mad` 文件。它保持原样，这段说明的存在是为了让下一位读者不要去“修复”它。

`meta.plist` 是文档自身的元数据，写入位置为 `MADocument.m:636-644`：

```xml
{
  "generator" => "MAD Designer"
  "version"   => 1
}
```

版本在写入时是 double（`MADocument.m:611`），在示例中读回时是整数。使用方应当同时接受两者。

### `1.1` 能力文件头

组合文档、带有现代（修订版本 5）MADQL 定义的文档，或同时需要两者能力
的文档，会写入格式版本 **1.1** 而不是 1.0，并在 `meta.plist` 旁增加一个
`requirements.plist` 成员。该记录是一个小型 XML plist：

```xml
{
  "format" => 1,
  "requiredCapabilities" => ["query-composition", "madql-definition"]
}
```

文档只列出自己需要的能力：组合图对应 `query-composition`，结构化修订版本 5
MADQL 定义对应 `madql-definition`，两者都需要时同时列出；没有 MADQL 定义的
组合只列出 `query-composition`。读取器在打开存储之前、以及在安装解包出的
文档之前，会把每项必需能力与当前构建进行比对；未知能力、1.1 归档中缺失
记录，或格式错误的记录（错误的 `format`、空或非字符串的能力列表，或无效
的 XML）会产生可操作的“升级 MAD Designer”错误，而不是误读文档。只认识
1.0 的读取器会拒绝 1.1 归档，而高于当前构建所支持次要版本的文头版本也会在
解包之前被拒绝。不需要任何能力的普通报表仍为 **1.0**，没有 requirements
成员——该记录是一项新增内容，因此容器的其余部分不变。版本常量是
`MAD/Source/MADConstants.m` 中的 `MADFileFormatMajorVersion`、
`MADFileFormatMinorVersion` 和 `MADFileFormatCompositionMinorVersion`
（两个 1.1 能力共用后者），能力名称是
`MADDocumentCapabilityQueryComposition` 和 `MADDocumentCapabilityMADQL`；
归档在 `MADArchiveManager.m` 中写入并检查该记录。

**Stage 3D 能力。** 语言版本 2 的修订 5 文档（复合查询、标量函数、`CAST`、余数）还会列出 `madql-extended`（`MADConstants.m` 中的 `MADDocumentCapabilityMADQLExtended`）。此类文档列出 `madql-definition`、`madql-extended`，组合时还包括 `query-composition`；基线 MADQL 文档仅保留 `madql-definition` 和语言版本 1。旧读者在提取或任何写入前拒绝 `madql-extended`。
