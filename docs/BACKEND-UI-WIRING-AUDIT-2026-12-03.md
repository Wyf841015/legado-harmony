# 后端 ↔ UI 接线全量核对（2026-12-03）

## 〇、核对结论修订（同日动手时发现，原报告有两处**误判**）

按建议动手实现时逐条复核，两条被推翻。记在这里，别让错误的审计结论继续流传：

| 原结论 | 复核结果 | 证据 |
| --- | --- | --- |
| 3.1「`backup/BookSourceChecker` 全仓零 import，整块缺 UI」 | **误判，已完整接线** | `BookSourceViewModel.ets:60-63` 是多行 import（`import {\n BookSourceChecker,\n …\n} from '../backup/BookSourceChecker'`），我的模块级扫描只统计了「UI 文件 → 后端」的直接 import，没算 VM 层，`import.*BookSourceChecker` 这种单行 grep 也漏了多行 import。实际链路：书源页「体检」→ `vm.runCheck` → `BookSourceChecker.checkAll` → `applyCheckReports` → 面板按级别分组展示 |
| 四节「书源多选缺『新增分组』」 | **误判，已接线** | 页面有 `openGroupDialog(SourceGroupDialogAction.ADD_GROUP, '')`，弹窗确认走 `addGroupToUrls`；`addGroupToSelected` 只是它的薄封装，未被用属正常 |

**教训**：判「模块没接 UI」不能只看 `pages/` 的 import —— 大量能力是经 ViewModel 转接的。
多行 import 也要求正则跨行匹配。本轮的模块级判据（只看 UI 直接 import）只能当线索，不能当结论。

**同时翻出一条真 bug（原报告没发现）**：

`ReadBookViewModel.loadHighlightRules()` 全仓 **0 处调用** → `highlightRules` 恒为空数组 →
`ReaderPage` 里 6 处按规则切 Span 的代码全部走空分支 →
**用户在「高亮规则 / 分组规则」里配的规则，在阅读页根本不生效**。
已修：进书 boot 后载入 + `onPageShow` 返回时刷新（失败降级为空规则，不影响阅读）。

---

## 一、口径与方法

| 项 | 说明 |
| --- | --- |
| UI 层 | `pages/` `ui/` `components/` `entryability/`，共 **96** 个 .ets |
| 后端 | 其余目录（`core/` `data/` `service/` `net/` `backup/` `viewmodel/` `tts/` …），共 **272** 个 .ets |
| 判定 | ① 模块级：后端文件被哪些 UI 文件 `import`；② 方法级：公开方法在 UI 层是否有调用点；③ 字段级：ViewModel 公开字段是否被 UI 读取 |
| 关键修正 | 同文件内 `this.xxx()` **单独计**为「内部调用」，否则内部实现会被误判成「没人用」（第一版就是这么错的，把 `CacheManager` 整个模块都判成了未接线） |
| 轮次 | 三轮：名字级 → 分层级 → 模块级（含 import 图），逐条人工复核 |

扫描规模：**666 个类 / 5268 个公开方法 / 519 个导出函数**。

---

## 二、结论速览

| 类别 | 数量 | 性质 |
| --- | --- | --- |
| 整块功能没有任何 UI 入口 | **1** | 真缺口（书源校验） |
| 已接线模块里 UI 零引用的方法 | 150 | 其中「死代码」112、「只有测试在调」38 |
| ViewModel 公开字段没人读 | 107（UI+后端都没读） | 多数是**备用实现**（页面走了另一个方法），少数是真缺口 |

核心判断：**这个仓库不是"后端写完了没接 UI"，而是"迁移时多写了一套实现，UI 只用了其中一套"**。
剩下的 112 个"死代码"里，绝大多数在 UI 侧有等价实现走了别的路径 —— 清理价值大于补界面价值。
真正值得补 UI 的只有下面第 3、4 两条。

---

## 三、真缺口（建议补 UI）

### 3.1 ~~书源批量校验 —— `backup/BookSourceChecker.ets` 全仓零 import~~（**误判，见〇**）

文件 800+ 行，能力完整，但**没有任何 UI 文件引用**：

| 成员 | 行 | 作用 |
| --- | --- | --- |
| `BookSourceChecker.check` | 697 | 单源校验 |
| `BookSourceChecker.checkAll` | 712 | 全量校验 |
| `BookSourceChecker.summarize` | 732 | 汇总 |
| `BookSourceChecker.errorReports` | 721 | 错误清单 |
| `BookSourceChecker.formatReport` | 748 | 生成可读报告 |
| `BookSourceChecker.countByLevel` | 761 | 按严重级别统计 |
| `BookSourceCheckReport.isClean / hasError / warningCount / infoCount / summary` | 51–78 | 报告聚合 |

**注意区分**：书源页里的「在线体检」走的是 `service/OnlineSourceChecker.ets`（联网测**能通**），
而 `BookSourceChecker` 是**离线静态校验**（规则字段缺失、正则不合法、URL 为空这类）。
两者不重叠 —— 现在用户只能知道"源通不通"，不知道"源写得对不对"。

**建**：书源页多选 → 菜单里加「校验规则」，结果用浮层列出（错误/警告/提示 + 逐条 `formatIssue`）。

### 3.2 首页恢复后看不到结果明细

- `pages/BackupPage.ets:435` 有 `this.vm.summary.text()` —— **备份页有**明细
- `pages/HomePage.ets:1106` 只有 `ToastHelper.short(... '恢复完成')` —— **首页恢复完只有一句话**

`RestoreSummary` 里 10 个字段（`sourcesAdded` / `sourcesUpdated` / `sourcesSkipped` /
`booksRestored` / `rulesRestored` / `bookmarksRestored` / `readRecordsRestored` /
`rssRestored` / `settingsRestored` / `groupsNote`）在首页这条路径上一个字都没显示。

**建议**：恢复完成后用现有的 `errorDetailOverlay` 同款弹窗显示 `summary.text()`，
别只 toast。用户刚冒着覆盖数据的风险点了恢复，最该确认的就是"到底进去多少"。

---

## 四、半接线（模块接了，能力没接全）

| 模块 | 未接能力 | 影响 |
| --- | --- | --- |
| `service/CacheManager.ets` | `autoTrim`(270)、`totalBytes`(133) | 缓存页有配额清理，但**没有自动清理**和总量统计入口 |
| `service/ChapterCache.ets` | `bookSize`(396) | 缓存列表显示不出**单本占用** |
| `service/OnlineSourceChecker.ets` | `resetCancel`(289) | 影响小：`check()` 开头会重置 |
| `service/ReaderImageLoader.ets` | `cached`(20)、`isLoading`(30) | 阅读器图片占位/状态没有暴露 |
| `backup/BackupManager.ets` | `writeToFile`(789)、`readFromFile`(798)、`groupsToRestore`(935) | 本地文件端口另走一套，这几个是等价旧实现 |
| `net/CookieStore.ets` | `setSessionCookie`、`getValue`、`removeKey`、`isIpAddress` 等 4+ | Cookie 管理页只能看/不能精细操作 |
| `viewmodel/DownloadViewModel.ets` | `setChapters`(155)、`hasChapters`(159) | 下载详情页拿不到章节列表态 |
| `viewmodel/SearchViewModel.ets` | `getLastSummary`(1542)、`findSearchBook`(1547) | 搜索页没显示上次搜索汇总 |
| `viewmodel/BookInfoViewModel.ets` | `hasSourceRepository`(380)、`isVideoBook`(1357)、`isImageBook`(1362)、`bookInfoRuleTexts`(1916) | 详情页对视频/图片书没有专门展示 |
| `viewmodel/ReadBookViewModel.ets` | `loadHighlightRules`(583)、`currentBook`(527)、`useSettingsStore`(522) | 阅读器高亮规则走别的入口加载 |
| `viewmodel/HomeViewModel.ets` | `totalHoursText`(191)、`todayMinutesText`(210)、`hasRecent`(215) | 首页走了 `todayMinutes()` 等其它方法，这些是备用 |
| `viewmodel/SettingsViewModel.ets` | `previewParagraphs` / `previewPlainText` / `previewIndentWidth` / `colorSchemeNames` / `presetSwatchColor` / `isCurrentSchemeAt` / `readerThemeLabel` / `letterSpacingText` 等 **12 个** | 设置页底部预览只用了 `previewTitle` / `previewMetricsText` / `previewPalette`，其余是**未采用的备选实现** |
| `viewmodel/BookshelfViewModel.ets` | `moveSelectedToGroup`(918)、`cycleSort`(622)、`filterLabel`(653) | 页面用的是 `setGroups` / `setGroup`，前者是重复实现 |
| `viewmodel/BookSourceViewModel.ets` | `addGroupToSelected`(1218)、`stateFilterIndex`(810)、`cycleSortMode`(825) | ~~书源批量分组只接了「设置」没接「新增」~~（**误判**：`ADD_GROUP` 已接，`addGroupToSelected` 只是薄封装） |
| `viewmodel/MarkingViewModel.ets` | `loadBook`(185)、`countResolvableIn`(262)、`previewStyle`(526)、`effects`(531) | 批注页未接 |
| `viewmodel/ExploreViewModel.ets` | `parsedCount`(389) | 发现页不显示解析条数 |
| `viewmodel/RssViewModel.ets` | `clearTop`(321) | RSS 没有「清空置顶」 |

---

## 五、死代码（谁都不调）

按文件统计的 TOP（`data/repository/` 是重灾区）：

| 文件 | 死方法数 | 代表 |
| --- | --- | --- |
| `BookSourceRepository.ets` | 26 | `getSourceGroups`、`getSourceCount`、`updateSourceOrder`、`deleteSourceParts` |
| `BookRepository.ets` | 21 | `hasBookByNameAuthor`、`queryShelfByGroup`、`searchShelf`、`updateProgressPos`、`deleteAllBooks`、`moveBooksToBottom`、`saveShelfOrder` |
| `ChapterRepository.ets` | 13 | `searchChapters`、`replaceChapterList`、`appendChapters`、`chapterCachePointer*` |
| `ReadRecordRepository.ets` | 12 | `saveSessions`、`searchRecords`、`getRecentBooks`、`mergeUnknownAuthorRecord` |
| `BookInfoViewModel.ets` | 5 | — |
| `net/CookieStore.ets` | 4 | — |
| `backup/BackupManager.ets` | 4 | — |

**没有调用点、也没有等价 UI 路径的**（这些是"能力做了但没人用"）：
`BookRepository.updateProgressPos`（652）、`updateReadAloudProgress`（661）、
`updateVideoPlayProgress`（672）、`deleteAllBooks`（587）、`deleteNotShelfBooks`（618）、
`saveShelfOrder`（955）、`ChapterRepository.searchChapters`（248，正文搜索页走了别的实现）。

**建议**：先不要删。这些多半是 legado 原版的批量能力，删了以后想加功能得重写。
把「有 UI 入口」和「无 UI 入口」分开标一遍，再决定哪些删。

---

## 六、字段级（107 个 UI 与后端都不读）

绝大部分是**过渡实现留下的中间字段**（如 `FileManageViewModel.totalSize` 数字版 vs 页面用的
`totalSizeText`；`HomeViewModel.todayReadTimeMs` vs 页面用的 `todayMinutes()`）。
已确认**只有 1 处是真缺口**：`BackupViewModel.RestoreSummary` 那 10 个字段在首页路径无人读（见 3.2）。

---

## 七、建议动手顺序（含实际结果）

1. ✅ **首页恢复后显示明细**（3.2）—— 已实现：恢复成功弹「恢复完成」明细弹窗，含「复制」。
2. ❌ ~~书源静态校验入口~~ —— **误判，本来就有**。
3. ✅ **缓存页补「自动清理」** —— 已实现：`CacheManageViewModel.autoTrim()` + 页面按钮；
   `CacheManager.autoTrim`（先按天数、再按配额 LRU）终于有人调了。
   注：单本占用其实早就有（`CacheRow.sizeText`），这条原报告也写重了。
4. ❌ ~~书源多选补「新增分组」~~ —— **误判，本来就有**。
5. ✅ **额外修掉真 bug：阅读器高亮规则从未加载**（见〇）。
6. 死代码与备选实现：**只做标注不做删除**，等下次重构时再清。

---

## 八、复现方式

扫描脚本：`/tmp/audit_module.py`（模块级 import 图 + 方法级引用）、`/tmp/audit_layers.py`（分层统计）。
数据落地：`/tmp/audit_module.json`、`/tmp/audit_layers.json`、`/tmp/audit_wiring.json`。
