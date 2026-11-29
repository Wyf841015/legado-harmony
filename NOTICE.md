# NOTICE / 第三方声明

本项目的许可证与来源说明。分发（包括上架应用商店、公开仓库、提供安装包下载）时
必须随附本文件与 LICENSE。

## 1. 本项目的许可

本项目（legado-harmony）是开源阅读 App **legado** 的 HarmonyOS / ArkTS 重写版，
属于 legado 的**衍生作品**。

- 上游项目：legado（https://github.com/gedoor/legado）
- 上游许可证：**GNU General Public License v3.0**（见 LICENSE）
- 因此本项目同样以 **GPL-3.0** 分发

这意味着：**分发本项目的二进制或源码时，必须一并提供完整源代码，且同样采用 GPL-3.0。**
如果你只是自己在本机编译使用，不对外分发，则 GPL 的义务不触发。

书源规则解析引擎（CSS 选择器、XPath、JSONPath、规则拆分、@js 桥接等）是对上游
`io.legado.app.model.analyzeRule` 与 `io.legado.app.data.entities.rule` 的移植，
这部分逻辑的著作权归 legado 原作者及贡献者所有。

## 2. 第三方组件

### mbed TLS 3.6.2

- 用途：为书源 JS 的 `java.ajax()` 提供同步 HTTPS 能力（鸿蒙设备上没有可动态
  加载的系统 TLS 库，只能自带 TLS 栈）
- 许可证：**Apache-2.0 OR GPL-2.0-or-later**（双许可，使用者可选其一）
- 本项目按 **GPL-2.0-or-later** 使用（可升级至 GPL-3.0，与本项目许可证兼容）
- 版权：Copyright The Mbed TLS Contributors
- 源码：https://github.com/Mbed-TLS/mbedtls
- 许可证全文：见 thirdparty/mbedtls-3.6.2/LICENSE（构建时引入，不随本仓库分发源码时请另行获取）

Apache-2.0 许可证要求保留版权与许可声明；本文件即承担该告知义务。

## 3. 免责

本项目为阅读器客户端，不提供、不托管、不分发任何书籍内容。书籍内容来自用户自行
导入的书源，其合法性与版权责任由内容提供方与用户承担。
