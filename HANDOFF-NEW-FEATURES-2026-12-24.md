# 交接：2026-12-23～24 新功能（状态说明）

> 接手第一件事：打开 **[`HANDOFF-NEW-FEATURES-VERIFY-2026-12-24.md`](HANDOFF-NEW-FEATURES-VERIFY-2026-12-24.md)**，按 §0 装包，再按 V-1…V-20 上机。
> 本文只说明「改了什么、为什么、哪里有坑、还剩什么」，不重复验收步骤。
> 代码审查报告见 [`docs/AUDIT-NEW-FEATURES-2026-12-24.md`](docs/AUDIT-NEW-FEATURES-2026-12-24.md)：审查时 P0 0 / P1 6 / P2 7；**全部修复已提交 `93a1e74`，待真机复验**（修复状态表见审计报告顶部）。
> 更早批次仍看 [`HANDOFF-INDEX.md`](HANDOFF-INDEX.md)；历史验收清单不因本批失效。

---

## 0. 本批做了什么

从 `a1d28a9` 到功能 HEAD `5603353` 共 8 个提交、36 个文件、+5116 / −45 行：

| 提交 | 功能 | 入口/主要文件 | 新测试 |
|---|---|---|---|
| `dde0afc` | 安卓 Legado 备份 ZIP 导入/导出 | `backup/LegadoZipCompat.ets`、`pages/BackupPage.ets`、`viewmodel/BackupViewModel.ets` | `test/legado_zip_compat_test.js` |
| `f894d08` | 书源搜索质量统计 + 连续失败降权/软熔断 | `service/SourceQualityStore.ets`、`viewmodel/SearchViewModel.ets` | `test/source_quality_test.js` |
| `f3f1b95` | StarDict 本地词典导入 + 离线查词 | `translate/LocalDictionaryStore.ets`、`translate/StarDict.ets`、`translate/RuleDictQuery.ets`、`pages/DictRulePage.ets` | `test/stardict_parser_test.js` |
| `af28f8f` | 划线页导出 Markdown / JSON | `pages/MarkingListPage.ets`（调用既有 VM 导出） | 无新增（由回归覆盖） |
| `59807ed` | AI 聊天真流式（`requestInStream`） | `ai/AiProvider.ets`、`viewmodel/AiChatViewModel.ets` | `test/ai_stream_delta_test.js` |
| `bb33663` | 主题包导出/导入（`legado-harmony-theme-pack` v1） | `theme/ThemePackIO.ets`、`viewmodel/CustomThemeViewModel.ets`、`pages/CustomThemePage.ets` | `test/theme_pack_io_test.js` |
| `c82cba5` | 阅读月报/年报 + 月历热力图 | `viewmodel/ReadReport.ets`、`data/dao/ReadRecordDao.ets`、`data/repository/ReadRecordRepository.ets`、`viewmodel/ReadRecordViewModel.ets`、`pages/ReadRecordOverviewPage.ets` | `test/read_report_test.js` |
| `5603353` | 阅读体检/处方码/阅读习惯/阅读尺/字重/对齐/休息提醒 | `core/ReadingCheckup.ets`、`core/ReadingHabit.ets`、`pages/ReadingCheckupPage.ets`、`pages/ReaderPage.ets`、`pages/BookReadConfigPage.ets`、`viewmodel/ReadRecordViewModel.ets`、`pages/ReadRecordOverviewPage.ets`、`util/Paginator.ets`、`viewmodel/ReadBookViewModel.ets`、`main_pages.json` | `test/reading_checkup_test.js`、`test/reading_habit_test.js` |

**一句话**：补齐了 Legado 生态互操作（ZIP、主题包）、离线词典、AI 流式、搜索质量调度，以及阅读统计/体检/舒适度一整套读完体验功能。

---

## 1. 环境事实（2026-12-24 07:0x 本机实测）

| 项 | 值 |
|---|---|
| 工程根 | `/vol3/1000/hermes/legado-harmony` |
| 分支 / 功能 HEAD | `master` / **`93a1e74`**（审查修复提交；文档提交在它之上，见 `git log -1`） |
| 远端 | 以 `git branch -vv` / `git ls-remote origin refs/heads/master` 为准（修复与交接文档已推送，最终 SHA 以远端输出为准） |
| 版本 / 包名 | `versionName 1.1.2` / `versionCode 1001102` / `com.wyf.legado` |
| 构建 | `bash /vol2/1000/DevEco/scripts/build.sh`（约 60–110 秒；看 `BUILD SUCCESSFUL` 与 `ERROR 数: 0`） |
| 最新产物 | `/vol2/1000/DevEco/hap/com.wyf.legado-1.1.2-20261224-070045.hap`<br>约 24 MB；SHA256 `c8622161bfef4ffb956ee70dbc03ca30f09f8390edccd36e51eaeb5ccf83dbfb` |
| 产物一致性 | 与 `Release/entry-default-unsigned.hap` SHA256 完全一致；构建发生在修复提交 `93a1e74` 之后、文档更新之前 |
| 是否签名 | **否**。`build-profile.json5` 没有 `signingConfig`；`build.sh` 只产出 `entry-default-unsigned.hap`，装机前必须签名 |
| 签名材料 | `/vol2/1000/DevEco/sign/`：`com.wyf.legado.p7b`（与当前包名匹配）、`app-cert-legado.cer`、`app-cert-legado-chain.cer`、`profile-wyf.json`、`app.p12` 等；另有 `com_hermes_legado.p7b` 是旧包名，别用错 |
| 重签/安装脚本 | `WYF_KEYSTORE_PWD=<问用户要> bash /vol2/1000/DevEco/scripts/rebuild-install-wyf.sh` |
| 设备状态 | **`hdc list targets` = `[Empty]`**（hdc：`/vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/toolchains/hdc`）。本批 8 个提交没有上过真机 |
| 工作树 | 除本交接/审查文档外无源码改动；**不要提交**未跟踪的 `tmpFile1797513849026` |

**密码规则**：签名密码不在仓库里。问用户要，通过 `WYF_KEYSTORE_PWD` 环境变量传入，不要写进任何文件或聊天记录。

---

## 2. 各功能行为、入口与格式约定

### 2.1 Legado 备份 ZIP（`dde0afc`）

- **导出**：备份页 → 「导出 Legado 备份」；页面层把 `buildLegadoZipFiles` 生成的 JSON 写成 store（不压缩）标准 ZIP，文件在 ZIP 根目录，文件名 `legado_backup_<ms>.zip`。已覆盖 `bookSource.json`、`bookshelf.json`、`bookGroup.json`、`replaceRule.json`、`bookmark.json`、`readRecord.json`、`readRecordDetail.json`、`readRecordSession.json`、`rssSources.json`（固定 9 个文件，**不含 settings**）。
- **导入**：备份页 → 「导入 Legado 备份」用 `DocumentViewPicker` 选 `.zip` → `zlib.decompressFile` 解到 cache → 读取其中 `.json` → `parseLegadoZipFiles` 转成 `BackupSnapshot` → 走既有 `restore()` 流程。
- **兼容**：解析文件按 basename 匹配（支持 ZIP 内带顶层目录）；ZIP 可由任意工具生成（导入侧可读 deflate；导出侧使用 store）。
- **已知限制**：`bookGroups` 会解析/预览，但恢复时**不落库**，恢复完成摘要里有 `（分组 N 个未落库）` 提示（既有设计，不要当成新 bug）；没有真实 Android Legado 往返测试。

### 2.2 书源搜索质量（`f894d08`）

- 新增 `SourceQualityStore`，按 `sourceUrl` 记录 attempts / successes / empties / failures / consecutiveFailures / totalElapsedMs / lastAt，持久化 key `source.search.quality.v1`（preferences 未初始化时退化为内存）。
- 搜索结束后 `sourceQuality.save()`；`SearchViewModel.settle` 只对真实终态（SUCCESS/EMPTY/FAILED）记一笔，取消/暂停不计。
- 排序：`weight` 永远第一；同权重下有 ≥2 次样本的源按质量分排；连续失败 ≥3 的源在同权重内排后（**软熔断**，仍会执行）；再按 `customOrder`、中文名。
- 无手工「重置统计」入口；测试需要干净状态时清应用数据或直接注入 `SourceQualityStore` 单测。

### 2.3 StarDict 本地词典（`f3f1b95`）

- 受支持格式：未压缩的 `.ifo` + `.idx` + `.dict`（同一 ZIP 内同一 basename；可带一层目录，`keepTopLevelFolder:false` 解压）。**`.dict.dz` / `.idx.gz` 不支持**，导入会明确提示「需要 .ifo/.idx/.dict，暂不支持 .dz/.gz」。
- 导入入口：字典规则页 → 选 ZIP → 词条写入 `filesDir/local_dicts/<id>/`；`DictRule.urlRule` 用 `local://<id>` 接既有 `RuleDictQuery` 查询链路。
- 查询：`RuleDictQuery` 对 `local://` 走 `LocalDictionaryStore.query`；`LocalDictionaryStore.query` 对词条做 `trim`、按小写索引精确匹配（`loadDict` 里建立 `byLower`），每个词条最多返回 5 条释义；查不到返回空数组，加载失败也返回空数组（不抛异常）。
- 安全注意：ZIP 解压没有显式文件数/总大小/路径审计（见审查 P2-6）；只测试可信词典 ZIP，不要用恶意压缩包做导入。

### 2.4 划线导出（`af28f8f`）

- `MarkingListPage` 顶栏新增「MD」「JSON」两个导出入口：导出 Markdown / JSON（`picker.DocumentSaveOptions` + `fs.writeSync` 写文件）。使用 `MarkingViewModel.exportMarkdown()` / `exportJson()` 既有方法；`safeFileBase()` 把书名中的非法文件名字符替换为 `_`。
- 测试关注：空列表提示（「还没有可导出的划线」）、取消选择器、文件名（书名为空时 `book_markings`）、导出内容/编码、特殊字符转义、导出后列表状态不变。

### 2.5 AI 真流式（`59807ed`）

- `AiProvider.ets` 新增 `HttpClientTransport.postJsonStream`（`@ohos.net.http requestInStream` + `dataReceive` + `TextDecoder(stream:true)`），`OpenAiCompatProvider.streamChat` 走流式；`AiChatViewModel` 把 `onDelta` 传给聊天页，边收边更新 live bubble，完成后替换为最终文本（`replaceLiveBubble`）。
- 无 `http.createHttp` 或 transport 不支持时 `streamChat` 回退到 `postJson`（非流式，UI 继续旧分段显示）。
- 配置字段 `timeoutMs` 同时用于 `connectTimeout`/`readTimeout`；`retry` 传入但**流式路径当前没有重试**（审查 P1-4）。
- SSE 解析器 `SseDeltaState` 负责跨分块攒帧、提取 `choices[0].delta.content`；最终文本另外用 `parseSseResponse` 解析完整 `fullBody`。

### 2.6 主题包（`bb33663`）

- 格式：`{format:"legado-harmony-theme-pack", version:1, exportedAt, themes:[{name, seed, createdAt}]}`。
- 导入兼容：本工程主题包、普通 `[{name,seed}]` 数组、单主题对象、上游 `[{themeName, primaryColor}]`；颜色支持 `#RRGGBB`、`#AARRGGBB`、`0xRRGGBB`、`CUSTOM#`、3 位简写；同种子去重，坏条目跳过并计数。
- 入口：`CustomThemePage` 的「已保存主题」卡片「导入主题包 / 导出主题包」；导出用 `DocumentViewPicker` 保存 `legado_themes_...json`。

### 2.7 阅读月报/年报 + 月历（`c82cba5`）

- 新纯计算模块 `ReadReport`：`buildStats(details, year, month, isYear)`、`calendarCells(...)`、`dateKey`、`formatDuration`、`formatWords`；支持月/年模式切换、月历 0–4 档热力、今日描边、最长连续。`ReadRecordDao`/Repository 新增全设备查询（`deviceId=''` 汇总全设备），`ReadRecordViewModel` 新增 `overviewDetails`。
- 入口：阅读记录总览页（`ReadRecordOverviewPage`）新增报告卡片和月历；页面里有月份前后切换 / 月年报切换按钮。

### 2.8 阅读体检、阅读习惯、舒适度设置（`5603353`）

- 纯逻辑：`ReadingCheckup.ets`（体检 6 项、三档处方、`LD1-` base64url 处方码）、`ReadingHabit.ets`（近 30 天统计、长时/深夜提示）。
- `ReadingCheckupPage` 入口：
  1. `BookReadConfigPage` 顶栏「体检」按钮；
  2. `ReaderPage` 设置面板顶部「阅读体检 → 打开」；
  3. 体检页底部跳转阅读习惯/记录总览。
- 处方码：`LD1-` + base64url(JSON)，只含版式参数（fontSize/lineSpacing/paragraphSpacing/pagePadding/letterSpacing/preset），不含书籍/正文/账号；解码校验字段类型、版本、范围。
- 阅读页新增：阅读尺（开关、可拖动色带，AppPrefs 键 `reader.ruler.b`）、字重（默认/中等/加粗，`reader.textWeight.b`）、对齐（左对齐/两端对齐，`reader.textAlign.b`）；`ReaderSettings.fromJson` 修复了漏读 letterSpacing/pagePadding/firstLineIndent/pageFlipMode。
- 应用处方后写 `AppStorage('readerSettingsChangedAt')`；ReaderPage `onPageShow` 检测到变化会 `vm.loadSettings()` + `repaginate(true)`。
- 连续阅读 40 分钟提醒：ReaderPage `setInterval(60000)`；已修复 P1-3：`onPageHide` 暂停并清理 timer，`onPageShow` 清零重新计，离开页面/后台时间不计入。
- 习惯卡片：`ReadRecordOverviewPage` 用 `vm.overviewSessions` 调 `analyzeReadingHabits(sessions, Date.now())`。

---

## 3. 已修复问题与真机复验重点

审计发现（P1 6 项、P2 7 项）已在提交 `93a1e74` 修复；测试时按以下重点确认修复效果（明细见 `docs/AUDIT-NEW-FEATURES-2026-12-24.md`）：

| 编号 | 修复内容 | 复验 |
|---|---|---|
| P1-1 | 每行字数下限 14；默认 22fp/20vp 在 360/384/412vp 通过；一键建议直达达标值 | V-7；`reading_checkup_test.js` 57/0 |
| P1-2 | 持久化字重/对齐加载后重新分页 | V-12 重启首开检查页底/页数 |
| P1-3 | `onPageHide` 暂停计时；`onPageShow` 清零重新计 | V-14 切后台回来后不提前提醒 |
| P1-4 | 流式请求按 `retry` 重试（只在未收到片段时重试，避免重复内容） | V-15 断网重试/慢网络 |
| P1-5 | 2xx 流式等待 `dataEnd` 再 flush/返回；等待期间可取消 | V-15 长回复慢流核对最后字符 |
| P1-6 | 6 处箭头/› 字形改用 `HIcon` | `harmony_symbol_icons_test.js` 112/0；V-4 |
| P2-1~7 | 体检摘要按所选处方算字数；文案 14~32；年度标题；阅读日均+`trailingStreak`；跨午夜深夜重叠；ZIP 限制；Legado 坏条目跳过并显示 | V-4/V-7/V-8/V-17/V-18；对应定向测试通过 |

**仍需真机确认**：P1-2、P1-3、P1-4、P1-5、P2-6 的界面/原生网络/文件行为；Android Legado 真恢复、StarDict 真实 ZIP、文件选择器保存路径。其余修复以单测/编译为准。

**测试数据保护**：Legado ZIP / JSON 恢复会覆盖/合并书源、书架、替换规则、书签、阅读记录、RSS、设置。先在测试前用应用自身「JSON 备份」另存一份，或只在可丢失的测试 profile 上做；不要拿用户主书架直接试恢复。WebDAV 密码/AI key 不写进任何证据文件。

---

## 4. 测试基线与构建验证

- 新增/相关定向测试（修复后本机已运行）：
  - `node test/legado_zip_compat_test.js`（40/0）
  - `node test/source_quality_test.js`（17/0）
  - `node test/stardict_parser_test.js`（19/0）
  - `node test/ai_stream_delta_test.js`（8/0）
  - `node test/ai_provider_test.js`（246/0）
  - `node test/theme_pack_io_test.js`（29/0）
  - `node test/read_report_test.js`（40/0）
  - `node test/reading_checkup_test.js`（57/0）
  - `node test/reading_habit_test.js`（21/0）
  - `node test/harmony_symbol_icons_test.js`（112/0，P1-6 修复）
  - 回归：`paginator_test.js` 27/0、`read_record_viewmodel_test.js` 43/0、`backup_v2_test.js` 83/0、`backup_viewmodel_test.js` 111/0
- 构建：`bash /vol2/1000/DevEco/scripts/build.sh` → `BUILD SUCCESSFUL`、`ERROR 数: 0`（2026-12-24 06:59–07:00 本机实测；产物见 §1）。
- **全量 fail-closed 基线**（2026-12-24 07:14 实测，200 个 `test/*_test.js`，修复后）：
  - 原始脚本输出 `文件数: 200 断言: 10507 通过 / 7 失败`；7 个失败全部是 `UNPARSED`（新测试输出 `通过 N，失败 0`，脚本 `parseCounts()` 未识别），没有真实失败。
  - 7 个 UNPARSED 逐个直接重跑全部通过：40+40+57+21+17+19+29 = **223 通过 / 0 失败**。
  - **有效基线：200 个文件 / 10730 通过 / 0 文件失败**；`harmony_symbol_icons_test.js` 已从 111/1 修复为 **112/0**。明细见 `docs/AUDIT-NEW-FEATURES-2026-12-24.md` §3。

---

## 5. 还剩什么

1. **真机验收**：本批 0 项上机；按 VERIFY 文档 V-1…V-20 执行，记录证据。
2. **修复状态**：审查 P1 6 项、P2 7 项已全部修复并提交 `93a1e74`；其中 P1-2/3/4/5、P2-6 及相关 UI/原生网络/文件路径仍需真机复验，详见 §3 与审计报告修复表。
3. **未做兼容验证**：Android Legado 真恢复、StarDict `.dict.dz`（不支持是当前设计）、真实大/恶意 ZIP 限制、主题包/划线在真机文件选择器的保存路径。
4. **未升版本/未写功能 README**：本批保持 `1.1.2`，没有改 `README.md` 版本说明或 FnDepot；需要发布时再按项目约定更新 `AppScope/app.json5`（versionName/versionCode）、`oh-package.json5` 版本与 README 更新段。
5. **GitHub**：修复提交、交接文档与本批新功能的完整历史已随本次 `master` 推送；最终远端 SHA 以 `git ls-remote origin refs/heads/master` 为准。

---

## 6. 文档地图

- 本批状态：`HANDOFF-NEW-FEATURES-2026-12-24.md`（本文）
- 本批验收清单：`HANDOFF-NEW-FEATURES-VERIFY-2026-12-24.md`
- 本批代码审查：`docs/AUDIT-NEW-FEATURES-2026-12-24.md`
- 历史总入口/旧批次：`HANDOFF-INDEX.md`、`HANDOFF-UI-2026-12-11.md`、`HANDOFF-UI-VERIFY-2026-12-11.md` 等（旧清单不因本批失效）
