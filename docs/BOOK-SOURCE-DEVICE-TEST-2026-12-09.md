# 错误书源真机测试与解析引擎优化（2026-12-09）

## 一、背景与方法

真机恢复联网后，对本地静态审计（`docs/BOOK-SOURCE-TRIAD-AUDIT-2026-12-09.md`）
整理出的错误书源做真机实测。设备 1260×2844 / 联网正常，应用 `com.wyf.legado`。

**方法**：工程自带 `SourceSelfCheck` 四段自检（搜索→详情→目录→正文），
通过 `aa start --ps selfcheck` 冷启动触发（应用已在运行时 want 参数不会重新执行，
必须先 `aa force-stop`）。为定向测试特定书源，用 sqlite 切换 `enabled` 字段
（**测试前后均备份并精确恢复数据库**，备份在 `.workbuddy/tmp/db_backup/`）。

三轮测试：
1. 「三段必填全缺」的坏源 19 个
2. 「搜索可用但后段静态报编译问题」的源 15 个
3. 「规则齐全、静态无问题」的对照源 15 个

## 二、失败原因归类（真机）

### 轮 1：三段必填全缺的源 → 候选源 0
19 个源**全部没有 searchUrl**，自检（从搜索入口进）根本无法测试。
印证静态审计结论：这些是「仅发现 / 仅详情」型源，不是坏源。

### 轮 2：静态报编译问题的源（15 个，全通 0）
| 失败原因 | 数 | 性质 |
|---|---|---|
| bookList 命中 0 条 | 5 | 站点改版 / 反爬（返回 13 万字节 HTML 但规则取不到） |
| HTTP 404 | 2 | 站点失效 |
| 书名规则没取到值 | 2 | **书源本身 `ruleBookInfo.name` 为空**（书名塞在 intro 模板里） |
| DNS 解析失败 | 2 | 站点域名失效 |
| 超时 / 重定向超限 / chapterList 命中 0 | 3 | 站点问题 |

### 轮 3：规则齐全的对照源（15 个，全通 0）
| 失败原因 | 数 | 性质 |
|---|---|---|
| DNS 解析失败 | 6 | 站点域名失效 |
| bookList 命中 0 条 | 4 | 站点改版 / API 返回 mock 空数据 |
| 超时 | 3 | 站点不可达 |
| 连接失败 | 2 | 站点失效 |

**共性结论**：这个书源合集整体质量很差，绝大多数"失败"是**站点已失效或改版**，
不是解析引擎能力不足。静态审计报的"编译问题"经真机验证，无一导致引擎解析失败。

## 三、发现的真实引擎缺陷与修复 ✅

轮 3 中「连城读书」失败返回 `{"RETCODE":10003,"MSG":"不合法时间戳"}`，
其 searchUrl 用 `time=Math.round(new Date())` 生成签名时间戳。

**根因**：本工程的 JS 解释器把 `Date` 实现为带 `__ms` 字段的普通对象，
但 `JsValue.toNumber(OBJECT)` 返回 `NaN`，`toJsString(OBJECT)` 返回 `[object Object]`。
于是 `Math.round(new Date())` = `NaN`，`String(new Date())` = `[object Object]`，
与 ECMAScript 语义（`Date` 数值运算取毫秒时间戳）不符。书源里这种签名写法极常见。

**修复**（2 个文件）：
- `entry/src/main/ets/rule/js/interp/JsInterp.ets`：Date 实例构造时打 `__isDate` 标记
- `entry/src/main/ets/rule/js/interp/JsValue.ets`：新增 `dateMsOf()`，
  `toNumber()`/`toJsString()` 识别 Date 实例 → 返回 `__ms` 毫秒值 / 标准日期串。
  用 `__isDate` 布尔标记避免把用户自定义的 `{__ms:5}` 误当 Date。

**测试**：`test/js_runtime_parity_test.js` 新增 6 条断言（Date 数值/字符串语义 +
误判防护），47/0 通过。相关 6 个测试文件共 335 条断言全部通过：
`js_interp_test` 159、`js_runtime_parity` 47、`js_objects_and_payaction` 45、
`source_js_runtime` 21、`js_rule_injection` 20、`js_host_objects` 43。

**真机验证**：构建装机后单测连城读书 —— 搜索从失败的 `search=0 / 不合法时间戳`
变为 **`search=20`（成功拿到 20 条结果）**，失败点推进到目录段
（`chapterList 命中0章`，属站点规则问题，与引擎无关）。修复确认生效。

## 四、结论

1. **解析引擎整体健壮**：三轮真机测试 + 静态审计均未发现其他引擎缺陷；
   书源失败绝大多数源于**站点失效 / 改版 / 书源本身规则不全**。
2. **发现并修复 1 个真实缺陷**：Date 数值/字符串转换不符合 JS 语义，
   影响所有用 `Math.round(new Date())` 做签名时间戳的书源（连城读书等），已修复并真机验证。
3. **检测工具口径偏严 —— 已修正并真机验证**：`SourceSelfCheck` 原先判「详情失败」
   只看 `ruleBookInfo.name`，但森林文学 / 轻菠萝包这类源把书名塞进 intro 的 `{{...}}`
   模板、`ruleBookInfo.name` 本就为空。真实阅读链路会用搜索结果书名兜底
   （`SearchPage` 带 name → `BookInfoPage` → `shouldApplyIdentity` 在详情书名为空时保留），
   不影响用户阅读，只是自检误报。
   修正：`SourceSelfCheck.checkOne` 的搜索段先求 `ruleSearch.name` 存为兜底，
   详情判定改为「详情书名 或 搜索书名」；新增 `nameFrom` 字段（detail/search）标明来源并写进日志。
   `test/webjs_and_checkkeyword_test.js` 加 5 条守卫断言，31/0 通过。
   **真机验证**：这 7 个源（含变体）详情通过率从 0% → **100%**，全部 `SDTC`，
   日志 `nameFrom=search` 证实走了兜底；剩余正文失败属站点/规则问题，与书名无关。
   未改解析引擎，零回归风险。
4. **数据治理建议**：合集中存在大量重复源（同 URL 带/不带 `/`、同名不同 URL）
   和失效站点，导入前应先跑静态审计筛掉无 searchUrl / 规则缺失的源，能显著提升体检成功率。

## 五、复现

```bash
# 触发自检（先 force-stop，冷启动 want 参数才生效）
hdc shell "aa force-stop com.wyf.legado"
hdc shell "aa start -b com.wyf.legado -a EntryAbility --ps selfcheck 0 --ps keyword 斗破"
# 抓结果
hdc shell "hilog" | grep SELFCHECK
```

版本仍为 1.0.6（修复已在 1.0.6 内，本次为工作区改动，未单独发版）。
