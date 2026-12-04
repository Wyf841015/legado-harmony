# 鸿蒙 7 设计标准对照 · 逐页美化优化建议

> 审计范围：`entry/src/main/ets/pages/*.ets` **77 个页面 / 56,914 行**
> 审计方式：机器扫描（token 化率、能力覆盖、触控热区、响应式、无障碍、动效）+ 官方规范对照
> 日期：2026-12-04

---

## 一、官方标准基线（来源标注）

### 已确认的官方规范（developer.huawei.com/consumer/cn/design）

| 主题 | 官方要求 | 来源 |
|---|---|---|
| **设计理念** | One Harmonious Universe：One（以人为本）/ Harmonious（光影材质平衡）/ Universe（空间感） | 设计理念页 |
| **布局** | **8vp 网格**为基本单位，图标等小控件对齐 4vp；用 vp/fp 而非固定像素；响应式（断点/栅格/媒体查询/自适应）；**移动优先** | 布局基础页 |
| **视觉风格** | 色彩 / 鸿蒙黑体 / 文本排版 / 应用图标 / HarmonyOS Symbol / **沉浸光感** / 圆角参数 / 间隔参数 | 视觉风格目录 |
| **多设备导航** | 手机/折叠屏用**底部页签**；平板及宽屏用**侧边页签/侧边栏**。调用系统控件可自动适配 | 应用设计最佳实践 |
| **导航条避让** | 底部页签/工具栏/悬浮按钮需**自动抬高避让**底部导航条；沉浸式页面（阅读/视频/游戏）超 2 秒自动隐藏导航条 | 同上 |
| **弹出框** | 建议用**系统弹出框控件**；自定义则 8 栅格以上设备**最宽 ≤ 400vp** | 同上 |
| **分栏** | 8 栅格以上设备支持分栏（手机横屏/折叠屏/平板） | 同上 |
| **悬停态** | 折叠屏悬停：上半屏内容向上避让 16vp、下半屏向下避让 40vp；操作型控件放下半屏 | 同上 |
| **双指缩放** | 图文阅读类页面（新闻详情/网页/笔记/文档）建议支持双指缩放调字号 | 同上 |
| **应用图标** | 1024×1024 **分层** PNG、正方形无圆角、背景**不允许透明像素**；渐变统一方向（**不用斜向/上深下浅**）、光源至上而下 | 应用图标页 |
| **UX 体验标准** | 定义了点击热区、深色模式、系统手势、LTR/RTL 等维度的**测试规范** | UX 体验标准概述 |

### HarmonyOS 7 新能力（UI Design Kit）

官方提供符合 HarmonyOS Design System 的扩展组件与光影效果：

- **HDS 沉浸视效**：点光源效果、按压阴影、双边边缘流光、背景流光、沉浸光感材质
- **⚠️ 模拟器不支持 HDS 沉浸视效** —— 必须在真机验证
- 组件导航、侧边栏样式/菜单样式、底部页签、即时操作、核心操作栏、列表、应用加载自定义 Symbol、颜色选择与收藏管理

### 未能取得的数值

以下页面的**具体数值**（圆角参数表、间隔参数表、文本排版字号表）在官方站点是 JS 渲染，
`web_extract` 与浏览器均未取到正文（返回空壳）。报告中凡涉及具体数值的，
以**我们自己的 token 体系**为基准（它本身符合官方 8vp 栅格与 44vp 触控），
并标注「待核」。需要精确数值时请人工打开这两个页面：
- `design-guides/interval-parameter-0000002562577161`（间隔参数）
- `design-guides/typography-0000002622688363`（文本排版）

---

## 二、现状量化（机器扫描结果）

### 能力覆盖（77 页）

| 能力 | 有该能力的页面 | 评价 |
|---|---|---|
| **断点 / 响应式**（GridRow/GridCol/mediaquery） | **0 / 77（0%）** | ✗ 完全没有 |
| 安全区避让 | — | ✓ **已做**（见下方「审计修正」） |
| 无障碍语义（accessibilityDescription/Text） | **54 / 77（70%）** | ✓ 较好，缺口是 32 个图标按钮 |
| **fontFamily**（HarmonyOS Sans） | 3 / 77（3%） | ✗ 未显式指定 |
| **半模态 / 弹窗**（bindSheet/CustomDialog/bindPopup） | 6 / 77（7%） | ✗ 极少 |
| **系统导航**（Navigation/Tabs） | 11 / 77（14%） | ✗ 大量自绘 |
| **交互态**（pressed/hover/stateStyles） | 21 / 77（27%） | 偏少 |
| **动效**（transition/animation/animateTo） | 30 / 77（38%） | 偏少 |
| 自绘 topBar | 48 / 77（62%） | 需换系统导航 |
| 深色 token（`this.colors.*`） | 62 / 77（80%） | ✓ 好 |
| 触控 44vp token | 61 / 77（79%） | ✓ 好 |
| 列表（LazyForEach/ForEach） | 61 / 77（79%） | ✓ 好 |
| 滚动容器 | 65 / 77（84%） | ✓ 好 |
| 硬编码颜色 | 仅 5 / 77（6%） | ✓ 很好 |

### Token 化率

| 维度 | token | 魔数 | 化率 |
|---|---|---|---|
| 字号 | 1220 | 268 | **81%** |
| 圆角 | 501 | 87 | **85%** |
| 内边距 | — | 653 | 未 token 化 |
| 外边距 | — | 1084 | 未 token 化 |
| 固定宽度 vp | — | 100 | 应改百分比/断点 |

### 我们的 token 体系（`theme/HmosTokens.ets`，116 个常量）

**质量很高，本身符合官方要求**：

```
字号  CAPTION_M=10  CAPTION_L=12  BODY_S=12  BODY_M=14  BODY_L=16
      SUBTITLE_S=14  SUBTITLE_M=16  SUBTITLE_L=18  DISPLAY_S=38/M=48/L=56
圆角  TAG=4  SMALL=8  CARD=16  BUTTON=20  SHEET=32  FULL=999
间距  GAP_TIGHT=4  GAP_TEXT_V=2  GAP_NORMAL=8  GAP_TEXT_H=8  GAP_SECTION=24  MARGIN_SIDE=16
触控  TOUCH_TARGET_MIN=44          ✓ 符合 UX 标准
断点  SM=600  MD=840  LG=1080      ✓ 有定义（但页面里 0 处使用！）
栅格  PHONE=4  TABLET=8  DESKTOP=12   GUTTER 8/12/16
动效  SIMPLE=100 SMALL=150 LOCAL=200 COMPLEX=300 FULLSCREEN=350
曲线  STANDARD(0.4,0.2) / DECELERATE(0.0,0.4)
对比度 BODY 4.5/5.0  LARGE_TEXT 3.0  CONTROL_BACKPLATE 2.2
弹窗  DIALOG_MAX_WIDTH=400        ✓ 符合官方「≤400vp」
标题栏 56 / 大标题 112
列表项最小高 56
```

**结论：问题不在 token 数值，在「落地率」与「缺失能力」。**

### 45 个页面同时缺响应式 + 动效（无障碍口径修正后重算）

```
AboutPage AddBookUrlPage AiSettingsPage AudioPlayPage BackupPage BookGroupPage
BookInfoEditPage BookInfoPage BookLorePage BookReadConfigPage BookSourceEditPage
BookSourcePage BookshelfPage CacheManagePage CastCapsuleStylePage CrashReportPage
CustomThemePage DownloadPage ExploreBooksPage GroupManagePage HighlightGroupRulePage
ImportRemotePage MainTabsPage MarkingSheet MultiRoleRecognitionPage MyPage
OnlineImportPage ReadAloudPage RemoteBookPage RssArticleListPage RssReadPage
RssSourceEditPage SearchPage SettingsBubblePage SettingsCoverPage SettingsDownloadPage
SettingsLabPage SettingsMangaPage SettingsOtherPage SettingsPrivatePage
SettingsTranslationPage SourceLoginFormPage TtsEnginePage VideoPlayPage WebServicePage
```

---

## 三、P0 全局问题（跨页面，改一处受益全站）

### P0-1 断点/响应式 0% —— 官方「多设备设计」的核心要求完全缺失

**现状**：token 里定义了 `HMOS_BREAKPOINT_SM/MD/LG`、栅格列数、gutter，但 **77 个页面里 0 处使用**。
官方要求：手机/折叠屏底部页签、平板侧边栏；8 栅格以上支持分栏；避免固定像素。

**建议**：
1. 主框架（`MainTabsPage`）按断点切换：`< 840vp` 底部页签、`≥ 840vp` 侧边栏（官方导航适配规则）
2. 书架/发现/书源/下载等列表页套 `GridRow` + `GridCol({ span: { sm: 4, md: 8, lg: 12 } })`
3. 100 处固定宽度 vp 改为百分比或 `layoutWeight`
4. 阅读器/漫画/视频页做横竖屏与折叠屏适配（沉浸式页面超 2s 自动隐藏导航条）

### P0-2 无障碍 —— 真实缺口是 32 个图标按钮（已修）

> **审计修正**：初版报告写「无障碍 3%」是**错的**。脚本只搜了 `accessibilityText` /
> `accessibilityGroup` / `.id()`，漏了 `accessibilityDescription`（实际 105 处、53 页在用）。
> 真实覆盖 **54/77（70%）**。

**真实缺口**（已在本轮修完）：
- 143 个图标按钮（HIcon + onClick）中 **32 个缺读屏语义** —— 纯图标无文字，读屏念不出
- `accessibilityGroup` **0 处**（列表项未分组，读屏会逐个子元素念）
- `accessibilityText` 仅 1 处（纯图标按钮更该用它）

**已做的修法**：
1. 32 个按钮补 `.accessibilityDescription()`，语义按图标名查表（back→返回、close→关闭、
   search→搜索、add→添加、check→确认、arrow_up→上移…）
2. `ReaderPage.aloudHeaderButton` **加 label 参数** —— 图标名是动态的（展开/收起是同一按钮两种状态），
   写死图标名会让读屏念出 "expand_more"，语义必须跟状态走
3. 21 个「容器内已有 Text」的按钮**正确跳过**（读屏能念文字）
4. 装饰性指示箭头（列表项右侧 chevron_right，旁边有标题文字）不补语义 —— 补了反而重复朗读

**仍未做**：`accessibilityGroup` 列表项分组（需逐页判断，收益低于图标按钮）

### P0-3 安全区 —— 报告误判，实际已做

> **审计修正**：初版写「安全区 1%」是**错的**。`EntryAbility.ets:300-318` 有明确的真机验证决策：

```
// 窗口与系统条：**不做**全屏布局。
// 真机实测：setWindowLayoutFullScreen(true) 会让页面内容顶到状态栏下方，
// 标题与状态栏图标重叠、右侧「排序/搜索」等入口被状态栏盖住看不见。
// 全屏布局要求每个页面自己避让安全区（padding），本工程 11 个页面均未实现，
// 因此改为让系统自动避让（内容从系统条下方开始），系统条用页面背景色保持视觉连续。
```

这是**真机踩过坑后的正确决策**，不是遗漏：
- 全局 `setWindowLayoutFullScreen(false)` → 系统自动避让
- 记录 `statusBarHeightVp` 到 AppStorage，供需要真沉浸的页面用
- `applySystemBar` 让系统条背景跟随主题，保持视觉连续
- **ReaderPage 已实现完整沉浸**：`setWindowLayoutFullScreen` 进出切换（5634/5653 行）、
  `resolveTouchOffset()` 状态栏触摸补偿（997 行，真机发现窗口顶部 95px 是系统触摸死区）、
  `navInsetVp()` 底部导航条避让

**本项无需改动。**

### P0-4 自绘 topBar 62% —— 应换系统 `Navigation`

**现状**：48 个页面有自绘 `topBar()` / `titleBar()`，只有 11 个用 `Navigation` / `Tabs`。

**问题**：自绘标题栏拿不到系统的返回手势、标题栏动效、滚动联动（大标题折叠）、深色模式适配、折叠屏适配。

**建议**：二级页统一改 `Navigation` + `NavDestination`（系统自动处理返回、标题、动效）；列表页启用标题栏滚动折叠（`HMOS_TITLE_BAR_HEIGHT_LARGE=112` 已有 token）。

### P0-5 弹窗/半模态 7% —— 官方建议用系统控件

**现状**：只有 6 个页面用 `bindSheet` / `CustomDialog` / `bindPopup`，其余是自绘全屏弹层。

**问题**：自绘弹层在宽屏上会被拉伸得过大、拿不到系统侧滑关闭、键盘避让。

**建议**：筛选/排序/更多操作改 `bindSheet`；确认框改 `CustomDialog`；长按菜单改 `bindPopup`。
我们的 `HMOS_DIALOG_MAX_WIDTH=400` 已符合官方「≤400vp」，但**只有用系统控件才自动生效**。

### P0-6 字号/圆角魔数 351 处

| 页面 | 字号魔数 | 圆角魔数 |
|---|---|---|
| ReaderPage | **91** | 19 |
| BackupPage | 33 | 11 |
| CacheManagePage | 29 | 6 |
| BookSourceEditPage | 26 | 4 |
| DownloadPage | 22 | 6 |
| CrashReportPage | 15 | — |

**建议**：全部替换为 `HMOS_FONT_*` / `HMOS_RADIUS_*`。ReaderPage 91 处最多，但它是阅读页（用户可调字号），需区分「用户可调」与「UI 固定」—— 后者必须 token 化。

### P0-7 动效 38% / 交互态 27%

**建议**：
- 页面转场统一用系统默认（`Navigation` 自带），自绘页加 `HMOS_DURATION_LOCAL=200` + 标准曲线
- 可点击元素加 `stateStyles({ pressed: { scale: 0.97 } })`（`.stateStyles` 只有 21 页在用）
- 列表项增删用 `ListItem` 的 `swipeAction` + 过渡动效
- **HarmonyOS 7 的 HDS 沉浸视效**（点光源、按压阴影、边缘流光）值得在书架/阅读页试点 —— 但**模拟器不支持，必须真机验证**

---

## 四、逐页面组建议（77 页全覆盖）

### 组 1 · 主框架（1 页）

| 页面 | 行数 | 建议 |
|---|---|---|
| **MainTabsPage** | — | **P0**：按断点切底部页签/侧边栏；底部导航条避让；页签图标用 HarmonyOS Symbol；页签切换加动效 |

### 组 2 · 书架与书籍（8 页）

| 页面 | 行数 | 现状问题 | 建议 |
|---|---|---|---|
| **BookshelfPage** | 2058 | 无断点、3 处圆角魔数、无无障碍 | 宫格改 `GridRow`（sm 2 列 / md 3 列 / lg 4 列）；封面卡加按压态；长按菜单改 `bindPopup`；书籍卡加 `accessibilityGroup` + 摘要；筛选改 `bindSheet` |
| **BookInfoPage** | 1356 | 无响应式/无障碍/动效；4 处字号魔数 | 宽屏改分栏（左封面信息 / 右目录）；大标题滚动折叠；封面加载占位动效；「开始阅读」按钮用系统 `Button` |
| **BookInfoEditPage** | 385 | 自绘 topBar | 改 `Navigation`；表单用系统 `TextInput` + 校验态 |
| **BookGroupPage** | 520 | 自绘 topBar、无动效 | 改 `Navigation`；分组拖拽排序加动效；空状态加插画 |
| **GroupManagePage** | — | 无响应式/无障碍/动效 | 列表项加按压态与无障碍文本 |
| **CoverAlbumsPage** | 800 | 2 处圆角魔数 | 封面墙改 `GridRow` + 断点列数；图片加载加模糊占位 |
| **AddBookUrlPage** | — | 裸页面 | 输入框用系统 `TextInput` + 清除按钮；粘贴板一键填入 |
| **ExploreBooksPage** | 419 | 2 处圆角魔数 | 瀑布流改 `WaterFlow` + 断点列数 |

### 组 3 · 阅读（9 页）—— 用户停留最久，优先级最高

| 页面 | 行数 | 现状问题 | 建议 |
|---|---|---|---|
| **ReaderPage** | 6344 | **91 处字号魔数 / 19 处圆角魔数 / 13 处 height<44**；动效仅 5 处 | ①区分「用户可调字号」与「UI 固定字号」，后者 token 化；②沉浸式：`expandSafeArea` + 2s 隐藏导航条（官方要求）；③**支持双指缩放调字号**（官方对图文阅读页的建议）；④翻页动效用标准曲线 + `HMOS_DURATION_LOCAL`；⑤菜单改 `bindSheet`；⑥13 处小热区逐一核对 |
| **MangaReaderPage** | 618 | 沉浸式未做安全区 | 沉浸式安全区 + 导航条自动隐藏；图片加载骨架屏；双指缩放（代码注释里标了"未覆盖"） |
| **AudioPlayPage** | 637 | 自绘 topBar、无动效 | 沉浸式背景渐变；播放控制用系统图标；封面旋转动效；导航条避让 |
| **VideoPlayPage** | — | 裸页面 | 全屏沉浸式；手势控制亮度/音量；2s 隐藏导航条 |
| **ReadAloudPage** | — | 无响应式/无障碍 | 朗读高亮跟随；控制条改 `bindSheet` |
| **BookReadConfigPage** | 374 | 自绘 topBar | 改 `Navigation`；字号/行距/背景用系统 `Slider`；预览实时反馈 |
| **BookmarkPage** | 588 | 动效 2 处 | 书签卡加按压态；左滑删除用 `swipeAction`；时间分组吸顶 |
| **ReadRecordPage** | 614 | — | 阅读时长可视化；日历热力图 |
| **ReadRecordOverviewPage** | — | — | 数据卡片用统一 `HMOS_RADIUS_CARD`；图表配色走 token |

### 组 4 · 搜索与发现（5 页）

| 页面 | 行数 | 建议 |
|---|---|---|
| **SearchPage** | — | 搜索框用系统 `Search` 组件；搜索建议下拉动效；历史词用 `Flex` wrap + chip；空状态插画 |
| **SearchContentPage** | — | 关键词高亮；结果列表虚拟化（已用 LazyForEach ✓）；筛选改 `bindSheet` |
| **DiscoveryPage** | — | 分类宫格改 `GridRow` + 断点；卡片按压态 |
| **ExploreBooksPage** | 419 | 见组 2 |
| **HomePage** | 1474 | 8 处 height<44、38 处外边距魔数、1 处硬编码色 | 首页是门面：模块卡片统一圆角/间距 token；金刚区图标用 HarmonyOS Symbol；banner 轮播加动效；模块可配置 |

### 组 5 · 书源管理（8 页）

| 页面 | 行数 | 建议 |
|---|---|---|
| **BookSourcePage** | 2527 | 31 内边距 + 37 外边距魔数；无动效 | 批量操作条改吸底 `bindSheet`；分组折叠加动效；源卡片按压态；搜索/筛选吸顶 |
| **BookSourceEditPage** | 779 | 26 处字号魔数 | 表单分区用统一卡片；规则编辑用等宽字体；保存态反馈 |
| **RuleSubPage** | — | 规则编辑 | 代码编辑区用等宽字体 + 行号；语法高亮 |
| **SourceDebugPage** | — | 调试页 | 日志区等宽字体；请求/响应分栏（宽屏） |
| **SourceLoginPage** / **SourceLoginFormPage** | 306 | 表单 | 系统 `TextInput` + 密码显隐；7 处字号魔数 token 化 |
| **OnlineImportPage** | — | — | 进度用系统 `Progress`；URL 校验即时反馈 |
| **ImportLocalPage** / **ImportRemotePage** | — | — | 文件选择用系统 `picker`；扫描进度动效 |

### 组 6 · 设置（16 页）—— 结构最统一，适合先做

`SettingsPage` `SettingsSearchPage` `SettingsDownloadPage` `SettingsOtherPage` `SettingsPrivatePage`
`SettingsLabPage` `SettingsMangaPage` `SettingsCoverPage` `SettingsBubblePage` `SettingsTranslationPage`
`CustomThemePage` `VoiceSettingsPage` `TtsEnginePage` `CloudTtsEnginesPage` `CastCapsuleStylePage` `AboutPage`

**共性建议**（一次改完受益 16 页）：
1. 统一走 `SettingsListShell`（已有组件 ✓），确保分组标题/间距/圆角一致
2. 开关统一用系统 `Toggle`（已有 25 处 ✓）
3. 滑块统一用系统 `Slider`（仅 8 处，**应更多**）
4. 设置项加副标题说明（描述性文案），提升可发现性
5. 危险操作（清缓存/重置）统一红色 + 二次确认 `CustomDialog`
6. **触控热区**：`VoiceSettingsPage` 11 处、`CloudTtsEnginesPage` 8 处、`CustomThemePage` 7 处 height<44 要核对
7. `CustomThemePage` 2 处圆角魔数；主题预览加实时切换动效
8. `AboutPage` 加版本信息卡片 + 开源许可入口

### 组 7 · 下载与缓存（4 页）

| 页面 | 行数 | 建议 |
|---|---|---|
| **DownloadPage** | 291 | 22 字号 + 6 圆角魔数 | 进度条用系统 `Progress`；任务卡片按压态；批量操作吸底 |
| **CacheManagePage** | 570 | 29 字号 + 6 圆角魔数、12 处 height<44 | 容量可视化（环形图）；清理确认用 `CustomDialog`；魔数 token 化 |
| **RemoteBookPage** | 579 | 8 处 height<44 | WebDAV 目录树；文件图标按类型区分 |
| **TtsCachePage** | — | — | 缓存占用列表 + 一键清理 |

### 组 8 · RSS（5 页）

`RssPage`(716) `RssArticleListPage` `RssReadPage` `RssSourceEditPage` `RssSourceManagePage`(1093)

**建议**：文章列表加未读标记；阅读页沉浸式；源管理 10 处 height<44 核对；订阅源图标圆角统一 `HMOS_RADIUS_SMALL`；文章卡片左滑标记已读。

### 组 9 · AI 与语音（6 页）

`AiChatPage`(916) `AiProfilesPage`(1072) `AiSettingsPage`(1016) `BookVoiceCastingPage`(645)
`MultiRoleRecognitionPage` `DictRulePage`(670)

**建议**：
- `AiChatPage`：消息气泡统一圆角；流式输出打字机动效；输入框吸底避让键盘；代码块等宽字体
- `AiProfilesPage`：**15 处 height<44（最多）** + 35 处外边距魔数 → 优先修
- `MultiRoleRecognitionPage`：角色区分用色板 token + 头像
- 语音页：波形动效；试听按钮统一尺寸

### 组 10 · 其他（15 页）

| 页面 | 建议 |
|---|---|
| **BackupPage**(643) | **33 字号 + 11 圆角 + 15 处 height<44** → 魔数第二多，优先 token 化；备份进度动效 |
| **CrashReportPage**(335) | 15 处字号魔数；堆栈用等宽字体；一键复制 |
| **MarkingSheet**(298) | 5 处圆角魔数；书签弹层改 `bindSheet` |
| **HighlightGroupRulePage**(1038) / **HighlightTagRulePage**(647) | 高亮规则预览实时反馈；9 处 height<44 |
| **ReplaceRulePage**(1297) / **TxtTocRulePage**(700) / **TxtTocRulePreviewPage** | 规则编辑等宽字体；正则校验即时反馈 |
| **WebViewPage**(355) / **WebServicePage** | 进度条；错误页重试；安全区 |
| **MyPage** | 个人中心：头像/统计卡片/功能入口宫格；入口图标统一 HarmonyOS Symbol |
| **SettingsLabPage** | 实验功能加「实验」标签徽章 |
| **FileManagePage** | 文件列表按类型图标；批量选择吸底 |
| **BookLorePage**(859) | 书籍设定/关系图：可视化卡片 |
| **CustomThemePage**(831) | 见组 6 |

---

## 五、落地路线（建议顺序）

| 阶段 | 内容 | 受益面 | 风险 |
|---|---|---|---|
| **第 1 步** | **P0-2 无障碍 + P0-3 安全区** —— 纯增量，不改结构 | 全站 | 低 |
| **第 2 步** | **P0-6 魔数 token 化**（351 处）—— 机械替换，先改 6 个魔数最多页面 | 6 页 → 全站 | 低 |
| **第 3 步** | **P0-5 弹窗系统化** —— 自绘弹层换 `bindSheet`/`CustomDialog` | ~20 页 | 中 |
| **第 4 步** | **P0-4 标题栏换 `Navigation`** —— 二级页统一 | 48 页 | 中（需逐页验证返回手势） |
| **第 5 步** | **P0-1 响应式** —— 主框架断点 + 列表页 GridRow | 全站 | 高（折叠屏/平板需真机） |
| **第 6 步** | **P0-7 动效 + HDS 沉浸视效** —— 需真机（模拟器不支持 HDS） | 重点页 | 中 |

---

## 六、需要人工补充的两处

1. **官方圆角/间隔/字号数值表**（JS 渲染页，工具取不到）：
   - `design-guides/interval-parameter-0000002562577161`
   - `design-guides/typography-0000002622688363`
   拿到后可核对我们的 `HMOS_RADIUS_*` / `HMOS_FONT_*` / `HMOS_GAP_*` 是否与官方逐级一致。

2. **真机验证清单**：折叠屏分栏、悬停态避让、HDS 沉浸视效、底部导航条避让 —— 这些**模拟器都验不了**。

---

## 附：审计脚本

`/tmp/ui_audit.py`、`/tmp/ui_audit2.py` —— 可复跑。统计口径：
- 魔数 = `.fontSize(数字)` / `.borderRadius(数字)` / `.height(数字)` 等直接写数值
- token = 引用 `HMOS_*` 常量或 `this.colors.*`
- 能力覆盖 = 正则命中对应 ArkUI API 关键字
