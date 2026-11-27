# 交接文档 —— 真机闭环测试

> 本文写给接手的开发者。目标是让你在最短时间内知道：**这堆代码是什么状态、哪里能信、哪里必须自己验**。

---

## 1. 项目是什么

Android 开源阅读 App **legado**（HapeLee/legado-with-MD3，GPL-3.0，2657 个 `.kt` / 19.87MB Kotlin）
的 **HarmonyOS 7.0 / API 26 / ArkTS** 全量重写。

- 工程根：`/vol3/1000/hermes/legado-harmony`
- 包名：`com.hermes.legado`
- 目标：`compileSdkVersion` / `targetSdkVersion` / `compatibleSdkVersion` = `26.0.0`
- 规范：`CONVENTIONS.md`（含 ArkTS 硬规则：禁 `any` / 禁 `@ts-ignore` / 禁裸对象字面量 / 禁函数重载 / 动态属性用 `Map`）
- 任务台账：`TASKS.md`

---

## 2. 当前状态（可信度分层）

| 层 | 状态 | 可信度 |
|---|---|---|
| 规则引擎（HTML/CSS/XPath/JSONPath/正则/TTF/JS 桥接） | 完成 | **高** —— 有 1000+ 离线断言 |
| 数据层（66 表 / 57 实体 / 5 DAO / 4 Repository） | 完成 | **高** —— Schema 灌进真实 SQLite 逐列比对过 |
| 本地书解析（TXT/EPUB/MOBI/PDF/UMD/Markdown） | 完成 | **高** —— 131 条断言 + 真实文件验证 |
| 网络层（HttpClient/Cookie/限流/加密） | 完成 | **中高** —— 105 条断言与 Node crypto 逐字节对照 |
| 服务（章节缓存/整书下载/书源导入导出/WebDAV） | 完成 | **中高** —— 226 条断言 |
| 各页面 ViewModel | 完成 | **高** —— 3500+ 条断言 |
| **各页面 `build()`（ArkUI UI）** | 完成 | **低 —— 零静态验证，见第 4 节** |
| 朗读 / AI / 翻译 / RSS / 漫画 | 逻辑完成 | **中高** —— 有断言，但**播放器与网络出口未真机验** |

---

## 3. 怎么验证（三条命令）

```bash
# ① 类型检查（必须 0 错误）
cd /vol3/1000/hermes/legado-harmony/.compiler && ./run.sh

# ② 全部行为断言
cd /vol3/1000/hermes/legado-harmony && for t in test/*.js; do echo "── $t"; node "$t" 2>&1 | tail -2; done

# ③ 解析器专项
cd /vol3/1000/hermes/legado-harmony && node tools/book-parser-verify/test.js
cd /vol3/1000/hermes/legado-harmony && node tools/reader-verify/test.js
```

⚠️ **不要用 `./run.sh <单个文件>.ets` 检查页面类文件**。检查器只对命令行显式列出的文件做预处理（清空 `build()` 体），
被 import 的页面走原始内容 → `@Builder` 体原样喂给 TS parser → 报几十个假错。
`BookshelfPage` 报 47 个、`SearchPage` 报 89 个，全是假的。**页面一律用全量 `./run.sh`。**

---

## 4. ⚠️ UI 层零静态验证 —— 这是最大的风险

`.compiler` 的检查器会**把 `build()` 方法体整个清空**再检查。所以：

```typescript
build() {
  Text('x').fontSize('字符串不是数字').onClickNonsense(() => {})   // ← 一点错都不报
}
```

我实测过：把 ArkUI 真实声明（34 个 d.ts，2.9MB）拉下来、保留 `build()` 体，
结果只报 `TS1005` 语法错 —— 因为 `Column() { ... }` 是 **ets-loader 的编译器扩展**，
标准 TS parser 解析不了。详情见 `docs/UI-layer-verification-limits.md`。

**应对策略（已贯穿整个代码库）**：把逻辑全部挪出 `build()`。
所有会算错的代码（分页、进度换算、排序、过滤、格式化、token 预算）都写在 ViewModel
或独立模块里 —— 那部分能被真检查，也能被 Node 转译后跑断言（3500+ 条就是这么来的）。
`build()` 里只剩属性绑定和事件转发。

**所以真机测试时，UI 层的问题会集中在「样式没生效」而不是「逻辑算错」。**

---

## 5. 真机测试重点清单

### 5.1 最优先：ArkWeb 同步 JS 桥接（决定书源 JS 能不能用）

书源规则里的 `@js:` / `{{...}}` 需要 JS 引擎。方案是 ArkWeb + `registerJavaScriptProxy`
的 **同步 `methodList`**（`docs/P2.6-js-engine-design.md`）。

**未验证的结构性风险**：同步 proxy 在 ETS 主线程跑，而 HTTP 是异步 IO ——
`java.ajax(url)` 这种"同步拿响应体"的书源写法能不能成立，**只能真机验**。

验证入口已备好：`rule/js/jsrt.ets` 的 `JsRuntime.selfTest()`，挂载后 `onPageEnd` 自动跑并打日志。
若不通过，`java.ajax` 相关书源会失效，需要回头评估 QuickJS/NAPI 方案。

### 5.2 分页与阅读进度

一期是**滚动模式**（不碰分页），进度用**字符偏移** `durChapterPos`（不是页号）。要验：

- 滚动后退出 → 重进，是否回到同一位置
- 调字号后位置是否合理偏移（字符偏移应该跟字走，页号会飞）
- 若发现进度**反向**（往下滚但进度减），改 `ReadBookViewModel` 里的 `SCROLL_DELTA_SIGN` 一个常量

上游分页是三层块级排版流水线（`ReaderChapterBlockMeasurer` 54KB + `ReaderPaginator` 58KB +
`ReaderCanvasSurface` 201KB = 313KB），一期刻意没做。详见 `docs/P4.1-reader-pagination-real-architecture.md`。

### 5.3 各页面

| 验什么 | 注意 |
|---|---|
| 书架 | `LazyForEach` 在 500+ 本时的流畅度；`@State vm` + `@Observed` 单层字段刷新是否生效 |
| 阅读 | 逐段 `Text`（不是整章一个）在 3 万字章节的滚动性能 |
| 搜索 | 多源并发峰值是否 6；逐步返回是否真的逐个冒出来 |
| 详情 | 换源候选评分是否合理 |
| 书源 | 单条开关是否**不重拉全量**（就地换行对象） |
| 设置 | 主题切换是否全局即时生效（写 `AppStorage('appColorScheme')`） |
| 朗读 | `AvPlayerSink implements AudioSink` —— MediaKit 调用全包了 try/catch，失败应降级提示不闪退 |
| 漫画 | **自然排序**（`page2` 必须在 `page10` 前）；翻页方向默认**从右往左** |

### 5.4 已知的组件层限制

- `@CustomDialog` 必须由调用方传 `customStyle: true`，否则系统白底盖住自绘样式
- `Alignment.Center` 在组件里用数值 `4` 代替（`.compiler` 无 ArkUI 枚举声明，真机等价）
- `ListItem` 与 ArkUI 内建同名 → 用过的地方都别名成 `MdListItem`
- `BottomSheet` 拖拽手势只挂把手触控条（挂整个面板会与内部 `Scroll` 抢事件）

---

## 6. 明确不支持的项（不要当 bug 报）

| 项 | 原因 |
|---|---|
| 加密 PDF / 扫描件 OCR | 超出文本层抽取范围 |
| HUFF/CDIC 压缩的 MOBI | 实现量极大、覆盖书籍极少；报错里给了 calibre 转换命令 |
| 无 ToUnicode 的 CID 字体 | **宁可不输出也不出乱码** |
| `webView` / `webJs` 书源 | 需要 Web 组件介入，属后续阶段 |
| `dnsIp` / `proxy` 书源 | 鸿蒙 http 不支持自定义 DNS；代理未实现 |
| `type: 二进制` 响应 | 返回 `NOT_IMPLEMENTED` |
| 系统 TTS | 需 `@kit.MediaKit`，接口已留好 |
| AI 流式输出 | `@ohos.net.http` 无流式 body，是"假流式"（收全再按 SSE 累加），UI 拿不到增量回调 |

---

## 7. 目录导航

```
entry/src/main/ets/
├─ core/            57 个实体（对应上游 data/entities 全部 59 个）
├─ data/
│  ├─ db/           Schema.ets(1732 行 66 表) · DbProvider · Migrations
│  ├─ dao/          BookDao(124 方法) · BookChapterDao · BookSourceDao · ReadRecordDao · ReplaceRuleDao
│  └─ repository/   Book · Chapter · BookSource · ReadRecord
├─ rule/
│  ├─ html/         HtmlNode(1013) · HtmlParser(797) · CssSelector(1289)  ← 替代 jsoup
│  ├─ jsonpath/     JsonPath(2024)                                        ← 替代 jayway
│  ├─ xpath/        XPath(2103)                                           ← 替代 JsoupXpath
│  ├─ engine/       AnalyzeRule(2408) · AnalyzeUrl(1445) · RuleAnalyzer(1002)
│  ├─ js/           JavaBridge(J1 同步方法) · JsEngine · jsrt
│  ├─ TtfDecoder.ets(1621)  ← 字体反爬
│  └─ RegexRule.ets(1517)
├─ book/            TxtParser · EpubParser · MobiParser · PdfParser(3333) · UmdParser · MarkdownParser
├─ net/             HttpClient · CookieStore · Semaphore
├─ service/         ChapterCache · BookDownloader · CacheManager
├─ backup/          BookSourceIO · BookSourceChecker · BackupManager(WebDAV)
├─ readaloud/       SpeechSplitter · TtsEngine · ReadAloudController · SpeechCache · ...
├─ ai/              AiProvider · PromptBuilder · ChatSession · AiTaskRunner
├─ translate/       TranslateEngine · TranslateBatcher · DictLookup · TranslateCache
├─ rss/             RssParser · RssContentExtractor · RssSubscriber · RssRefreshScheduler
├─ comic/           MangaPageParser · MangaLoader · MangaReaderState · LocalMangaScanner
├─ ui/              11 个通用组件
├─ pages/           8 个页面（全部在 main_pages.json 注册）
├─ viewmodel/       6 个 ViewModel（逻辑都在这）
├─ theme/           ThemeTokens · ColorScheme(10 套) · ReaderTheme
└─ entryability/    EntryAbility（数据库初始化 + 沉浸式窗口）
```

---

## 8. 构建

本机已有华为官方 Command Line Tools 26.0.0.865（装在 `/vol2/1000/DevEco`），可真编译出 HAP：

```bash
bash /vol2/1000/DevEco/scripts/build.sh
# → BUILD SUCCESSFUL / 0 ERROR
# → entry/build/default/outputs/default/entry-default-unsigned.hap（未签名，6.7MB）
```

产出为**未签名** HAP，真机安装需要签名证书与 profile（见 §6 真机 agent 部分）。
`build-profile.json5` 已配好三个版本字段为 `26.0.0`，`AppScope/app.json5` 是 `com.hermes.legado`。

---

## 9. 优先级建议

按「投入产出比」排序：

1. **ArkWeb 同步 proxy 验证**（5.1）—— 不通的话书源 JS 这条路要重做，影响面最大
2. **装起来跑一遍首页** —— 先确认 8 个页面都能打开、不白屏
3. **书架 → 阅读 → 目录** 主链路
4. **一个真实书源**跑通搜索 → 详情 → 加书架 → 读章
5. 其余模块按需
