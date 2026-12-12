# legado-harmony 全面评估（2026-12-12）

范围：418 个 .ets / 227,610 行；211 个测试文件。HEAD 之前 `42d7b38`。
方法：3 并行子代理分维度审（阅读器核心 / 规则引擎 / ViewModel 状态）+ 主 agent 逐条回读 file:line 与实测验证。
本轮**只评估，未修改任何生产代码**；对比工具 `tools/page-curl-compare.html` 属上一轮产物。

## 结论

**没有 P0。** 确认 5 个 P1、3 组 P2。其中 2 个是能直接复现的真 bug，2 个是异步竞态（后果需真机确认），1 个是待验证输入条件。

### 旧审计核对（不重复计入）

`docs/FULL-AUDIT-2026-12-07.md` 的 P1 ReDoS 旁路（8 处）**已全部修**：8 处均改成 `safeCompile`（`BookChapter.ets:478` 行号未变但代码已换）。P2 的 `sweepTimer` / 24ms settle 也已修。
本次发现的新旁路在 **JS 解释器内部**（`JsBuiltins` / `JsInterp`），不是旧报告那 8 处。

---

## P1-1 缓存保护名单重启即丢（最确定，直接可修）

- **位置**：`pages/CacheManagePage.ets:42` → `new CacheManageViewModel(new DefaultCacheStore(), new MemoryCacheSettingsStore())`；`viewmodel/CacheManageViewModel.ets:501-509`
- **证据**：全仓 `implements CacheSettingsStore` **仅 1 处**（grep=1），就是内存版。类注释 `499-500` 自己写着「保护名单重启即失——真机持久化由装配层换 preferences 实现」，但装配层从未替换。`data` 是 `Map<string,string>`，进程重启归零。
- **可证明后果**：`toggleProtect()`(:273-283) 加入的保护书籍、`ageDays`/`quotaMB`(:294/300) 全在内存。重启后 `clearByAge`(:342) / `enforceQuota`(:430) 拿空保护名单执行 → **用户特意保护的书被清理，需重新联网下载**。
- **修法**：加一个 `PrefsSettingsStore implements CacheSettingsStore`（复用 `AppPrefs`），装配处替换内存版；接口不用改。补一条「写入→重建 VM→读回」的单测。

## P1-2 JS 解释器正则绕过 safeCompile（实测卡顿）

- **位置**：`rule/js/interp/JsBuiltins.ets:154/159/162`（`re = new RegExp(source, flags)` 后直接 `test/exec`）、`:577`（`makeRegex` 直接 `new RegExp(source, f)`）；`JsInterp.ets:821/2850-2851`
- **证据**：书源 JS 的正则字面量走这里，只 `try/catch` 语法错，不调 `analyzeRisk/safeCompile`。`safeCompile('(a+)+$')` 在 `test/safe_regex_test.js:29` 已断言返回 null（11/11 通过）；而裸 `/(a+)+$/.test('a'.repeat(n)+'!')` **我本机实测**：n=18 → 102ms，n=22 → 212ms，n=24 → **834ms**，n=26 6s 未返回。JS 在 UI 线程同步执行（解释器文件头自述会卡死主线程），4MB 长度闸只加在 `indexOf/lastIndexOf/includes`，正则方法不受覆盖。
- **可证明后果**：同一条恶意正则写进正文解析链会被 `RegexRule` 拦下并自动停用，写进书源 JS 则绕过守卫，单次即可卡住 UI 秒级。
- **修法**：`makeRegex` / 正则方法分派 / `split` / `webViewGetSource` 统一走 `safeCompile`，返回 null 时跳过并记日志；正则输入加长度上限。

## P1-3 快照异步回调在页面销毁后写状态（10–14MB 泄漏）

- **位置**：`pages/ReaderPage.ets:1409-1421` `componentSnapshot.get(...).then(pm => { this.curlSnapshot = pm; AppStorage.setOrCreate('readerCurlSnapshot', pm); ... })`；`:1399-1406` `discardSnapshot()`
- **证据**：回调无存活/代次校验。`aboutToDisappear`(:668-675) 调 `discardSnapshot()` 只释放当时已持有的 pm；飞行中的 `get` 回调随后把新 pm 写回死页面和 AppStorage，永不 `release()`。代码注释 `:1392` 自己标注一屏 10–14MB。
- **可证明后果**：每次在快照抓取窗口内退页，泄漏 1 张整屏原生图（10–14MB）；`@StorageLink` 还持有死页面引用。**不是每翻一页泄漏**（下一次翻页会释放上一张），只发生在离页竞态。
- **修法**：加 `destroyed` 标志 + `captureGen` 计数；回调里若 `destroyed || gen !== captureGen` 则 `pm.release()` 后 return。

## P1-4 音量键注册与页面销毁竞态（后果待真机确认）

- **位置**：`pages/ReaderPage.ets:730-744` `loadVolumeKeySetting()` 在 `await AppPrefs.getNumber` 后才 `registerVolumeKeys()`；`:669` `aboutToDisappear` 只调一次 `unregister`，此时 `volumeRegistered=false` 直接返回。
- **证据**：`aboutToAppear` 里 fire-and-forget 调该方法，await 窗口内退页时无存活校验。
- **后果分级**：能证明的是「可能把监听器注册到已销毁页面」。华为 InputKit 的 `on('keyPressed')` 会屏蔽系统音量默认响应，只有 `off` 恢复；但页面销毁后 `getContext` 是否仍有效、注册是否真的成功，**静态不能确证**，需真机验证。按能证明的那一层定 P1。
- **修法**：`destroyed` 标志 + `aboutToDisappear` 置位，register 前检查；已销毁则 `off` 掉刚注册的回调。

## P1-5 朗读多角色规则正则无守卫（输入条件待验证）

- **位置**：`core/CastMarkup.ets:335-336` `new RegExp(pattern); re.test(context)`；调用链 `pages/ReadAloudPage.ets:690` → `:701 setCastRules` → `playback/ReadAloudWiring.ets:184` → `CastMarkup.ets:373/377`。
- **证据**：用户配置规则直接编译执行，`try/catch` 只防语法错。`:349` 把上下文截到 60 字符，但按 P1-2 实测 22 字符即可卡 212ms。
- **待验证**：真实书籍中是否有 ≥22 连续同字符的引号上下文。若没有则无法触发灾难性回溯。
- **修法**：`ruleHits` 改用 `safeCompile`，高危规则跳过。

---

## P2

- **P2-1 timer 清理不全**（阅读器）：`ReaderPage.ets:4115-4119` 的 `repaginateTimer` 有 150ms 防抖但没有在 `aboutToDisappear` 清理（全仓仅这 3 处出现）；另有 4 处匿名 `setTimeout(scrollTo)` 不存 id（`:1730/3572/4077/5324`，其中两处无 try/catch）。离页后仍可能写死页面 @State。
- **P2-2 8 个核心 ViewModel 测试 0 覆盖**：`ReplaceRuleViewModel`(821行)、`SmallRuleViewModels`(817)、`ExploreBooksViewModel`(462)、`FileManageViewModel`(392)、`RssArticleListViewModel`(243)、`MultiSourceRecommendViewModel`(128)、`QQRecommendViewModel`(110)、`CustomThemeViewModel`(76)。grep 验证 8 个在 211 个测试文件中均 0 命中，且都被页面实际引用。
- **P2-3 阅读设置裸异步调用**：`ReaderPage.ets:4129/4135/4143/4152/5884/5906/6215/6228` 的 `stepFontSize/setChineseConvert/setThemeMode/setFontFamily/setLineSpacing/setParagraphSpacing/setReplaceRuleEnabled/setReSegmentEnabled` 均未 await，与紧随的 `repaginate()` 并发，存在按旧正文先排版、落盘顺序不定的竞态。

## 已核实为非缺陷（勿重复报）

1. `ReplaceRulePage.ets:192` — 保存时语法校验，只编译不 `test()`，无回溯。
2. `ReplaceRule.ets:136` — `compileRegex()` 注释 `:113-117` 明示零调用；`isValid()` 也只编译。
3. `HighlightRule.ets:402` — 全仓仅定义+注释，零调用（阅读器实际走已修的 `HighlightSpans.ets:86`）。
4. `RegexCastRule.ets:170` — 仅 `matches()` 调用，全仓无该类型调用点，不可达（实际走 P1-5 路径）。
5. `HttpClient.ets:47-50/463-464` — 默认 15s/60s 超时齐全，未发现无超时请求。
6. 空 catch 0 处；`setInterval` 22 / `clearInterval` 22 配对；4 个大 VM 的 `load*` 方法均有 ≥2 处调用，未发现新的「有消费端无填充点」。
7. `CrossDeviceProgress.write` 的 `autoSync:true` 无需手动 flush — 非缺陷。

## 建议动手顺序

| 项 | 成本 | ROI |
|---|---|---|
| P1-1 缓存保护名单持久化 | 半日（新 Store + 装配 + 单测） | 最高：直接丢用户数据，且可完整单测 |
| P1-2 JS 正则接 safeCompile | 半日 | 高：书源导入是外部输入，实测秒级卡 UI |
| P1-3 快照竞态 | 1 小时 | 中：每次离页泄漏 10–14MB |
| P1-4 音量键竞态 | 1 小时 | 中：需真机配合验证 |
| P1-5 朗读规则守卫 | 半小时 | 中低：依赖真实输入条件 |
| P2 全部 | 2–3 小时 | 测试覆盖优先于 timer 清理 |

## 修复状态（2026-12-12 当日全部修完）

| 项 | 状态 | commit | 验证 |
|---|---|---|---|
| P1-1 缓存保护名单持久化 | ✅ 已修 | `6525cb5` | 11/0 + 编译 |
| P1-2 JS 正则守卫 | ✅ 已修 | `4d2a3b6` | 13/0 + 编译 |
| P1-3 快照竞态 | ✅ 已修 | `6639a03` | 16/0 + 编译 |
| P1-4 音量键注册竞态 | ✅ 已修 | `6639a03` | 同上 |
| P1-5 朗读规则守卫 | ✅ 已修 | `4d2a3b6` | cast_markup 46/0 |
| P2-1 timer 清理 | ✅ 已修 | `4f99063` | 17/0 + 编译 |
| P2-2 8 个 VM 测试空白 | ✅ 已补 | `787efe0` | 36/0 |
| P2-3 裸异步调用 | ✅ 已修 | `4f99063` | 同上 |

新增测试 5 个文件，共 93 项断言全部通过；每次代码改动后 `BUILD SUCCESSFUL`、`ERROR 数: 0`。

**仍需真机验证的 3 项**：P1-3/P1-4 的生命周期竞态、音量键 `inputConsumer` 注册是否成功、跨设备续读端到端同步。本机 HAP 为 unsigned，无法直接安装验证。

**未打包**：本轮只修代码与测试，未执行 `fnpack build`；需要打包时单独说。
