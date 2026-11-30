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

---

# 第二部分：逐页对齐进度与剩余任务（2026-11-30 追加）

> 以上 §1–§9 是更早一轮的交接（讲**整体架构与可信度分层**）。
> 以下是之后的 27 轮「逐页对照上游补功能」工作的交接，两者互补。

## 10. 当前快照

```
HEAD            b88b6ae
commit 总数      283
编译             ERROR 数: 0
测试             62 / 62 通过
.todo() 剩余     27
未上机 commit    20（e1f9ba2 → b88b6ae）
真机             离线，本轮 20 个 commit 一次都没上机
```

> **接手第一件事：先做 §12 批量装机验收，不要急着写新功能。**
> 这 20 个 commit 里大量依赖真机系统 API（`setWindowKeepScreenOn`、
> `PhotoViewPicker`、`DocumentViewPicker`、`ImageInterpolation`），
> 本地编译通过 ≠ 真机行为正确。

## 11. 本次 27 轮做了什么

从 `d154995`（38 个假设置诚實化）到 `b88b6ae`（书架阅读时长），共 20 个 commit：

```
b88b6ae  书架显示每本累计阅读时长（跨三层）
230d373  删除四项编造的气泡设置，换成上游真实两项
2283394  隐藏书名 + 优先自定义封面接上消费方
a7ba612  删除前二次确认开关接上消费方
e68aadb  漫画预加载开关与画质档位接上消费方
12c3833  启动刷新书架 + 紧凑列表接上消费方
8e29f1e  其它设置两项从「有 UI 无实现」变成真生效
94c312c  分组补私密/下拉刷新/本组排序三个入口
a048719  替换规则补导出与四种排序
32abbcb  书签支持导出 JSON 与 Markdown
a51bb52  底部导航可隐藏并支持透明度
021d363  阅读背景图（选图/淡化/清除）真正作用于阅读页
39aa684  沉浸材质用户开关真正生效 + 界面材质配置区
3ca0684  新增单本书阅读配置页（整页新建）
392a1f6  新增阅读概览页（整页新建）
1333a17  书源列表动作表补发现开关与复制地址
da86ae8  视频页补复制地址/外部播放器/上下章，音频补定时关闭
6df9c92  搜索结果补类型筛选与精确搜索
3f08506  书源编辑页补高级选项（事件监听/自定义按钮/脚本）
b3f10ec  漫画阅读器补双指缩放、双击缩放与缩放后拖拽
c671ff5  阅读页补重新翻译、浏览器打开、确认跳章
4d03bc9  目录页补更多菜单、多选增强与定位当前阅读
ffd97be  详情页补更多菜单与书籍级开关
1bf1223  订阅阅读页改用 WebView 渲染原文
dbf464b  订阅源管理补多选批量、分组过滤与管理
e1f9ba2  首页补齐备份/恢复链路与统计跳转
```

### 修掉的真 bug（验收时重点看）

1. **沉浸材质开关从未生效** —— `ImmersiveMaterialConfig.materialFor()` 注释写着
   「已判断用户材质开关」，实际 `material()` 在 `global === undefined` 时用硬编码
   `defaults()`，用户开关一次都没被读。已改为读 `MaterialPrefs`
   （AppStorage 同步读 + Preferences 落盘）。
   **教训**：注释承诺必须核对实现，这次是读注释再读代码抓到的。
2. **38 个假设置**（`d154995`）—— UI 能调、能存值，但零消费方。已灰显标「待实现」。
3. **4 个编造的设置项**（`230d373`）—— `setting.bubble.*` 的气泡大小/不透明度/
   震动/自动隐藏，上游根本没有。已删除换成上游真实的两项。

## 12. 第一优先：批量装机验收清单

按风险从高到低：

| # | 改动 | 验证点 |
|---|---|---|
| 1 | `setWindowKeepScreenOn` | 进阅读页不熄屏；**退出阅读页要恢复自动熄屏**（漏复位会一直占屏） |
| 2 | `PhotoViewPicker` 选背景图 | 选图成功、图**复制到沙箱** `filesDir/reader_bg/`、重启后仍在 |
| 3 | `DocumentViewPicker` 导出 | 书签导出 JSON/MD、替换规则导出 JSON，文件内容正确 |
| 4 | `ImageInterpolation` 画质档位 | low/medium/high 切换后渲染有可见差异 |
| 5 | 底部导航隐藏 | 隐藏后**不留空白条**、正文占满；透明度 <15% 时不该还能点到 |
| 6 | 紧凑列表 `dense` | 行高变紧但**点击热区仍够 44vp** |
| 7 | 书名掩码 | 书名变 ●●●（长度保留）；长按菜单显示真名 |
| 8 | 阅读时长 | 右侧「32% · 3 小时 20 分」；**同名不同书会合并**是已知限制 |
| 9 | 分组三件套 | 私密/下拉刷新/本组排序切换后重进页面仍在 |
| 10 | 两个整页新建 | 阅读概览页、单本阅读配置页能进得去、不崩 |

验收命令：

```bash
HDC=/vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/toolchains/hdc
$HDC tconn 192.168.1.62:41389        # 上次记录地址，端口可能已变
$HDC list targets                     # Unauthorized → $HDC kill 后重连，请用户在设备点「允许」

$HDC shell hilog -r                   # 清日志
# 手动操作应用
$HDC shell hilog | grep -iE "legado|ArkTS|JSAPP" | tail -100
$HDC shell snapshot_display -f /data/local/tmp/shot.jpeg
$HDC file recv /data/local/tmp/shot.jpeg ./shot.jpeg

$HDC shell aa force-stop com.hermes.legado   # 收尾必做
```

> **hdc 自动点击不可用**：`uitest uiInput click` 注入后焦点被最近活跃窗口（飞书）
> 抢走、应用退后台；`aa start` 返回 success 但不切前台。**只能只读验证**
> （dumpLayout / snapshot_display / hilog），深页面导航必须用户手点。

## 13. 剩余 27 项 `.todo()`

全在 `entry/src/main/ets/settings/SettingsPageDefs.ets`。
`.todo()` 语义 = **原项目有、本工程尚未实现**（UI 灰显，不伪装可用）。
基线：`grep -c "\.todo()" SettingsPageDefs.ets` → **27**。

### 13.1 上游有、但连功能本体都没有（8 项，最重）

| 键 | 前置工作 |
|---|---|
| `bubble.package` / `bubble.forceSoftware` | **段评 UI 本体没做**。只有 `BookSource` 的段评规则字段（迁移自 `rule/ReviewRule.kt`），阅读页无段评气泡渲染 |
| `download.threadCount` / `retry` / `wifiOnly` | **下载模块本体没有**（无 `DownloadManager`、无下载任务表）。`net/HttpClient` 的 retry 是 HTTP 层重试，不是下载重试 |
| `lab.enableJsEngine` / `xpathCache` / `parallelParse` | 解析引擎架构能力 |

### 13.2 需真接外部服务（6 项）

`translate.endpoint` / `apiKey` / `targetLang` / `autoTranslate` /
`keepOriginal` / `mergeParagraph`

翻译是**整块功能**不是开关：服务选型、密钥管理、失败降级、段落合并、原文保留渲染。建议单独立项。

### 13.3 漫画（3 项）

| 键 | 为什么没做 |
|---|---|
| `manga.rightToLeft` | 本工程漫画是**竖向连续滚动**（条漫），没有横向翻页，「从右到左」无处生效 |
| `manga.cropBorders` | 需图像处理（白边检测+裁剪） |
| `manga.doublePageLandscape` | 要 `List` → 横屏 `Grid` 双列，`ForEach` index 映射与缩放态重写 |

### 13.4 私密（3 项）

`hideRecent` / `blockPrivateNet`（书源请求禁指私网，SSRF 防护）/
`stripReferer` —— 后两项要做在 `net/HttpClient` 出站校验层，不是页面开关。

### 13.5 缓存与封面（3 项）

`cover.cacheRemote`（需落盘缓存+失效策略+清理入口）/
`cover.quality`（需按档位改请求尺寸，书源不一定支持）/
`other.cacheDirName`（改缓存目录需重启，有迁移风险，建议最后做）

### 13.6 基础设施缺失（4 项）

`lab.verboseLog`（**本工程没有 Logger 模块**，要先建分级/落盘/轮转）/
`lab.showPerfOverlay`（需性能采集，可基于 `hiTraceMeter`）/
`lab.strictRuleCheck`（需规则语法校验器）

## 14. 开发经验（踩过的坑，照着避）

### 14.1 ArkTS / 编译类

1. **方法名撞内置**：`valueOf` 撞 `Object.prototype.valueOf`，报错是
   `Argument of type 'XxxPage' is not assignable to parameter of type 'Object'`
   —— 完全看不出根因。改名 `valueLabelOf` 解决。同理避开 `toString` / `constructor`。
2. **改函数名必须 grep 全调用点**。`confirmDelete` → `confirmDeleteNow` 只改了一处
   （`:1584` 漏了），且新加的同名 boolean 让 `this.confirmDelete()` 变成
   「调用 Boolean」编译不过。**别信"我记得只有 N 处"，grep 才是真相**。
3. **测试断言源码模式时，源码改了必须同步改测试**。`bookshelf_delete_test.js:91`
   断言 `/private confirmDelete\(\)/`，改名后必挂。跑测试前先想这轮有没有动
   被断言的符号名。
4. **import 重复**报 `Duplicate identifier`；加 import 前先 grep 该文件是否已有。
5. **`@Entry` 的 `build()` 只能一个根节点**；`@Builder` 不能接收函数类型参数。
6. **`throw` 只接受 `Error` 及子类**，不能 throw 字符串。
7. **常量必须放文件级**（`@Component struct` 内不能声明 `const`），本轮
   `MAX_ZOOM` / `FILTER_TYPES` / `SORT_LABELS` 都踩过。

### 14.2 数据模型类

8. **`ReadRecord` 没有 `bookUrl`** —— 它是「设备 × 书名+作者」一条。
   按书聚合阅读时长只能按书名+作者匹配，**同名不同书会合并**。
9. **「实体有字段、UI 无入口」是本项目最多的缺口类型**（本次补了 4 处：
   `BookGroup` 的 `isPrivate`/`enableRefresh`/`bookSort`、`MaterialGlobalConfig` 四字段、
   `SettingsPageDefs` 的 `.todo()` 项）。**排查同类问题先看实体字段再看 UI 入口**。
10. **`ShelfBookCell.coverUrl` 是合并后的封面**，只存它就没法反选「优先自定义封面」。
    已加 `originCoverUrl` 单独留书源封面。
11. **跨层改动顺序**：实体加字段 → DAO/VM 加读写 → 页面消费，三处缺一就「有 UI 无效果」。
12. **DB 迁移在有真机之前别动**。需要加列的项（如 `BookGroup.groupColor`）宁可不动数据。

### 14.3 设置系统类

13. **`SettingItem.todo()`** = 原项目有、本工程没实现，UI 会灰显。
    **不要为了「看起来完成」去掉 `.todo()`** —— 必须有真实消费方才去标记。
14. **布尔存 `${key}.b`（1/0），字符串存 `key` 本身**。写消费方时别搞混。
15. **假设置比缺功能更糟**，它让差距统计失真。判断方法：去 `/vol2/1000/legado-ref`
    全仓搜该功能的 `PreferKey`，搜不到就要怀疑是编造的。
16. **不要用键名差集自动判定编造**。我方用语义化键名（`setting.other.confirmDelete`），
    上游用 camelCase 常量（495 个），键名体系不同 —— 按「尾部同名」比对会得到
    35 个「对不上」，其中绝大多数是真实功能。**此路不通，只能手工核语义**。

### 14.4 页面结构类

17. **设置子页都是 26 行的配置壳**（`SettingsListShell` + `SettingsPageDefs`），
    看到 26 行别以为是空壳。
18. **`showDeleteConfirmDialog()` 是书架删除的唯一入口**（单本/批量都走它），
    删除相关行为放这里，不要改调用点。
19. **半透明控件要连命中测试一起改**：底栏 `opacity < 15%` 时置
    `hitTestBehavior Transparent`，否则「看不见但能点到」。
20. **展示顺序不写库**：替换规则排序只重排内存 + 重建可见列表，
    不改用户持久化的顺序（实际生效顺序由库决定）。

### 14.5 文件选择类

21. **`PhotoViewPicker` 返回的外部 URI 重启后失效**，选中的图必须**复制到沙箱**
    （`filesDir/<用途>/`）。这是这类功能最常漏的一步。

## 15. 鸿蒙 7（API 26）UI 风格规范

本项目已沉淀 116 个 `HMOS_*` 设计令牌，全部在 `entry/src/main/ets/theme/HmosTokens.ets`。
**新页面一律用令牌，不写硬编码数值。**

### 15.1 尺寸与圆角

| 令牌 | 值 | 用途 |
|---|---|---|
| `HMOS_RADIUS_TAG` | 4 | 标签/徽章 |
| `HMOS_RADIUS_SMALL` | 8 | 小卡片、输入框 |
| `HMOS_RADIUS_CARD` | 16 | 标准卡片 |
| `HMOS_RADIUS_BUTTON` | 20 | 按钮 |
| `HMOS_RADIUS_SHEET` | 32 | 底部面板 / 弹窗 |
| `HMOS_RADIUS_FULL` | 999 | 胶囊、圆形头像 |
| `HMOS_TOUCH_TARGET_MIN` | **44** | **最小点击热区（无障碍底线，不许低于）** |
| `HMOS_ICON_SIZE_SMALL/NORMAL/LARGE` | 16 / 24 / 32 | 图标 |

> 紧凑模式（`dense`）也只把视觉内边距减半，`minHeight` 仍保 44 ——
> **视觉可以更紧，点击热区不能缩水**。

### 15.2 字体与文字层级

字体用**透明度分级**而非灰度色值，这是鸿蒙 MD3 风格的要点：

| 层级 | Alpha | 用途 |
|---|---|---|
| Primary | `0xE5`（#E5000000 / #FFFFFFFF） | 主文本、标题 |
| Secondary | `0x99`（#99000000 / #A9FFFFFF） | 副文本、说明 |
| Tertiary | `0x66` | 辅助信息、时间戳 |
| Fourth | `0x33` | 占位符、禁用 |
| Emphasize | `0xFF0A59F7` / `0xFF5EA1FF` | 强调/链接（浅色/深色不同） |

字号：`DISPLAY_L/M/S` = 56 / 48 / 38。**注意 `HMOS_FONT_CAPTION_M` 不存在**，
需要 12 号字就直接写字面量 `12`（本项目踩过）。

### 15.3 深色模式

- 所有颜色走 `colors` 对象（`this.colors.error` / `this.colors.primary` 等），
  **不写死色值**。
- 深浅色不是简单反色：Secondary 深色用 `0xA9FFFFFF`（不是 `0x99FFFFFF`），
  细节见 `HmosTokens.ets` 注释。
- `body { transition }` 这类主题过渡要挂在 `body` 上而不是 `:root`
  （主题类在 `body.theme-X` 上，变量才生效）。

### 15.4 页面骨架约定

- 列表用 `MdListItem`（`ui/ListItem.ets`，`AppListItem`），支持 `dense` / `destructive` /
  `showDivider` / 可选项。
- 顶栏动作多的页面用 `bindMenu` 收进「更多」，不在顶栏堆 5 个图标。
- 空状态、加载态、错误态三态要齐（本项目大部分页面已实现，新页面照做）。

## 16. 验证纪律（必须遵守）

1. **编译判据**：`bash /vol2/1000/DevEco/scripts/build.sh` → `ERROR 数: 0`。
2. **测试判据**：62 个测试文件**全绿**才是通过。
   统计脚本（**别用 `tail -3` 截断，会误判**）：
   ```bash
   ok=0; bad=""
   for f in test/*_test.js; do
     if node "$f" >/dev/null 2>&1; then ok=$((ok+1)); else bad="$bad $(basename $f)"; fi
   done
   echo "测试：$ok 通过 / 失败项:$bad"
   ```
3. **每轮记录 `.todo()` 计数**：`grep -c "\.todo()" SettingsPageDefs.ets`，
   作为「诚实度」指标 —— 数字只应因**真实现**而下降。
4. **提交信息必须写「未实现」清单**。用户明确要求过：只报喜会把差距藏起来。
5. **不要编造验证结论**。本地 Node 打桩通过 ≠ 真机正确；ArkWeb / 系统库 /
   网络环境的结论必须真机实测。
6. **真机调试收尾必须** `aa force-stop com.hermes.legado`。

## 17. 建议路线

1. **先验收 §12**（20 个 commit 逐个过真机），出问题直接在当前 HEAD 上修。
   宁可回头修，也别在未验收的基线上继续叠加。
2. 验收通过后按此顺序啃剩余 27 项：
   1. `lab.verboseLog` —— 先建 Logger，后面所有排查都受益
   2. `cover.cacheRemote` —— 独立、闭环、用户可感知
   3. `private.blockPrivateNet` / `stripReferer` —— 安全，做在 HttpClient 出站层
   4. `manga.doublePageLandscape` —— 布局重写，做完 `rightToLeft` 才有意义
   5. `translate.*` 整块立项（最大工程量）
   6. `download.*` + 段评 —— 「先建子系统」量级，单独立项
3. **不要假装完成**：新增功能同理，宁可少做，不要留假的「看起来能用」。
