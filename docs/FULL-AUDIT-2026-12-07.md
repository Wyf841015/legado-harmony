# legado-harmony 全面代码审查报告（2026-12-07）

范围：395 个 ETS 文件 / 21.3 万行，HEAD `ac65046`。
方法：3 并行子代理分维度审（数据层/规则引擎/阅读器UI）+ 主 agent 独立 grep 兜底与逐条回读验证。
基线：受影响测试 34/34 通过（regex/css/highlight）。

## 结论

**没有 P0。** 子代理报的 3 个"候选高危"经逐条回读**全部推翻**（见文末"已排除"），不采信虚报。
确认 1 个 P1（可收敛为一组同类）+ 2 个 P2。

---

## P1-1：用户可配置正则绕过 RegexRule 四道 ReDoS 闸门（跨 6+ 处）

**根因**：`rule/RegexRule.ets` 明确写了 ReDoS 四道闸门（① 静态风险识别 analyzeRisk 拒绝高危结构 ② 4MB 输入上限 ③ 按行切块+时间预算 ④ 慢规则自动停用），文件头直言"ArkTS 的 RegExp 同步且不可中断，灾难性回溯会卡死主线程"。但这套闸门**只保护正文解析的 `##` 正则链**，其余用户可配置正则全部直接 `new RegExp(pattern)` 绕过：

| 位置 | 代码 | 来源 |
|---|---|---|
| `rule/html/CssSelector.ets:266` | `new RegExp(value)` | 书源 CSS `[attr~=regex]` |
| `rule/html/CssSelector.ets:379` | `new RegExp(arg)` | 书源 `:matches(regex)` |
| `core/BookChapter.ets:478` | `displayTitle.replace(new RegExp(rule.pattern,'g'),...)` | 用户标题替换规则 |
| `core/HighlightSpans.ets:86` | `new RegExp(pattern,'g')` | 用户高亮规则 |
| `core/SourceMatcher.ets:228` | `new RegExp(pattern)` | 书源匹配规则 |
| `core/BookGroupBits.ets:132` | `new RegExp(rule.pattern)` | 书单分组规则 |
| `net/MediaUrlExtractor.ets:114` | `new RegExp(pattern,'gi')` | 媒体 URL 提取规则 |
| `viewmodel/ReadBookViewModel.ets:1883` | `new RegExp(pattern)` | 正文替换规则 |

**危害**：同一份书源/规则，写进正文解析链会被 analyzeRisk 拦下并回报"高危规则已停用"，换个入口（CSS :matches / 标题替换 / 高亮）写同样的 `(a+)+$` 就能卡死 UI 线程。有 try/catch 只防语法错，不防回溯；HighlightSpans 的 200 次 guard 只防多次 exec，不防单次 exec 的回溯。

**修复**：把 RegexRule 的 `analyzeRisk()` 抽成公共守卫，上述各处在 `new RegExp` 前统一调用（高危结构拒绝执行并回报），并统一输入长度上限。至少先覆盖 CssSelector 两处（书源导入是外部输入，风险最高）。

---

## P2-1：自动翻页扫页动画的 sweepTimer 不可取消

`pages/ReaderPage.ets:1402` `settleCurl()` 用局部 `setInterval` 逐帧扫页（最多 20 帧约 480ms），页面销毁/换章/手动翻页时无法取消，残余帧仍改 `curlTouchX/Y` 并 `commitTurn`。有 `turnDir` 保护、窗口很短，影响有限。

**修复**：把 sweepTimer 提为成员字段，`aboutToDisappear`/`goNext` 时 clearInterval。

## P2-2：24ms settle 延时回调不取消

`pages/ReaderPage.ets:1579` `startTurn()` 的 `setTimeout(settleCurl,24)` 用匿名回调，24ms 窗口内离页仍执行。影响极小。

**修复**：保存 timer id，离页时 clearTimeout。

---

## 已排除（子代理虚报，逐条回读推翻）

1. **"P0 ReDoS — AnalyzeRule 调用 unsafe getElement"**：`getElement/getElements` 是公共 API，无 safe 对照版本，内部仅 self 调用。不成立。
2. **"P1 解压炸弹 — PdfParser 文件声明大小直接分配"**：`PdfParser.ets:57-82` 有 256MB 文件 / 128MB 流 / 5000 页 / 深度上限完整防护。不成立。
3. **"P0 承诺挂起 — AvPlayerSink.waitForStart 双回调不清理"**：`AvPlayerSink.ets:452-473` 成功/失败/超时三路都清 timer 并清钩子。不成立。
4. 我自己的 grep 假阳性：fetch 超时（HttpClient 默认 15s/60s、SyncHttp native 默认 15s 全覆盖）、空 catch（0 处）、定时器无清理（多数成对）、ViewModel 死字段（0 处）、JsInterp 死循环（MAX_STEPS 20万 + 循环上限完整）。

---

## 建议动手顺序

1. **P1-1**：公共守卫抽取 + CssSelector 两处先接（半日）
2. **P2-1/P2-2**：sweepTimer / settle timer 提字段 + 离页清理（半小时）

本次只审查，**未修改任何代码**。需要修哪几项告诉我。
