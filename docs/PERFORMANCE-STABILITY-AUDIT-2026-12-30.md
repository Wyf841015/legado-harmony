# legado-harmony 性能与稳定性审查（2026-12-30）

范围：`entry/src/main/ets` + `entry/src/main/cpp`，HEAD `b58007e`（已包含 v1.5.0、RSS 本地订阅源导入、全页面转场与按钮动效）。
方式：只读审查，逐条回读 `file:line`，正则回溯用本机 Node 实测；未修改生产代码、未编译、未真机验证。
基线：`docs/FULL-AUDIT-2026-12-12.md` 已修项（缓存保护名单、JS 正则、快照竞态、音量键、朗读角色规则、timer/测试等）未重复计入。

## 结论

**未发现新的 P0。** 确认 **4 个 P1、1 个 P2**，集中在三类：用户可控正则仍绕过 `SafeRegex`、RSS 列表/刷新路径的数据库与渲染放大、同步 HTTP 的响应体与 DNS 边界。

---

## P1-1 用户可控正则仍有 4 条主链路绕过 `SafeRegex`（可卡死 UI 线程）

**位置**
- `entry/src/main/ets/viewmodel/ReadBookViewModel.ets:176-196` `compileRuleRegex()` 直接 `new RegExp(body, flags)`；调用点：
  - `:2486` `applyReplaceRules()` 对整章正文跑用户替换规则；
  - `:1921`、`:1932` `applyContentRulePreprocess()` 编译书源 `ruleContent.sourceRegex` / `replaceRegex`。
- `entry/src/main/ets/rule/js/interp/JsBuiltins.ets:318-319` `s.split(sep.regex)`、`:393-394` `s.search(pattern.regex)`；
  `sep.regex` / `pattern.regex` 来自 `entry/src/main/ets/rule/js/interp/JsValue.ets:123-132` `ofRegex()` 的裸 `new RegExp(source, flags)`。`JsInterp.ets:822`（正则字面量）和 `:1765`（`new RegExp`）都走这里。
- `entry/src/main/ets/rule/xpath/XPath.ets:1209` `new RegExp(pattern).test(source)`（XPath `matches()`，规则来自外部书源，`source` 可为整页 HTML）。
- `entry/src/main/ets/book/TxtParser.ets:676-710` `compilePattern()` 直接 `new RegExp(src, flags)`；调用 `:617` / `:625` / `:1221`，编译用户 TXT 目录规则并扫描样本文本。

**问题**
2026-12-12 审计的 P1-2 已把 JS 解释器的 `test/exec/replace/match/makeRegex` 接上 `safeCompile`，`BookChapter`/`CastMarkup` 也已修；但上面 4 条路径仍直接构造并执行原始正则。`safeCompile()`（`rule/SafeRegex.ets:28-37`）正因为只做「风险识别」才拦得住 `(a+)+$` 这类回溯；裸 `new RegExp` 完全绕过它。

真实服务端/书源输入即可触发：书源 `ruleContent` 的 `sourceRegex`/`replaceRegex` 对正文整章执行，TXT 目录规则对整本书样本执行，XPath `matches()` 对外部 HTML 执行，JS 脚本可写 `"a".repeat(24)+"!".split(/(a+)+$/)`。ArkTS 的 `RegExp` 同步执行，主线程卡住会被系统按 `THREAD_BLOCK_6S` 判 AppFreeze。

**实测**（Node，模式 `/(a+)+$/`，输入 `'a'.repeat(n)+'!'`）：
`n=18 → 101ms`、`n=22 → 209ms`、`n=24 → 809ms`；n 再增大为秒级/更长。

**建议**
1. `ReadBookViewModel.compileRuleRegex` 改为 `safeCompile(pattern, flags)`（保留 `(?m)(?s)(?i)` 剥离逻辑）；`applyReplaceRules` 遇 `null` 跳过并在 `outcome.errors` 提示。
2. `JsValue.ofRegex` 不再预编译裸正则（`regex` 保持 `null` 或只保存 source/flags）；`JsBuiltins.split/search` 统一走 `makeRegex(pattern.regexSource, pattern.regexFlags, false)`，与 `replace/match` 一致。
3. `XPath.matches()` 和 `TxtParser.compilePattern()` 改走 `safeCompile`（TXT 的 flags 需保留 `m`）；高危规则跳过。
4. 补 4 条回归测试：`/ (a+)+$ /.test` 同类 pattern 在 split/search、ReadBookViewModel 替换、XPath matches、TxtParser 均被拦截并快速返回。

---

## P1-2 打开订阅文章页自动全量刷新，且全部文章逐行写入无事务

**位置**
- `entry/src/main/ets/pages/RssArticleListPage.ets:72-80`：`aboutToAppear` 每次 `vm.load()` 后立即 `vm.refresh()`。
- `entry/src/main/ets/viewmodel/RssArticleListViewModel.ets:138-149`：`options.incremental = false`；刷新后取 `subscriber.getArticles()` **全部**文章（含已存在、未变化的），调用 `dao.upsertAll(fetched)`，没有使用 `outcome.addedArticles`。
- `entry/src/main/ets/data/dao/RssArticleDao.ets:133-143`：`upsertAll` 在 `for` 循环中逐条 `await this.store.executeSql(...)`，无事务、无 batch。

**问题**
每次点开一个订阅源都会联网抓完整 feed，然后对全部条目执行 N 次独立 `INSERT OR REPLACE`。N 随历史文章增长（常见 RSS 源几十到几百条），打开页面从「读缓存」变成「网络 + 串行 N 次数据库写」；中途失败或退出时只有前一半落库（虽然可重试，但列表状态与数据库短暂不一致）。若多个源/大 feed，主线程调度压力和数据库 I/O 明显。

**建议**
- 只写 `outcome.added` + 需要更新的条目（给 `RssSourceOutcome` 增加 `updatedArticles`），不要全量重写 `fetched`。
- `upsertAll` 用 `beginTransaction` / `commit` / `rollBack` 包住整批，或使用 `batchInsert`；失败整批回滚并返回错误。
- 打开页面可先读缓存快速展示，网络刷新放后台且加「最近刷新时间」节流（例如 2 分钟内不重复抓），不要每次进入都强制全量。

---

## P1-3 RSS 列表未虚拟化，收藏页全表读取 `content`，文章行 key 含 `read/index`

**位置**
- `entry/src/main/ets/pages/RssFavoritesPage.ets:348-355`：`Scroll() { Column() { ForEach(this.visible()) } }`，一次性建出全部收藏卡片；`:123-125` 进入页面 `load()` 调 `dao.all()` / `dao.search()`。
- `entry/src/main/ets/data/dao/RssExtraDaos.ets:72-103`：`all()` 执行 `select *`，逐行读取 `description`、`content` 等全部列；`RssStar.content` 可含完整文章正文。
- `entry/src/main/ets/pages/RssArticleListPage.ets:472-477`：`List() { ForEach(this.vm.articles, ..., key = origin-link-index-read) }`。key 含 `index` 且含 `read`，任意一篇标记已读/未读都会改变 key，导致整表行重建。
- `entry/src/main/ets/viewmodel/RssArticleListViewModel.ets:105-115`：每次 `reloadFromDb()` 都调用 `starDao.all()` 重建收藏集合，连带加载所有收藏正文。

**问题**
1. 收藏页使用 `Scroll + Column + ForEach`，没有用 `List/Grid + LazyForEach`，收藏数增大后首帧同步创建全部卡片，内存和帧时间线性增长；项目已有 `ui/LazyData.ets` 的 `ArrayDataSource` 可用。
2. `RssStarDao.all` 的 `select *` 把正文列拉进内存，而文章列表页只需要判断「是否收藏」的 `origin+link` 集合；打开一篇文章列表却加载所有收藏正文，数据库序列化和内存占用都被放大。
3. 文章列表 key 含 `index/read`，违反稳定业务 ID key 的要求；已读切换会重建全部行，滚动位置和复用节点失效。

**建议**
- 收藏页改 `List + LazyForEach(this.rowSource)`，用 `ArrayDataSource`，key 固定 `origin|link`；分组过滤在 `setItems()` 时计算，不在 `build()` 里每次 `visible()` 重建数组。
- `RssStarDao` 增加 `allKeys()`（只 `select origin, link`）供 `RssArticleListViewModel.reloadStars` 使用；只有收藏页才需要 `content` 时可延迟加载正文。
- 文章列表改 `LazyForEach` + `ArrayDataSource`，key 改为 `${article.origin}|${article.link}`（业务主键），去掉 `index` 和 `read`；已读状态用 `replaceItem` 或行内刷新。

---

## P1-4 同步 HTTP 无响应体上限，DNS 不在总预算内，极端输入可 OOM / AppFreeze

**位置**
- `entry/src/main/cpp/sync_http.cpp:63-67` `WriteToString`：`out->append(ptr, total)` 无上限；`:349-358` raw recv 循环 `resp.append(buf, n)` 无上限；`:453-455` libcurl 只设 `CURLOPT_TIMEOUT_MS`，没有大小限制。
- `entry/src/main/cpp/tls_http.cpp:329-340` mbedTLS 读循环 `resp.append(...)` 无上限。
- `entry/src/main/cpp/sync_http.cpp:286` 和 `tls_http.cpp:81`：`getaddrinfo()` 在连接/读取 deadline 之外同步阻塞；`SyncRequest` 的 4~5s 总预算只从 `deadlineMs` 之后开始计时，DNS 慢查询可超过预算。

**问题**
同步 HTTP 跑在 ArkTS UI 线程（由 `JsInterp` / `SyncJsEvaluator` 调用）。4~5 秒 deadline 只能限制时间，不能限制内存：高速源在截止前可返回几十/几百 MB，`std::string` 持续增长导致 OOM / 应用崩溃；`curl` 回调路径同样无上限。DNS 解析若遇到慢 DNS/被劫持域名，可阻塞数秒以上，绕过 deadline，触发系统 `THREAD_BLOCK_6S`。

**建议**
- `SyncRequestOptions` 增加 `maxBodyBytes`（默认如 4~8MB）；raw recv / mbedTLS / `WriteToString` 三个路径统一累计，超限立即停止读取并返回 `[synchttp] 响应体过大`。
- 用带超时的异步 DNS（或把 `getaddrinfo` 放到工作线程/`getaddrinfo_a`，等待不超过剩余 deadline）；至少在连接前检查剩余预算，DNS 返回后再检查一次，超时直接失败。
- 针对「无限流响应」「慢 DNS」各补一条 native/单测回归用例（只测 mock socket / 小上限）。

---

## P2-1 规则标签分组仍直接 `new RegExp`

**位置**：`entry/src/main/ets/data/dao/RuleStyleDao.ets:261-284` `groupNameOfTags()` → `:277` `new RegExp(pattern).test(joined)`。

**问题**：标签分组规则由用户配置；输入 `joined` 是标签串（通常较短），风险低于 P1-1，但仍是旁路 `SafeRegex` 的用户可控正则点。建议改 `safeCompile(pattern)`，返回 `null` 时按非法规则跳过（不要退化成字面串匹配，以免改变行为）。

---

## 已核实未重复报告

- `docs/FULL-AUDIT-2026-12-12.md` 的 P1-1 缓存保护名单持久化、P1-3 快照竞态、P1-4 音量键注册、P1-5 朗读规则守卫、P2-1/P2-3 均已确认仍在当前代码中生效（未重报）。
- `rule/SafeRegex.ets` 的 4 道闸门本身实现正常；问题是调用方仍有绕过。
- 本轮全页面 `pageTransition`/`clickEffect` 改动只有转场和按压反馈，未见额外状态/定时器泄漏；页面转场 `duration 300/200` 未引入新的大对象分配。

## 建议修复顺序

| 项 | 成本 | 收益 |
|---|---|---|
| P1-1 正则旁路 | 1~2 小时 | 最高：直接防 UI 线程卡死，和既有 `SafeRegex` 体系一致 |
| P1-2 RSS 写入事务/增量 | 1 小时 | 高：打开订阅源速度与数据一致性 |
| P1-3 RSS 列表虚拟化 + 只查键 | 1~2 小时 | 高：长列表首帧/内存/滚动 |
| P1-4 同步 HTTP 上限 + DNS | 1~2 小时 | 中高：防 OOM/AppFreeze，需 native 编译后验证 |
| P2-1 标签规则 | 10 分钟 | 低中：补齐剩余正则入口 |

**未验证/边界**：本轮未编译、未真机跑；P1-4 的 DNS 阻塞时长依赖具体网络环境，代码上可证明不在 deadline 内；P1-1/P1-2/P1-3 为静态路径 + Node 正则基准实测。

## 修复状态（2026-12-30 当日修复）

| 项 | 状态 | 说明 |
|---|---|---|
| P1-1 正则旁路 | ✅ 已修 | `ReadBookViewModel` / `JsBuiltins` / `JsValue` / `XPath` / `TxtParser` / `RuleStyleDao` 统一走 `safeCompile`；JS 正则不再预编译裸 `RegExp`；`split/search/replace/match/matchAll` 全部走安全编译 |
| P1-2 RSS 全量刷新逐行写 | ✅ 已修 | `RssSourceOutcome` 增加 `updatedArticles`；刷新只写新增+更新；`RssArticleDao.upsertAll` 包事务 |
| P1-3 RSS 列表未虚拟化 | ✅ 已修 | `RssFavoritesPage` 改 `List + LazyForEach + ArrayDataSource`；`RssArticleListPage` 改 `LazyForEach` 并使用业务主键 key；`RssStarDao.allKeys()` 只查 `origin,link` |
| P1-4 同步 HTTP 边界 | ✅ 已修 | 增加 `maxBodyBytes`（默认 8MB）覆盖 curl/raw/TLS；DNS 改带超时解析（`ResolveWithTimeout`），预算纳入总 deadline |
| P2-1 标签规则 | ✅ 已修 | `RuleStyleDao.groupNameOfTags` 改 `safeCompile` |

验证：`bash /vol2/1000/DevEco/scripts/build.sh` → `BUILD SUCCESSFUL in 1 min 21 s`，`ERROR 数: 0`；
`rss_core_test.js` 228/0、`rss_local_file_import_test.js` 23/0、`rss_web_source_test.js` 69/0、
`js_interp_test.js` 159/0、`js_runtime_parity_test.js` 71/0、`js-regex-safe-compile-test.js` 18/0、
`tag_group_rule_test.js` 18/0、`xpath_semantics_test.js` 43/0、`jsonpath_semantics_test.js` 47/0。
未真机验证；未打包（按约定只编译 HAP）。
