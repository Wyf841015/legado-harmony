# legado-harmony

开源阅读 App [legado](https://github.com/gedoor/legado) 的 HarmonyOS NEXT / ArkTS 重写版。

上游是 Kotlin + Jetpack Compose 的 Android 应用。本工程把它的数据层、规则引擎、阅读器、
书源体系按模块重写为 ArkTS / ArkUI，运行在 HarmonyOS NEXT（API 26）上。

[![License: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-blue.svg)](LICENSE)
![Platform](https://img.shields.io/badge/Platform-HarmonyOS%20NEXT%20(API%2026)-green.svg)
![Language](https://img.shields.io/badge/Language-ArkTS-blue.svg)

> 本项目是 legado 的修改版本，按 GPL-3.0 分发。分发义务与第三方署名见 [NOTICE.md](NOTICE.md)。

---

## 现状

| 项 | 值 |
|---|---|
| 版本 | 1.1.2 |
| 目标平台 | HarmonyOS NEXT，API 26 |
| 页面 / 组件 | 80 个页面，24 个基础 UI 组件 |
| 单测 | 192 个文件；最近一次全量运行覆盖 192 个、10475 条断言，纯 Node 运行，不需要设备 |
| 当前验证状态 | 编译与单测通过；UI 层改动尚未在真机复核 |

UI 层（`build()` 内的布局与交互）无法静态验证，相关改动需要装机确认。

## 功能

### 阅读

- 书源书籍与本地书籍统一阅读，支持 EPUB / TXT / MOBI / AZW3 / UMD / PDF / HTML
- 真分页，非滚动视图：按实测字高排版，`Stack` 三层加 `translate` 实现翻页
- 9 档翻页动画：覆盖 / 滑动 / 视差 / 淡入淡出 / 滚动 / 仿真 / iOS 卷曲 / 谷歌卷曲 / 无动画
- 字号、行距、字间距、字体、页边距、背景图、缩进、繁简转换
- 划线、高亮、笔记：7 种效果与 7 色调色板，锚点定位（同一句多次出现取最近一处，
  正文被替换规则改过仍可定位）
- 全文搜索、书签、章节跳转，阅读进度以字符偏移记录而非页号
- 朗读：系统 TTS（CoreSpeechKit）与云引擎（HTTP TTS），支持离线音色与 AVSession 播控
- 段评气泡、文本选择菜单（复制 / 书内搜索 / 词典 / 翻译 / 问 AI / 划线 / 笔记）

### 书源与规则

- 规则引擎支持 CSS 选择器、XPath、JSONPath、正则与规则组合
- 书源 JS 由纯 TypeScript 实现的解释器执行（`rule/js/interp/`），
  `java.ajax()` 走 C++ NAPI 提供同步 HTTP
- 书源编辑器（基础 / 规则 / 高级三段）、规则调试页、登录页
- 书源导入、导出、在线导入、合并，在线体检，拖拽排序
- 替换净化规则、TXT 目录规则、字典规则、高亮规则、标签规则
- 漫画书源（图片类）

### RSS 与 AI

- RSS 源管理、文章阅读、已读记录
- AI 服务商配置（baseUrl / apiKey / 认证方式 / 对话路径）、模型档案、提示词预设
- AI 对话与带当前章节上下文的提问，支持工具调用（`AiToolCalling` / `AiToolExecutor`）

### 其他

- 书架分组、书籍详情、换源、阅读记录与统计
- 备份恢复（本地 / WebDAV）、缓存管理、文件管理
- 主题（跟随系统 / 亮 / 暗）与 MD3 色彩体系
- 崩溃记录，仅保存在本机，不上报

## 构建

### 环境要求

| 项 | 版本 |
|---|---|
| DevEco Studio / 命令行工具 | SDK 26.0.0（HarmonyOS NEXT） |
| JDK | 17 或 21 |
| 目标设备 | HarmonyOS NEXT，API 26 |

`build-profile.json5` 中 `compileSdkVersion = targetSdkVersion = compatibleSdkVersion = 26.0.0`。

### DevEco Studio

打开工程根目录，执行 `Build` → `Build Hap(s)`；或使用命令行：

```bash
hvigorw assembleHap --no-daemon
```

产物在 `entry/build/default/outputs/default/`。产物未签名，装到真机前需要签名。

### 命令行工具

```bash
# 加载环境变量、编译、归档产物到 hap/
bash /path/to/DevEco/scripts/build.sh
```

### 签名

```bash
java -jar <toolchains>/lib/hap-sign-tool.jar sign-app \
  -mode localSign \
  -keyAlias <别名> \
  -appCertFile <证书>.cer \
  -profileFile <profile>.p7b \
  -keystoreFile <密钥库>.p12 \
  -signAlg SHA256withECDSA \
  -compatibleVersion 26 \
  -signCode 1 -profileSigned 1 \
  -inFile entry-default-unsigned.hap \
  -outFile entry-default-signed.hap
```

### mbed TLS（可选但推荐）

书源 JS 的同步 HTTPS 需要自带 TLS 栈。mbed TLS 源码放在仓库外，用 CMake 变量指定：

```bash
-DLEGADO_MBEDTLS_DIR=/path/to/mbedtls-3.6.2
```

不指定时构建仍会成功，但 `java.ajax()` 的 https 不可用，构建日志会给 WARNING。

## 测试

单测是纯 Node 运行的，不需要鸿蒙设备，也不需要先编译工程：

```bash
node test/run-all.js          # 全量，退出码 0 表示全部通过
node test/run-all.js --quiet  # 只列失败项

node test/reader_actions_test.js   # 跑单个文件
```

共 187 个测试文件；最近一次全量运行覆盖其中 182 个、9536 条断言，涵盖规则引擎、AI 协议、
阅读器分页与锚点、划线笔记、朗读、漫画、设置系统、备份导入导出等纯逻辑层。

不要用 `for f in *_test.js` 的 shell 循环来判断结果：各文件的汇总行有三种格式，
只认其中一种会把其余文件当成"没有输出"，若判据再写成"解析不到也算通过"，就会掩盖真实的失败。
`run-all.js` 是 fail-closed 的，解析不出来的文件记为 UNPARSED，并让退出码非 0。

### 测试的边界

`.ets` 文件由 `test/ai_test_util.js` 的 `loadEts()` 经 TypeScript 编译器转译后执行，
因此只有不依赖 ArkUI 运行时的纯逻辑能被覆盖。UI 层（`build()` 里的内容）无法静态验证，
改动 UI 后需要在真机上确认。这也是当前唯一没有自动化保障的部分。

## 目录结构

```
entry/src/main/ets/
├── ai/            AI 协议、工具调用、会话编排
├── backup/        备份与恢复（本地 / WebDAV）
├── book/          书籍解析（EPUB / TXT / MOBI / AZW3 / UMD / PDF）
├── comic/         漫画加载与翻页
├── components/    可复用组件（隐藏 WebView、性能浮层等）
├── core/          领域模型与纯逻辑（分页、锚点、规则、动作注册表）
├── data/          数据层
│   ├── dao/       24 个 DAO
│   ├── db/        Schema 与 DbProvider
│   ├── cache/     缓存
│   └── repository/
├── entryability/  应用入口（注入 JS 运行时、深链处理）
├── net/           网络与 WebView 抓取
├── pages/         80 个页面
├── playback/      播放控制
├── readaloud/     朗读（TTS 引擎、分句、缓存、WAV 编码）
├── rss/           RSS 解析
├── rule/          书源规则引擎
│   └── js/
│       ├── interp/          纯 TS 的 JS 解释器，生产链使用
│       ├── JsEngine.ets     ArkWeb 版本，无生产调用方，历史遗留
│       └── JsEvaluatorAdapter.ets
├── service/       后台服务（自检、在线体检、段评）
├── settings/      设置项定义
├── theme/         主题与 MD3 色彩
├── ui/            24 个基础 UI 组件
├── utils/         工具函数
└── viewmodel/     34 个 ViewModel

entry/src/main/cpp/   NAPI：同步 HTTP + mbed TLS
test/                 187 个 Node 单测
docs/                 设计与调研文档、完整更新记录
```

## 更新日志

各版要点。逐项施工记录（含踩坑与真机验证结论）见 [docs/CHANGELOG.md](docs/CHANGELOG.md)。

### 1.1.2

漫画阅读补齐页漫翻页与参考项目对齐，阅读器划线体验更顺手。

**漫画阅读**
- 页漫改为「一张图一页」，支持翻页特效与章末换章，与文字书翻页体验一致
- 漫画翻页改为独立开关，不再跟随文字书全局设置
- 新增仿真 / iOS / 谷歌卷曲翻页
- 翻页视图菜单页码贴底，中间点击可唤出菜单
- 对齐参考项目：进度锚点、九宫格点击、章末过渡卡
- 修复翻页改造审查发现的 6 个 P1 + 2 个 P2 问题
- 回退条漫自动判定，修复所有漫画变成滚动模式的回归

**阅读器**
- 点击与长按手势分离，普通菜单和划线菜单不再同时弹出
- 新增划线 / 笔记列表页，可快速回看全部标记
- 修复划线时提示「标记功能还在初始化」的问题

### 1.1.1

新增 OPDS 书库完整支持，修好 EPUB 目录与显示，并让目录更好用。

**OPDS 书库**
- 新增 OPDS 多源管理：可添加多个书库、切换浏览、进度下载提示
- 下载改为后台任务：支持暂停/继续/停止/删除/重试/清空已完成
- 书源文件类型自适应：EPUB/PDF/CBZ 等按链接与 MIME 自动识别，多格式可选
- 兼容 comic-library 漫画源（CBZ 后缀自动推断）与 TaleBook/Calibre 书库
- 加入书架改为本地书入库，修复「书源不存在：opds」
- 解析按真实 feed 修正（封面 rel、站外链接、书与目录判定）
- 源列表对齐发现页视觉风格，从顶部开始显示
- 大 EPUB 下载遇源站 500 时自动等待重试（最长 3 分钟）
- 修复大文件下载写入失败、下载任务页不自动更新

**EPUB 阅读**
- 修复 OPDS 下载书正文为空：跳过纯图片封面页，避免打开就是空章
- 修复封面缺失：优先用 OPDS 远程封面
- 老书自愈：目录首章为空封面时自动重解析，无需重新下载
- 大 chunk 按目录锚点切成每一回（如西游记 100 回，不再十几回跳一章）
- 修复 EPUB 脚注渲染，注文不再打断正文

**目录体验**
- 深色主题下目录改为高对比配色，修复部分章节标题暗到看不见
- 目录增加上下翻页，可浏览全部章节（每页 41 章，打开自动定位当前章）

**其它**
- B 档三项：OPDS/Calibre 接入、书架标签管理（统计/搜索/批量打标/筛选）、EPUB 脚注
- 桌面卡片快照测试随公共入口重构更新

### 1.1.0

新增桌面「继续阅读」服务卡片，并让书源链接过期后能自动更新——打开几天前的书不再突然读不出来。

**桌面卡片**
- 新增 2×4「继续阅读」卡片：显示书名、章节与进度，点击直接进入阅读页
- 文字、漫画、有声书、视频四类书籍全部联动，进度随翻页/翻章实时更新
- 卡片刷新改为读取官方推荐的数据共享方式，翻页即可更新，不再等半小时
- 修复重复点击卡片无反应、第二次点击无法直达的问题

**书源链接自动更新**
- 章节直链、漫画图片、正文插图的签名过期后（403）自动重解析目录换链重试，读者无感
- 刷新得到的新链接会写回本地目录，下次冷启动不再用回过期地址
- 离线整书缓存、±1 章预取同样支持签名过期自动换链
- 正文缓存校验章节地址，换章/换源不再读到旧内容

**阅读与同步**
- 新增跨设备续读：同一账号下阅读进度通过分布式 KV 同步
- 新增划线/笔记跨设备同步
- 修复页内朗读与阅读页进度不同步、目录跳转定位不准、音量键翻页不生效
- 书籍详情编辑可手工修正「文字 / 漫画」类型标错

**稳定性**
- 缓存保护名单改用持久化存储，重启不再丢失
- 阅读页异步回调与定时器增加离页判活与清理，消除竞态
- JS 解释器与朗读规则的正则接入统一安全编译
- 完成一轮书源解析全量审计，修复发现的时效链接与缓存一致性问题

### 1.0.9

面向 HarmonyOS 7 的一轮体验升级。

- 底部导航改为 HdsTabs 原生悬浮胶囊，首页与全部主 Tab 顶栏统一为 HdsNavigation 沉浸渐变
- 目录、设置等半模态与朗读播放条接入沉浸材质，浮动播控胶囊的玻璃层重做
- 新增弹簧曲线令牌层，按压反馈推广到按钮、详情页、音频控制与列表卡片
- 护眼模式与主题实时联动，进入阅读页与播放页自动全屏沉浸
- 29 个页面共 71 个自绘浮层迁到系统半模态，获得系统遮罩、拖拽把手与安全区避让
- 配色按 WCAG 重做，资源层 41 处、预设色板 21 处对比度不达标清零
- 字号收敛为 8 档，热区统一 44vp，书封角标在 4 位数下不再越界
- 「更多 → 封面」新增严格匹配书名和作者的开关，默认关闭
- 修复书架与发现页搜索栏遮挡、底栏隐藏态配色与指示器、唤出态 tab 点击失效

### 1.0.8

书源能力强化，以本地 4083 个书源的全量审计和真机实测驱动。

- 解析引擎修复一批书源规则兼容问题
- 完善书源在线体检、导入合并与拖拽排序
- 补全部分站点的封面、目录与正文

### 1.0.7

- 封面补全可关闭
- 朗读遇到纯符号段落不再卡死
- 搜索结果列表滚动稳定性

### 1.0.6

- 全量主题改造，接入鸿蒙 7 语义色与色彩体系
- 手机、折叠屏、平板三档布局适配
- 漫画元数据链路、换源逻辑重构
- 系统分享

### 1.0.5

- 书源搜索提速，封面兜底与导入流程强化

### 1.0.4

- 新增推荐页，第三方封面兜底，全局 UI 统一

### 1.0.3

- 朗读支持后台播控与浮动胶囊

## 已知限制

以下是刻意不做或尚未实现的部分，不属于缺陷：

| 项 | 说明 |
|---|---|
| 扫描件 OCR | 不做 OCR。会抽取内嵌 JPG/JP2 走图片章节通道显示，纯扫描且无内嵌图时才报错 |
| HUFF/CDIC 压缩的 MOBI | 1.0.6 起已支持，仅极少数畸形码表仍会报错 |
| 无 ToUnicode 的 CID 字体 | 宁可不输出，也不输出乱码 |
| `dnsIp` / `proxy` 书源 | 鸿蒙 http 不支持自定义 DNS；代理未实现 |
| AI 流式输出 | 取决于底层 HTTP 是否支持流式 body，当前为收全后按 SSE 累加 |
| 波浪 / 虚线 / 荧光标记 | ArkUI 的 `TextDecorationType` 只有实线与删除线，这三种退化为实线，颜色仍正确 |

## 开发文档

| 文档 | 作用 |
|---|---|
| [HANDOFF-INDEX.md](HANDOFF-INDEX.md) | 当前状态、环境事实、已知阻塞（权威入口，事实均经实测） |
| [HANDOFF-VERIFY.md](HANDOFF-VERIFY.md) | 真机验收清单，上手第一件事 |
| [HANDOFF-GAP.md](HANDOFF-GAP.md) | 与上游逐项对照后的 P0/P1/P2 功能差距清单 |
| [CONVENTIONS.md](CONVENTIONS.md) | 工程约定 |
| [docs/CHANGELOG.md](docs/CHANGELOG.md) | 逐版本、逐项的完整施工记录 |

其余 `HANDOFF-*.md` 为历史存档，其中的路径、命令与计数可能与现状不符，勿直接照抄。

## 许可证

GPL-3.0，继承自上游 legado。完整条款见 [LICENSE](LICENSE)。
本工程是 legado 的修改版本，修改说明与版权归属写在 `LICENSE` 末尾。

### 上游与致谢

| 项目 | 说明 |
|---|---|
| [gedoor/legado](https://github.com/gedoor/legado) | 上游，Copyright (C) 2019-2023 gedoor |
| [HapeLee/legado-with-MD3](https://github.com/HapeLee/legado-with-MD3) | MD3 界面实现参考 |

感谢 legado 原作者与所有社区贡献者。书源规则解析引擎是对上游
`io.legado.app.model.analyzeRule` 的移植，著作权归上游作者及贡献者。

### 第三方组件

| 组件 | 许可证 | 用途 |
|---|---|---|
| mbed TLS 3.6.2 | Apache-2.0 OR GPL-2.0-or-later | 书源 JS 的同步 HTTPS |
| Material Icons | Apache-2.0 | 图标字体 |

许可证正本随仓库提供：`thirdparty/mbedtls-3.6.2/LICENSE`、
`thirdparty/material-icons/LICENSE.txt`。完整署名与分发义务见 [NOTICE.md](NOTICE.md)。

## 免责声明

本项目为阅读器客户端，不提供、不托管、不分发任何书籍内容。书籍内容来自用户自行导入的书源，
其合法性与版权责任由内容提供方与用户承担。

请支持正版。使用本项目产生的任何版权纠纷与本项目作者无关。
