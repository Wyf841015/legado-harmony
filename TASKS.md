# 阅读 3.0 鸿蒙版 — 重写任务规划

> 目标仓库：`HapeLee/legado-with-MD3`（GPL-3.0，Kotlin 19.87MB / 2657 个 `.kt` / 约 55–60 万行）
> 目标工程：`/vol3/1000/hermes/legado-harmony`（**HarmonyOS 7.0 / API 26**，ArkTS，`compileSdkVersion` / `targetSdkVersion` / `compatibleSdkVersion` 三者均为 `26.0.0`）
> 生成时间：2026-11-26

---

## 📊 实际进度快照（滚动更新）

> **2026-11-27 终态**：全部可离线完成的工作已收尾，进入真机闭环测试阶段。
> 交接文档：`docs/DEVICE-TEST-HANDOFF.md`（11 页验收点 / UNVERIFIED 优先级 / 真机坑）。

| 指标 | 实测值 |
|---|---|
| 代码规模 | **173 文件 / 108,904 行** |
| 类型检查 | **0 错误**（195 条 TS28040 提示，按 §6 允许忽略） |
| 行为断言 | **21 套件 / ~4,430 条 / 0 失败** |
| 实体覆盖 | **59 / 59**（上游 `data/entities`，AI 8 + 朗读语音 12 已补齐） |
| 页面 | **11 个**，全部在 `main_pages.json` 注册，**全部可达**（设置页「更多」→ 书源/缓存/备份；书详情 → 下载管理） |
| commit | HEAD `d008b65`（工作树干净） |

### 已完成的层

| 层 | 覆盖 | 验证强度 |
|---|---|---|
| **规则引擎** | HTML/CSS(3099) · JSONPath(2024) · XPath(2103) · 正则(1517) · TTF 解混淆(1621) · JS 桥接 · AnalyzeRule(2408) · AnalyzeUrl(1445) · RuleAnalyzer(1002) | **高**（1000+ 离线断言，替代 jsoup / jayway / JsoupXpath） |
| **数据层** | Schema(1732 行/66 表/75 索引/1 视图/14 种子) · DbProvider · Migrations · 5 DAO · 4 Repository | **高**（Schema 灌进真实 SQLite 逐列比对） |
| **本地书** | TXT(1270) · EPUB(1572) · MOBI(1812) · PDF(3333) · UMD(937) · Markdown(2113) | **高**（131 条断言 + 真实文件） |
| **网络** | HttpClient(899) · CookieStore(587) · Semaphore(363) · Crypto(1140) | **中高**（105 条与 Node crypto 逐字节对照） |
| **服务** | ChapterCache/BookDownloader/CacheManager(2025) · 书源导入导出+WebDAV(2734) | **中高**（278 条断言） |
| **UI** | 11 组件 · 11 页面 · 9 ViewModel | **逻辑高 / UI 零**（见 `docs/UI-layer-verification-limits.md`） |
| **朗读** | SpeechSplitter(536) · TtsEngine(912) · ReadAloudController(851) · SpeechCache · Transport | **中高**（303 条断言，播放器走接口注入未真机验） |
| **AI** | AiProvider(822) · PromptBuilder(651) · ChatSession(516) · AiTaskRunner(495) | **高**（850 条断言） |
| **翻译/字典** | TranslateEngine(519) · TranslateBatcher(624) · DictLookup · TranslateCache(334) | **高**（264 条断言） |
| **RSS** | RssParser · RssContentExtractor · RssSubscriber · RssRefreshScheduler | **中高**（228 条断言） |
| **漫画** | MangaPageParser · MangaLoader · MangaReaderState · LocalMangaScanner | **中高**（292 条断言） |
| **入口层** | EntryAbility · module.json5 · 11 页路由 · 应用图标 | 编译级 |

### 剩余未完成（全部依赖真机）

| 项 | 说明 |
|---|---|
| **真机闭环测试** | 交给有 SDK/真机的 agent，开工文档 `docs/DEVICE-TEST-HANDOFF.md` |
| UI 层视觉/交互 | `build()` 体无法静态检查，只能真机验 |
| ArkWeb 同步 proxy | 能否同步拿 `java.ajax()` 响应体——书源 JS 引擎关键路径，**真机最先验证** |
| 上游 5.5 万行 UI 的完整复刻 | 当前 11 页覆盖主链路（书架/阅读/详情/搜索/书源/设置/朗读/TTS配置/缓存/下载/备份），其余次要页面未做 |

> **2026-11-27 更新**：本机已装华为官方 Command Line Tools 26.0.0.865（`/vol2/1000/DevEco`），
> 首次真编译暴露 63 个 ArkTS 语义错误（自制检查器全漏），已全部修复于 `fbad5e8`，
> 现 `BUILD SUCCESSFUL` / 0 ERROR，产出未签名 HAP 6.7MB。
> 因此**「编译能否通过」不再依赖真机**，真机侧只剩运行时行为与签名安装。
> 完整诊断见 `/vol2/1000/DevEco/COMPILE-ERRORS.md`。

### 检查器的三个已知缺陷（会误导判断）

1. **单文件模式对含 `@Builder` 的项目不可用**：只预处理命令行显式列出的文件，被 import 的页面走原始内容 → `@Builder` 体原样喂给 TS parser → 报几十个假错。页面一律用全量 `./run.sh`
2. **`build()` 体被整个清空**：UI 层零类型检查。已在代码库层面应对——逻辑全部挪出 `build()`
3. **只做 TS 类型检查，不做 ArkTS 语义约束**（最重要）：自制检查器用 ohos-typescript 4.9.5，
   禁 `any`/`unknown`、禁 prototype 赋值/Function.call、组件命名与字段冲突、import 位置、
   `Dimension` branded 类型、结构化类型等 **ArkTS 子集规则一条都不检查** —— 曾出现
   「自制 0 错误、真编译器 63 错误」。`./run.sh` 只能当快速语法检查，
   验收一律以 `bash /vol2/1000/DevEco/scripts/build.sh` 的真编译为准。

详见 `docs/tech-debt.md`。

---

## 0. 硬约束（每个任务都必须遵守）

| 约束 | 说明 |
|---|---|
| **无鸿蒙 SDK** | 本机没有 DevEco / hvigorw / ohpm，**不能出 HAP**。验证手段只有 `.compiler` 的 ArkTS 类型检查 |
| **类型检查是唯一验收线** | `cd .compiler && ./run.sh` 必须 0 错误 |
| **ArkTS 严格模式** | 禁 `any`、禁 `@ts-ignore`、禁裸对象字面量（必须显式 interface），禁 `Object.assign` 伪类型 |
| **GPL-3.0** | 重写版必须同样开源，文件头保留来源说明 |
| **API 26 基线** | 不做向下兼容，`@since 26.x` 的 API 可直接用；`uiMaterial`（液态玻璃）、`relationalStore` / `media` 的 26 新接口优先 |
| **不臆造 API** | 用了什么 `@ohos.*` / `@kit.*` 接口，必须在 `.compiler/types/api/` 里有对应 `.d.ts` 声明；没有就先跑 `fetch-types.js` 拉 |

---

## 1. 总览：源码体积分布（实测，按需重写的工作量依据）

| legado 模块 | 文件数 | 体积 | 鸿蒙对应目录 |
|---|---:|---:|---|
| `ui/book`（阅读器+详情+漫画） | 290 | 4657 KB | `ets/reader`, `ui/` |
| `ui/widget`（组件库） | 242 | 1621 KB | `ets/ui` |
| `ui/main`（书架） | 67 | 1115 KB | `ets/pages`, `ui/` |
| `data/repository` | 149 | 1116 KB | `ets/data/repository` |
| `ui/config`（设置） | 87 | 698 KB | `ets/ui`, `pages` |
| `help/readaloud`（朗读） | 53 | 495 KB | `ets/service` |
| `help`（http/config/storage） | 189 | 1428 KB | `ets/net`, `utils` |
| `feature`（142） | 142 | 1224 KB | 分散 |
| `model/analyzeRule`（书源引擎） | 11 | 154 KB | `ets/rule/engine` |
| `model/localBook`（本地书解析） | 16 | 179 KB | `ets/book` |
| `data/dao` | 49 | 183 KB | `ets/data/dao` |
| `data/entities` | 78 | 160 KB | `ets/core` |
| `domain`（use case） | 212 | 584 KB | `ets/data/repository` |
| `lib/mobi` | 34 | 53 KB | `ets/book` |
| `lib/icu4j` | 8 | 158 KB | `ets/utils` |

---

## 2. 阶段划分

### P0 — 地基（串行，主会话负责）

| ID | 任务 | 产出 | 状态 |
|---|---|---|---|
| T0.1 | 鸿蒙工程骨架 | `AppScope/`, `build-profile.json5`, `oh-package.json5`, `entry/` | ✅ 已完成 |
| T0.2 | ArkTS 类型检查系统 | `.compiler/`（复用 harmony-cam-server 那套，415 个 d.ts） | ✅ 已完成（55M，改 `PROJECT` 指向本工程，实测 0 错误） |
| T0.3 | 核心数据模型 | `ets/core/*.ets` | ✅ **已完成**：11 个文件 / 约 3200 行 / 类型检查 0 错误（Book, ReadConfig, BaseBook, BookChapter, BaseSource, BookSource, ReadRecord, ReadRecordSession, Bookmark, BookGroup, SearchBook） |
| T0.4 | 通用工具层 | `ets/utils/` | ✅ **已完成**：5 文件 3733 行（Codec/JsonUtils/StringUtils/DateUtils/FileUtils） |
| T0.5 | 编码规范 + 任务台账 | `CONVENTIONS.md` / 本文件 | ✅ |

### P1 — 数据层（可 3 路并行）

| ID | 任务 | 参考源 | 产出 | 并行 |
|---|---|---|---|---|
| T1.1 | relationalStore 封装 + 建表 DDL | `AppDatabase.kt` + `data/entities/*.kt` | `ets/data/db/` | A ⏳ 进行中 |
| T1.2 | DAO 层 | `data/dao/*.kt`（49，BookDao 达 48KB） | `ets/data/dao/` | B ⏳ 进行中（Book+Chapter / Source+ReadRecord+ReplaceRule 两路） |
| T1.3 | Repository — 书籍/章节 | `data/repository/Book*`, `Chapter*` | `ets/data/repository/` | C |
| T1.4 | Repository — 书源/订阅 | `data/repository/BookSource*`, `Rss*` | `ets/data/repository/` | D |
| T1.5 | Repository — 阅读进度/书签/替换规则 | `data/repository/ReadRecord*`, `Bookmark*`, `ReplaceRule*` | `ets/data/repository/` | E |

### P2 — 网络与规则引擎（**核心难点**，可 4 路并行）

| ID | 任务 | 参考源 | 产出 | 并行 |
|---|---|---|---|---|
| T2.1 | HTTP 客户端（Cookie/重试/代理/UA/并发限流） | `help/http/*.kt`（16） | `ets/net/` | A ✅ **已完成**：HttpClient(899)+CookieStore(587)+Semaphore(363) |
| T2.2 | HTML 解析（替代 Jsoup） | `AnalyzeByJSoup.kt` | `ets/rule/html/` | ✅ **完成**：HtmlNode(1013)+HtmlParser(797)+CssSelector(1289)=3099 行，146 断言+3000 例模糊测试 |
| T2.3 | XPath 引擎（替代 JsoupXpath） | `AnalyzeByXPath.kt` | `ets/rule/xpath/` | C ⏳ 进行中 |
| T2.4 | JSONPath 引擎（替代 jsonPath） | `AnalyzeByJSonPath.kt` | `ets/rule/jsonpath/` | ✅ **完成**：JsonPath.ets 2024 行，146 断言（修 4 个真 bug） |
| T2.5 | 正则 + TTF 字体解混淆 | `AnalyzeByRegex.kt`, `QueryTTF.java`(37KB) | `ets/rule/` | ✅ **完成**：TtfDecoder(1621)+RegexRule(1517)，真实字体 PUA 样本 187 断言逐字还原 |
| T2.6 | **JS 引擎** | `help/JsExtensions.kt`(38920B/100签名), `modules/rhino/*`(31) | `ets/rule/js/` | F ⏳ J1 进行中（方案见 `docs/P2.6-js-engine-design.md`：**ArkWeb 同步 proxy，纯 ArkTS**） |
| T2.7 | 规则引擎主控（AnalyzeRule + AnalyzeUrl） | `AnalyzeRule.kt`(34KB), `AnalyzeUrl.kt`(35KB) | `ets/rule/engine/` | G |

### P3 — UI 基础（可 3 路并行）

| ID | 任务 | 参考源 | 产出 |
|---|---|---|---|
| T3.1 | 主题/配色（MD3 → ArkUI tokens，含 10 套预设 + API 26 uiMaterial） | `ui/theme/*`(31) | `ets/theme/` ✅ **已完成**：ThemeTokens(472)+ColorScheme(1285, 10套940色通道逐值相等)+ReaderTheme(456)+ImmersiveMaterialConfig(410) |
| T3.2 | 通用组件 Part1（Dialog/Toast/Sheet/列表项） | `ui/widget/*`(242) | `ets/ui/` |
| T3.3 | 通用组件 Part2（选择器/输入/开关/滑块/加载态） | 同上 | `ets/ui/` |

### P4 — 主要界面（可 4 路并行）

| ID | 任务 | 体积 | 产出 |
|---|---|---:|---|
| T4.1 | 书架页 | 1115 KB | `ets/pages/Bookshelf.ets` |
| T4.2 | 书籍详情页 | 108 KB×n | `ets/pages/BookInfo.ets` |
| T4.3 | **阅读页 + 翻页引擎**（最重） | 197+165+123 KB | `ets/reader/` |
| T4.4 | 搜索页 / 目录 / 书签 / 笔记 | — | `ets/pages/` |
| T4.5 | 设置页 / 书源管理 | 698 KB | `ets/pages/` |

### P5 — 本地书籍解析（可 3 路并行）

| ID | 任务 | 参考源 | 产出 |
|---|---|---|---|
| T5.1 | TXT（编码检测 + 章节切分 + 规则） | `model/localBook/*Txt*` | `ets/book/TxtParser.ets` |
| T5.2 | EPUB（69 文件 447 KB） | `model/localBook/*Epub*` | `ets/book/EpubParser.ets` |
| T5.3 | MOBI/AZW3（34 文件 53 KB） | `lib/mobi/*` | `ets/book/MobiParser.ets` |
| T5.4 | PDF | `PdfFile.kt` | `ets/book/PdfParser.ets` |

### P6 — 增强功能（可 4 路并行）

| ID | 任务 | 参考源 | 产出 |
|---|---|---|---|
| T6.1 | 朗读 TTS（53 文件 495 KB） | `help/readaloud/*` | `ets/service/` |
| T6.2 | 缓存 / 离线下载 | `model/cache/*` | `ets/service/` |
| T6.3 | 订阅 RSS（28 文件 261 KB） | `ui/rss/*`, `model/rss/*` | `ets/rss/` |
| T6.4 | 漫画（25 文件 165 KB） | `ui/book/manga/*` | `ets/comic/` |
| T6.5 | 翻译（139 文件 1089 KB） | 翻译相关 | `ets/translate/` |
| T6.6 | WebDAV 备份/恢复 | `lib/webdav/*` | `ets/backup/` |
| T6.7 | 书源导入导出（JSON） | — | `ets/backup/` |

---

## 3. 执行策略

1. **不允许"一次全写完"**：55 万行无法单轮交付。按 P0 → P1 → P2 → P3/P5 → P4 → P6 顺序推进。
2. **每个批次结束必须**：跑 `.compiler` 类型检查到 0 错误 + 更新本文件的状态列 + git commit。
3. **并行方式**：同一阶段内标 A/B/C… 的任务互不依赖，可同批派发 subagent；不同阶段的同名并行位（如 P1-A 与 P2-A）含义不同，不冲突。
4. **参考代码获取**：subagent 用 GitHub raw 拉取单个源文件精读，不要整仓 clone（103 MB 且网络不稳）：
   `https://raw.githubusercontent.com/HapeLee/legado-with-MD3/main/<path>`

---

## 4. 进度台账

| 阶段 | 状态 | 类型检查 | 备注 |
|---|---|---|---|
| **P0–P6 全部** | ✅ **离线部分全部完成**（2026-11-27 终态） | **0 错误 / 195 诊断 / 22 文件** | 173 文件 / 108,904 行 / 21 套件 ~4,430 断言 0 失败 / 11 页全注册全接线；历史分阶段明细见 git log，终态交接见 `docs/DEVICE-TEST-HANDOFF.md` |
  
## 5. 已踩过的坑（避免重复）

| 坑 | 现象 | 对策 |
|---|---|---|
| subagent 把时间全花在找文件 | 5 个 agent 全部 60s 超时零产出 | 先用 `git sparse-checkout` 把参考源码拉到本地 `.reference/`（199 个 .kt / 2.4MB），并在 context 里写死绝对路径 |
| `.reference` 被 git 记成 gitlink | `git ls-files -s` 显示 `160000`，别人 clone 出来是空目录 | 加进 `.gitignore`，需要时重跑 sparse-checkout 重建 |
| Kotlin interface 带默认方法体 | ArkTS interface 不支持方法体 | 落成 `abstract class RuleVariableEntity` + 具体类 `BaseBook`，Book/SearchBook 改为继承 |
| 两路 subagent 产出互相不知道 | SearchBook 平铺字段、没 implements BaseBook | 主会话做整合：删 16 个重复字段块 + 2 个重复 variableMap()，净减 86 行 |

## 6. 技术债 / 待整合项

| 项 | 说明 | 何时处理 |
|---|---|---|
| `BookChapter.ets` 内联了 MD5 / 1513 对繁简表 / URL 绝对化 | 写它时 `utils/` 还不存在。`utils/Codec.ets` 已有 MD5/URL 能力 | 繁简表要抽到 `utils/CjkConvert.ets`（JS bridge 的 `t2s`/`s2t` 也要用），P2 收尾时统一 |
| `BookSource.loginInfo` 明文存储 | legado 用 AES（androidId 派生密钥），鸿蒙无 androidId 等价物 | `utils/Crypto.ets` ⏳ 进行中，落地后替换 |
| `utils/Codec.ets` 3 条 TS28040 | `cryptoFramework` 同步 MD 接口标注「可能抛异常」，故意不吞 | 保持；摘要算错比崩更糟 |
| `net/HttpClient` 的 `finalUrl` 不可靠 | `@ohos.net.http` 不暴露重定向后的 URL，只在响应带 `content-location` 时准确 | 书源规则若依赖真实 URL 需另想（如手动跟随跳转） |
| `net/HttpClient` 无法自动区分持久/会话 cookie | `HttpResponse.cookies` 无属性信息 | 调用方解析 Set-Cookie 后走 `setSessionCookie()` |
| multipart 上传未实现 | 已明确声明（非占位） | 书源需要传图/传文件时补 |
| `BookGroup.getManageName()` 去掉了 context 参数 | 原依赖 Android `R.string`，改为硬编码中文 | i18n 阶段交给 UI 层 |

## 7. JS 引擎（P2.6）关键结论摘要

详见 `docs/P2.6-js-engine-design.md`，这里只留最容易忘的三条：

1. **方案定了**：`registerJavaScriptProxy` 的 `methodList` 参数是**同步方法列表、可返回值**，对上书源 JS 的 `var h = java.ajax(url)` 语义。纯 ArkTS，不需要 QuickJS/NAPI。
2. **必须挂常驻隐藏 Web 组件**：`WebviewController` 脱离 Web 组件会抛 `17100001`，不能凭空 new 一个就用。
3. **最大未验证点**：同步 proxy 在 ETS 主线程执行，而 HTTP 是异步 IO —— `java.ajax()` 返回前拿不到响应体。J1（纯计算）能过不代表 J2（HTTP）能过，**必须实测**。
