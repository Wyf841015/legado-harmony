# 用户可见按钮 / 入口「接线」审查（2026-12-08）

范围：`entry/src/main/ets/pages/*.ets`（80 个）、`ui/*.ets`（20 个），以及它们背后的
viewmodel / repository / service 调用链。基线 `dfef69a`。

目的：找出**界面上看得见、点了却没有真实效果**的入口（假按钮 / 半接线 / 只提示）。

---

## 一、口径与规模

| 检查项 | 覆盖 | 结果 |
| --- | --- | --- |
| `onClick` 处理器 | 762 个 | 0 个空函数体、0 个只有 `return`、0 个只有「尚未实现」提示 |
| `Button(...)` | 全量 | 未挂 `onClick` 的仅 16 处，逐条回读**全部为误报**（handler 在 30 行外，或走 `bindMenu`） |
| 路由目标 | `pushUrl` / `replaceUrl` 全量 | 73 条已注册路由，**0 个指向未注册页面** |
| 设置项 | 37 项（`SettingsPageDefs`） | 26 个 `KEY_*` 常量**全部有非设置层的消费方**（见 §四） |
| 列表行 | 45 处 `AppListItem` | `showArrow: true` 却没写 `onItemClick` 的 **0 处**（只有文档注释里的示例） |
| 显式「未实现」标记 | `implemented:false` | **2 处**（阅读器 action），见 §二 |
| 占位页 / 「建设中」文案 | 全量 | 0 处 |
| 永久禁用控件 | 全量 | `enabled(false)` 0 处 |

扫描脚本：`.workbuddy/tmp/audit_wiring.js` / `audit_setting_keys.js` /
`audit_reader_actions.js` / `audit_arrow_rows.js` / `audit_dispatch.js`。

结论：**这个 App 的入口不是「普遍假按钮」，而是「个别功能没做，但 UI 诚实标了未实现」。**
真正需要处理的只有 3 条，其余全接线。

---

## 二、真缺口（用户点了确实什么都不会发生，或只发生一半）

### 2.1 阅读器 · 更多菜单 · 分享 —— 灰显 + 「未实现」

> **状态：已修复（2026-12-08）**。接入官方 Share Kit（`systemShare`）拉起系统分享面板，
> 无可用目标时自动降级为复制链接。方案与版权结论见 `docs/SHARE-OPTIONS-2026-12-08.md`。

- 位置：`core/ReaderActions.ets:236-238`（`id: 'share'`, `implemented: false`）
  → 渲染在 `pages/ReaderPage.ets` 的 `moreActionRow`（灰显 + 「未实现」徽标）
  → 点击走 `onMoreAction` 的统一门禁，只弹 `「分享」尚未实现`（`ReaderPage.ets:4674`）。
- 现状：菜单里能看到，但点了没有任何分享动作。
- **后端能力：完全没有**。全仓 `systemShare` / ShareKit 零引用。
- 可做的最小实现：Share Kit 拉起系统分享面板（标题 + 书籍链接）；
  或先退化成「复制链接」（已有 `copyText` 能力，几分钟）。

### 2.2 阅读器 · 更多菜单 · 进度同步 —— 灰显 + 「未实现」

> **状态：已删除菜单项（2026-12-08）**。与整库备份/恢复重叠，且缺单书推/拉的封装，
> 常驻灰项比没有更碍眼。

- 位置：`core/ReaderActions.ets:264-266`（`id: 'progress_sync'`, `implemented: false`）。
- 现状：同上，只提示未实现。
- **后端能力：半具备**。`BackupManager` 的备份 JSON 里已经带
  `durChapterIndex/durChapterTitle`（`backup/BackupManager.ets:380`），
  `WebDavPort` 也有上下传；缺的是「单本书的进度单独推/拉」这条薄封装。
- 注意：它和「整库备份/恢复」功能重叠，若不做，建议**直接从菜单里摘掉**，
  比常驻一个灰项更干净。

### 2.3 设置搜索 · 主设置页的 14 项 —— 只跳页不定位（半接线）

> **状态：已修复（2026-12-08）**。`SettingsPage` 的 4 个分区改由 `List` 承载，
> 搜索页 push 时带 `params.focusSection / focusLabel`，设置页 `scrollToIndex` 滚到
> 对应分区并把分区标题点亮 2.6 秒。精度是「分区」而不是「那一行」（分区内只有 3~7 行）。

- 位置：`pages/SettingsSearchPage.ets:62` `open()`。
- 现状：搜索「行距」能搜到，但点击只 `pushUrl('pages/SettingsPage')` 回顶部，
  再弹一句「在「设置 → 阅读」分区里」。**上游 legado 是滚到该项并高亮**。
- 影响：搜索的价值被削掉一半（用户还是要自己找）。
- 可做：给 `SettingsPage` 加 `params: { focusKey }`，进页后 `Scroll` 滚到对应
  `@Builder` 锚点（主设置页是硬编码 @Builder，需要给每个分区挂 `.id()` 或
  `scrollToIndex`，工作量约半天）。

---

## 三、死代码 / 卫生问题（用户看不到，但会造成下一次误判）

| # | 内容 | 位置 | 说明 |
| --- | --- | --- | --- |
| 3.1 | ~~`notPorted()` 零调用~~ **复核为误判** | `pages/MyPage.ets:44/447` | 第 447 行 `it.route.length === 0` 时确实调用它；保留 |
| 3.2 | 7 个只写不读的 `@State` **已删除** | `ReaderPage.ets` | 阅读器改用 `sheetVisible + sheetMode` 之后的遗留。同时清掉连带死代码：`HitRect` 类、`TOP_BAR_HIT_BAND/TOP_BAR_SAFE_TOP`、恒返回 false 的 `dispatchTopBar()`、只写 `touchOffsetY` 的 `resolveTouchOffset()` |
| 3.3 | `SettingsListShell` 的 `implemented=false` 分支 | `ui/SettingsListShell.ets:279/307/349` | 会灰显 + 标「待实现」+ 拦拨动，逻辑是对的，但**当前 0 个设置项命中**（`.todo()` 全仓 0 次），属未激活的兜底 |
| 3.4 | `SettingsListShell:310/350` 的 `该设置项尚未实现` | 同上 | 同上，兜底文案暂不可达 |

---

## 四、已排除的「疑似」误报（记录在案，别下次又翻出来）

1. **「26 个设置开关写了没人读」→ 不成立。** `SettingsBridge.ets` 的 26 个 `KEY_*`
   每个都有真实消费方（`JsEvaluatorAdapter` / `XPath` / `BookDownloader` /
   `MangaReaderPage` / `TranslationSettings` / `HttpClient` 等），
   明细见 `audit_setting_keys.js` 输出。这是本工程做得相当扎实的一块。
2. **`BookSourcePage` 的 `groupMenuExpanded/sortMenuExpanded/stateFilterIndex`「写了不读」→ 不成立。**
   它们是 `$groupMenuExpanded` 形式传给子组件的双向绑定，静态扫描看不到 `this.` 前缀。
3. **16 个 `Button()` 找不到 `onClick` → 全部误报。** handler 在 30 行开外
   （`AloudFloatPage` / `BookshelfPage` / `TtsEnginePage`）或按钮走
   `bindMenu`（`ui/DropDownMenu.ets:548`）。
4. **`onChange` 里没有持久化 → 大量误报。** 其中绝大多数是 `TextInput`/`Slider`
   的输入回调，值在「保存」按钮里统一提交。

---

## 五、建议（按性价比排序）

| 优先级 | 事项 | 预期工作量 | 建议 |
| --- | --- | --- | --- |
| P1 | 2.3 设置搜索定位到具体项 | ~0.5 天 | **做**。搜索有用但现在只做了一半 |
| P2 | 2.2 进度同步：**摘掉菜单项**（或接薄封装） | 摘 10 分钟 / 接 2~3 小时 | **先摘**。和整库备份重叠，常驻灰项更碍眼 |
| P2 | 2.1 分享：先用「复制链接」兜底，再考虑 Share Kit | 10 分钟 / 半天 | **做兜底**。真分享面板要新引能力，收益一般 |
| P3 | 3.1 / 3.2 / 3.3 清死代码 | 半小时 | 顺手做，减少后续误判 |

> 未做真机逐屏点击（本轮是静态 + 调用链审查）。2.1~2.3 的「点击后行为」已由
> 代码路径确定；若需要视觉确认，可装机逐屏点一轮。

---

## 六、实施结果（2026-12-08 执行）

| 项 | 结果 | 验证 |
| --- | --- | --- |
| 2.1 分享 | 接入官方 Share Kit（`systemShare` + `UniformDataType.TEXT`），失败自动降级复制链接；图标补 `share`（`sys.symbol.share`） | `assembleHap` 通过；`reader_actions 96/0`、`reader_actions_wired 53/0` |
| 2.2 进度同步 | 从 `READER_ACTIONS` 删除；动作表 `implemented:false` 数量归零，旧「未实现」提示逻辑保留为兜底并用构造对象单测 | 同上 |
| 2.3 设置搜索 | `SettingsPage` 的 4 个分区改 `List` + `Scroller`，收 `focusSection/focusLabel` 后 `scrollToIndex` 到分区并点亮标题 2.6s | `settings_viewmodel 321/0`；`assembleHap` 通过 |
| 3.2 死代码 | 7 个只写不读 `@State`、`HitRect`、顶栏命中常量、`dispatchTopBar`、`resolveTouchOffset` 全部删除 | `assembleHap` 通过 |
| 3.1 | 复核后保留（有调用） | — |
| 3.3 / 3.4 | 保留（未激活的防御性兜底，不是死代码） | — |

> 分享方案的选型与许可证结论单独记在 `docs/SHARE-OPTIONS-2026-12-08.md`。
> 本轮 `hdc list targets` 为空（设备未连），未做真机逐屏点击。
