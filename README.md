# legado-harmony

开源阅读 App [legado](https://github.com/gedoor/legado) 的 **HarmonyOS NEXT / ArkTS 重写版**。

上游是 Kotlin + Jetpack Compose 的 Android 应用；本工程把它的数据层、规则引擎、阅读器、
书源体系按模块重写为 ArkTS / ArkUI，运行在 HarmonyOS NEXT（API 26）上。

[![License: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-blue.svg)](LICENSE)
![Platform](https://img.shields.io/badge/Platform-HarmonyOS%20NEXT%20(API%2026)-green.svg)
![Language](https://img.shields.io/badge/Language-ArkTS-blue.svg)

> 本项目是 legado 的**修改版本**，按 GPL-3.0 分发。分发义务与第三方署名见 [NOTICE.md](NOTICE.md)。

---

## 1.0.6 更新

（2026-12-07 ~ 12-08）

**鸿蒙 7 全量主题改造 + 手机/折叠/平板适配 + 漫画元数据链 + 系统分享 + 一批真机缺陷修复。**

### 12-08 增量

漫画元数据链收口
- 首页「累计阅读书籍价格」新增漫画来源：Bangumi → 当当字段级互补 → 失败退豆瓣，
  详情页 / 搜索页 / 首页三处统一走同一条链
- 阅读记录按 (书名, 作者) 去重回查书籍类型，漫画副本任一为图片书即计入
- `coverOnly` 模式不再因「定价为空」多发一次当当请求

阅读器与 PDF（真机逐项验证）
- PDF 扫描页清晰度：改用可按尺寸指定的区域渲染，按 CropBox 取渲染区域、倍率自校准、
  出图宽高比自检；普通页 1240×1858 → 1839×2600
- **修复超宽 PDF 只渲染 1/3 页**：区域 bitmap 上限从 4096 提到 7000，
  6236pt 宽的折叠说明书不再被裁（原来 20 格只显示 7 格，右侧与底部全丢）；
  输出再由 finishPage 等比缩到纹理上限
- 超宽页（说明书/横向扫描件）撑满屏幕高度 + 横向滚动看全幅，翻章按钮固定底部、
  竖向滚动条改为 Auto；单指平移手势仅在放大后启用，不再拦截横滑
- 双击放大 / 双指缩放 / 放大后平移钳制，修掉「缩放后图片乱跳/消失」
- 漫画缺图自愈：PDF 页缓存被清掉时按源文件重建
- **修复资源耗尽**：漫画列表改 LazyForEach + 自定义 IDataSource + 缓存 1 页，
  不再一次性解码整本漫画（真机 RSS 滚完整章后回落到 177MB，反复进出无泄漏）
- 封面兜底进一步完善：豆瓣图床 Referer、按书隔离封面目录、
  「先落盘再落库」的 file:// 缓存，返回书架即时显示新封面

入口接线（762 个 onClick / 73 条路由 / 37 个设置项全量审查后收口）
- **阅读器「更多 → 分享」接系统分享面板**：用鸿蒙官方 Share Kit（`systemShare`），
  分享「书名 · 章节名 + 原文链接」；面板里自动列出微信 / QQ / 邮件 / 中转站等所有接收方，
  应用侧不维护目标列表、接收方无需逐个适配。无可用目标时自动降级为复制到剪贴板。
  **未引入任何第三方分享库**（选型与许可证结论见 `docs/SHARE-OPTIONS-2026-12-08.md`）
- 阅读器「更多 → 进度同步」摘除：与整库备份功能重叠且缺单书推/拉封装，不如不留常驻灰项；
  动作表现在不再有「标了未实现」的条目
- 设置内搜索从「跳回设置页顶部 + 提示分区名」改为**真定位**：设置主页改由 List 承载，
  搜索结果点击后滚到所属分区并把分区标题点亮
- 订阅页「规则 / 收藏」从竖排大卡片（96vp、52×52 图标块）改为横排胶囊，图标+文字整组居中，
  与上方操作行同高
- 推荐页搜索入口的 `›` 字形换成矢量图标（`chevron_right`），换肤与深色下与旁边图标同一套

### 12-07 内容

主题（MD3 紫粉 → 鸿蒙语义 + 华为阅读国风）
- 主色改黄栌橙（#B25534）、辅助色宇宙蓝（#0B4CC4），亮/暗两套共 43 个语义色重新定义
- 阅读器五套背景改为「既白 / 黄栌 / 青苔 / 月黑 / 纯黑」，正文对比度 7.5–13.2:1（浅色底全部 ≥7:1）
- 品牌色资源、图标/按钮/弹窗的强调色同步；错误色统一到 error 语义

规范
- 补 hoverEffect(HoverEffect.Highlight) 覆盖控件层与页面层，与按压态叠加的重复项去重
- 按钮/输入框高度统一到 36vp，自绘弹窗宽度加 400vp 上限

多端（手机 / 折叠屏 / 平板）
- 断点补到五档（XS 320 / XL 1440），内容最大宽度 720 / 840 / 960
- 折叠屏：监听 foldStatusChange 进入半折，信息条不预留、菜单面板不超半屏
- 阅读器正文限宽 900 / 780 / 720，翻页几何零改动
- 订阅页列数 3 → 3/4/6 随断点

新功能
- 首页「累计阅读书籍价格」：已读书籍豆瓣定价之和，独立一行；先出缓存、后台逐本补齐并显示进度；只统计人民币定价（台币/港币/美元跳过）
- 设置 · 高级：「允许重计算书源」开关 —— 部分书源用纯 JS 算签名（需数千万步），默认步数上限会误判死循环，开启后放宽

修复
- 设置页滑条数值文案不刷新（通用列表项字段缺 @Prop，父组件重建时被复用旧值）
- 书源管理输入关键词后列表不刷新（计数变了、列表没动）
- 发现页置顶不生效（改 customOrder 但按名称排序）+ 新增「取消置顶」
- 发现页打开一片空白（补骨架屏；排序从每次重建改为加载时一次 + 分组解析缓存）
- JS 解释器缺 `&=` `|=` `^=` 三个复合赋值，含这类写法的书源 jsLib 整段解析失败
- 豆瓣定价混币种：台币被当人民币计入总额

本地书解析（4 个解析器补齐）
- MOBI HUFF/CDIC 解压（BigInt 移植 Kotlin 64 位码表），补齐 azw3 支持
- EPUB 正文图片抽取：`<img>`/`<image>` 按章复制到按书隔离的图片目录，路径写进章节
- UMD 漫画型不再报「不支持」：JPG 图片块原样落盘，整本一章连续显示
- PDF 扫描页兜底：抽内嵌 JPG/JP2 流走图片章节通道，有图不再报「没有文本层」
- 新增 **CBZ**（ZIP 漫画包）：按自然序排图、按子目录分章，直接接漫画阅读器
- 新增 **FB2**（FictionBook 2.0）：复用本工程 XML 树解析，章节 + 内嵌 base64 图片
- 上述图片统一接入 MangaReaderPage：章节带图片时直接 file:// 渲染，不抓书源、不联网预取
- 10MB 以上超长章按字节偏移拆成约 512KB 子章，打开旧目录即时拆分并迁移阅读进度（不再闪退/回章首）

AI 工具（7 → 22，对齐上游全部）
- 只读 14 个：章节窗口/正文搜索/AI 产物/人物搜索与详情/知识搜索/大纲/记忆回忆等
- 写入 8 个：人物设定·事件·关系/知识条目/大纲节点/记忆存删/AI 产物，统一确认后才落库
- 章节类工具只读缓存、不联网；所有查询有界（章数/条数/字数封顶）

解析能力调研（NOTICE.md §2.0 记录取舍）
- 本地书解析器全部自研，未引入任何第三方解析库；调研过的开源项目逐一记录结论
- 3 个 UMD 实现无 LICENSE 不采用；mupdf 是 AGPL 不采用；pdfium(BSD-3) 可引入但需交叉编译，暂缓

安全与稳定性
- 用户可配置正则统一走 ReDoS 安全闸门（CSS 选择器/标题替换/高亮/书源匹配等 7 处）
- 翻页扫页动画定时器可取消，离页/换章不再有残余帧

## 1.0.5 更新

**书源搜索提速 + 封面兜底 + 导入强化。**

书源搜索
- 并发按设备能力自适应（性能高/中/低 → 12/8/4 路，平板/PC 再加，夹在 3–24），不再把整机拖死
- 搜索专用 DB 投影 + 分片让出，消除点搜索的启动卡顿（点热词 300ms 内出搜索界面）
- 结果按与关键字的相关度排序（完全匹配 > 前缀 > 包含 > 子序列 > 作者命中）
- 搜索资源治理：任务队列限并发替代一次建 4000 Promise、取消时销毁在飞请求、超时收敛（10s/20s）、结果上限 5000，长搜不再闪退

书源导入
- 兼容紧凑型 JSON：单行压缩、一行一条 JSONL、`{...}{...}` 拼接、注释/尾逗号、BOM 零宽字符
- 本地导入弹窗显示解码后的完整文件路径；修复「要选两次文件才生效」

封面与书架
- 封面全链路兜底：无封面/占位图自动从豆瓣获取，破解图床防盗链（带 Referer），按书隔离缓存
- 新书加入书架后台补目录，网络书未读角标恢复；补完封面返回书架直接可见，无需重启

界面
- 修复大屏下底部导航胶囊右侧贴边、末项被压窄

## 1.0.4 更新

**推荐页 + 豆瓣兜底 + 全局 UI 统一。**

推荐页
- 底部导航新增「推荐」tab，多书站聚合首页（QQ读书/七猫/番茄/豆瓣）
- QQ `__NUXT__` 解析器与四站解析器，分类聚合/热度排序/QQ 大图标横滑区
- 修封面空、角标遮挡、底栏遮挡、新书速递无法点击

豆瓣兜底
- 搜索按书名查豆瓣补封面；详情页加「豆瓣资料」卡片（评分/出版社/ISBN/装帧/定价等，无值显示「无」）
- 详情页无封面时豆瓣回填；搜索封面带入详情，加入书架不丢封面

UI 统一
- 5 个主页面标题栏统一（字号/加粗/居中）
- 右上角按钮统一 36vp 圆形实心 + 20vp 图标 + 按压反馈，位置/间距/垂直居中对齐
- 主色降饱和（#0A59F7→#0B4CC4）；AI 对话气泡多轮修复

功能与修复
- 自动备份（24h 间隔 + 三开关）；备份时间戳修复
- 「我的」页移除 AI 服务商，改在 AI 设置里以「AI 预设」呈现
- 漫画阅读进度落盘、翻页手势修复、断点续读
- 书源全选/反选后列表不刷新；朗读段/章图标对调；搜索书源状态面板默认收起

## 1.0.3 更新

**朗读的后台播控与浮动胶囊。**

实况窗 / 锁屏

- 4 个按键落地：上一章 / 下一章 / 上一段 / 下一段。靠 `setMediaCenterControlType`
  主动声明（API 26）—— 光注册监听不够，系统不会替应用猜该放几个键
- 启用播放队列，让上一章/下一章真正可用；跨章边界有兜底
- 卡片补上封面与真实书名（封面下载解码成 `PixelMap`，系统不加载 http 地址）
- 按字数 ÷（4.5 字/秒 × 倍速）估算本章时长，位置经
  `position.elapsedTime` 交给系统推算当前时间
- 快进/快退按系统给的 `time` 折算成段（内含 ×4 放大，15 秒约 20 段）

浮动胶囊

- 弹簧收缩式：收起只有封面圆圈（56×52），点开是完整播控（276×52），
  过渡用 `curves.springMotion`。点封面展开/收起，双击回播放页
- 播放时封面自转（60°/秒，6 秒一圈），暂停即停、不复位角度
- 应用级全局浮层（`OverlayManager`），所有页面可见
- 拖动跟手，且拖完不会误触展开

朗读本身

- 跳段先通知位置再合成：以前连点会把每次合成作废，一段都播不出来
- 进度落盘并与阅读页实时联动；换书时先存完旧书进度再起播新书

已知限制

- 实况窗**不画总时长进度条**：朗读是 TTS 逐段合成，没有连续音频流，
  系统侧 `MediaSynchronousSink: Get duration failed` 一直报。总时长改写进
  副标题文本（`第 7 章 · 本章约 12:30`），当前时间正常走动
- 卡片按键的图标由系统按控件类型渲染，应用无法自定义（"下一章"显示成
  "下一首"的样式）

## 功能

### 阅读

- 书源书籍与本地书籍统一阅读（EPUB / TXT / MOBI / AZW3 / UMD / PDF / HTML）
- **真分页**（不是滚动条）：按测得的真实字高排版，`Stack` 三层 + `translate` 实现翻页动画
- **9 档翻页动画**：覆盖 / 滑动 / 视差 / 淡入淡出 / 滚动 / 仿真 / iOS 卷曲 / 谷歌卷曲 / 无动画
- 字号、行距、字间距、字体、页边距、背景图、缩进、繁简转换
- 划线 / 高亮 / 笔记：7 种效果 + 7 色调色板，锚点定位（同一句多次出现取最近一处，正文被替换规则改过仍能定位）
- 全文搜索、书签、章节跳转、阅读进度（字符偏移，不是页号）
- 朗读：系统 TTS（CoreSpeechKit）+ 云引擎（HTTP TTS），支持离线音色与 AVSession 播控
- 段评气泡、文本选择菜单（复制 / 书内搜索 / 词典 / 翻译 / 问 AI / 划线 / 笔记）

### 书源与规则

- 书源规则引擎：CSS 选择器、XPath、JSONPath、正则、规则组合
- **书源 JS**：纯 TypeScript 写的 JS 解释器（`rule/js/interp/`），`java.ajax()` 由 C++ NAPI 提供同步 HTTP
- 书源编辑器（分「基础 / 规则 / 高级」三段）、规则调试页、登录页
- 书源导入 / 导出 / 在线导入 / 合并、书源在线体检、拖拽排序
- 替换净化规则、TXT 目录规则、字典规则、高亮规则、标签规则
- 漫画书源（图片类）

### RSS / 订阅

- RSS 源管理与文章阅读、已读记录

### AI

- 服务商配置（baseUrl / apiKey / 认证方式 / 对话路径）、模型档案、提示词预设
- AI 对话、带当前章节上下文的提问
- 工具调用（`AiToolCalling` / `AiToolExecutor`）

### 其它

- 书架分组、书籍详情、换源、阅读记录与统计
- 备份恢复（本地 / WebDAV）、缓存管理、文件管理
- 主题（跟随系统 / 亮 / 暗）+ MD3 色彩体系
- 崩溃记录（仅本机，不上报）

## 构建

### 环境要求

| 项 | 版本 |
|---|---|
| DevEco Studio / 命令行工具 | SDK 26.0.0（HarmonyOS NEXT） |
| JDK | 17 或 21 |
| 目标设备 | HarmonyOS NEXT，API 26 |

`build-profile.json5` 里 `compileSdkVersion = targetSdkVersion = compatibleSdkVersion = 26.0.0`。

### 用 DevEco Studio

打开工程根目录 → `Build` → `Build Hap(s)`，或用命令行：

```bash
hvigorw assembleHap --no-daemon
```

产物在 `entry/build/default/outputs/default/`。**未签名**，装到真机前需要签名。

### 用命令行工具（本工程开发环境）

```bash
# 一条命令：环境变量 + 编译 + 产物归档
bash /path/to/DevEco/scripts/build.sh
```

该脚本会自动加载 `env.sh`、检查 `HAP` 产物并归档到 `hap/` 目录。

### 签名（装真机）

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

不指定时构建仍会成功，但 `java.ajax()` 的 https 不可用（构建日志会给出 WARNING）。

## 测试

单测是纯 Node 跑的，**不需要鸿蒙设备**，也不需要编译整个工程：

```bash
cd test

# 跑单个
node reader_actions_test.js

# 跑全部
for f in *_test.js; do echo "== $f"; node "$f"; done
```

共 **85 个测试文件、6937 条断言**，覆盖：规则引擎、AI 协议、阅读器分页/锚点、
划线笔记、朗读、漫画、设置系统、备份导入导出等纯逻辑层。

```bash
node test/run-all.js          # 全量，退出码 0 = 全绿
node test/run-all.js --quiet  # 只列失败项
```

> 不要用 `for f in *_test.js` 的 shell 循环统计 —— 各文件汇总行格式不统一（三种），
> 只认一种会把另外 7 个文件当「没输出」，判据若再写成「解析不到也算通过」就会掩盖真失败。
> `run-all.js` 是 fail-closed 的：解析不出来的文件记 UNPARSED 并让退出码非 0。

### 测试覆盖的边界

`.ets` 文件通过 `test/ai_test_util.js` 的 `loadEts()` 用 TypeScript 编译器转译后执行，
因此**只有不依赖 ArkUI 运行时的纯逻辑能被测到**。UI 层（`build()` 里的内容）
无法静态验证 —— 这是本工程最大的验证盲区，改动 UI 后必须真机确认。

## 目录结构

```
entry/src/main/ets/
├── ai/            AI 协议、工具调用、会话编排
├── backup/        备份与恢复（本地 / WebDAV）
├── book/          书籍解析（EPUB / TXT / MOBI / AZW3 / UMD / PDF）
├── comic/         漫画加载与翻页
├── components/    可复用组件（隐藏 WebView、性能浮层等）
├── core/          领域模型与纯逻辑（分页、锚点、规则、动作注册表…）
├── data/          数据层
│   ├── dao/       23 个 DAO
│   ├── db/        Schema 与 DbProvider
│   ├── cache/     缓存
│   └── repository/
├── entryability/  应用入口（注入 JS 运行时、深链处理）
├── net/           网络与 WebView 抓取
├── pages/         77 个页面
├── playback/      播放控制
├── readaloud/     朗读（TTS 引擎、分句、缓存、WAV 编码）
├── rss/           RSS 解析
├── rule/          书源规则引擎
│   └── js/
│       ├── interp/ 纯 TS 的 JS 解释器  ← 生产链
│       ├── JsEngine.ets       ArkWeb 版（无生产调用方，历史遗留）
│       └── JsEvaluatorAdapter.ets
├── service/       后台服务（自检、在线体检、段评…）
├── settings/      设置项定义
├── theme/         主题与 MD3 色彩
├── ui/            基础 UI 组件
├── utils/         工具函数
└── viewmodel/     31 个 ViewModel

entry/src/main/cpp/   NAPI：同步 HTTP + mbed TLS
test/                 77 个 Node 单测
docs/                 设计与调研文档
```

## 已知限制

本工程刻意不做或尚未做的部分，**不要当 bug 报**：

| 项 | 说明 |
|---|---|
| 扫描件 OCR | 不做 OCR；但会抽内嵌 JPG/JP2 走图片章节通道显示（纯扫描无内嵌图才报错） |
| HUFF/CDIC 压缩的 MOBI | 已支持（1.0.6）；仅极少数畸形码表仍报错 |
| 无 ToUnicode 的 CID 字体 | 宁可不输出也不出乱码 |
| `dnsIp` / `proxy` 书源 | 鸿蒙 http 不支持自定义 DNS；代理未实现 |
| AI 流式输出 | 依赖底层 HTTP 是否支持流式 body，当前为「收全再按 SSE 累加」 |
| 波浪 / 虚线 / 荧光标记 | ArkUI `TextDecorationType` 只有实线与删除线，这三种退化为实线（颜色正确） |

接手这个工程请从这里入手：

| 文档 | 作用 |
|---|---|
| [HANDOFF-INDEX.md](HANDOFF-INDEX.md) | **当前状态 / 环境事实 / 已知阻塞**（权威入口，事实均经实测） |
| [HANDOFF-VERIFY.md](HANDOFF-VERIFY.md) | **真机验收清单** —— 上手第一件事 |
| [HANDOFF-GAP.md](HANDOFF-GAP.md) | 与上游逐项对照后的 P0/P1/P2 功能差距清单（任务定义仍有效） |
| [CONVENTIONS.md](CONVENTIONS.md) | 工程约定 |

> 其余 `HANDOFF-*.md` 为历史存档，其中的路径、命令与计数可能与现状不符，勿直接照抄。

## 许可证

**GPL-3.0**，继承自上游 legado。完整条款见 [LICENSE](LICENSE)。

本工程是 legado 的**修改版本**，修改说明与版权归属写在 `LICENSE` 末尾。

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

本项目为阅读器客户端，**不提供、不托管、不分发任何书籍内容**。书籍内容来自用户
自行导入的书源，其合法性与版权责任由内容提供方与用户承担。

请支持正版。使用本项目产生的任何版权纠纷与本项目作者无关。
