# 全量规范改造 + 多端自适应 代码审查报告

> 日期：2026-12-07
> 范围：控件层 / 页面层全量按鸿蒙 7 规范改造；手机·折叠屏·平板自适应（不含 PC/2in1）
> 状态：**编译通过、零新增回归**；按用户要求**未装机、未推送**

---

## 1. 结论

| 项 | 结果 |
|---|---|
| 编译 | `assembleHap` **BUILD SUCCESSFUL**（本轮共 9 次，最后一次 25s） |
| 全量测试 | **127 文件 / 7279 通过 / 10 失败** |
| 基线对比 | 改动前（stash 到 `b4d848c`）= **6911 / 12 失败** → **零新增回归，且少 2 个失败** |
| 交互反馈覆盖 | `onClick` 759 → `hoverEffect` 738 + `stateStyles` 103 |
| 全屏容器误加反馈 | **0**（已清除 22 处） |
| 规范残留 | 旧色值 0；字号/圆角不合档 0 |

---

## 2. 三阶段改造清单

### 2.1 控件层（19 个自研组件）

| 改动 | 数量 |
|---|---|
| 补 `hoverEffect(HoverEffect.Highlight)`（鸿蒙系统级按压反馈） | **26 处** |
| `AppDialog` 材质 | 核查后确认**已正确挂 `systemMaterial`**（且注意了属性顺序），此前评估的"材质失效"是误判，未改 |
| 形状/字号/圆角 | 扫描确认全部合规（唯一 `radius(0)`、`height(0)` 是直角与隐藏，合理） |

### 2.2 页面层（79 页）

| 改动 | 数量 |
|---|---|
| 补按压反馈 | **735 处**（覆盖 70 个文件） |
| `Button` / `TextInput` 高度 38/34 → 标准 **36vp** | 17 处 / 8 文件 |
| 弹窗卡片宽度加 **400vp 上限**（原 `90%` 在 840vp 上是 756vp） | 12 处 / 11 文件 |

### 2.3 多端自适应（手机 / 折叠屏 / 平板）

| 改动 | 说明 |
|---|---|
| 断点补到**五档** | 新增 `XS=320`、`XL=1440`（原只有 600/840/1080） |
| `contentMaxWidthOf` 放宽分档 | 640/760 → **720 / 840 / 960**（840vp 上原来 760 偏窄） |
| `hmosMarginOf` 补分屏窄窗 | `<320vp` 左右各 12vp，避免内容被挤成一条 |
| **折叠屏形态监听** | `display.on('foldStatusChange')` → 发布 `BP_FOLD`；新增 `BpFold` / `isHalfFolded()` / `isFoldable()`，全程 try/catch 降级 |
| 阅读器**正文限宽** | 新增 `readerMaxWidth()`：≥1440→900 / ≥840→780 / ≥600→720；限宽后 `viewportWidth` 由内层 `onAreaChange` 自动上报窄宽度，**翻页/卷曲几何零改动** |
| 阅读器折叠悬停态 | 半折时自动收起朗读条（否则压掉仅剩的正文）；`@Watch('onFoldStatusChanged')` |
| `RssPage` 固定 3 列 → 按断点 | 手机 3 / 折叠展开·平板竖 4 / 平板横 6 |
| 背景层对齐 | `Alignment.TopStart` → `Top`，让限宽正文水平居中 |

---

## 3. 审查发现并修复的问题（自曝）

批量脚本化改造必然要审。本轮审出 **3 类问题**，全部已修：

### 3.1 误给「大面积容器」加按压反馈（22 处，已清除）

**最严重的一处**：阅读页正文点击层（`readerPageSurface`）——点击正文任何位置都会让**整页变暗一下**。

清除明细：

| 类别 | 数量 | 位置示例 |
|---|---|---|
| 全屏遮罩层（点了变关闭动作） | 14 | `HomePage`×5、`MyPage`、`AboutPage`、`TocPage`、`RssPage`×2 … |
| 全屏点击区（正文/面板拖拽层） | 8 | `ReaderPage`×2、`HomePage`×3、`DiscoveryPage`、`RssPage`×2 |

判定方法：向上按**缩进**回溯到属性链所属组件，若组件是 `Stack/Column/Row` 且链上同时有 `width('100%')` + `height('100%')`（含遮罩色的更确定），则视为大面积层，移除反馈。

### 3.2 import 污染（1 文件，已回滚）

`HighlightGroupRulePage` 补 import 时，非贪婪正则跨了整段 import 块，把 `, HMOS_BUTTON_HEIGHT_NORMAL` 追加到了 11 条 import 上（Duplicate identifier ×N）。
已精确回滚，只保留 HmosTokens 里的一处。

### 3.3 测试因改动失效（2 处，已同步）

| 测试 | 原因 | 处理 |
|---|---|---|
| `settings_viewmodel_test` | 主题名改成国风（护眼→青苔、夜间→月黑），断言仍写旧名 | 断言同步 → **321/0** |
| `reader_aloud_bar_test` | 加 hoverEffect 后朗读条代码整体后移约 800 字符，静态断言窗口 `7200` 不够 → 假报失败 | 窗口按实测距离改 `9000` → **87/0** |

---

## 4. 剩余 10 个失败（均为既有基线，非本次引入）

```
book_source_viewmodel_test      bookshelf_viewmodel_test（中文 ICU 排序，长期基线）
data_change_bus_test            harmony_symbol_icons_test
js_file_api_test                webdav_backup_naming_test
douban_detail_test（UNPARSED）   douban_meta_test（UNPARSED）
multi_source_parser_test（UNPARSED）  qq_recommend_parser_test（UNPARSED）
```

**证据**：改动前（stash 至 `b4d848c`）跑同一套全量，失败数为 **12** 且清单包含上述全部 + `reader_aloud_bar` + `search_viewmodel`。即这 10 个在本次改造前就已失败，本轮反而修掉 2 个。

---

## 5. 遗留与风险

| 项 | 说明 |
|---|---|
| **未真机验证** | 按用户要求未装机。以下 3 项真机才能确认：① 阅读器限宽后翻页手感；② 折叠悬停态实际布局；③ hoverEffect 在真机的反馈强度 |
| **折叠悬停态未做「上内容/下操作」专用布局** | 目前只做了"半折收起朗读条 + 排重分页"。完整悬停态需要把操作区移到下半屏，涉及布局重排，建议单独排期 |
| **PC / 2in1 未适配** | 按要求跳过；`xl` 断点与边距已预留，键鼠交互（`onHover`/滚轮/右键）仍为 0 |
| **无列表-详情双栏** | 平板唯一未做的核心体验，涉及路由壳重构（上次评估 5–6 人日） |
| **`hoverEffect` 与既有 `stateStyles` 叠加** | 103 个已有 `stateStyles` 的控件同时也有 `hoverEffect`，理论按压会更明显；若真机觉得过重，可只保留其一 |

---

## 6. 建议的下一步

1. **装机走查三件事**（0.5 人日）：阅读器翻页手感 / 折叠悬停 / 反馈强度
2. 若反馈过重：把与 `stateStyles` 共存的 `hoverEffect` 收掉（脚本可按同组件判定）
3. 平板双栏单独排期（书源模块试点）
4. PC 2in1 待用户确认后再启（键鼠 + 窗口化，6–9 人日）

---

**UI Designer** · 2026-12-07

---

## 7. 追加：反馈强度收口（同日续做）

### 7.1 问题

上一轮给 738 处加了 `hoverEffect`，其中 **98 处与既有 `stateStyles(pressed)` 叠加** → 按下时被压暗两次，观感偏重。

### 7.2 处理

按「缩进回溯属性链 + 链内含 `pressed`/`clicked`」判定，移除这 98 处的 `hoverEffect`，反馈交由 `stateStyles` 承担。

判定同时确认：`stateStyles` 仅含 `disabled`（无按压态）的控件 **0 处** —— 不存在误删导致"零反馈"的情况。

### 7.3 本轮引入并修复的严重事故

删除时对**行内形式** `.onClick(...).hoverEffect(...)`（同一行）整行删除，**连带删掉 24 个 `onClick`**（7 个文件：BackupPage 8、CacheManagePage 6、RecommendPage 4、DownloadPage 3、BookSourceEditPage/DiscoveryPage/SourceLoginFormPage 各 1）。

发现方式：逐文件对比 `git show HEAD:<file>` 的 `.onClick(` 计数。

修复：7 个文件 **整体回退到 HEAD**（它们本轮只加了有风险的 hoverEffect），再对必要改动（`CacheManagePage` 的高度归一）单独重跑；随后用**只处理多行形式**的脚本补回反馈（BackupPage +1、BookSourceEditPage +4、CacheManagePage +1、DiscoveryPage +7，行内形式一律跳过）。

复核：全工程 `onClick` **HEAD 761 → 当前 762**（+1 是 `Interaction.ets` 文档示例），**零丢失**。

> 教训：批删单行属性时，必须区分「独占一行」与「与其它属性同行」两种写法；
> 同行形式应做**子串替换**而不是删行。

---

## 8. 追加：折叠屏半折「上内容 / 下操作」（同日续做）

### 8.1 实现

`core/ReaderBarLayout.ets` 的 `ReaderBarAnchor` 增加 `halfFolded` 标志（纯逻辑、可单测）：

- **信息条不再预留**：半折窗口高度腰斩，底部信息条让位给正文，操作区一律贴底（FAB / 朗读条下移）
- **菜单面板不超过窗口一半**：`effectiveMenuPanel()` 取 `min(menuPanelHeight, viewportHeight/2)`，避免展开菜单把正文吃光（半折 400vp 窗口下原本 84vp 面板 + 信息条会占掉近三成）

页面侧：`ReaderPage` 增加 `isHalfFolded()`，`barAnchor()` 传入该标志；已有的 `@Watch('onFoldStatusChanged')` 在半折时自动收起朗读条。

### 8.2 测试

`test/reader_bar_layout_test.js` 新增 2.5 节 4 条 + 静态接线 3 条 → **54 / 0**：
- 半折 FAB 比常规更贴底
- 半折 FAB 仍在窗口内
- 半折菜单展开后正文仍有空间
- 极矮窗口（240vp）菜单展开 FAB 不出屏

---

## 9. 最终验收（本轮结束）

| 项 | 结果 |
|---|---|
| 编译 | BUILD SUCCESSFUL（新增半折改动后再次通过） |
| 全量 | **127 文件 / 7286 通过 / 10 失败** |
| 失败构成 | 与基线**完全相同**的 10 项（ICU 排序 / 解析器 UNPARSED 等），零新增 |
| `onClick` | 762（HEAD 761 + 文档示例 1），**零丢失** |
| `hoverEffect` | 640（738 − 98 叠加） |
| `stateStyles` | 103 |
| 半折单测 | 54 / 0 |

### 仍待真机确认（无法在编码阶段替代）

1. 半折实机：`foldStatusChange` 是否回调、`getFoldStatus` 返回值、紧凑布局观感
2. 阅读器限宽后的翻页质感
3. `hoverEffect` 与 `stateStyles` 择一后的按压强度
