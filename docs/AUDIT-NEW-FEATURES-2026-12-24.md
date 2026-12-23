# 新代码审查（2026-12-23～24）

> 审查范围：`a1d28a9..5603353`（8 个提交，36 个文件，+5116 / −45 行），覆盖 Legado ZIP 备份、书源质量、StarDict 本地词典、划线导出、AI 真流式、主题包、阅读月报/月历、阅读体检/习惯/阅读舒适度设置。
>
> 审查方式：逐文件读 diff + 关键调用链 grep + Node 定向测试 + 全量 fail-closed 基线（结果见 §3）。**审查发现已在 2026-12-24 修复，修复提交 `93a1e74`；本报告保留原始发现并标注已修复状态，待真机复验。**

## 修复后状态（2026-12-24，commit 93a1e74）

| 编号 | 修复要点 | 验证 |
|---|---|---|
| P1-1 | 每行字数舒适下限调整为 14（默认 22fp/20vp 在 360–412vp 通过）；一键建议改为按公式算到达标值（减边距或减字号），不再只减 2；文案统一 `14~32` | `reading_checkup_test.js` 57/0（含 320vp 窄屏、默认屏宽） |
| P1-2 | `loadReaderExtras` 读到持久化字重/对齐变化后 `repaginateDebounced()`；忽略销毁后回调 | 源码核查 + 编译通过；待真机 |
| P1-3 | `onPageShow` reset/重启连续阅读计时；新增 `onPageHide` 暂停并清理 timer，后台/设置页时间不再累计 | 源码核查 + 编译通过；待真机 |
| P1-4 | `postJsonStream` 按 `retry` 进行有限重试；只在未收到任何片段时重试，避免重复 UI 内容；5xx/网络错误退避重试 | 编译通过；native 路径待真机验证 |
| P1-5 | 流式在 2xx 后等待 `dataEnd` 事件（轮询期间检查取消），再 flush decoder、返回完整 body；不再按 `requestInStream` promise 提前 destroy | 编译通过；待真机慢速长回复验证 |
| P1-6 | 6 处 `Text('‹')/Text('›')/Text('打开 ›')/Text('查看 ›')` 改为 `HIcon(chevron_left/chevron_right)` | `harmony_symbol_icons_test.js` **112/0** |
| P2-1 | 体检摘要的每行字数改为按所选 `prescription` 调用 `estimateCharsPerLine` 计算 | 编译通过 |
| P2-2 | 体检文案统一使用 `14~32` 常量 | `reading_checkup_test.js` 57/0 |
| P2-3 | 年度报告标题切为「年度最爱书籍」 | 编译通过 |
| P2-4 | UI 标签「日均时长」改为「阅读日均」；新增 `trailingStreak`（保留 `currentStreak` 兼容旧调用） | `read_report_test.js` 40/0 |
| P2-5 | 深夜占比按会话与 23:00–次日 05:00 的真实重叠时长计算；跨午夜记到两个自然日 | `reading_habit_test.js` 21/0 |
| P2-6 | Legado ZIP / 词典 ZIP 增加大小、文件数、解压总量、路径 `..` 检查；读取不完整直接拒绝；半成品目录清理 | 编译通过；待真机 |
| P2-7 | `parseLegadoZipFiles` 逐项 try/catch，坏条目跳过并统计 `skippedItems`；预览描述追加「跳过 N 条」 | `legado_zip_compat_test.js` 40/0 |

---

## 0. 结论

- **审查时 P0：0 项**（未发现会导致编译失败、必然崩溃或必然破坏数据的问题）。
- **审查时 P1：5 项确定 + 1 项待真机确认**（见 §1；其中阅读体检默认设置的状态/一键修复是主功能可见缺陷；P1-6 是本批新增代码导致既有单测失败）。**均已修复，见顶部修复表。**
- **审查时 P2：7 项**（见 §2）。**均已修复，见顶部修复表。**
- **测试覆盖缺口**：新测试全部是纯逻辑/假传输测试，没有 UI 页面、系统文件选择器、真实 `requestInStream`、Android Legado 往返或 StarDict 真实词典 ZIP 的验证；见 §3。

---

## 1. P1

### P1-1 默认阅读设置做体检必报「每行字数偏少」，且一键建议无法修到通过

**位置**：`entry/src/main/ets/core/ReadingCheckup.ets:10-23, 157-160, 208-225`；页面调用在 `entry/src/main/ets/pages/ReadingCheckupPage.ets`。

**事实**：`estimateCharsPerLine` = `floor((screenWidthVp - 2*pagePadding) / (fontSize + letterSpacing))`。App 默认设置是 `fontSize=22`、`pagePadding=20`（`ReadingCheckup.ets:27-43` 的 `CheckupSettings` 默认值）。在 360vp 宽度下：

- 默认：`floor(320 / 22) = 14` 字，低于下限 `CHECKUP_TARGET_CHARS_MIN=18`；
- `isFontBig = settings.fontSize >= 24` 为 false，所以「采用建议」只把 `pagePadding` 每次减 4：20→16→12→8，估算依次为 14、14、15、15 字，**永远到不了 18**（`pagePadding` 最小 8）。
- 384vp / 412vp 也有同类问题（最高约 15–17 字），只有较宽屏或用户手动改小字号/字间距才会通过。

而 `ReadingCheckupPage` 的三档处方中 `standard` 档明确写「跟随当前设置，避免体检反而改坏」，所以默认用户进入体检页会看到警告项，不断点「采用建议」也不消失。

**影响**：主推的「阅读体检」在默认配置的常见手机宽度上表现为「体检说不合格，但按建议改还是不合格」，直接削弱功能可信度。

**建议修法**（任选其一，需同步测试）：
1. 把默认设置纳入推荐区间（例如把「每行字数」下限/文案改为按 360vp 默认值可接受的口径，或默认正文字号/边距调小），并统一 `20~32` 文案与 `CHECKUP_TARGET_CHARS_MIN/MAX`（目前文案写 20~32、常量是 18~32，见 P2-2）；或
2. `line_length` 的一键建议同时降 `fontSize`（例如 22 → 20/18）直到估算进入区间；不要只减少 `pagePadding`。
3. 增加「默认设置（22/1.9/20）在 360/384/412vp 下报告可修复」的 Node 回归。

**验证命令（无需真机）**：
```bash
node test/reading_checkup_test.js   # 现有测试只覆盖 16fp+12padding 的好配置，不覆盖默认配置
```

---

### P1-2：持久化的字重加载后不重新分页，首屏可能截字/少一节

**位置**：`entry/src/main/ets/pages/ReaderPage.ets:6683-6697`（`loadReaderExtras`）与 `:6754-6760`（`cycleTextWeight`）。

**事实**：`aboutToAppear` 中 `boot()` 按默认 textWeight=0（400）分页测量；`loadReaderExtras()` 异步读 `reader.textWeight.b` 后只改 `@State textWeight`（:6692），**没有 `repaginate`/`repaginateDebounced`**。只有用户手动循环字重时（:6758）才重新分页。如果用户上次设置为「中等/加粗」，本次打开正文以 500/700 渲染，但页高仍按 400 计算，可能底部溢出/被裁，页数/进度也偏。

**建议修法**：在 `AppPrefs.getNumber(...textWeight.b).then` 回调里，若值改变则调用 `repaginateDebounced()`（确认 boot 完成后执行）；同时给「持久化字重首开分页」加真机用例。

---

### P1-3：休息提醒把后台/设置页停留时间算进「连续阅读」

**位置**：`entry/src/main/ets/pages/ReaderPage.ets:6778-6798`；页面显示 `onPageShow()` `:939-969` 未重置 `readSessionSince`。

**事实**：`startRestReminder` 仅在 `aboutToAppear` 设一次 `readSessionSince = Date.now()`，setInterval 每分钟拿 `Date.now() - readSessionSince` 比较 40 分钟；`aboutToDisappear` 才清 timer。用户在阅读页中按 Home 切到后台、或 push 到设置/书源页再返回，ReaderPage 不销毁、timer 继续跑，期间都算作「连续阅读」。最坏情况：后台 30 分钟后返回，下一分钟就弹「已连续阅读 40 分钟」，实际阅读不到 10 分钟。

**建议修法**：在 `onPageShow` 里重置 `readSessionSince = Date.now()`（或实现 `onPageHide` 暂停、`onPageShow` 恢复/清零）；至少保证离开前台的时间不计入连续阅读。

---

### P1-4：AI 真流式传输丢弃 `retry` 重试，和原有非流式请求行为不一致

**位置**：`entry/src/main/ets/ai/AiProvider.ets:498-586`（`HttpClientTransport.postJsonStream`），对比 `postJson` :462-483（`req.setRetry(retry)` 由 `HttpClient.request` 负责重试）。

**事实**：`postJsonStream` 形参里有 `retry`，方法体从未使用，也没有任何重试循环；直接 `requestInStream` 一次，网络失败/超时/5xx 直接返回失败。`OpenAiCompatProvider.execute`（:851-856）在流式分支把 `this.config.retry` 传给 `postJsonStream`，但被忽略。AI 聊天现在默认走流式（有 `onDelta` 且 `http.createHttp` 存在），因此原本 `postJson` 的重试保障在聊天流式路径消失。

**建议修法**：在 `postJsonStream` 做与 `postJson` 一致的 retry 次数（注意：重试前清空 `fullBody`/decoder/已发 delta；已向 UI 发过 partial delta 时不要静默重试导致内容重复），或明确在 UI 层给出可重试失败状态；补一个 mock transport 失败后成功的 Node 测试。

---

### P1-5（待真机确认的风险）：流式完成只 await `requestInStream`，未等 `dataEnd` 就 `settled=true` 并 destroy

**位置**：`entry/src/main/ets/ai/AiProvider.ets:518-560, 573-587`。

**事实**：当前实现注册 `dataReceive`，`await request.requestInStream(url, options)` 返回后立刻 flush decoder、`settled = true`、finally 里 `off('dataReceive')` + `destroy()`。**如果**平台在响应头返回时就让 promise resolve（而数据继续通过 `dataReceive` 到来），那么最后若干块会被 `if (settled) return;` 丢掉，最终 `fullBody` 截断、聊天最终气泡只剩前半段。官方文档示例在 `.then` 里 destroy，但社区实现也有「必须等 `dataEnd` 事件才算收完」的做法，两者说法不一致，必须真机用慢速长回复验证。

**验证计划**：用支持 slow streaming 的 OpenAI 兼容端点（或代理限速），要求一次长回复，记录：
- onDelta 实时显示的字符数与最终 `fullBody`/最终气泡是否完全一致；
- 最后 20 个字符是否丢失；
- 若截断，改为 `on('dataEnd')` 等待收包完成后再返回，或保留请求直到 dataEnd（并加超时/取消清理）；
- **不要**在没有真机证据前直接改，改法取决于 `requestInStream` 实际时序。

---

### P1-6 新页面使用 Text 直接渲染箭头/› 字形，导致既有 `harmony_symbol_icons_test.js` 失败

**位置**：`ReadRecordOverviewPage.ets:379,397,528,539`（`Text('‹')` / `Text('›')`）；`ReaderPage.ets:6185`（`Text('打开 ›')`）；`ReadingCheckupPage.ets:433`（`Text('查看 ›')`）。

**事实**：项目既有测试 `test/harmony_symbol_icons_test.js` 第 3 节禁止页面用 `Text('...')` 直接渲染独立字形图标（字符集含 `‹›` 等）；每个 `.ets` 文件都会被扫描。实测 `node test/harmony_symbol_icons_test.js` 输出：
```
合计：111 通过 / 1 失败
✗ 无 Text 直渲独立字形图标: ... [6 != 0]
```
本批新增的 4 个箭头按钮和 2 个带 `›` 的入口文案正好命中，导致本批前全绿的单测变红；全量基线也把它标为 EXIT1。

**建议修法**：按项目既有约定改用 `HIcon({ name: 'chevron_left'/'chevron_right', ... })`（`SYMBOL_MAP` 已有映射）；入口文字可用「查看」+ HIcon，或把 `›` 从 `Text` 中拆成 HIcon。修后重跑 `node test/harmony_symbol_icons_test.js` 应恢复 112/0，并检查没有其他新页面字形命中。测试文件/断言不要放松。

---

## 2. P2

### P2-1 体检页「当前选择」摘要用了当前设置的字数，不是所选处方

`ReadingCheckupPage.ets:290-294`：选了紧凑/宽松后摘要行仍显示 `this.report.charsPerLine`，但 `this.report` 是当前已应用设置的报告，不是所选处方的估算。用户切换处方卡片时摘要字数不变，会误以为处方没生效。建议用 `estimateCharsPerLine(this.prescription, width)` 在页面计算所选处方的预览字数。

### P2-2 体检文案与常量区间不一致

`core/ReadingCheckup.ets:216-217` 通过项文案写「20~32 字」，`:220-222` 建议也写「20~32 字」，而常量是 `CHECKUP_TARGET_CHARS_MIN=18`、`MAX=32`（:10-11）。按 18 通过却提示按 20~32，文案与逻辑矛盾；建议统一成同一区间（并和 P1-1 一起定口径）。

### P2-3 年度报告仍显示「本月最爱书籍」

`ReadRecordOverviewPage.ets:437` 固定 `Text('本月最爱书籍')`，在 `reportMode === REPORT_MODE_YEAR` 时下方 `topBooks` 是整年的，标题错误。建议按模式切换「本月 / 年度」。

### P2-4 `ReadReport` 的日均/连续语义容易误导

`viewmodel/ReadReport.ets:266-269`：`avgPerReadDay = totalReadTime / readDays`（只除「有阅读的天数」），但 UI `:424` 标签「日均时长」。用户通常理解「所选自然日平均」，至少应改名「阅读日均」或调整分母。`currentStreak` 实为所选区间末尾的连续天数（不是今天为终点的当前连续），目前 UI 未展示，但后续使用会误导；建议改名 `trailingStreak` 或按 today 计算。

### P2-5 阅读习惯的深夜判断只看会话开始时间

`core/ReadingHabit.ets:54-56, 102-104`：只看 `startTime` 的本地小时；22:50 开始、跨午夜到 00:30 的会话整段都不算深夜（或 23:30 开始算整段深夜）。若「深夜阅读占比」要准确，应按会话与 23:00–05:00 区间求交。`dates.add(localDateKey(start))` 也只把跨午夜记到开始日。

### P2-6 ZIP 解压入口缺少资源限制/异常输入审计

- `BackupPage.ets:357-368`（Legado ZIP）和 `translate/LocalDictionaryStore.ets:60-135`（词典 ZIP）直接把用户选择的 ZIP 交给 `zlib.decompressFile`，没有文件数/解压总大小限制；恶意/异常 ZIP 可能造成内存/存储压力，路径穿越行为需确认 zlib 是否清洗（当前没有显式检查）。
- `LocalDictionaryStore` 明确只支持未压缩 `.ifo/.idx/.dict`；`.dict.dz` / `.idx.gz` 会报「暂不支持」（代码 :105-134 已告知），交接测试时准备未压缩测试词典。
- `BackupPage.pickLegadoZipFile` 用单次 `fs.readSync` 读整个 ZIP（:345-348），大文件/短读时可能不完整；建议改循环读或限制大小并提示。

### P2-7 Legado ZIP 单条坏数据可能中断整个导入

`backup/LegadoZipCompat.ets:165-201` 对每个数组项直接调用 `bookSourceFromObject` / `bookFromObject` / ...；外层 `parseLegadoZipFiles` 没有逐项 try/catch，`BackupViewModel.previewLegadoZipFiles` 也没有 try/catch。若某个条目字段类型异常让 fromObject 抛错，整个导入会跳到 `BackupPage` 的 catch 只给一条 toast 而不是「跳过坏条目 + 保留其余」。建议对单条转换 try/catch（记录 skipped 数量），并补一个含坏条目的 Node 测试。

---

## 3. 测试覆盖与基线

- 本批新增 8 个测试文件：`ai_stream_delta_test.js`、`legado_zip_compat_test.js`、`read_report_test.js`、`reading_checkup_test.js`、`reading_habit_test.js`、`source_quality_test.js`、`stardict_parser_test.js`、`theme_pack_io_test.js`；均通过（见交接文档基线）。
- **缺口**：
  - `reading_checkup_test.js` 已补默认配置（22fp/20vp 在 360/384/412vp）与 320vp 窄屏一键建议回归；仍无 UI 页面测试；
  - `ai_stream_delta_test.js` 使用内存 fake transport，未覆盖 `HttpClientTransport.postJsonStream` 的 `requestInStream/dataReceive` 时序、重试、取消、dataEnd（覆盖不到 P1-4/P1-5）；
  - `legado_zip_compat_test.js` 用 Node 校验 ZIP 字节，不代表 Android Legado 真能恢复，也未测真实文件选择器/大 ZIP；已补非对象坏条目跳过计数测试；
  - `stardict_parser_test.js` 只测纯解析，未测 ZIP 导入（`LocalDictionaryStore.importZip`）与实际查词；
  - 所有新页面无 UI/E2E 测试（`ReadingCheckupPage`、`ReadRecordOverviewPage` 新卡片、`BackupPage` 新入口、`CustomThemePage` 新按钮、`MarkingListPage` 导出按钮、`DictRulePage` 导入按钮）。

**全量 fail-closed 基线**（命令：`node /home/admin/.hermes/skills/project-handoff-documentation/scripts/fail-closed-test-baseline.js --dir=test --pattern=_test.js --timeout=120000`）：

**实测结果（2026-12-24 07:14，全量 200 个 `test/*_test.js`，修复后）**：

- **原始 fail-closed 输出**：`文件数: 200 断言: 10507 通过 / 7 失败`，`结论: 7 个文件未通过`；7 个全部是 `UNPARSED`，**没有真实失败**：
  - `legado_zip_compat_test.js`、`read_report_test.js`、`reading_checkup_test.js`、`reading_habit_test.js`、`source_quality_test.js`、`stardict_parser_test.js`、`theme_pack_io_test.js`。原因：这些测试输出 `通过 N，失败 0`（中文逗号），脚本的 `parseCounts()` 只识别 `N 通过 / 0 失败` 等格式，**不是测试失败**。
- **7 个 UNPARSED 逐个直接重跑**（`node test/<file>`）：`legado_zip_compat_test.js` 40/0、`read_report_test.js` 40/0、`reading_checkup_test.js` 57/0、`reading_habit_test.js` 21/0、`source_quality_test.js` 17/0、`stardict_parser_test.js` 19/0、`theme_pack_io_test.js` 29/0（合计 **223 通过 / 0 失败**）。
- **有效基线**：**200 个文件 / 10730 条断言通过 / 0 文件失败**；`harmony_symbol_icons_test.js` 现为 **112/0**（P1-6 已修复）。注意：`real_source_api_coverage_test.js` 本次脚本输出 `0 通过 / 0 失败`，属无前置数据探针（历史已知，不计通过）。
- 后续如需脚本自动解析新测试，应给 `parseCounts()` 增加 `通过\s*(\d+)[，,]\s*失败\s*(\d+)` 规则，**不要放松 fail-closed 判据**。


---

## 4. 修复后复验（2026-12-24，commit 93a1e74）

- 已修复：P1-1～P1-6 与 P2-1～P2-7 全部落地，详见顶部修复状态表；本次只改源码/测试与交接文档，未改版本号、未改 FnDepot、未碰 `tmpFile1797513849026`。
- 定向回归：`reading_checkup_test.js` 57/0、`reading_habit_test.js` 21/0、`read_report_test.js` 40/0、`legado_zip_compat_test.js` 40/0、`harmony_symbol_icons_test.js` 112/0、`ai_stream_delta_test.js` 8/0、`ai_provider_test.js` 246/0、`backup_v2_test.js` 83/0、`backup_viewmodel_test.js` 111/0、`paginator_test.js` 27/0、`read_record_viewmodel_test.js` 43/0、`source_quality_test.js` 17/0、`stardict_parser_test.js` 19/0、`theme_pack_io_test.js` 29/0。
- 构建：`bash /vol2/1000/DevEco/scripts/build.sh` → `BUILD SUCCESSFUL`、0 错误（06:59–07:00）；HAP `/vol2/1000/DevEco/hap/com.wyf.legado-1.1.2-20261224-070045.hap`，SHA256 `c8622161bfef4ffb956ee70dbc03ca30f09f8390edccd36e51eaeb5ccf83dbfb`（未签名）。
- 全量 fail-closed 基线：见 §3 最新结果。
- **仍需真机确认**：P1-2/P1-3/P1-4/P1-5/P2-6 的 UI 与原生网络/文件行为，以及真实 Android Legado 往返、StarDict 真实 ZIP、文件选择器保存；本轮未连真机（`hdc list targets = [Empty]`）。
