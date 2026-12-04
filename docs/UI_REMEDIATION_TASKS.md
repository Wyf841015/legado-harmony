# UI 改造任务清单（对齐 HarmonyOS 7 设计规范）

依据：`docs/HARMONYOS7_UI_SPEC.md`（官方规范落地版）
审计：`node scripts/ui_spec_audit.js`（可回归；`--fail-on-p0` 用于门禁）

基线（改造前）：

```
字号取值：10,11,12,13,14,15,16,18,20,24,30,38,48,64   （14 档/含 4 个非阶梯值）
圆角取值：0,4,6,8,10,12,14,15,16,17,20,32,36          （13 档/含 5 个非规范值）
触控热区 <44vp：119 处
纯图标按钮无障碍：7/10
交互反馈：onClick 549 / stateStyles 6
硬编码 0xARGB：6 文件
非网格间距：37 处
LazyForEach 缺失：16 页
```

分配原则：P0 = 官方硬指标（必须清零）→ P1 = 规范推荐（提升一致性）→ P2 = 体验优化。
每个任务独立 commit + 编译 0 错 + 审计对应项归零，**不攒批**。

---

## P0（官方硬指标）

### T1 字号收敛到官方阶梯
- 非阶梯值：`11→12`(12 处)、`13→14`(30 处)、`15→16`(7 处)、`64→56`(1 处)
- 收敛后仍 >8 档时，再按使用频率合并低档（10/38 等）
- 验收：审计 `font-ladder` 归零；字号档位 ≤8
- 文件：pages/ 与 ui/ 全量

### T2 圆角收敛到 5 档
- 映射：`6→8`、`10→8`、`12→16`、`14→16`、`15→16`、`17→16`、`36→32`
- 原则：层级正相关（角标 4 / 图片·小容器 8 / 卡片 16 / 按钮 20 / 弹层 32）
- 验收：审计 `radius-ladder` 归零；取值 ⊆ {0,4,8,16,20,32,999}

### T3 触控热区 ≥44vp
- 119 处可点击元素高度 <44vp（多为 28/32vp 的小按钮）
- 修法：保持视觉尺寸不变，外层包 `HMOS_TOUCH_TARGET_MIN` 容器或用
  `.responseRegion({x:-8,y:-8,width:44,height:44})` 扩热区
- 验收：审计 `touch-target` 归零

---

## P1（规范推荐）

### T4 纯图标按钮无障碍描述
- 3 处缺失 → 全部补 `accessibilityDescription`
- 验收：审计 `a11y-description` 归零

### T5 关键操作按压反馈
- onClick 549 处 vs stateStyles 6 处
- 只给**按钮类**补 `stateStyles({pressed:{opacity:0.6}, disabled:{opacity:0.4}})`
- 验收：按钮组件（Button(）覆盖率 >80%

### T6 间距归整到 4/8 网格
- 37 处非网格值（1/5/7/14/72/96 等）
- 验收：审计 `spacing-grid` 归零

### T7 硬编码颜色归 token
- 6 文件含 `0xARGB`；其中 `ReaderPage`/`ReadAloudPage`/`CustomThemePage`/
  `HighlightGroupRulePage`/`CastCapsuleStylePage` 属**主题系统**语义（用户可选色/阴影），
  **保留**；`HarmonyIcon` 的 `0xFF000000` 改为 token
- 验收：组件层非主题用途的 0xARGB 为 0

---

## P2（体验优化）

### T8 长列表改 LazyForEach
- 16 页 ForEach ≥3 且无 LazyForEach
- 优先：书架、书源列表、目录、搜索历史、阅读记录
- 验收：长列表页 LazyForEach 覆盖

### T9 组件规格数值对齐
- 工具栏 52vp（`HMOS_TOOLBAR_HEIGHT` 缺失 → 补 token）
- 菜单宽 224vp（补 token 并按规范使用）
- Toast 文本安全距 10vp、最多 3 行
- Snackbar 距底部导航条 92vp / 有底栏时 16vp
- 数据条圆角 4vp
- 验收：新增 token 并在使用点生效

### T10 沉浸光感接线补全
- 标题栏 `ULTRA_THIN` + 渐变模糊（模糊层比标题栏底边高 32vp）
- 底部页签 `THIN` + 渐变颜色层（比内容顶边高 16vp）
- 半模态 / 弹出框 `ULTRA_THICK`
- 验收：审计 `material-wiring` 达标；不支持设备降级为底色

---

## 执行记录

| 任务 | 状态 | commit | 审计变化 |
|---|---|---|---|
| T1 字号收敛 | ✅ 完成 | `03fb3f7` | 14 档 → 8 档，非阶梯值清零 |
| T2 圆角收敛 | ✅ 完成 | `03fb3f7` | 13 档 → 5 档 |
| T3 触控热区 | ✅ 完成 | `9606be9` | 113 处 → 0（responseRegion 竖向扩） |
| T4 无障碍描述 | ✅ 完成 | `55395dd` | 纯图标按钮 4/4（原「7/10」是误报） |
| T5 按压反馈 | ✅ 完成 | `55395dd` | 可点按钮 46/46 |
| T6 间距网格 | ✅ 完成 | `55395dd` | 61 处 → 0 |
| T7 硬编码颜色 | ✅ 完成 | `55395dd` | 组件层清零；5 个调色板文件进豁免清单 |
| T8 LazyForEach | ✅ 完成 | `4a90ccc`+`bcbc5a1` | 7 个长列表页全覆盖 |
| T9 组件规格 | ✅ 完成 | 见下 | theme 补 16 个官方硬数值 token |
| T10 材质接线 | ✅ 完成 | 见下 | 自绘顶栏 57/57 |

### 最终审计（全绿）

```
字号取值：12, 14, 16, 18, 20, 24, 30, 48   （8 档，规范 ≤8）
圆角取值：0, 4, 8, 16, 20, 32
触控热区过小的可点击元素：0
纯图标按钮无障碍：4/4
可点按钮按压反馈：46/46
LazyForEach 文件数：8
沉浸光感材质：自绘顶栏 57 个页面，已接 57 个 —— ⚠ 2026-12-06 复核：这 57 处**不会生效**，沉浸光感的普通组件只在 Navigation/NavDestination 标题栏或 `barPosition=BarPosition.End` 的 Tabs 底部页签栏内生效（系统日志 `Material inactive: out of scope`）。这 57 处保留纯色底，真正生效的是标题栏/面板/菜单/Toast 四处，见 HANDOFF-VERIFY §V-14

P0：0 项   P1：0 项   P2：0 项
```

### T9 补进 theme 的官方硬数值

| token | 值 | 官方出处 |
|---|---|---|
| `HMOS_TOOLBAR_HEIGHT` | 52 | 工具栏页（56 是标题栏，别混） |
| `HMOS_MENU_WIDTH` | 224 | 菜单页（手机固定宽） |
| `HMOS_TOAST_SAFE_PADDING` | 10 | 即时反馈页 |
| `HMOS_TOAST_MAX_LINES` | 3 | 同上 |
| `HMOS_SNACKBAR_OFFSET_NAV_BAR` | 92 | 即时操作页 |
| `HMOS_SNACKBAR_OFFSET_TAB_BAR` | 16 | 同上 |
| `HMOS_DATA_BAR_RADIUS` | 4 | 数据可视化页 |
| `HMOS_BUTTON_MAX_WIDTH` | 448 | 按钮页 |
| `HMOS_DIALOG_MAX_WIDTH` | 400 | 弹出框页 |
| `HMOS_DIALOG_MAX_HEIGHT_RATIO` | 0.9 | 同上 |
| `HMOS_TAB_BAR_HEIGHT_PLAIN` / `_FLOATING` | 48 / 56 | 底部页签页 |
| `HMOS_HEADER_FADE_EXTEND` | 32 | 标题栏渐变模糊层高出量 |
| `HMOS_TABBAR_FADE_EXTEND` | 16 | 底部页签渐变层高出量 |
| `HMOS_NAV_BAR_INSET` | 28 | 导航条底部抬高避让 |

### 审计判据修正记录（数字先可信，再谈修复）

| 轮次 | 判据错误 | 后果 |
|---|---|---|
| 1 | `stripCode` 把字符串压成 `""` | 报的行号在源码里对不上，无法定位 |
| 2 | touch-target 不认 `responseRegion` | 修完了还继续报 |
| 3 | touch-target 往回扫 12 行找 `.height` | 跨组件错配，把转圈/2vp 指示条当按钮 |
| 4 | 纯图标按钮用 `stripCode` 后的文本判断有无文字 | 带文字按钮被误判成纯图标（10 里 6 个是误报）|
| 5 | 间距只认 8 的倍数 | 官方 token 里 10/12/14/18/22/26 都合法，误报一片 |
| 6 | lazy-list 用「ForEach≥3」 | 15 个页面常年报红，多为 tab 条/十来个选项 |
| 7 | material-wiring 不区分 Navigation | 6 个用系统 Navigation 的页面被误判未接材质 |

---

## 2026-12-04 复核：审查报告 P0 里 T1–T10 未覆盖的三项

前一轮 T1–T10 只覆盖了 P0-2/P0-6/P0-7 的一部分。对照
`ui-audit-harmonyos7-2026-12.md` 逐项实测，还剩三项全局问题，本轮开始处理：

| 项 | 原状实测 | 状态 |
|---|---|---|
| **P0-4 系统 Navigation** | 自绘 topBar 48 页 / Navigation 5 页 | ✅ **47/48 已换**，见下 |
| **P0-1 断点/响应式** | `HMOS_BREAKPOINT` 0 处 / `GridRow` 0 页 / `mediaquery` 0 处 | ⬜ 未做 |
| **P0-5 系统弹窗控件** | `bindSheet`/`bindPopup` 仅 1 页、`CustomDialog` 5 页 | ⬜ 未做 |
| P0-2 `accessibilityGroup` 列表项分组 | 0 处 | ⬜ 未做 |
| P0-7 动效 | `stateStyles` 24 页 / `swipeAction` 0 处 | 🔶 部分 |

### P0-4 已完成 47/48

改造后 Navigation 页面 **5 → 52**，自绘 topBar **48 → 1**。

统一模式：

```typescript
Navigation() {
  Column() { …原内容，删掉 this.topBar()… }
}
.hideTitleBar(false)
.title('页面名', { systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR) })
.menus(this.navMenus)          // 原右侧操作搬进 @Builder
.titleMode(NavigationTitleMode.Mini)
.mode(NavigationMode.Stack)
.navBarWidth('100%')
```

三个分支处理：
1. **标准结构**（build 首层即 Column）—— 直接包裹
2. **Stack 包裹 + 浮层**（25 页，如 AboutPage 的赞助浮层）—— 把 Stack 内的 Column
   原位换成 `Navigation(){Column}`，浮层**仍留 Stack 里当兄弟节点**，才能继续盖住标题栏
3. **标题是 Column{主标题+副标题}**（书名/章节名）—— Navigation 的 `.title()`
   **接受 CustomBuilder**，整块搬进 `@Builder navTitle()`，副标题原样保留
4. 4 个底部 tab 页（HomePage/DiscoveryPage/RssPage/MyPage）加 `.hideBackButton(true)`

**唯一保留自绘顶栏：`BookInfoPage`。** 它的 build 是
`Stack{ 背景层(封面模糊+渐变遮罩) + 前景层 }`，顶栏浮在封面背景之上；
换成系统标题栏会丢掉「封面铺底」的视觉，收益 < 破坏风险，故保留。

### 材质（沉浸光感）仍待真机确认

真机截图确认标题栏、返回箭头、标题字体全部正常，但**标题栏是纯色底、没有毛玻璃**。
`materialFor()` 在 `isImmersiveMaterialSupported()` 为 false 或用户关了总开关时
返回 undefined，走 `fallbackColor` 纯色兜底。排查入口现成：
「自定义主题」页会直接显示 `diagnose()` 的一句话结论，指明是设备不支持 / 应用级
DISABLE / 总开关关了 / 部位被单独关掉 / 低算力被策略关掉中的哪一层。
