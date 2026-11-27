# 真机闭环测试交接文档（DEVICE-TEST-HANDOFF）

> 交付基线：`63d63cc`（**真编译 BUILD SUCCESSFUL / 0 ERROR，产出 `entry-default-unsigned.hap` 6.6MB**）。
> 交接对象：有 DevEco Studio / 真机 / 完整 HarmonyOS SDK 的闭环测试 agent。
> 工程根：`/vol3/1000/hermes/legado-harmony`，包名 `com.hermes.legado`，API 26。
> 编译环境：`/vol2/1000/DevEco`（华为官方 Command Line Tools 26.0.0.865 / hvigor 6.26.9 / JDK 21），详见其 `SETUP.md`。

> **2026-11-27 全面代码审查「全修」已完成**（4 批 commit：`270edea` / `f4c2044` / `b36766e` / `63d63cc`）：
> 修复 P0×3（嵌套事务双重 beginTransaction、主题键 `appColorScheme` 类型冲突、书源 URL scheme 校验）
> + P1×11 + P2×9，真编译每批 0 ERROR、25 个测试脚本每批全绿。
> 关键变化：新增 `data/db/StoreTransaction.ets` 共享事务守卫（6 处仓储/DAO 统一改调）；
> `EntryAbility.onCreate` 的 `appColorScheme` 改存 `Md3ColorScheme` 对象；`BackupPage` 装配
> `DefaultWebDavPort`；下载/书架页补 `onPageShow`；CookieStore 并发串行；HttpClient 编码 UTF-8 优先。
> 详细清单见本文 §9。

## 0. 一句话背景

Android 开源阅读 legado（GPL-3.0）→ HarmonyOS ArkTS 全量重写。
**本机（开发环境）已能真编译出 HAP，但没有真机，所有 UI 的运行时行为从未验证过**——
静态层面已做到：真 ArkTS 编译器 `assembleHap` 0 ERROR、全部业务逻辑进 ViewModel 并有 Node 转译断言、
自制检查器 0 错误、25 个测试脚本全绿。真机侧要做的就是把「能编译」变成「能运行」。

> 历史：首次真编译曾暴露 63 个 ArkTS 语义错误（自制检查器抓不到），已全部修复于 `fbad5e8`，
> 完整诊断与修法见 `/vol2/1000/DevEco/COMPILE-ERRORS.md`。

## 1. 环境与验证命令（在开发机 / 真机侧各跑一次）

```bash
# 真编译（本机可用）：BUILD SUCCESSFUL / 0 ERROR，产出未签名 HAP
bash /vol2/1000/DevEco/scripts/build.sh

# 静态全量（本机可用）：0 错误 / 195 诊断 / 22 文件为基线
cd /vol3/1000/hermes/legado-harmony/.compiler && ./run.sh

# 逻辑回归（本机可用，全部应 0 失败）：
node test/cache_download_viewmodel_test.js   # 90
node test/backup_viewmodel_test.js           # 64
bash test/run_comic_tests.sh                 # 292
bash test/run_settings_tests.sh              # 266
node test/local_book_loader_test.js          # 50
node test/font_anti_crawler_test.js          # 35
# …以及 test/ 下其余 *_test.js / run_*.sh（合计 ~4,400 断言）
```

真机侧只需 DevEco 打开工程 → 真机运行。遇到行为与预期不符，先对照
`docs/UI-layer-verification-limits.md`（build() 体被检查器清空的机制说明）。

## 2. 页面清单与每页验收点（路由 pages/*，共 11 个）

| 页面 | 入口 | 验收点 |
|---|---|---|
| BookshelfPage | 桌面 | 书架增删/分组/排序/搜索；长按多选；确认弹窗为 **Stack 遮罩 @Builder**（非系统 Dialog），点遮罩关闭 |
| ReaderPage | 书详情→开始阅读 | 翻页/菜单/进度保存；TXT/EPUB/MOBI/PDF/UMD/MD 六格式经 `LocalBookLoader` 分发 |
| BookInfoPage | 书架点书 | **「缓存整本/缓存未读」发起后跳 DownloadPage**；换源 BottomSheet；封面缓存 |
| SearchPage | 书架搜索 | 搜索/多源并发结果；点结果进 BookInfo |
| BookSourcePage | 设置入口 | 书源导入（JSON 单个/数组）/校验/启停 |
| SettingsPage | 设置 | 10 套配色写入 `appColorScheme`（注意 EntryAbility 写的是 string，页面 resolveColors 有兜底——真机若首帧配色不对，根因在 ability 侧） |
| ReadAloudPage | 阅读菜单 | 朗读播放/暂停/换源；页面与 TtsEngineStore 装配层为最后一批产出，**运行时零验证** |
| TtsEnginePage | 朗读设置 | TTS 引擎配置 |
| CacheManagePage | 设置→更多→缓存管理 | 总览/按天数清理/配额清理/全部清理（遮罩确认）/保护名单（保护后「清理」按钮置灰并拒绝） |
| DownloadPage | BookInfo 发起 | 进度条/暂停/继续/取消（遮罩确认）/失败续传/并发滑杆；与 BookInfo 共享 **sharedDownloader() 单例** |
| BackupPage | 设置→更多→备份与恢复 | 本地备份落盘 / 解析预览 / 三种书源冲突策略 / 恢复（遮罩确认）/ WebDAV 连接·上传·列表·拉取预览 |

**入口接线（已完成）**：SettingsPage「更多」分组 → 书源管理 / 缓存管理 /
备份与恢复（`otherSection`，router.pushUrl）；下载入口在 BookInfoPage「缓存整本/未读」。

## 3. UNVERIFIED 清单（优先打这些）

1. **ArkWeb 同步 proxy 能否同步返回 `java.ajax()` 响应体**——书源 JS 引擎核心路径，
   若不能同步，`rule/` 的 js 翻译层要改异步（影响面大，最先验证）。
2. **FontAntiCrawler 真书源效果**——合成样本全过，真字体跨映射还原未实测（正文乱码书源）。
3. **ReadAloudPage / TtsEnginePage 运行时**——页面是 429 限流期产出，无任何运行时验证。
4. **漫画进度映射**——「进度页 0-1000」↔ `durChapterPos` 换算、RTL、p001 > p2 自然排序怪癖。
5. **Stack 遮罩确认弹窗**——三层确认弹窗（删书/取消下载/恢复备份）的触摸穿透与 scrim 颜色。
6. **下载并发**——并发 > 4 时书源限流/重试栈（`retryBackoffMs`）表现。
7. **本地书 6 格式**——`LocalBookLoader` 分发链（TXT 需 >1000 字节章节间隔才识别多章，见 MIN_MATCH_GAP）。

## 4. 真机坑清单（历史验证过的，直接对照）

- `@CustomDialog` 必须 `customStyle: true` 才按组件样式画（本项目已改用页面内 Stack 遮罩，无此问题）。
- ArkWeb 加载失败错误码 `17100001` = 代理/网络层问题。
- `relationalStore` **没有** PRAGMA foreign_keys——外键逻辑在 DAO 层。
- LazyForEach 刷新：改数据源必须配合键值生成器，直接改数组内容不刷新。
- CEF/WebView 下 `<script defer>` 可能不执行（若后续加 Web 帮助页）。
- ~~`entryability/EntryAbility.ets` 把 `appColorScheme` 写成 string~~ —— **已修复（P0-2，`270edea`）**：
  `onCreate` 现写 `Md3ColorScheme` 对象，配色名另存 `appColorSchemeName`，`onForeground` 不再把它当 string 覆盖。
  真机首帧主题若仍异常，检查 `ColorSchemes.forDark()` 与 `@StorageLink` 联动，而非旧写法。

## 5. 设计取舍（不是 bug，验收时按此口径）

- 分组恢复**不落库**（P1 无 book_groups DAO），备份/恢复界面都如实标注数量。
- 书源冲突策略默认「覆盖」，可选跳过/副本；书籍按 bookUrl 覆盖。
- WebDAV 凭据只存进程内（MemoryBackupFilePort / 内存表单），重启需重填——
  真机阶段如需持久化，把两个 Memory 端口换成 preferences 实现即可，接口不变。
- 下载页是「控制台」，发起入口在书详情页（与 legado 上游一致）。
- Crypto 模块保留未接线（TD-7）；`analyzeRule` 的 `textDecoder` 钩子默认关闭，由书源 `queryTTF` 触发。

## 6. 回归纪律

- 每修一个真机问题 → `./run.sh` 保持 0 错误 + 跑对应 `test/*_test.js`。
- 改 ViewModel 逻辑必须同步改断言（多个套件有源码 regex 断言，改源码会挂测试）。
- ArkTS 硬规则见 `CONVENTIONS.md` §0（禁 any/@ts-ignore/裸对象字面量/重载/交叉类型）。


## 9. 全面代码审查「全修」记录（2026-11-27）

4 路并行 subagent 分模块审 + 主会话逐条 grep 回读核实（不采信自报）。共 4 批 commit，
每批真编译 `BUILD SUCCESSFUL / 0 ERROR`、25 个测试脚本全绿、工作树干净。净改动 26 文件 / +367 −125。

### 已修（P0×3 / P1×11 / P2×9）
| 级别 | 问题 | 修法 | commit |
|---|---|---|---|
| P0 | 4 仓储+2 DAO 对同一 store 双重 `beginTransaction` | 新增 `data/db/StoreTransaction.ets` 共享守卫（模块级深度计数，嵌套复用外层事务），6 处统一改调 | `270edea` |
| P0 | `appColorScheme` 键写 string / 读对象 / `onForeground` 覆盖 | `onCreate` 写 `Md3ColorScheme` 对象、名称另存、删 string 往返 | `270edea` |
| P0 | 书源 URL 无 scheme/私网校验 | `HttpClient.validateUrl`（http(s) 白名单 + 可配置私网拦截，默认放行保护局域网书源） | `270edea` |
| P1 | POST/PUT 等非幂等请求 5xx/超时被重放 | `request()` 仅 GET/HEAD 参与重试 | `270edea` |
| P1 | 302 后 `finalUrl` 只认 content-location | `resolveFinalUrl` 优先取 location 头 | `270edea` |
| P1 | `writeTextAtomic` rename 失败回退原地 TRUNC | 改为先 unlink 目标再 rename，绝不原地截断 | `f4c2044` |
| P1 | CacheManager 删 meta 缺失目录绕过保护名单 | `removeEntry` 加目录名白名单 + protect 传递 | `f4c2044` |
| P1 | WebDavClient.check 除 401/0 全判成功 | 仅 2xx/207 视为连通 | `f4c2044` |
| P1 | WebDAV 生产链路从未注入端口 | BackupPage 注入 `DefaultWebDavPort` | `f4c2044` |
| P1 | `@Entry` 带 `@Prop`（编译 WARN、恒空） | 两页改普通字段，统一 router.getParams() | `f4c2044` |
| P1 | 下载/书架页只在 aboutToAppear 刷一次 | 两页补 `onPageShow` | `f4c2044` |
| P1 | JsEngine TIMEOUT 后页面卡死连续超时 | 超时自动 `refreshPage()` | `b36766e` |
| P1 | CookieStore 并发读-改-写丢 cookie | `replaceCookie` 写队列串行 + `ensureLoaded` 单飞 | `63d63cc` |
| P2 | Rss 超时滞后任务反写 ok/水位 | generation token（`RssRefreshToken`） | `f4c2044` |
| P2 | TranslateEngine register/get 大小写键不一致 | register 统一 lowercase | `f4c2044` |
| P2 | RssSubscriber 数组长度不等静默截断 | 补 warn | `f4c2044` |
| P2 | ReadAloudPage bootFailed 返回跳过刷新 | bootFailed 分支清标志 + 重扫引擎 | `f4c2044` |
| P2 | XPath 递归无深度上限 | 512 层上限（可选参数，调用点不变） | `b36766e` |
| P2 | BookSourceIO merge catch 吞异常 | 用 `errorText` 记日志 | `b36766e` |
| P2 | GBK 解码 UTF-8 字节静默乱码 | 字节合法 UTF-8 时优先 UTF-8 解 | `63d63cc` |
| P2 | FontAntiCrawler http URL 静默跳过 | 补 warn（一期不支持是设计取舍） | `63d63cc` |
| P2 | FileUtils.exist catch 静默 | 补异常码日志 | `63d63cc` |

### 核实后判定「非缺陷/设计取舍」→ 未改（如实说明，别当遗漏）
- **comic 进度口径**：测试 `comic_core_test.js` 明确固化 `page/total`（末页 90%），是设计口径非 bug。
- **AiChatMessage.toSessionMessage 丢字段**：文件头明写 ai/ 层不消费分支态、partsJson 只落纯文本，是范围取舍。
- **contextWindow=0 除零**：`ChatSession.applyModelWindow` / `AiTaskRunner.budgetFor` 已有守卫，subagent 误报，已回退误改。
- **三页 `$r('app.color.*')` 换肤不跟随**：与 `Md3ColorScheme` 是两套色系，无法机械映射，需单独设计决策。
- **JsEngine `define` 落 window 全局**：文件头明写的共享 scope 设计（对齐 legado），改 IIFE 注入需 J3 analyze 层配合，属架构级。
- **55 个"孤儿"模块 / TD-7 Crypto**：多为预留移植层，接线属功能开发不是 bug；本轮登记不删除。
- **FontAntiCrawler http URL**：一期设计取舍，文件头与 SETUP.md 已标注。

### 真机侧仍需验（审查发现但静态/编译验不了）
- 主题首帧 `ColorSchemes.forDark()` + `@StorageLink` 联动、换肤是否真正跟随。
- WebDAV 真实服务器连通（注入的是真实 `DefaultWebDavPort`，此前只在测试里跑过）。
- 共享事务守卫在真机并发写下的串行语义（本地阅读器低频写，静态验证通过）。
- CookieStore 写队列 / Rss generation token 在真实并发响应下的行为。
- SSRF 校验默认放行私网，若导入不可信第三方书源需 `setAllowPrivateNetwork(false)` 收紧。

—— 交付即此文档 + git 仓库当前 HEAD。祝顺利。
