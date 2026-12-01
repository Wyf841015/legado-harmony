# 交接文档：逐页面核对结果与下一步计划（HANDOFF-PAGES）

>
> ## 🗄 历史存档 —— 不是当前状态
>
> 本文是按 Windows 路径编写的逐页对照表，其中「测试文件数（64）」「HEAD（cdd6d6f）」「包名（com.hermes.legado）」
> **均与现状不符**（现状：85 个测试文件 / `2c8d4d4` / `com.wyf.legado`）。
>
> **判断当前状态只看 [`HANDOFF-INDEX.md`](HANDOFF-INDEX.md)；上手验收只看 [`HANDOFF-VERIFY.md`](HANDOFF-VERIFY.md)。**
> 本文保留是因为任务定义、设计决策与踩坑经验仍有参考价值 —— 但任何**路径、命令、计数**都要重新核实。

> 初版写于 2026-11-30 22:20；**2026-12-01 00:10 大幅更新**（新增 13 个 commit 的完成记录、环境改为 Linux、下一步入口改为真机验收）。
>
> **接手人请先读 [`HANDOFF-VERIFY.md`](HANDOFF-VERIFY.md)** —— 那是当前最重要的文档，
> 逐项列了 13 个 commit 的真机验收步骤。本文 §5 的 74 页核对表仍有效，作为差异参考。
>
> 历史细节回查：`HANDOFF-NEXT.md`（P0~P2-12 各项完成记录，§13.5）、`HANDOFF.md`（更早期 26 项）。
>
> 本文结论来自 2026-11-30 晚间对**本工程全部 74 个页面/入口**与上游
> `.reference/legado-with-MD3` 的逐页只读核对（5 个并行核对任务，每页都实际读了双方代码并给出文件行号证据），
> 不是照抄旧交接文档。

---

## 0. 30 秒速览

| 项目 | 路径 / 值 |
|---|---|
| 工程根 | **`/vol3/1000/hermes/legado-harmony`**（Linux；旧文档写的 `D:\HarmonyOS\...` 已不适用） |
| 上游参考（Kotlin，稀疏检出） | `.reference/legado-with-MD3`，读文件必须用 `git -C .reference/legado-with-MD3 show HEAD:<path>` |
| 当前 HEAD | **`cdd6d6f`**（远端 master 已同步） |
| 本轮范围 | `14751ea..cdd6d6f`，**13 个 commit，22 文件，+2161/−20** |
| 构建 | `bash /vol2/1000/DevEco/scripts/build.sh`，判据 `ERROR 数: 0` |
| 产物目录 | `/vol2/1000/DevEco/hap/`（`/vol3` 只有 17G，别往那放） |
| 本地测试基线 | **64 / 64 通过**（文件级）。`bookinfo_viewmodel_test.js` 偶发 flaky，重跑即过 |
| 真机状态 | **离线**（`hdc list targets` = `[Empty]`）—— 13 个 commit **一次都没上过机** |
| 签名 HAP | `/vol2/1000/DevEco/hap/entry-default-signed.hap` 是 **11-30 05:42 的旧包**，装之前必须重签 |
| 页面核对原始表 | `.workbuddy/page_audit/*.md`（5 份，本文 §5 是其汇总） |
| **下一步入口** | **`HANDOFF-VERIFY.md`**（真机验收清单，13 项待验 + 历史 4 项） |

---

## 1. 已完成的事

### 1.1 本轮（2026-11-30 → 12-01，13 个 commit）

全部已 commit、已推 GitHub（`14751ea..cdd6d6f`），**全部只过编译 + 本地单测，零真机验证**。
逐项验收步骤见 `HANDOFF-VERIFY.md`。

| commit | 内容 | 风险 |
|---|---|---|
| `b7d2779` | **修 `pendingOpenBookUrl` 死链**：`EntryAbility` 抽 `stashBookUrl`，`onCreate` 与 `onNewIntent` 双调；`BookshelfPage` 加 `@StorageLink + @Watch` 接前端重入；关于页加本工程仓库入口（保留 gedoor 原链） | 中：冷启动/前台重入是两条路径 |
| `3370224` | **AI 默认模型可从模型档案选**：`AiSettingsPage` 加 `modelPickerOverlay`，选中只填输入框不落盘（需再点保存） | 低 |
| `9c08c76` | **搜索范围按书源分组限定**：`SearchViewModel.listSourceGroups()` + `SearchPage` 范围行 + `BottomSheet`；后端 `search(keyword, group)` 本就支持，只是恒传空 | 中：浮层位置 |
| `0da7a6e` | 修「已在书架」按钮点了无反应 → 改调 `startReading()` | 低 |
| `7bd7c28` | **朗读页补上/下一章 + 定时关闭**（15/30/60 分钟 + 本章后停）；复用 `session.start(engine, chapterIndex)` 切章 | **高**：后台定时器行为未验 |
| `c666cf3` | **WebDAV 补设备名字段 + 密码可见切换**；`backupFileTime` 从前导数字解析（原 `Number(rest)` 遇设备名会得 NaN） | 中：设备名位置影响时间解析 |
| `c60a974` | 替换规则补**反选 + 批量置顶/置底**（`RuleBatch.invertKeys/moveToEdgeKeys` 纯函数） | 低 |
| `5a24b65` | **修书源缓存持久化**：`setSourceCache` 从未被调用，`gCache` 恒为纯内存 → 新建 `PersistentSourceCache`（同步读内存 + 异步落 preferences），在 `EntryAbility.onCreate` 注入 | **高**：用户可感知，且注入是异步的 |
| `f9908e5` | 新增 `tools/dead-code-scan.js`（导出但无调用方扫描），实测约 140 项 | 无 |
| `2ca9627` | **备份可选范围**（书源/书架/分组/替换规则可关）；范围状态放页面 `@State`（`BackupViewModel` 无 `@Observed`，改嵌套字段不刷新） | 中：勾选框双触发坑 |
| `60c513d` | 替换规则**分组 Tab 筛选**（`splitGroupList` 纯函数；分组从全部规则聚合而非筛选结果） | 中：Chip 条渲染 |
| `1881e27` | 替换规则**分组重命名 / 删组**（只替换完全相等的那一段，没命中原样返回） | 中：多值分组边界 |
| `cdd6d6f` | 替换规则**批量导入 + 预览面板**（`ReplaceRuleIO` 纯函数，容错三种包装/字段缺失/类型脏数据；文件里的 id 一律丢弃） | **高**：picker 回调 + 预览交互 |

### 1.2 更早（上一轮，仍未上机）

| 编号 | 内容 | 状态 |
|---|---|---|
| P1-9 | AI 服务商配置补全：测试连接（/models）、拉模型建档、服务类型 text/image、自定义 Headers、预设、模型档案能力参数接入调用侧 | 代码完成，未上机 |
| P2-10 | 四个规则页多选批量启停/删除/↑↓排序；高亮规则页补高级样式编辑 | 代码完成，未上机 |
| P2-11 | 一键导入剩余类型：`determineImportKind()`、theme JSON、readConfig zip、addToBookshelf、`importonline` 分流 | 代码完成，未上机 |
| P2-12 | AI 消息复制/重新生成（保留旧分支）/思考过程折叠/停止生成；关于页保存日志 | 代码完成，未上机 |

**注意**：以上 17 项（本轮 13 + 上轮 4）**没有一项上过真机**。设备恢复后按 `HANDOFF-VERIFY.md` 逐项验收。

---

## 2. 环境、构建、测试命令（照抄即可）

> **2026-12-01 更正**：本节原为 Windows 写的，当前实际环境是 **Linux**。
> 下面给 Linux 命令，Windows 旧命令折叠在 2.5 备查。

### 2.1 构建（Linux）

```bash
cd /vol3/1000/hermes/legado-harmony
bash /vol2/1000/DevEco/scripts/build.sh 2>&1 | grep -E "ERROR 数|BUILD (SUCCESSFUL|FAILED)"
# 判据：ERROR 数: 0
# 产物：/vol2/1000/DevEco/hap/entry-default-unsigned.hap
```

工具链位置：CLI 26.0.0.865 / hvigor 6.26.9 / JDK 21 / API 26，全部在 `/vol2/1000/DevEco/`。

**注意**：`/vol2` 是 btrfs trimacl，解压后文件权限可能全变 `000`，须按 ELF/shebang 字节头恢复
755/644（不是 noexec 问题）。`build.sh` 已修过这个坑。

### 2.2 签名（Linux）

```bash
cd /vol3/1000/hermes/legado-harmony
JAVA=/vol2/1000/DevEco/jdk/bin/java
TOOL=/vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar
SIGN=/vol2/1000/DevEco/sign
HAP=/vol2/1000/DevEco/hap
"$JAVA" -jar "$TOOL" sign-app -mode localSign -keyAlias xiaobai -keyPwd '<PWD>' \
  -appCertFile "$SIGN/xiaobai-debug.cer" -profileFile "$SIGN/com_hermes_legado.p7b" \
  -inFile "$HAP/entry-default-unsigned.hap" -signAlg SHA256withECDSA \
  -keystoreFile "$SIGN/xiaobai.p12" -keystorePwd '<PWD>' \
  -outFile "$HAP/entry-default-signed.hap" -compatibleVersion 26 -signCode 1 -profileSigned 1
```

- 密码**问用户要**，不要猜、不要写进任何文件
- 证书链必须用 `xiaobai-debug.cer`；用 `devleaf.cer` 会报 `11013004 Profile cert must a cert chain`
- 签名材料在 `/vol2/1000/DevEco/sign/`（**不在**工程内，工程里的 `signing/` 目录不存在）

### 2.3 本地测试（Linux）

```bash
cd /vol3/1000/hermes/legado-harmony
for f in test/*_test.js; do timeout 60 node "$f" >/dev/null 2>&1 && echo "PASS $f" || echo "FAIL $f"; done
# 判据：64 个文件全部 PASS
```

**基线说明**：
- 当前 **64 / 64 通过**（旧文档的「60/63 + 3 个 Windows 环境差异」已不适用，Linux 下那 3 个也过）
- `bookinfo_viewmodel_test.js` 偶发 flaky（单独跑 217 断言全过，连跑 3 轮全量也全过）→ 重跑确认，**不要**为了让测试稳定去改松断言
- 新写测试**必须用 `U.finish()` 汇总**，不要手写 `U.passed`/`U.failed`（计数器叫 `counter`，取错名字会得到 undefined，导致测试失败也显示通过）

### 2.4 工作区状态

**干净，无未提交改动**。原文档说的「35 文件 +4570/-397 未提交」已在 `b7d2779` 之前全部提交。

当前 HEAD `cdd6d6f`，远端 master 已同步。

### 2.5 Windows 旧命令（仅备查，当前不适用）

<details>
<summary>展开看旧的 PowerShell 命令</summary>

```powershell
$env:DEVECO_SDK_HOME = "D:\HarmonyOS\DevEcoStudio\sdk"
$env:OHOS_HOME = "D:\HarmonyOS\DevEcoStudio"
$env:HOS_SDK_HOME = "D:\HarmonyOS\DevEcoStudio\sdk\default"
$env:PATH = "D:\HarmonyOS\DevEcoStudio\tools\hvigor\bin;D:\HarmonyOS\command-line-tools\ohpm\bin;" + $env:PATH
Set-Location "D:\HarmonyOS\Workspace\legado-harmony"
& "D:\HarmonyOS\DevEcoStudio\tools\hvigor\bin\hvigorw.bat" assembleHap --mode module -p product=default -p buildMode=debug --no-daemon 2>&1 | Select-String -Pattern "ERROR|BUILD SUCCESSFUL|BUILD FAILED|COMPILE RESULT"
```

</details>

### 2.6 ArkTS 硬约束（违反必挂构建）

- `catch (e: Error)` 不允许 → `catch (e)` 后 `(e as Error).message`
- 接口类型不能当具体类调子方法（`AiProviderFactory.create()` 返回类型必须是 `OpenAiCompatProvider`）
- `@Observed` 数组要刷新必须**整体替换新数组**（`RuleBatch.ets` 全部返回新数组就是这个原因）
- ForEach 的 key 要把影响显示的状态算进去（如选中态）
- UI 文件用 `.compiler/run.sh` 会大量误报，**以 hvigor assembleHap 为最终判据**
- **`@Entry` 组件的 `build()` 只能有一个根节点** —— `BottomSheet` 之类浮层必须放在根容器**内部**（`SearchPage.ets` 踩过）
- **`HIcon` 的尺寸参数是 `iconSize` 不是 `size`** —— 写 `size` 报 `'size' does not exist`
- **`Checkbox` 的 `onChange` 与外层 `Row` 的 `onClick` 不能同时挂** —— 两者都触发，点一次等于取反两次，表现为「点了没反应」；且要用 `onChange` 回传的新值，不要自己 `!` 取反
- **ViewModel 没加 `@Observed` 时，改它的嵌套字段不会刷新 UI** —— `BackupViewModel` 就是这种情况，所以备份范围四个勾选放在页面 `@State` 上
- **`ReplaceRuleRow` 上没有 `groupList()`**（那是实体 `ReplaceRule` 的方法），且分隔符常量 `REPLACE_RULE_LIST_SPLIT` 没 export —— 已在 `viewmodel/RuleBatch.ets` 补 `splitGroupList()`
- **`git add -A` 在本仓库是危险的**（曾误提交 271MB 的 `tools/gradle-dist` 和 14 个别人的文件）→ 只 `git add <具体文件>`
- **提交信息用 `git commit -F .commitmsg`**，命令里带 `&` 会被拒绝；写完 `rm -f .commitmsg`

---

## 3. 本轮核对方法与可信度

- 每页都实际读了：本工程 `.ets` 页面（含直接依赖的 ViewModel/Dao）+ 上游对应 Kotlin Screen/ViewModel/Contract（全部 `git show HEAD:` 读取，磁盘是稀疏检出没有这些文件）。
- 每行结论带**文件行号证据**，可直接按行号复查。
- 核对任务被明确要求"不复述交接文档结论"，所以表里出现与旧文档不一致的地方时，**以本文为准**。
- 74 项核对结论分布：**已对齐主体 3**（MainTabsPage、MultiRoleRecognitionPage、CoverAlbumsPage）、
  **本工程扩展 3**（DownloadPage、BookReadConfigPage、ImportRemotePage）、
  **上游无对应 1**（ImportRemotePage）、**其余 67 项均为"部分"**——主数据链在、外围能力系统性缺失。

---

## 4. 核对中发现的**跨页面问题**（优先看这里，不是逐页小差异）

1. ~~**深链接路没闭合（真 bug）**~~ **→ 已部分修复**
   - **scheme 已注册**：`module.json5:32-34` 已声明 `legado://` / `yuedu://` 两个 scheme，
     系统级深链**可用**；`HANDOFF-VERIFY.md §8.4` 冷启动验证通过。
   - **仍存在的洞**：`EntryAbility.ets:232-239` 的 `onNewIntent` 写入的 `pendingOpenBookUrl`
     需要确认有无读取方（旧结论说全工程无消费）。上游
     `MainActivity.checkStartupRoute/resolveStartRoute` + `MainNavigator.resolveStartRoute`
     支持启动直达任意路由（登录/WebView/调试/阅读/播放），本工程尚未做到这种通用路由分发。
2. **AboutPage 项目主页 URL 疑似写错**：写的是 gedoor 而非上游作者 HapeLee 的仓库地址（`AboutPage.ets:126-162`）。
3. **上游"规则列表通用能力"在本工程四个规则页 + 书源/订阅源/收藏页系统性缺失**：
   拖拽排序+SaveSortOrder、反选、复制规则、导出/上传（UploadSelection）、在线导入 Dialog（逐条编辑、New/Update 勾选、keepOriginalName/分组）。
   本工程只有 ↑/↓ 按钮和多选启停删（P2-10 刚补的）。要做就做一个通用组件，别逐页复制。
4. **8 个设置子页被收敛成自建键**（SettingsOtherPage/Lab/Translation/Manga/Private/Bubble/Cover/Download）：
   上游用 `SearchableSettingsList + ViewModel/Gateway + 专用对话框`，字段面大；本工程 `SettingsPageDefs + SettingsListShell + AppPrefs`，
   其中 SettingsPrivatePage 5 个键、SettingsLabPage 6 个键与上游**零重合**（是本工程自建隐私/实验开关，各有消费方），
   合理性没问题，但接手人不要误当"漏移植"去对齐上游。
5. **非流式 AI**：`AiChatViewModel.isStreaming` 没有置真路径，整段回复一次到达（页面上如实标识了）。
   上游是流式 + 工具调用确认 + 阅读上下文 + 分支切换。已做：复制、重新生成（保留旧分支）、思考过程折叠、停止 HTTP。
6. **AiSettingsPage 默认模型是自由文本**（`PREF_AI_CHAT_MODEL`），上游是从模型档案 DB 用 bottom sheet 选 `modelProfileId`。
   调用侧已经能用 `resolveForModel()` 按名字匹配档案，UI 侧改成从档案选即可闭环。
7. **「启停开关」注释与代码不符（原文措辞有误，已更正）**：
   - 旧文写「BookSourcePage 注释宣称的启停开关在代码中不存在（AiSettingsPage 头注释）」——**这句是错的**。
     `BookSourcePage.ets:1301` 有 `Toggle({ type: ToggleType.Switch, isOn: row.enabled })`，
     单条书源启停**是存在的**；另有快速模式/在线体检项/保留原名共 4 个 Toggle。
   - **真正缺的是 `AiSettingsPage`**：`AiSettingsPage.ets:9` 头注释宣称「服务商列表 + 新增/编辑/删除/**启停**」，
     但该页 `Toggle(` 计数为 **0**，服务商启停 UI 不存在。
   - 已按「以代码为准」修 `AiSettingsPage.ets` 头注释（去掉「启停」）。
     若要做服务商启停，参照 `BookSourceEditPage.ets:637` 的写法补 Toggle + DAO 落库。

---

## 5. 逐页面核对表（74 项，5 组）

> 结论取值：已对齐主体 / 部分 / 缺失 / 本工程扩展 / 上游无对应。
> 原始文件在 `.workbuddy/page_audit/`（含每组的独立总结），本文为汇总。
>
> **重要：本表是 2026-11-30 22:20 的核对快照，不是当前状态表。**
> 表里标「缺失/未实现」的项，有一部分在之后 13 个 commit 里已经补上了
> （替换规则反选/置顶置底/分组/批量导入、朗读页定时+上下章、搜索范围、
> AI 模型选择、备份范围等）。**判断某项是否已完成，一律以 §6 和
> `HANDOFF-VERIFY.md` 为准**，本表只用来看「还差哪些、差在哪儿」。

### 5.1 组一：主框架与书源/规则/配置（15 项）

| 本工程页面 | 上游对照 | 结论 | 主要差异/未实现 | 证据 |
|---|---|---|---|---|
| MainTabsPage | `ui/main/MainScreen.kt` + `MainDestination.kt` + `MainContract.kt` | 已对齐主体 | 五个页签顺序与默认书架一致；缺 `MainDestination.ordered()` 自定义排序、`defaultHomePage`、`labelVisibilityMode(auto/labeled/unlabeled)`、`usePagerTopBar`、`useRail` 宽屏导航、横滑切换、底栏滚动自动收起、搜索 FAB、听书胶囊槽、自定义图标路径、重复点书架回顶。本工程只有 `showBottomNav`/`bottomNavOpacity` 两个 AppPrefs 和自绘 BottomNav | `MainTabsPage.ets:26,101-179`；`MainDestination.kt:35-46`；`MainContract.kt:9-22`；`MainScreen.kt:255-259,340-346,686,958-1013` |
| ReaderPage | `ui/book/read/ReadBookScreen.kt` + `ReadBookContract.kt` + `ReadMenuActionDefs.kt` | 部分 | 分页/覆盖+仿真翻页/滚动、目录、书签、翻译、查词、护眼、自动翻页、段评气泡、高亮规则已对齐；工具栏仅 7 项。上游共享按钮池 23 项+顶栏专属 11 项+MoreActions 约 30 项：缺 `ai_chat`/`ai_summary`/`ai_rewrite`、独立下载/换源弹层、`edit_content`、章节摘要、Marking 标注/划线、预下载与预合成、多角色配音/角色表/AI 分配、BGM、字体与标题字体选择、工具按钮/悬浮条/标题栏动作配置、气泡样式与下划线配置、模拟阅读、日志等 | `ReaderPage.ets:2781-2855,1063-1380,1983-2072`；`ReadBookContract.kt:547-577`；`ReadMenuActionDefs.kt:50-70`；`ReadBookScreen.kt:448-760` |
| BookInfoPage | `ui/book/info/BookInfoScreen.kt` + `BookInfoContract.kt` | 部分 | 封面背景、简介折叠、目录预览、换源候选评分/切窗已对齐；缺 `CoverPicker`/`GroupPicker`/`ReadRecord`/`WebFiles`/`ArchiveEntries`/`Variable` 弹层与 22 项菜单中的 Edit/Share/Upload/SyncRemote/Login/Top/变量/可更新/长章切分/删除提醒/日志/私密解锁；缺备注、人物-事件-知识模块、相关推荐、Web 简介渲染 | `BookInfoPage.ets:307-420,1038-1082`；`BookInfoContract.kt:153-180,376-394`；`BookInfoScreen.kt:547-645,913-940` |
| ExploreBooksPage | `ui/book/explore/ExploreShowScreen.kt` | 部分 | 分类条、书籍列表、加载更多、空/错态、JS 分类提示已对齐；缺列表↔网格切换及网格数（1-10）保存、长按 `SearchBookPreviewSheet`、结果页直接加书架与 `BookshelfConflictSheet`、跳页对话框、书内搜索入口 | `ExploreBooksPage.ets:124-214,338-368`；`ExploreShowScreen.kt:227-270,410-430,473-488` |
| SearchPage | `ui/book/search/SearchScreen.kt` | 部分 | 多源并发、每源状态点与进度、取消、历史热词、路由关键词已对齐；缺 `ScopeSelectSheet`（按分组/书源范围）、书源类型过滤（文本/漫画/音频/视频）、精确搜索模式、书源分组布局与网格数、内容质量检测（章节规格/关键词/跳过字数+流水线）、`SearchBookPreviewSheet` 加书架与冲突处理、`ExpandedSourceSheet` 单源分页列表、按条删除历史、滚动位置保存 | `SearchPage.ets:289-435`；`SearchScreen.kt:339-370,669-831` |
| BookSourcePage | `ui/book/source/manage/BookSourceScreen.kt` | 部分 | 分组/排序/状态筛选、批量启停、权重与置顶置底、QR+文件导入预览、导出、编辑/登录/调试入口已对齐；缺拖拽排序 `CommitSortOrder`、`GroupManageBottomSheet`；体检仅"选间隔"，缺 `timeoutSeconds`/`threadCount`/`quickMode`/`checkDomain`/`checkSearch`/`checkDiscovery`/`checkInfo`/`checkCategory`/`checkContent`；导入缺 keepOriginalName/Group/Enable、自定义分组与 New/Update 勾选，缺网络导入与上传导出 | `BookSourcePage.ets:291-388,465-605,698-720`；`BookSourceScreen.kt:173-215,255-373` |
| BookSourceEditPage | `ui/book/source/edit/BookSourceEditScreen.kt` | 部分 | 搜索/详情/目录/正文四类规则、eventListener/customButton/loginCheckJs/coverDecodeJs/variableComment、主键只读已对齐；上游为 Tab 分页+大文本框，含 `SaveAndDebug`、菜单 Login/Search/ClearCookie/AutoComplete/Copy/Paste/Variable/Share/Log/Help、`enabledCookieJar`、脏数据返回拦截、Markdown 帮助弹层，本工程均无；编辑态 URL 本工程刻意只读 | `BookSourceEditPage.ets:58-88,170-245,410-600`；`BookSourceEditScreen.kt:73-190,255-315,373-400` |
| SettingsPage | `ui/config/ConfigNavScreen.kt` + `ui/config/readConfig/ReadConfigScreen.kt` | 部分 | 本工程把阅读外观与导航合为一页；上游导航仅 13 个跳转，阅读设置独立且多出 Orientation/KeepLight/隐藏状态栏与导航栏/DisplayCutouts/TitleBar/MenuOpacity/BodyToLineHeight/FullJustify/BottomJustify/SpecialStyle/ChineseLayout/亮度模式与位置/Underline/DoublePage/音量键/TouchSlop/TocSheet/TocSplitLength/AutoChangeSource/ScrollAnimation 等；本工程无独立 `aloud_config` 入口 | `SettingsPage.ets:121-152,542-660,819-840,1108-1250`；`ConfigNavScreen.kt:71-124`；`ReadConfigScreen.kt:101-512` |
| CustomThemePage | `ui/config/customTheme/CustomThemeScreen.kt` + `config/themeManage/ThemeManageScreen.kt` | 部分 | HSL 调色+8 预设+预览+保存/应用/删除已对齐，并额外合并材质/阅读背景/底栏偏好；缺 `deepPersonalization` 总开关、日/夜独立种子色、12 个深度色槽、paletteStyle/contrast/materialVersion；主题管理缺重命名、主题包导出/导入与 legacy JSON 迁移、搜索 | `CustomThemePage.ets:54-150,443-537`；`CustomThemeScreen.kt:61-158`；`ThemeManageScreen.kt:88-146` |
| ReadAloudPage | `ui/book/readaloud/player/ReadAloudPlayerScreen.kt` | 部分 | 播放/暂停/上下段/停止、段列表高亮与 seek、语速/音量、引擎音色、章节音频下载、角色音色绑定已对齐；缺定时关闭（分钟/章节模式、播完当前章）、上/下一章按钮、章节列表抽屉、封面页↔正文页模式切换与背景模式循环、按字符位置的 `PlayerProgressSlider` | `ReadAloudPage.ets:673-875,924-1100`；`ReadAloudPlayerScreen.kt:259-455,440-455` |
| TtsEnginePage | `ui/book/readaloud/cloudtts/CloudTtsScreen.kt` + `CloudTtsContract.kt` | 部分 | HTTP/云端引擎 CRUD、启用、测试按钮已对齐；上游 `CloudTtsTab` 有 Voices/Engines 双 Tab：Voices 含试听、自定义预览文本、批量选择与加入音色池、恢复排除音色；Engines 含设默认引擎、httpTTS 文件/URL 导入导出、清 TTS 缓存、登录。本工程无 Voices Tab、默认引擎、导入导出、缓存清理与试听 | `TtsEnginePage.ets:98-219,356-400`；`CloudTtsScreen.kt:170-430`；`CloudTtsContract.kt:64` |
| CacheManagePage | `ui/book/cache/manage/BookCacheManageScreen.kt` + `CacheMaintenanceScreen.kt` | 部分 | 总览/配额/按天清理/全部清理二次确认/保护名单/孤立缓存扫描删除已对齐；上游维护页为 `OrphanChapters`+`WordCount` 双 Tab（本工程无字数重算）；上游另有按书展开章节列表、逐章下载/暂停/删除、全书与全部下载/停止、分组筛选、书名作者搜索、Downloading/Waiting/Paused/Error/Cached 状态，本工程无逐章下载控制 | `CacheManagePage.ets:63-205,387-459`；`BookCacheManageScreen.kt:200-290,496-625`；`CacheMaintenanceViewModel.kt:22` |
| DownloadPage | `ui/config/downloadCacheConfig/DownloadCacheConfigScreen.kt` + `ui/book/read/sheet/DownloadSheet.kt` | 本工程扩展 | 上游无独立"下载控制台"页：下载入口是 `DownloadSheet` 章节区间选择 + `BookCacheManageScreen` 逐章下载；设置分散在 `DownloadCacheConfigScreen`。本工程做成进度/暂停/失败续传/取消/并发监控页，并发滑块上限 16 而 VM clamp 到 32 | `DownloadPage.ets:31-210`；`DownloadViewModel.ets:36-47`；`DownloadCacheConfigScreen.kt:108-257`；`DownloadSheet.kt:60-100` |
| BackupPage | `ui/config/backupConfig/BackupConfigScreen.kt` | 部分 | 本地 JSON 备份/预览/三种书源冲突策略/恢复确认/WebDAV 检查+上传+远端列表+拉取已对齐；缺 WebDAV url/account/subdir/deviceName 与密码可见切换、TestWebDav、syncBookProgress(+plus)、autoCheckNewBackup、backupSyncMode、onlyLatestBackup、备份/恢复忽略项（config 与 db 两类）、导入旧版本数据、备份路径选择、local/network/both 备份与恢复选项；本页自述"分组恢复一期不落库" | `BackupPage.ets:54-90,244-325`；`BackupConfigScreen.kt:171-312,333-412` |
| ReplaceRulePage | `ui/replace/ReplaceRuleScreen.kt` + `replace/edit/ReplaceEditScreen.kt` | 部分 | 规则列表、开关、内联编辑（scope/excludeScope/timeout/正则校验）、多选、导出 JSON、四种排序已对齐；缺分组 Tab 与 `GroupManageBottomSheet`（重命名/删组）、拖拽排序、批量导入（文件/在线、逐条编辑、New/Update 勾选）与上传导出、批量启用/禁用/置顶/置底/反选、独立编辑页 | `ReplaceRulePage.ets:38-173,220-320`；`ReplaceRuleScreen.kt:130-150,275-335,363-394` |

### 5.2 组二：关于/记录/规则/分组/AI 对话/订阅源（15 项）

| 本工程页面 | 上游对照 | 结论 | 主要差异/未实现 | 证据 |
|---|---|---|---|---|
| AboutPage | `ui/about/AboutScreen.kt` + `AboutViewModel` | 部分 | 上游 9 项入口：CheckUpdate/updateToVariant 变体下载、隐私/许可/免责声明 MarkdownSheet、第三方许可页、CreateHeapDump、CrashLogSheet；本页仅静态卡片 + SaveLog + 跳 CrashReportPage + 浏览器打开（且项目主页写的是 gedoor 而非 HapeLee）。崩溃记录读取/删除在子页而非 sheet | `AboutPage.ets:126-162,198-320`；`AboutScreen.kt:171-235`；`AboutViewModel.kt:68-74` |
| ReadRecordPage | `ui/book/readRecord/ReadRecordScreen.kt` + `ReadRecordViewModel.kt` | 部分 | 上游三视图 AGGREGATE/TIMELINE/LATEST 且 displayMode 持久化、日期筛选、MergeRecords、ScanRepair/RepairDatabase、readRecordEnabled/skipDeleteConfirm、封面与章节标题；本页是单一扁平列表（书名/作者/readTime/lastRead），无 session 概念，仅搜索、多选删除、清空、按书名+作者跳 ReaderPage | `ReadRecordPage.ets:131-135,212-228,388-405`；`ReadRecordViewModel.kt:29-56,155-166,310-355` |
| ReadRecordOverviewPage | `ReadRecordOverviewScreen.kt` + `ReadRecordOverviewViewModel.kt` | 部分 | 上游 DAY/WEEK/MONTH/YEAR/ALL 周期切换+前后日期导航、柱状图、5 项统计（累计/天数/总书/已完/在读）、热力图、阅读日历（每日 topBook+封面）、排行可点书；本页固定近 30 天色块热力图 + 3 格统计（累计/本数/今日）+ Top10 排行，无周期/日期导航/柱状图/日历/封面 | `ReadRecordOverviewPage.ets:127-147,166-266`；`ReadRecordOverviewScreen.kt:126-198,205-228,432` |
| BookReadConfigPage | 上游无独立单本书配置页；`Book.readConfig` 数据模型 + 全局 `ReadConfigScreen.kt` | 本工程扩展 | 上游 Book 有 `readConfig: ReadConfig?` 但仅 Web 端 `/getReadConfig` 读写；本页新增原生编辑入口。TTS 引擎、图片样式仅 `Text` 展示不可改；注释声明的「阅读记录开关」未渲染；无「恢复跟随全局」，也无上游全局 40+ 项 | `BookReadConfigPage.ets:275-353`；`Book.kt:139,487-513`；`KtorServer.kt:130`；`ReadConfigContract.kt:8-52` |
| BookmarkPage | `ui/book/bookmark/AllBookmarkScreen.kt` + `AllBookmarkViewModel.kt` | 部分 | 上游两级结构（书列表→书详情）+ 书签/标注笔记两 Tab、BookMarking 选中文本（anchorJson）、按书导出 JSON/MD（bookmarks+markings）、targetMarkingId 深链、BookmarkEditSheet；本页单一扁平书签列表，只有备注编辑、单条/按书/全部删除、全量 JSON/MD 导出、点击跳 ReaderPage，无标注笔记体系 | `BookmarkPage.ets:76-84,115-136,227-335`；`AllBookmarkViewModel.kt:44-100,227-246`；`AllBookmarkScreen.kt:79,169` |
| DictRulePage | `ui/dict/rule/DictRuleScreen.kt` + `DictRuleContract.kt` | 部分 | 上游拖拽排序+SaveSortOrder、反选、复制规则、BatchImportDialog 在线导入（逐条编辑/覆盖）、导出 JSON、UploadSelection；本页为上/下移按钮、全选/启用/禁用/删除、搜索与 5 字段编辑，无导入/导出/上传/反选/复制 | `DictRulePage.ets:224-249,306-317`；`DictRuleContract.kt:40-58` |
| TxtTocRulePage | `ui/book/toc/rule/TxtRuleScreen.kt` + `TxtTocRuleContract.kt` | 部分 | 缺 InvertSelection、UploadSelection、ExportSelection、ImportSource、ImportBuiltInRules、CopyRule、SaveSortOrder（拖拽）；本页额外有「预览」按钮跳 TxtTocRulePreviewPage（上游该路由存在但 TxtRuleScreen 内无入口） | `TxtTocRulePage.ets:184-199,242-267,335-345`；`TxtTocRuleContract.kt:35-55`；`TxtRuleScreen.kt:376-384` |
| HighlightTagRulePage | `ui/highlightTagRule/HighlightTagRuleScreen.kt` + Contract | 部分 | 上游反选、复制、在线导入、导出、上传、拖拽排序+SaveSortOrder；本页仅上下移、多选启停删、搜索与 title/pattern/order/enabled 四字段编辑 | `HighlightTagRulePage.ets:219-249,294-305,344-377`；`HighlightTagRuleContract.kt:39-58` |
| HighlightGroupRulePage | `ui/tagGroupRule/TagGroupRuleViewModel`（嵌在 GroupManageSheet）+ `HighlightRuleConfigSheet.kt`/`HighlightRuleEditSheet.kt` | 部分 | 本页合并两张表：tag_group_rules 支持 pattern/groupName/order 与本地试分组，但无上游批量导入/导出/SyncGroups；highlightRules 暴露文字色/底色/下划线/边框/九宫格/夜间色，但 `sampleText` 只是「备忘」无实时预览，fontPath、configName、letterSpacingBefore/After、lineSpacingTop/Bottom、position 不可编辑，上游另有预设、在线导入/导出、复制、拖拽排序 | `HighlightGroupRulePage.ets:150-200,275-333,777-778`；`TagGroupRuleContract.kt:38-58`；`HighlightRuleEditSheet.kt:211-232,838-870`；`HighlightRuleConfigSheet.kt:141-156` |
| BookGroupPage | `ui/main/bookshelf/GroupManageSheet.kt` + `GroupEditSheet.kt` + `GroupViewModel.kt` | 部分 | 上游分组编辑含 cover 选图/重置、关闭私密二次确认、组内 tagGroupRule 编辑与 SyncGroups、AI 自动分组；本页只有建组/改名/显示/私密/下拉刷新/排序(-1~3)/删除/按标签规则全库应用，无封面字段、无二次确认、无组内规则编辑 | `BookGroupPage.ets:80-248,361-390`；`GroupManageSheet.kt:150-177`；`GroupEditSheet.kt:106-112,196-221,252-264` |
| WebServicePage | `ui/main/my/MyScreen.kt` 的 `WebServiceSettingBlock` + `service/WebService.kt` | 部分 | 上游无独立页：MyScreen 内开关+运行时地址+复制 URL/浏览器打开，端口在 OtherConfig 的 `webPort` 偏好；本页为独立页，提供开关/端口输入/请求日志/已处理次数，但没有复制 URL、浏览器打开入口，端口改在页内而非偏好设置 | `WebServicePage.ets:42-46,77-131,190-225`；`MyScreen.kt:280-325`；`OtherConfigScreen.kt:243`；`WebService.kt:212-217` |
| FileManagePage | `ui/file/FileManageActivity.kt` + `FileManageViewModel.kt` | 部分 | 上游根目录为 `getExternalFilesDir(null).parentFile`，点文件用 `openFileUri(FileProvider)` 交给外部应用，面包屑可直接点任意级，长按菜单仅删除；本页是沙箱 files/cache/temp 分组 chips+文件名搜索+面包屑+占用汇总，点文件只 Toast 元信息（无法打开/预览），删除是长按确认弹窗 | `FileManagePage.ets:68-70,156-249,355-366`；`FileManageActivity.kt:51,115-147,176-194,218-223` |
| AiChatPage | `ui/ai/chat/AiChatScreen.kt` + `AiChatContract.kt` + `AiChatViewModel.kt` | 部分 | 上游有流式 `streamingMessage`、reasoningLevel、工具调用确认/拒绝、阅读上下文 SetReadingContext、bookResults 图书卡片、会话级 providerName/modelName、自动标题生成、SwitchBranch 分支切换；本页会话/消息真实落库，支持复制、重新生成（新分支保留旧）、思考过程折叠、停止 HTTP，但非流式、无工具/阅读上下文/图书结果/分支切换/自动标题，模型名是全局而非会话级 | `AiChatPage.ets:406-518,566-603,209-217`；`AiChatContract.kt:16,47-50,79-86`；`AiChatViewModel.ets:174` |
| RssSourceManagePage | `ui/rss/source/manage/RssSourceScreen.kt` + `RssSourceViewModel.kt` | 部分 | 上游拖拽排序+SaveSortOrder、topSource/bottomSource、导出/上传、导入默认规则、本地文件导入、批量 CheckSelectedInterval、批量删分组；本页有过滤条（全部/启用/禁用/需登录/无分组+实际组）、多选批量启停/加移组/删除、JSON 粘贴导入（覆盖开关）、分组重命名/删除、扫码预填、调试入口，但无拖拽/导出/上传/默认规则/区间勾选 | `RssSourceManagePage.ets:211-253,285-326,372-463,639-760`；`RssSourceViewModel.kt:78-99,311-427` |
| RssSourceEditPage | `ui/rss/source/edit/RssSourceEditScreen.kt` + `RssSourceEditContract.kt` | 部分 | 上游 4 Tab（Base/Start/List/WebView）分页字段，type/articleStyle/singleUrl/cookieJar/preload/autoComplete 选项，SaveDebug/SaveLogin/Copy/Paste/Import/Share/ClearCookie/Log/Help/变量编辑；本页单页 16 字段（基本 5+发现翻页 4+条目 5+正文 1+启用），未覆盖字段原样保留，但无 Tab 与上述菜单 | `RssSourceEditPage.ets:50-72,232-343`；`RssSourceEditContract.kt:11-45`；`RssSourceEditScreen.kt:70-84,179-196` |

### 5.3 组三：RSS/设置子页/AI 设置/目录/详情编辑（15 项）

| 本工程页面 | 上游对照 | 结论 | 主要差异/未实现 | 证据 |
|---|---|---|---|---|
| RssFavoritesPage | `ui/rss/favorites/RssFavoritesScreen.kt` + `RssFavoritesViewModel.kt` | 部分 | 上游是 `RuleListScaffold` 多选态：`SelectAll/InvertSelection/DeleteSelected`、菜单含 `delete_select_group`/`delete_all`/`group:*`，分组输入带 suggestions，卡片有 image 缩略图、pubDate 和独立 OpenInNew 按钮；本工程是常驻搜索框（查 title/origin/description，上游仅 title）、横排分组 chip、长按菜单；批量加/移组作用于"当前可见项"而非选中项；无 Edit 已有订阅、无 findByUrl 去重 | 本工程 `RssFavoritesPage.ets:91-115,139-169,401-418,548-561`；上游 `RssFavoritesScreen.kt:113-220`、`RssFavoritesViewModel.kt:60-130` |
| RssReadPage | `ui/rss/read/RssReadRouteScreen.kt` + `ReadRssViewModel.kt` | 部分 | 已对齐 ArkWeb 渲染、openUrl 单网址直开、startHtml 起始页、legado:///yuedu:// 导入拦截多级返回；缺失 `rssSource.ruleContent` 动态取正文、`getHeaderMap(userAgent)`/preloadJs 注入、`refresh()` 规则重解析；菜单无 Share/PlayVideo/ReadAloud/Login/RedirectPolicy/Log；收藏不弹"标题+分组"编辑 sheet；无全屏 customView、文件选择、UA 联动 | 本工程 `RssReadPage.ets:105-117,183-266,392-485`；上游 `RssReadRouteScreen.kt:101-109,249,386-455,607-619`、`ReadRssViewModel.kt:75-165` |
| RssArticleListPage | `ui/rss/article/RssSortRouteScreen.kt` + `RssSortScreen.kt` + `RssArticlesViewModel.kt` | 部分 | 本工程有联网刷新、全部已读、星标、阅读记录抽屉（上游卡片无星标）；上游以 sortName/sortUrl/searchKey 组织分类 Tab 和搜索，布局列表/大卡/网格/瀑布切换，有 loadMore+nextPageUrl+ruleNextPage 去重、恢复滚动位置；菜单缺 login/refresh_sort/set_source_variable/edit_source/switch_layout/clear_articles/redirect_policy；视频源走 onOpenVideoPlayer 而非阅读页 | 本工程 `RssArticleListPage.ets:61-98,109-137,139-181,267-335`；上游 `RssSortRouteScreen.kt:117-190`、`RssSortScreen.kt:168-248`、`RssArticlesViewModel.kt:31-140` |
| RuleSubPage | `ui/rss/subscription/RuleSubScreen.kt` + `RuleSubViewModel.kt` | 部分 | 类型常量一致（0/1/2/3）；本工程点卡片即 `HttpClient.get` 并按类型合并入库（书源 `importWithMerge(OVERWRITE)`、订阅源逐条插入、替换规则 JSON 数组解析），上游 `OpenRule` 只把 URL 分发到导入弹窗/回调，AUTO 走 `legado://import/importonline?src=`；本工程无搜索/多选/编辑已有订阅/重置排序/URL 去重，默认 `type=AUTO, autoUpdate=true`（上游 `type=BOOK_SOURCE, autoUpdate=false`） | 本工程 `RuleSubPage.ets:138-239,241-274,355-428`；上游 `RuleSubScreen.kt:66-105,113-221`、`RuleSubViewModel.kt:31-115`、`entities/RuleSub.kt` |
| SettingsOtherPage | `ui/config/otherConfig/OtherConfigScreen.kt` | 部分 | 8 页共用 `SettingsListShell`+AppPrefs 配置驱动；本页仅 7 个键，仅 `autoRefreshShelf` 近似上游 `other.pt_auto_refresh`；上游有 language、updateToVariant、updateEndpoint、autoCheckUpdateOnStart、webServiceAutoStart、defaultToRead、antiAlias、replaceEnableDefault、mediaButtonOnExit、ignoreAudioFocus、autoClearExpired、batteryOptimization、webPort、processText、recordLog 等；本工程 recordLog 在实验室页 | 本工程 `SettingsPageDefs.ets:118-132`、`SettingsListShell.ets:63-177`；上游 `OtherConfigScreen.kt:55-274`、`OtherSettings.kt` |
| SettingsLabPage | `ui/config/labConfig/LabConfigScreen.kt` | 部分 | 上游只有 `lab.enabled`、`lab.eInkDisplay`、`lab_page_estimate_diagnostics` 导出、`LabSettings.eyeProtection`；本工程 6 个键 enableJsEngine/strictRuleCheck/xpathCache/parallelParse/verboseLog/showPerfOverlay 在上游实验室页均不存在（部分取自其他模块能力），无总开关 gating；这 6 个键在 JS/XPath/BookDownloader/AppLogger/PerfOverlay 中确有消费方 | 本工程 `SettingsPageDefs.ets:136-147`、`SettingsBridge.ets:78-83`；上游 `LabConfigScreen.kt:88-125`、`LabSettings.kt` |
| SettingsTranslationPage | `ui/config/translation/TranslationConfigScreen.kt` | 部分 | 上游是 provider 下拉（含 APP AI）+ targetLanguage 下拉 + maxCharsPerChunk 滑块(1000–10000)，选 APP AI 出现跳 AI 设置入口；本工程是 endpoint/apiKey/targetLang 自由文本 + autoTranslate/keepOriginal/mergeParagraph 自造开关，只有 targetLang 概念重合 | 本工程 `SettingsPageDefs.ets:151-162`、`translate/TranslationSettings.ets:18-45`；上游 `TranslationConfigScreen.kt:69-115` |
| SettingsMangaPage | `feature/settings/manga/MangaConfigScreen.kt` | 部分 | 上游按 scrollMode(5 种)/pageScaleType/widePageMode/doublePageMode 三态枚举等组织，有 pinzeZoom/tapTurn/longPressSave/volumeKeyPage、gray 与 eInk 互斥、preDownloadNum、自动翻译；本工程仅 rightToLeft/cropBorders/doublePageLandscape/preloadNext/quality 五个键，cropBorders/quality 在上游无对应字段，双页是布尔非三态，无翻译/AI/缓存入口 | 本工程 `SettingsPageDefs.ets:166-176`、`MangaReaderPage.ets:308-317`；上游 `MangaConfigScreen.kt:98-160,165-196,219-259,264-273` |
| SettingsPrivatePage | `ui/config/privateConfig/PrivateConfigScreen.kt` | 部分 | 上游核心是 `private_feature_enabled`、本地密码、biometric、verifyOnEnterGroup/verifyOnOpenBook/verifyOnAppStart、unlockScope 三态 + backgroundGraceSeconds，且进入页面包 `PrivateVerifyGate`；本工程 5 个键 hideRecent/maskTitles/disableCrashReport/blockPrivateNet/stripReferer 与上游零重合（PreferKey.kt 也无），入口无门禁；属本工程自建隐私开关，各有消费方（HomePage/Bookshelf/CrashRecorder/HttpClient/SyncHttp） | 本工程 `SettingsPageDefs.ets:180-192`、`SettingsPage.ets:1240`；上游 `PrivateConfigScreen.kt:68-222`、`MainNavGraph.kt:2266-2272` |
| SettingsBubblePage | `ui/config/bubble/BubbleConfigScreen.kt` + `BubbleSettings.kt` | 部分 | 两个键对齐上游 `paragraphBubblePackage`/`forceSoftwareParagraphBubble`；但上游页面是气泡包管理：`BubblePackageManager` 条目列表、导入 ZIP/URL、导出、Apply/Edit/Delete、颜色滑块编辑、预览缓存；本工程只有一个文本输入+强制软件渲染开关，无包管理/预览/导入导出 | 本工程 `SettingsPageDefs.ets:196-206`、`service/ParagraphBubbleService.ets:50-55`；上游 `BubbleConfigScreen.kt:85-175,379-481`、`PreferKey.kt:449-452` |
| SettingsCoverPage | `ui/config/coverConfig/CoverConfigScreen.kt` | 部分 | 上游有 onlyWifi、coverRule 规则 sheet、useDefaultCover、defaultCover 相册 sheet、showShadow/showStroke/defaultColor/restrictRatio、infoOrientation、networkBookBadge、日/夜两套文字配置；本工程仅 preferCustom/cacheRemote/quality 三个自造键 + 跳 CoverAlbumsPage；preferCustom 由 BookshelfPage 按 AppPrefs 读取，封面下载在 BookInfoViewModel 读 cacheRemote/quality | 本工程 `SettingsPageDefs.ets:210-219`、`BookshelfPage.ets:201`、`BookInfoViewModel.ets:1723,1787`；上游 `CoverConfigScreen.kt:97-205,222-355` |
| SettingsDownloadPage | `ui/config/downloadCacheConfig/DownloadCacheConfigScreen.kt` | 部分 | 上游 threadCount 是滑块(1–256)，还有 cacheBookThreadCount、preDownloadNum/Prev、bitmapCacheSize、imageRetainNum、userAgent、Cronet、清缓存、shrinkDatabase；本工程 threadCount/retry 是文本输入，wifiOnly 为自造键；threadCount/retry/wifiOnly 在 BookDownloader/NetworkStatus 有消费方，但无 UA/Cronet/图片缓存/预下载链路 | 本工程 `SettingsPageDefs.ets:223-233`、`service/BookDownloader.ets:242-255,375`；上游 `DownloadCacheConfigScreen.kt:74-258` |
| AiSettingsPage | `ui/config/ai/AiConfigScreen.kt` + `AiProviderEditScreen.kt` + `AiModelEditScreen.kt` | 部分 | 服务商编辑字段（name/baseUrl/apiKey/modelsUrl/authType/chatPath/headers）、TestConnection、SyncModels 与上游基本对齐；但本工程把 5 个上游路由合成一页，默认模型是自由文本 `PREF_AI_CHAT_MODEL`（上游从模型档案 DB 用 bottom sheet 选 modelProfileId 并 SetDefaultModel），无 provider 列表的 protocol/modelCount、无协议下拉、无模型档案内联编辑（contextWindow/maxOutputTokens/reasoningLevel/temperature）、无翻译/摘要/提示词独立入口；上游 image provider 有完整 handler，本工程保存后提示"图像生成未移植"；注释宣称的启停开关在代码中不存在 | 本工程 `AiSettingsPage.ets:145-162,204-318,393-546`；上游 `AiConfigScreen.kt:103-165,182-210`、`AiProviderEditScreen.kt:169-274`、`AiModelEditScreen.kt:155-224` |
| TocPage | `ui/book/toc/TocScreen.kt` + `TocMenuActions.kt` + `TocViewModel.kt` | 部分 | 本工程已用 LazyForEach 长目录、正序/倒序、章节搜索、缓存/听书角标、长按多选与批量下载；上游菜单 10 项本工程只覆盖 showWordCount/reverse/updateToc 和"替换规则列表"跳转，缺 useReplace、新增替换规则、本地目录规则、长章拆分、书签 JSON/MD 导出；上游有卷组展开/折叠、三 Tab（目录/书签/标注）、书签 CRUD、逐章下载按钮与 DownloadState 四态；本工程下载走自建 BookDownloader | 本工程 `TocPage.ets:120-123,460-514,553-638,740-851`；上游 `TocScreen.kt:368-405,483-582,678-687`、`TocMenuActions.kt:14-42` |
| BookInfoEditPage | `ui/book/info/edit/BookInfoEditScreen.kt` + `BookInfoEditViewModel.kt` | 部分 | 书名/作者/自定义封面/简介/标签字段语义一致（只写 customXxx）；但本工程 canUpdate 开关上游编辑页没有，上游有 fixedType、书籍类型下拉（TEXT/AUDIO/VIDEO/IMAGE 且保留 local bit）、remark、sourceKindList 只读 + KindEditor（增删排序、reset）、ChangeCoverSheet、coverChangeTo 真把 URI 拷到 covers 目录并 MD5 去重、resetCover、BookKnowledgeEditCard；保存侧上游还会 applyTagGroupRulesForBook、updateCacheFolder、replaceCurrentBook 并处理 SQLiteConstraintException；本工程相册选图只把 file:// URI 写进 customCoverUrl | 本工程 `BookInfoEditPage.ets:58-68,112-160,262-329`；上游 `BookInfoEditScreen.kt:172-233,294-343`、`BookInfoEditViewModel.kt:57-167` |

### 5.4 组四：多媒体/导入/Web 容器（15 项）

| 本工程页面 | 上游对照 | 结论 | 主要差异/未实现 | 证据 |
|---|---|---|---|---|
| BookLorePage | `ui/book/knowledge/` 7 个 Screen | 部分 | 本工程 4 tab 就地展开、只读 + 右上「AI 抽取」(extractLore→4 张表)；上游为 7 个独立路由，支持 SetRoleFilter、RunAiIdentify/ToggleAiCandidate/SaveAiCandidates、CRUD、头像 avatarUri/tagsJson、关系网 | 本 `BookLorePage.ets:63-79,731-823`；上游 `BookCharacterListContract.kt`、`BookKnowledgeListContract.kt` |
| MangaReaderPage | `ui/book/manga/MangaReaderScreen.kt` + VM | 部分 | 本工程竖向 List + 章内翻章 + MangaLoader 磁盘缓存/并发3/预取 + 捏合缩放/双击/裁边/右到左镜像/横屏双列；上游有 session、换源 changeSourceBook、自动阅读、ChapterTransition、MangaReaderSettings（scrollMode/pageScaleType/volumeKeyPage/eInk/clickActions）、目录/书籍信息/源登录入口 | 本 `MangaReaderPage.ets:93-109,391-483`；上游 `MangaReaderContract.kt` |
| VideoPlayPage | `ui/book/video/VideoPlayerScreen.kt` + `model/VideoPlay.kt` | 部分 | 本工程系统 Video + MediaUrlExtractor 抽 m3u8/mp4 候选 + VideoPlaybackPrefs + 倍速 + 复制/外部播放器；上游 ExoPlayer+VideoPlayService 前台保活、卷/集 sheet、弹幕、autoPlay/startFull/longPressSpeed/floating、源登录/编辑/自定义按钮、自动连播与 linkCache；字幕未实现 | 本 `VideoPlayPage.ets:139-183,418-505`；上游 `VideoPlayerContract.kt`、`model/VideoPlay.kt` |
| AudioPlayPage | `ui/book/audio/AudioPlayScreen.kt` + `AudioPlayContract.kt` | 部分 | 本工程 AVPlayer 流式播 + HTML 抽址 + Slider seek + 倍速 + 定时关闭(0/15/30/60) + 进度记忆；上游有 chapters/PlayerChapterUi、歌词 lyricLines、playMode、openCredits/closeCredits、audioGain、bgMode/coverRatio、wakeLock/mediaControl、换源/登录/编辑源/复制播放链/跳阅读页 | 本 `AudioPlayPage.ets:41-45,397-530`；上游 `AudioPlayContract.kt` |
| SearchContentPage | `ui/book/searchContent/SearchContentViewModel.kt` + `SearchContentRepository.kt` | 部分 | 本工程只搜 ChapterCache 已缓存章节、每章最多 3 片段(SNIPPET_PAD=24)、点结果带 chapterIndex 跳 ReaderPage；上游有 searchHistory/historyOnlyThisBook、replaceEnabled/regexReplace、getLastSession 恢复、阅读页选中文字 SubmitSearch、走 BookHelp.getContent（在线书可拉网）+ ContentProcessor 替换、E-Ink/autoScroll | 本 `SearchContentPage.ets:12-18,149-197,263-270`；上游 `SearchContentViewModel.kt`、`SearchContentRepository.kt` |
| VoiceSettingsPage | `ui/book/readaloud/cast/{VoicePool,BgmPool,MultiRoleRule,RegexCastRule,VoiceEffect}Screen.kt` | 部分 | 本工程 4 tab + 新建/删除 + 展开成员/曲目；上游 Intent 含 MoveItem/SaveSortOrder、ShowEditDialog/SavePool、ToggleMemberEnabled/RemoveMember/ShowMemberPicker、AskImportPackage/AskExportPackage、VoiceAudition、BGM 的 SetTrackVolume/SetFadeIn/PlayToggle、音效 RestoreBuiltins/ImportFrom/ExportTo、正则规则 PickPool/ExportTo/ImportFrom | 本 `VoiceSettingsPage.ets:223-329`；上游 `BgmPoolContract.kt`、`RegexCastRuleContract.kt`、`VoiceEffectContract.kt` |
| MultiRoleRecognitionPage | `ui/book/readaloud/cast/MultiRoleRecognitionScreen.kt` + VM | 已对齐主体 | 四符号 markStart/markEnd/poolStart/poolEnd + 整组校验 + 非法保留原值 + 恢复默认 + 预览，与 CastSyntaxStore.Config/save/preview 同语义；差异：本工程 TextInput.onChange 即时写 AppPrefs，上游 onConfirm 确认式；本工程多一张 helpCard | 本 `MultiRoleRecognitionPage.ets:42-84,120-187`；上游 `MultiRoleRecognitionViewModel.kt` |
| BookVoiceCastingPage | `ui/book/readaloud/casting/BookVoiceCastingScreen.kt` + Contract | 部分 | 本工程 book_voice_bindings(bookUrl+subjectType+subjectId) 支持 narrator/character/default，音色来自 read_aloud_voices.selectable，locked 暴露为用户开关；上游有 UnknownMale/UnknownFemale/Unknown 主体、avatarUri、bubbleRuleJson、poolLabel、角色级 voiceEffect、chapterCount/lineCount、SaveCharacterOrder 拖拽、SetAvatar、跳人物详情，locked 在 VM 内固定写 true | 本 `BookVoiceCastingPage.ets:52-62,311-416,581-591`；上游 `BookVoiceCastingContract.kt`、`BookVoiceCastingViewModel.kt:228` |
| ImportLocalPage | `ui/book/import/local/ImportBookScreen.kt` + VM | 部分 | 本工程单文件→复制沙箱 filesDir/books→LocalBookLoader.loadToc→编辑书名/作者→addBook，批量上限 20、WebDAV 入口；上游是文件浏览器：选文件夹/路径面包屑/搜索/按名称-大小-时间排序/多选删除/importCurrentFolderAsManga/fileNameRule/压缩包条目 ArchiveEntrySelected | 本 `ImportLocalPage.ets:136-209,267-338`；上游 `ImportBookScreen.kt`、`ImportBookViewModel.kt` |
| RemoteBookPage | `ui/book/import/remote/RemoteBookScreen.kt` + VM | 部分 | 本工程手填 WebDAV 地址/账号/密码/目录→PROPFIND 列目录→单文件下载→解析→入库，密码不落盘、可保存服务器；上游有 SelectServer、SearchChange、SortToggle、多选批量 AddBooks、路径导航、ArchiveEntrySelected/ShowDownloadArchiveDialog、isOnShelf 标记 | 本 `RemoteBookPage.ets:172-272`；上游 `RemoteBookViewModel.kt` |
| ImportRemotePage | 无（HEAD 中没有 ImportRemoteActivity/ui/main/importnovel） | 上游无对应 | 本工程自建「按 URL 拉规则文件」：KIND_OPTIONS 仅 booksource/rss，MERGE_OPTIONS 覆盖/跳过/副本，HttpClient.get→importWithMerge/parseRssSources；上游只有分散的 RssSourceImportDialog 等导入弹窗，无同名页面 | `git ls-tree -r --name-only HEAD \| grep -i ImportRemote` 为空；本 `ImportRemotePage.ets:7-18,61-81` |
| OnlineImportPage | `ui/association/OnLineImportActivity.kt` + `OnLineImportViewModel/BaseAssociationViewModel` | 部分 | 本工程按 QrImport kind 分流（booksource/rss 转页、addToBookshelf 转 BookSourcePage(openBookUrl)），规则/主题在页内拉取→determineImportKind 嗅探→逐条比对（默认只勾新增）+ groupName 落库；上游按 path/host 分流，规则用独立 Dialog 的 comparisonSource/selectStatus/groupName，另有 **bubblePack 气泡包**（BubblePackageManager.importZip）与 determineType 按 Content-Type 分支；本工程 bubble 明确不支持、readConfig 仅解 config.json→ReaderSettings（上游 readStyleGateway.importOrReplaceStyle） | 本 `OnlineImportPage.ets:286-340,411-475`；`core/QrImport.ets:178-181`；上游 `OnLineImportActivity.kt`、`OnLineImportViewModel.kt`、`ImportReplaceRuleViewModel.kt` |
| TxtTocRulePreviewPage | `ui/book/toc/rule/preview/TxtTocRulePreviewScreen.kt` + VM | 部分 | 本工程独立样例预览：贴 SAMPLE_TEXT→TxtParser.compilePattern 逐行匹配（卷优先）+ selectRule 自动推荐，规则来自 SmallRuleDaos + builtinRules，无书籍上下文、不回写；上游入口带 bookUrl/currentTocRegex，规则卡显示 chapterCount/totalCount/chapters，支持搜索、网格/列表切换、ChapterList sheet、RuleEditSheet、ApplyRule 回写书籍 | 本 `TxtTocRulePreviewPage.ets:163-251`；上游 `TxtTocRulePreviewContract.kt`、`TxtTocRulePreviewScreen.kt` |
| WebViewPage | `ui/browser/WebViewRouteScreen.kt` + `WebViewModel` | 部分 | 本工程 Web 容器：url/title/cookieKey、进度条、刷新/复制/更多菜单、onLoadIntercept 拦 legado://→OnlineImportPage、onPageEnd 自动 fetchCookieSync 存 CookieStore；上游有 sourceVerificationEnable/refetchAfterSuccess 验证闭环、AnalyzeUrl 带 header/UA/POST、图片保存、下载/Cloudflare/RenderProcessGone、检查按钮、shouldOverrideUrlLoading；JS 注入与请求改写本工程未覆盖 | 本 `WebViewPage.ets:11-18,89-128,223-251`；上游 `WebViewModel.kt`、`WebViewRouteScreen.kt` |
| SettingsSearchPage | `feature/settings/search/SettingsSearchScreen.kt` + Catalog/VM | 部分 | 本工程索引由 SettingsSearchIndex 构建，主设置页项 route 为空时仅 pushUrl('pages/SettingsPage') + Toast，另有常用词 chips 与索引条数卡；上游索引按 ReadSetting.entries + SettingsSearchCatalog 动态构建（按 hasProgressiveBlurSetting 过滤），含 path/description/keywords，onOpenSetting(entry.id) 精确跳转；本工程无项级锚点高亮 | 本 `SettingsSearchPage.ets:55-72,128-201`；上游 `SettingsSearchScreen.kt`、`SettingsSearchContract.kt` |

### 5.5 组五：登录/云 TTS/封面/调试/分组/崩溃/启动链路（12 项 + EntryAbility）

| 本工程页面 | 上游对照 | 结论 | 主要差异/未实现 | 证据 |
|---|---|---|---|---|
| SourceLoginPage | `ui/login/SourceLoginRoute.kt`+`SourceLoginViewModel.kt`+`SourceLoginSheets.kt`+`SourceLoginJsExtensions.kt` | 部分 | 上游 SourceLoginType 5 类（BookSource/RssSource/HttpTts/ReadingBook/AudioBook），本工程路由只接受 book/rss；上游单页内嵌 WebView 带 headers/webProgress，onPageStarted/onPageFinished 存 cookie、checkingCookie 后自动关闭，本工程跳外部 WebViewPage 只传 cookieKey=源 URL；上游 loginCheckJs 用于内容请求判登录态，本工程在 onPageShow 里 evalJS 判 false/0 并 toast，语义偏移 | `SourceLoginPage.ets:95,109-146,239-278`；`SourceLoginContract.kt:7-13,57-65`；`SourceLoginViewModel.kt:saveCookie()/initialize()`；`WebBook.kt:73` |
| SourceLoginFormPage | 上游无独立页，是 SourceLoginSheetHost 的 Form sheet | 部分 | 上游 action 是 JS：执行 source.evalJS(loginJs+action)，注入 java/result/book/chapter/isLongClick，并把 loginInfo 持久化到源、支持 ValueCommitted/长按/reLoginView 重建/草稿保存；本工程把 action 当 URL，HttpClient.post(urlencoded) 后取 set-cookie 写 CookieStore，仅支持 text/password/select/toggle/button，viewName 与 layout 属性未求值 | `SourceLoginFormPage.ets:59-74,131-179`；`SourceLoginViewModel.kt:runRowAction()/confirm()/evaluate()`；`SourceLoginContract.kt:12-48` |
| AiProfilesPage | `ui/config/ai/AiModelEditScreen.kt`、`prompt/AiPromptConfigScreen.kt`、`summary/AiSummaryConfigScreen.kt` | 部分 | 三 tab CRUD 主体对齐；但上游模型编辑有 TestConnection/RequestLocalNetworkPermission 且 provider 选项带 protocol/baseUrl，本工程无测试连接；上游提示词按固定 taskType 管理并支持单项 Reset/RestoreAllDefaults，本工程是自定义提示词库（builtIn 不可编辑）无恢复默认；上游摘要页有 temperature/maxOutputTokens，本工程 task 预设只有 modelProfileId/promptTemplate/taskType，无按 taskType 自动选择 | `AiProfilesPage.ets:98-120,259-366,766-768`；`AiModelEditContract.kt:12-30,42-47`；`AiPromptConfigContract.kt:25-42`；`AiSummaryConfigContract.kt:18-28` |
| CloudTtsEnginesPage | `ui/book/readaloud/cloudtts/CloudTtsScreen.kt`+`CloudTtsViewModel.kt` | 部分 | 引擎字段（name/provider/baseUrl/apiKey/secretKey/region/appId/model）一致；但上游是 Voices/Engines 双 tab，统一管理 Cloud/HttpTTS/System 三类，含 HTTP TTS 源导入（文本/URL/文件）、导出、loginUi/loginCheckJs/jsLib、音色试听（长按改试听文本）、目录发现音色、批量删除、孤儿音色清理；本工程只有两张表手工增删改+启用+打码，音色仅 speakerId/displayName，无试听/导入导出/目录同步，optionsJson 恒为 '' | `CloudTtsEnginesPage.ets:61-69,206-236,271-298`；`CloudTtsScreen.kt:234-241,662-690,853-1020`；`CloudTtsViewModel.kt:143-211,242-258` |
| TtsCachePage | `ui/book/readaloud/cache/TtsCacheScreen.kt`+`TtsCacheViewModel.kt`+`Contract.kt` | 部分 | 上游 Files/Logs 两 tab：列出 httpTTS/*.mp3（文本来自 tts_cache_index.json、大小、修改时间），可看详情、单条删除（同步改索引）、FAB 清空；Logs tab 从 AppLog 按 TTS 关键词过滤并可看完整堆栈。本工程只显示 SpeechCache.stats() 的 entries/bytes/hits/misses 与命中率，仅整体清空，无文件列表、文本索引、单条删除、日志 tab；命中率是本工程扩展 | `TtsCachePage.ets:65-122,317-320`；`TtsCacheContract.kt:6-40`；`TtsCacheViewModel.kt:loadCache()/loadLogs()/deleteFile()/clearAll()` |
| CoverAlbumsPage | `ui/config/coverConfig/CoverAlbumManageScreen.kt`+`CoverAlbumManageViewModel.kt`+`CoverAlbumUseCase.kt` | 已对齐主体 | 浅/深两档、相册 CRUD、多选导入并落盘相对路径、先删文件再删记录均对齐；差别在上游经 UseCase/flow 驱动、用 ContentResolver 流复制并读 DISPLAY_NAME、卡片显示浅色封面预览，本工程直连 CoverAlbumDao，PhotoViewPicker 限 9 张、按 URI 尾部猜扩展名，无 selection 流抽象 | `CoverAlbumsPage.ets:118-154,290-366`；`CoverAlbumManageViewModel.kt:addImages()/queryDisplayName()`；`CoverAlbumContract.kt:10-25` |
| CastCapsuleStylePage | `ui/book/readaloud/cast/CastCapsuleStyleScreen.kt`+`CastCapsuleStyle.kt`+`CastCapsuleStyleStore.kt` | 部分 | 上游按 role/placeholder/bgm 三类各存一份样式（caps_prefs 中 capsuleStyle_${type} 一条 JSON），有底图选择器（落盘+LruCache+signature 触发重排）与日夜底色；本工程只有一份样式、cast.capsule. 12 个独立键，bgColorNight/bgImage/bgImageNight 仅 load/reset 无 UI；口径不同：上游 avatarScale 30~150、直径=胶囊高×0.66×scale%，本工程 0~100、固定 28px | `CastCapsuleStylePage.ets:83-95,113-124,185-207,355-434`；`CastCapsuleStyle.kt:AVATAR_SCALE_MIN/avatarDiameter()/avatarLeft()`；`CastCapsuleStyleStore.kt:key()/saveImage()/signature` |
| SourceDebugPage | `ui/book/source/debug/BookSourceDebugScreen.kt`+`RssSourceDebugScreen.kt`+`BookSourceDebugViewModel.kt` | 部分 | 上游 Debug.startDebug 挂在真实搜索/发现/详情/目录/正文流程，实时事件流（Message/SearchSource/.../Error/Completed）、目标切换、示例、过滤器（全部/过程/响应/错误）、开始/停止、事件详情；本工程是分步回放：URL 求值→HTTP→逐条规则求值（书 10 字段、订阅 7+正文），输出 steps/outcomes/warnings/rawBody（截断 4000），无事件流/目标切换/过滤/会话/示例 | `SourceDebugPage.ets:156-198,683-686`；`viewmodel/SourceDebugViewModel.ets:116-229,240-350`；`BookSourceDebugViewModel.kt:start()/onDebugEvent()`；`BookSourceDebugScreen.kt:283-315` |
| GroupManagePage | `ui/main/bookshelf/GroupManageSheet.kt`+`ui/book/group/GroupViewModel.kt` | 部分 | 上游分组网格可拖拽排序（order）、设封面、bookSort、enableRefresh、isPrivate 私密组、TagGroupRule 自动分组与 AI 分组入口；本工程仅新增/改名/删除，内置判据 groupId<0 全只读（上游 groupId>0 \|\| Long.MIN_VALUE 可删），无排序/封面/私密/标签规则，id 取 max+1 | `GroupManagePage.ets:73-114`；`viewmodel/GroupManager.ets:list()/add()/remove()`；`GroupViewModel.kt:addGroup()/saveGroup()/saveTagGroupRule()`；`GroupEditSheet.kt:56-112` |
| AddBookUrlPage | `BookshelfScreen.kt:1633` 的 SourceInputDialog→`BookshelfViewModel.addBookByUrl`→`AddBookUseCase.kt` | 部分 | 上游按行拆 URL、用 getBaseUrl+bookUrlPattern 匹配源，WebBook.getBookInfoAwait 直接取详情并迁移同名作者书的目录（replaceEnableDefault/中文简繁）后插库，带进度与成功计数；本工程只校验 http(s) 前缀后把 URL 当 keyword 跳 SearchPage，由用户手选书，无匹配源、无详情/目录入库、无进度 | `AddBookUrlPage.ets:34-48`；`AddBookUseCase.kt:execute()`；`BookshelfViewModel.kt:addBookByUrl()` |
| CrashReportPage | `ui/about/CrashReportActivity.kt`+`CrashReportScreen.kt`+`help/CrashHandler.kt` | 部分 | 上游崩溃后 CrashHandler 带 EXTRA_CRASH_FILE_NAME 自动启动 Activity，单条全文+复制+重启（FLAG_ACTIVITY_NEW_TASK\|CLEAR_TASK）+关闭；本工程是设置里主动进入的列表页（listRecords/readCrash/removeCrash/clearAll），带开关提示、详情复制、删除/清空确认、沙箱目录展示，无自动弹页、无重启按钮，记录由自研 CrashRecorder 产生 | `CrashReportPage.ets:37-140,189-312`；`CrashReportActivity.kt:onCopy/onRestart`；`CrashHandler.kt:87-108` |
| EntryAbility（启动/深链接线） | `ui/main/MainActivity.kt`+`MainNavigator.kt:resolveStartRoute`+`MainIntent.kt`+Manifest legado:///yuedu:// | 部分 | 启动初始化（JS runtime/DB/Cookie/主题/崩溃/prefs）已建；但上游 checkStartupRoute（首次 Welcome）+resolveStartRoute(EXTRA_START_ROUTE) 直达 SourceLogin/WebView/源码管理/编辑/调试/RSS/阅读/音视频等路由，onNewIntent 发 routeEvents 并处理栈。本工程固定 loadContent(MainTabsPage)，onNewIntent 仅写 pendingOpenBookUrl（**全工程无读取点，链路未闭合**），不读 want.uri；module.json5 只有 HOME skill 无 scheme；legado:// 解析在 QrImport.parseImportUri，入口是扫码/文本/WebView 拦截而非系统深链 | `EntryAbility.ets:56-144,232-239,321-328`；`entry/src/main/module.json5:21-25`；`core/QrImport.ets:223-280`；`MainActivity.kt:1143,526-541`；`MainNavigator.kt:492-590`；`AndroidManifest.xml:291-307` |

---

## 6. 下一步优先级计划

> **2026-12-01 更新**：P0 已全部完成；P2 完成大半；P1（真机验收）仍是唯一硬阻塞。
> **详细验收步骤见 [`HANDOFF-VERIFY.md`](HANDOFF-VERIFY.md)。**

### P0（原 3 项）—— ✅ 全部完成

1. ~~commit 当前改动~~ → 已提交（现 HEAD `cdd6d6f`，工作区干净）
2. ~~修 `pendingOpenBookUrl` 死链~~ → `b7d2779`
3. ~~修 AboutPage 项目主页 URL~~ → `b7d2779`（**保留** gedoor 原链 + 新增本工程仓库入口；gedoor 就是上游正确仓库，改掉反而是错的）

### P1（设备恢复后立即做）—— ❌ 唯一硬阻塞

4. **真机验收**：13 个新 commit + 4 个历史项，共 17 项，逐项步骤见 `HANDOFF-VERIFY.md` §2 与 §3。

   优先级建议（按风险）：
   - **最高**：V-1 书源缓存持久化 / V-3 批量导入预览 / V-4 分组管理 / V-8 朗读定时
   - 高：V-2 深链冷启动 / V-5 备份范围 / V-6 反选置顶
   - 中：V-7 搜索范围 / V-9 已在书架 / V-11 WebDAV
   - 低：V-10 AI 模型选择 / V-12 关于页链接 / V-13 死代码脚本

### P2（功能补齐）—— 4.5 / 6 完成

5. **规则/源列表通用能力**（跨 6+ 页系统性缺口，见 §4.3）—— **5 / 9 完成**

   | 子项 | 状态 |
   |---|---|
   | 反选 | ✅ `c60a974`（先只在替换规则页） |
   | 批量置顶/置底 | ✅ `c60a974` |
   | 导出 JSON | ✅ 原有 |
   | 批量导入 Dialog（逐条勾选 + New/Update 分类） | ✅ `cdd6d6f` |
   | 分组 Tab / 重命名 / 删组 | ✅ `60c513d` + `1881e27`（上游 `GroupManageBottomSheet`） |
   | 导入「副本」模式 | ❌ 书源页有 `BookSourceMergeMode.DUPLICATE`，替换规则只有 新增/更新/已存在 |
   | 在线导入（从 URL 拉） | ❌ 现在只支持选本地文件 |
   | 上传导出 | ❌ 只有本地导出 |
   | 拖拽排序 | ❌ ArkUI 拖拽 API，手感必须真机调 |
   | 推广到其余 5 页（书源/订阅源/字典/目录/高亮） | ❌ **建议等 V-3/V-4 验过再推广** |

6. ~~AiSettingsPage 默认模型从档案选~~ → ✅ `3370224`
7. ~~搜索页 ScopeSelectSheet + 加书架冲突处理~~ → ✅ `9c08c76` + `0da7a6e`
8. **BookSourcePage 体检参数补齐**（`timeoutSeconds`/`threadCount`/`quickMode` + 6 个 check 开关）—— ❌ **未做，且必须真机**
   `BookSourceChecker.ets` 文件头明写「完全离线，不发任何网络请求」，在线体检链路要从零建
9. ~~ReadAloudPage 定时关闭 + 上下章~~ → ✅ `7bd7c28`
10. ~~BackupPage WebDAV 字段补齐~~ → ✅ 现状本已完整（baseUrl/username/password/remoteDir + 测试连接），本轮补 deviceName + 密码可见 + 备份忽略项（`c666cf3` + `2ca9627`）

**P2 里不需要真机的只剩 3 件小事**：导入副本模式、在线导入、推广到其余 5 页。

### P2.5（新增：审计工具扫出的真缺口，未修）

- `core/BaseSource.ets` 的 `getConcurrentRate/updateConcurrentRate` 只维护一张 Map，
  **生产请求链路里没有任何地方按 `concurrentRate` 调度** —— 书源里设的并发率等于不生效。
  修它要改 HTTP 调度层 + 并发压测，必须在真机上做。
  （由 `tools/dead-code-scan.js` 扫出，见 `f9908e5` 的 commit message）

### P3（大件，单独立项）—— 0 / 6

| 项 | 证据（本轮实测） |
|---|---|
| AI 流式输出 + 工具调用确认 + 阅读上下文（AiChatPage §4.5） | `AiChatViewModel.ets:19` 注释明写「不在 VM 里拼 SSE 流式：`provider.chat()` 是非流式完整回复」 |
| 阅读器菜单扩展（ReaderPage 30+ 项菜单、AI 动作、Marking 标注体系） | `ReaderPage.ets` grep `menuItem\|readerMenu` = **0** |
| 阅读记录三视图 + session/合并/修复链路 | `ReadRecordPage.ets` 存在，但 `viewMode/byBook/byDay/bySession` = **0** |
| 系统级深链（module.json5 scheme + 启动路由分发，对齐 `resolveStartRoute`） | `module.json5` grep `scheme\|uris` = **0** |
| 书源/订阅源编辑页 Tab 化 + 调试/变量/登录菜单 | 未做 |
| 段评气泡包管理（ZIP 导入导出）、云 TTS 音色池与导入导出 | 未做 |

### 明确不做（本工程自建形态，与上游刻意不同）

- SettingsPrivatePage / SettingsLabPage 的自建键（各有消费方，零重合是设计不是遗漏）
- DownloadPage 下载控制台形态（本工程扩展，上游是弹层+分散设置）
- ImportRemotePage（上游无对应）
- BookReadConfigPage（上游只有 Web 端读写，本工程是原生扩展）

---

## 7. 已知边界与坑

- **本地测试基线是 64 / 64**（Linux）。旧文档说的「3 个失败是 Windows 环境差异、保持 60/63」
  已不适用 —— 那 3 个（`book_source_viewmodel_test.js`、`bookshelf_viewmodel_test.js`、
  `font_anti_crawler_test.js`）在 Linux 下能过。
  唯一不稳定的是 `bookinfo_viewmodel_test.js` 偶发 flaky，重跑即过，**不要改松它的断言**。
- **`.compiler/run.sh` 对 UI 文件误报**，只信 hvigor assembleHap。
- **高亮样式字段归属**：SVG 下划线/九宫格/背景图/夜间色属于 `HighlightRule`，不属于 `TagGroupRule`（上游 `TagGroupRule` 只有 pattern/groupName/order）。旧文档曾误记，已纠正。
- **规则排序字段不统一**：ReplaceRule=`sortOrder`、TxtTocRule=`serialNumber`、DictRule=`sortNumber`、HighlightTagRule=`order`，写批量逻辑时别统一命名。
- **真机签名包核对版本**：装包后用 `bm dump -n com.hermes.legado | grep updateTime` 确认真是刚打的包，别把旧包现象当 bug。当前 `entry-default-signed.hap` 是 **11-30 05:42 的旧包**，不含本轮 13 个 commit，装之前必须重签。
- **`tools/dead-code-scan.js` 的输出不要盲信**：140 项里绝大部分是设计令牌（`HMOS_*`/`MD3_*`）、
  领域常量、便利读取器、重复实现。本轮逐条核过 235 个候选，**真缺口只有 1 个**（`setSourceCache` 未接线，
  已修）。判定前务必回代码看「这个能力是否应该有调用方」，不要照着报告直接删。
- **上游仓库是稀疏检出**：`.reference/legado-with-MD3` 磁盘上只有部分文件，读 Kotlin 一律 `git -C .reference/legado-with-MD3 show HEAD:<path>`，`ls-tree -r --name-only HEAD | grep -i 关键词` 定位文件。
