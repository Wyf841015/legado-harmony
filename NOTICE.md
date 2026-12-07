# NOTICE / 第三方声明

本项目的许可证与来源说明。**分发（上架应用商店、公开仓库、提供安装包下载）时
必须随附本文件与 `LICENSE`。**

## 1. 本项目的许可

本项目（legado-harmony）是开源阅读 App **legado** 的 HarmonyOS / ArkTS 重写版，
属于 legado 的**衍生作品（修改版本）**。

| 项 | 内容 |
|---|---|
| 上游项目 | legado — https://github.com/gedoor/legado |
| 上游版权 | Copyright (C) 2019-2023 gedoor |
| 上游许可证 | GNU General Public License v3.0 |
| 设计参考 | HapeLee/legado-with-MD3（MD3 界面实现） |
| 本项目版权 | Copyright (C) 2026 Wyf841015 |
| 本项目许可证 | **GPL-3.0**（继承上游） |

修改说明（GPL-3.0 §5(a) 要求）：本工程把上游 Kotlin / Jetpack Compose 实现按模块
重写为 HarmonyOS NEXT 的 ArkTS / ArkUI 实现，并调整了界面结构与部分数据访问方式
（Room → `@kit.ArkData` relationalStore）。重写自 2025 年起持续进行，逐处改动的
依据见各源文件头部注释。完整声明见 `LICENSE` 末尾。

这意味着：**分发本项目的二进制或源码时，必须一并提供完整源代码，且同样采用 GPL-3.0。**
如果只是自己在本机编译使用、不对外分发，GPL 的义务不触发。

书源规则解析引擎（CSS 选择器、XPath、JSONPath、规则拆分、`@js` 桥接等）是对上游
`io.legado.app.model.analyzeRule` 与 `io.legado.app.data.entities.rule` 的移植，
这部分逻辑的著作权归 legado 原作者及贡献者所有。

## 2. 第三方组件

### 2.4 PDF 光栅化：使用鸿蒙系统 PDF Kit（HMS），不引入 pdfium

扫描件与「文字转曲」的印刷稿（内容流里没有 `/Font`，全是矢量描边路径）无法靠
文本抽取显示，必须把页面光栅化成位图。本工程用鸿蒙系统自带的 PDF Kit 完成：

| 项 | 内容 |
|---|---|
| 模块 | `@kit.PDFKit`（`pdfService.PdfDocument` / `PdfPage`） |
| 关键 API | `getAreaPixelMapWithOptions(matrix, width, height, options)` 按指定尺寸渲染整页 |
| 提供方 | 华为 HarmonyOS 系统能力（`SystemCapability.OfficeService.PDFService.Core`） |
| 是否随本工程分发 | **否**。能力在设备系统侧，本工程只调用，不打包其代码 |
| 许可证影响 | **无新增义务**。这是系统 API，不是嵌入的第三方库 |

能力缺失时（旧设备或非 HarmonyOS 设备）自动回退到「抽内嵌图片流」路径，
并在 `warnings` 里提示，不会让 PDF 打不开。

### 2.0 本地书格式解析器：全部自研，未引入第三方解析库

`entry/src/main/ets/book/` 下的 TXT / EPUB / MOBI / PDF / UMD / CBZ / FB2 七个解析器
**均为本工程自行实现**，没有引入任何外部解析库的代码，因此不产生新的许可证义务。

实现依据（均为公开的**文件格式规范**，非他人代码）：

| 格式 | 依据 |
|---|---|
| EPUB / CBZ | ZIP（PKWARE APPNOTE）+ OPF/OPS 规范；解压用鸿蒙原生 `@ohos.zlib` |
| MOBI / AZW3 | MOBI 格式公开文档（PalmDOC / HUFF-CDIC 压缩算法说明） |
| PDF | PDF 1.7 参考（ISO 32000-1）：xref/对象流、Flate/LZW/ASCIIHex/ASCII85/RunLength 解码、内容流文本抽取 |
| UMD | 掌阅 UMD 格式的公开逆向说明（章节偏移 0x83/0x84、正文块 zlib、漫画 JPG 块） |
| FB2 | FictionBook 2.0 公开 XML 规范；建树复用本工程自己的 `HtmlParser.parseXml` |

**调研过但未引入的开源项目**（为避免版权纠纷，逐一记录取舍）：

| 项目 | 许可证 | 结论 |
|---|---|---|
| hhk-png/lingo-reader | MIT | 支持 epub/mobi/azw3/fb2，TS 实现。**未引入**：FB2 只需 XML 解析，自研更轻，且避免移植引入的维护负担 |
| chromium/pdfium | BSD-3-Clause | **未引入，已不需要**：PDF 光栅化改用鸿蒙系统 PDF Kit（见 §2.4）。pdfium 需 GN+ninja 交叉编译到 OHOS 并写 NAPI 桥接，工作量以人日计；系统能力已覆盖同等需求，故不做 |
| mupdf | AGPL-3.0 / 商业双许可 | **不引入**：AGPL 的传染性强于 GPL-3.0，对分发方式限制更多 |
| yjh4866/UMDReader、rhythmkay/UMDParser、linpinger/umd2txt | **无 LICENSE** | **不引入**：仓库未声明许可证，按默认版权规则不可用于衍生作品 |
| gnagy/mobi-java | **无 LICENSE** | 同上，不引入 |
| marcelmay/lib-mobi | Apache-2.0 | **未引入**：只读 MOBI 头部元数据，本工程已有完整 MOBI 解析 |

> 结论：当前版本**没有任何**本地书解析相关的第三方代码依赖。若将来引入（例如 pdfium），
> 会在本节补充版权声明、许可证全文与修改说明，并在「关于」页同步展示。

### 2.1 mbed TLS 3.6.2

| 项 | 内容 |
|---|---|
| 用途 | 为书源 JS 的 `java.ajax()` 提供同步 HTTPS 能力（鸿蒙设备上没有可动态加载的系统 TLS 库，只能自带 TLS 栈） |
| 许可证 | **Apache-2.0 OR GPL-2.0-or-later**（双许可，使用者可选其一） |
| 本项目选择 | 按 **GPL-2.0-or-later** 使用（可升级至 GPL-3.0，与本项目许可证兼容） |
| 版权 | Copyright The Mbed TLS Contributors |
| 源码 | https://github.com/Mbed-TLS/mbedtls |
| 许可证全文 | **随本仓库提供：`thirdparty/mbedtls-3.6.2/LICENSE`** |
| 是否修改 | 未修改源码。仅以 `USE_STATIC_MBEDTLS_LIBRARY=ON` 静态编译并链接 |

构建时 mbed TLS 源码位于仓库之外（`/vol3` 空间有限），路径通过 CMake 变量
`-DLEGADO_MBEDTLS_DIR=...` 指定，见 `entry/src/main/cpp/CMakeLists.txt`。
**许可证正本已复制进本仓库**，无需另行获取。

> 静态链接 Apache-2.0 代码时，Apache-2.0 §4 要求保留版权与许可声明、随附许可证副本、
> 并声明是否修改。以上三项由本文件 + `thirdparty/mbedtls-3.6.2/LICENSE` 覆盖。

### 2.2 Material Icons（`material_icons.ttf`）

| 项 | 内容 |
|---|---|
| 用途 | Material 图标字体，随应用打包在 `entry/src/main/resources/rawfile/` |
| 许可证 | **Apache-2.0** |
| 版权 | Copyright 2018 Google, Inc. All Rights Reserved. |
| 字体版本 | Version 1.017（取自字体 name 表） |
| 源码 | https://github.com/google/material-design-icons |
| 许可证全文 | **随本仓库提供：`thirdparty/material-icons/LICENSE.txt`** |
| 是否修改 | 未修改 |

### 2.3 @ohos/hypium 1.0.19

| 项 | 内容 |
|---|---|
| 用途 | 单元测试框架，**仅 devDependency**，不随应用分发 |
| 许可证 | Apache-2.0 |

仅用于仓库内测试，不进 HAP，因此不构成分发时的署名义务；此处登记以便追溯。

### 2.4 HarmonyOS SDK / ArkTS / ArkUI

系统组件（`@kit.*` / `@ohos.*`），按 Huawei HarmonyOS SDK 许可使用，不属于本项目分发物。

## 3. 分发前自检清单

打包上架或对外提供安装包前，逐项确认：

- [ ] 仓库根目录的 `LICENSE` 与 `NOTICE.md` 随包或随页面提供
- [ ] `thirdparty/mbedtls-3.6.2/LICENSE` 与 `thirdparty/material-icons/LICENSE.txt` 在仓库中可访问
- [ ] 对外提供的**完整源代码**与二进制版本一致（GPL-3.0 §6）
- [ ] 应用内「关于」页展示上游项目、本工程仓库与许可证（已实现，见 `pages/AboutPage.ets`）

## 4. 免责

本项目为阅读器客户端，不提供、不托管、不分发任何书籍内容。书籍内容来自用户自行
导入的书源，其合法性与版权责任由内容提供方与用户承担。
