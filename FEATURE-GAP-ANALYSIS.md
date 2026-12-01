# 参考项目功能全景与本项目缺项清单

>
> ## 🗄 历史存档 —— 不是当前状态
>
> 本文是功能差距分析原始盘点，其中「测试文件数（64）」「HEAD（cdd6d6f）」「包名（com.hermes.legado）」
> **均与现状不符**（现状：85 个测试文件 / `2c8d4d4` / `com.wyf.legado`）。
>
> **判断当前状态只看 [`HANDOFF-INDEX.md`](HANDOFF-INDEX.md)；上手验收只看 [`HANDOFF-VERIFY.md`](HANDOFF-VERIFY.md)。**
> 本文保留是因为任务定义、设计决策与踩坑经验仍有参考价值 —— 但任何**路径、命令、计数**都要重新核实。

> 盘点日期：2026-12-01
> 本项目基线：`HEAD bbbc9a9`（工作区干净，`docs: 记录 §14.8 真机验收结果（§15）`）
> 参考项目：`/d/HarmonyOS/Workspace/legado-ref`（Legado with MD3 / Compose 分支）
> 辅助参考：`/d/HarmonyOS/Workspace/legado-harmony/.reference/legado-with-MD3`

## 口径与路径缩写

- 参考项目路径前缀：`REF/` = `/d/HarmonyOS/Workspace/legado-ref/`
- 本项目路径前缀：`APP/` = `/d/HarmonyOS/Workspace/legado-harmony/`
- 状态标记：
  - 【齐】主链可达且与参考语义一致
  - 【部】有页面/代码但能力或操作项不完整
  - 【壳】有实体/测试/配置键，但无用户可感链路
  - 【缺】未找到实现
  - 【免】平台差异，不适用或已有替代实现
- 证据编号：
  - `UI-xxx`：参考项目界面功能点（共 128 组）
  - `CAP-xxx`：参考项目底层能力点（共 50 组）
  - `IMP-xxx`：本项目已实现点（共 134 组，详见 `HANDOFF-PAGES.md` §5 与 `HANDOFF-VERIFY.md` §15）
- 本清单只描述**代码与文档事实**，不把“编译通过”等同于“功能正确”；真机未验项单独标注。

---

## 0. 结论摘要

1. 参考项目 178 个功能点（UI 128 + CAP 50）中，本项目在**主数据链**上对齐度较高：规则引擎五类解析流程、66 表/21 DAO 数据层、书架→搜索→详情→阅读主链、页内朗读与 AVSession 后台长播、AI 对话与工具调用主链、本地备份、Web 服务骨架均已落地。
2. **完整缺失或仅剩壳的功能集中在六块**：
   - 阅读器动作体系（上游 30+ 可配置动作 + 20+ Sheet，本项目仅 8 个底栏工具）
   - 首页模块化信息流与模块管理（有实体无 UI）
   - AI 智能分组、书籍知识库完整 CRUD 与关系网
   - 隐私密码 / 生物识别 / 门禁体系（仅实现书名掩码与私网拦截）
   - Web 服务完整 HTTP + WebSocket API 与 Vue 前端（本项目仅书架/目录/正文）
   - 多人演播 / 云 TTS / 漫画 AI 排版 / 视频播放完整能力
3. **最需要优先补齐的 P0 项**：阅读器动作体系、标注/笔记写入链、AI 协议扩展与真流式、WebDAV 阅读进度同步、隐私门禁、JS 扩展 API 子集、`dnsIp`/proxy 书源。
4. **文档债必须先清**：至少 6 处交接文档描述与代码路径相反（尤其 JS 引擎实际是纯 TS 解释器 + C++ NAPI，而非文档所称 ArkWeb 同步 Proxy），详见 §4。
5. **验证债**：17 项 P0/P2 改动与 6 项 P3 大件仅过编译/单测，未真机逐项验证；AI 工具调用、云 TTS/气泡包恶意样本、并发限流等缺前置条件，详见 §5。

---

## 1. 参考项目界面功能全景（UI-001 ~ UI-128）

### 1.1 主框架 / 书架

| 编号 | 参考功能 | 本项目对应 | 状态 | 缺口 / 证据 |
|---|---|---|---|---|
| UI-001 | 底部五页签 + `ordered()` 自定义排序 | IMP-009 | 【部】 | 五页签、隐藏/透明度已有；无自定义排序、`defaultHomePage`、宽屏 rail、横滑切换、底栏滚动收起、听书胶囊槽。证据：`APP/entry/src/main/ets/pages/MainTabsPage.ets` |
| UI-002 | 书架网格/列表、分组筛选、顶部搜索 | IMP-001 | 【齐】 | `APP/entry/src/main/ets/viewmodel/BookshelfViewModel.ets:432/766` |
| UI-003 | 书架顶栏溢出菜单（远程/本地添加、更新目录、布局、分组、导入导出、日志） | IMP-002 | 【部】 | 批量操作已有；书架导入导出/系列入口缺。`APP/entry/src/main/ets/pages/BookshelfPage.ets` |
| UI-004 | 多选批量操作 + 书架系列 | IMP-002 | 【部】 | 批量下载/移动/删除已有；`bookshelf_series_create/remove` 缺 |
| UI-005 | 长按书架书籍直达详情 | IMP-001 | 【齐】 | `HANDOFF-VERIFY.md §8.1 V-9` 真机通过 |
| UI-006 | 分组管理弹层（增删改、排序） | IMP-006 | 【部】 | 无封面选图、无私密二次确认、无拖拽排序；内置组只读。`APP/entry/src/main/ets/pages/GroupManagePage.ets` |
| UI-007 | AI 智能分组 | — | 【缺】 | `REF/app/src/main/java/io/legado/app/ui/main/bookshelf/autoGroup/AiAutoGroupSheet.kt`；本项目无对应页面/ViewModel |
| UI-008 | 书架布局设置（封面/列表/系列/平板优化） | IMP-001/009 | 【部】 | 系列视图、平板布局缺 |
| UI-009 | 私密遮罩 / 锁定页 / 验证门 | IMP-003/106 | 【部】 | 仅 `maskTitles` 书名掩码；`PrivateCoverBlur`、`PrivateVerifyGate`、生物识别全缺。`APP/entry/src/main/ets/pages/SettingsPrivatePage.ets` |
| UI-010 | 书架冲突处理 Sheet | — | 【缺】 | 同名书覆盖/共存选择未实现 |
| UI-011 | 书架空态全局搜索入口 | IMP-001 | 【部】 | 空态卡片未逐项对照 |

### 1.2 首页 / 搜索 / 发现

| 编号 | 参考功能 | 本项目对应 | 状态 | 缺口 / 证据 |
|---|---|---|---|---|
| UI-012 | 首页模块化信息流（Banner/Card/Grid/Ranking/Waterfall 等 7 类模块） | — | 【壳】 | `core/HomepageModule.ets`、`core/HomepageCustomSet.ets` 实体存在，`pages/` 无消费方 |
| UI-013 | 首页模块管理（增删改、上下移、自定义集合、来源浏览） | — | 【缺】 | 仅实体，无 UI。参考：`REF/.../ui/main/homepage/HomepageModuleManageSheet.kt` |
| UI-014 | 多类型聚合搜索（书/漫/音/视频、精确搜索、质量检测、范围、历史） | IMP-011/012 | 【部】 | 多源并发/范围过滤已真机通过；类型过滤、精确搜索、质量检测、预览加架、单源分页、历史单条删缺。`APP/entry/src/main/ets/pages/SearchPage.ets` |
| UI-015 | 正文内搜索 | IMP-018 | 【部】 | 只搜 `ChapterCache` 已缓存章节；在线拉网、搜索历史、替换规则缺 |
| UI-016 | 搜索结果书籍预览 Sheet | — | 【缺】 | 参考：`REF/.../ui/widget/components/book/SearchBookPreviewSheet.kt` |
| UI-017 | 发现页分组树 / 展开 / 刷新 / 登录 / 搜索 | IMP-013 | 【部】 | 已真机修分类 chip 与图标居中；编辑发现规则缺 |
| UI-018 | 发现展示页 | IMP-013 | 【部】 | `ExploreBooksPage` 部分覆盖 |
| UI-019 | 发现类型选择 Sheet（banner/ranking/grid/card/filter） | — | 【缺】 | 参考：`REF/.../ui/widget/components/explore/ExploreKindSelectSheet.kt` |

### 1.3 RSS

| 编号 | 参考功能 | 本项目对应 | 状态 | 缺口 / 证据 |
|---|---|---|---|---|
| UI-020 | 订阅主页 + 星标/分组 | IMP-064 | 【部】 | `RssPage` 已有；分组管理深度不足 |
| UI-021 | RSS 排序/目录页（刷新、登录、分享、重定向策略） | IMP-067 | 【部】 | `RssArticleListPage` 仅列表；菜单项缺 |
| UI-022 | RSS 阅读页（收藏、朗读、外链、验证码、JS 扩展） | IMP-068 | 【部】 | ArkWeb 渲染与一键导入真机通过；`ruleContent` 动态取正文、headerMap/preloadJs、Share/PlayVideo 缺 |
| UI-023 | RSS 收藏夹（分组变更、清除、删除） | IMP-069 | 【部】 | 缩略图/pubDate、多选态、去重缺 |
| UI-024 | RSS 源管理（批量启停、导入导出、域名分组、登录、变量、日志） | IMP-065 | 【部】 | 拖拽排序、默认规则、区间勾选缺 |
| UI-025 | RSS 源编辑 / 调试 | IMP-066/048 | 【部】 | 4 Tab / SaveDebug / SaveLogin / 复制粘贴 / 变量 / 帮助缺 |
| UI-026 | 规则订阅 | IMP-070 | 【部】 | `RuleSubPage` 已有；刷新调度较简 |

### 1.4 阅读器（最大缺口区）

| 编号 | 参考功能 | 本项目对应 | 状态 | 缺口 / 证据 |
|---|---|---|---|---|
| UI-027 | 阅读菜单动作注册表（顶栏 11 + 共享 23 + 长按二级菜单，可排序开关） | IMP-030 | 【缺】 | 本项目 `ReaderPage.ets` 仅 `TOOL_BACK/TOC/TRANSLATE/BOOKMARK/SEARCH/FONT/READALOUD/MORE` 8 项；上游 30+ 动作缺。证据：`APP/entry/src/main/ets/pages/ReaderPage.ets` |
| UI-028 | 更多操作面板（换源/刷新/缓存/音频下载/编辑正文/高亮规则/内容反转/重分段/图片样式/翻页动画/模拟阅读/进度同步/底栏配置/日志等） | IMP-030 | 【缺】 | 同上，仅 AI 对话/书源调试/阅读概览 3 入口可达 |
| UI-029 | 阅读样式面板（字体/行距/段距/缩进/对齐/标题） | IMP-022 | 【部】 | 基础排版已有；标题样式、缩进、对齐细项缺 |
| UI-030 | 更多设置面板（屏幕方向、亮屏、隐藏栏、刘海、音量键翻页、点击区域、锚点、可选文本、自定义翻页键等 40+ 项） | IMP-022/098 | 【部】 | 大部分偏好键缺，见 `HANDOFF-PAGES.md` §5 |
| UI-031 | 阅读器 Sheet 全集（Download/Charset/ContentEdit/Highlight/Marking/Bubble/BGM/AI 改写/PageAnim/FloatingBar/Underline/ClickAction 等 25+） | IMP-030 | 【缺】 | 本项目无对应 Sheet 体系 |
| UI-032 | 文本选择菜单（划线/高亮/笔记/翻译/复制/AI，可配置） | — | 【缺】 | 上游 `TextActionSelectionMenu.kt` 等 |
| UI-033 | 划线标记 + 书签角标导航 | IMP-024 | 【部】 | `book_marks` 表已建但无 DAO/写入链；仅书签可用 |
| UI-034 | 浮动操作条 / 朗读胶囊 / 翻译思考胶囊 | IMP-032/035 | 【部】 | 朗读 FAB+控制条已有；胶囊形态与翻译胶囊缺 |
| UI-035 | 阅读搜索条 | IMP-018 | 【部】 | 见 UI-015 |
| UI-036 | 翻页方向 / 点击区域配置 | IMP-019/031 | 【部】 | 8 档翻页已实现；点击区域配置 UI 缺 |
| UI-037 | 正文页码估算与诊断（Lab） | — | 【缺】 | `SettingsLabPage.ets` 6 键与上游零重合 |

### 1.5 朗读 / TTS

| 编号 | 参考功能 | 本项目对应 | 状态 | 缺口 / 证据 |
|---|---|---|---|---|
| UI-038 | 朗读播放器（快进快退、上/下句章、语速、定时、音色、切回经典） | IMP-032/038 | 【部】 | 页内朗读+定时+上下章已真机通过；独立播放器句级控制缺 |
| UI-039 | 朗读偏好（音频焦点、来电暂停、唤醒锁、媒体键、按页朗读、预下载数等） | IMP-098 | 【部】 | 自建键体系，未覆盖上游偏好 |
| UI-040 | 云 TTS 管理（引擎增删改、语音池、连接测试、情绪/人格、批量模式） | IMP-115 | 【部】 | `CloudTtsEnginesPage` + ZIP 导入导出已实现；完整管理 UI 未对照 |
| UI-041 | TTS 缓存管理（文件/日志 Tab、总量、清空） | `TtsCachePage.ets` | 【部】 | 页面存在，项级未验 |
| UI-042 | 多人演播中心（引擎/语音池/BGM 池/角色识别/正则规则/音效/胶囊） | `MultiRoleRecognitionPage.ets` 等 | 【部】 | 入口页存在，规则编辑与池管理不全 |
| UI-043 | 多人识别/正则规则/音效/语音池/BGM 池/胶囊子页 | IMP-042 区域 | 【部】 | 部分页面存在，未逐项对照 |
| UI-044 | 配音表（书内角色-嗓音分配、气泡编辑） | `BookVoiceCastingPage.ets` | 【部】 | 页面存在，章节级分配链未验 |
| UI-045 | 有声书播放（倍速、定时、循环模式、片头尾跳过、增益、换源、登录） | IMP-076 | 【部】 | `AudioPlayPage` 基础播放+定时；其余缺 |
| UI-046 | 朗读投射到语音池 | — | 【缺】 | 上游 `ReadAloudCastSheet.kt` |

### 1.6 漫画 / 视频

| 编号 | 参考功能 | 本项目对应 | 状态 | 缺口 / 证据 |
|---|---|---|---|---|
| UI-047 | 漫画阅读器（左右/上下、双页、捏合、长按保存、复制跨页） | IMP-072 | 【部】 | 竖向 List + 镜像/裁边/横屏双页简化实现；真机无漫画书未验 |
| UI-048 | 漫画显示设置（灰度/墨水屏/渐隐/对齐/隐藏元素/滤镜/预载/缓存/购买/换源） | IMP-073 | 【部】 | 仅 3 项设置；其余缺 |
| UI-049 | 漫画全局偏好 | IMP-073 | 【部】 | `SettingsMangaPage` 自建键 |
| UI-050 | Webtoon 行渲染 / 跨页展开 / 图像滤镜 / 滚动模式 | IMP-072 | 【部】 | 基础设施简化 |
| UI-051 | 视频播放器（倍速、选集、全屏、小窗、画中画、弹幕、换源、登录） | IMP-075 | 【部】 | `VideoPlayPage` 基础播放；大部分缺 |

### 1.7 书籍详情 / 目录 / 缓存

| 编号 | 参考功能 | 本项目对应 | 状态 | 缺口 / 证据 |
|---|---|---|---|---|
| UI-052 | 书籍详情（阅读、加架、换封面、换源、目录、分享、备注、阅读记录、Web 文件） | IMP-014 | 【部】 | 主链真机通过；CoverPicker/ReadRecord/WebFiles/ArchiveEntries 弹层缺 |
| UI-053 | 详情顶栏溢出菜单（22 项） | IMP-014 | 【部】 | 大部分缺（置顶、允许更新、私密标记、WebDAV 重同步等） |
| UI-054 | 详情阅读记录 / 删除确认弹层 | IMP-014/007 | 【部】 | 删除确认已有；详情内记录弹层缺 |
| UI-055 | 书籍编辑（书名/作者/封面/分组/变量） | `BookInfoEditPage.ets` | 【部】 | 页面存在；GroupPicker 完整能力缺 |
| UI-056 | 换封面（相册/在线搜索/范围筛选） | `CoverAlbumsPage.ets` | 【部】 | 在线搜索封面缺 |
| UI-057 | 目录页（倒序、卷折叠、定位、下载、书签 Tab、多选、字数、VIP 标记） | IMP-020 | 【部】 | 上游 10 项菜单仅覆盖 3 项；卷折叠/书签标注三 Tab/四态下载缺 |
| UI-058 | 目录页溢出菜单（替换/字数/倒序/刷新/长章切分/书签导出） | IMP-020 | 【部】 | 大部分缺 |
| UI-059 | 全部书签页（搜索、按书分组、JSON/MD 导出） | IMP-024 | 【部】 | 搜索备注、按书分组、按书导出缺 |
| UI-060 | 书签编辑弹层 | IMP-024 | 【部】 | 备注编辑已实现；深链 `targetMarkingId` 缺 |
| UI-061 | 缓存管理（两区、分组筛选、暂停/恢复、错误重试） | `CacheManagePage` / `DownloadPage` | 【部】 | 章节级暂停/恢复与区间队列缺 |
| UI-062 | 缓存维护 + 排序 | IMP-129 | 【部】 | 维护逻辑已有；UI 项不全 |
| UI-063 | TXT 目录规则 + 预览 | IMP-060 | 【部】 | 批量反选/上传/导出/内置规则导入缺 |
| UI-064 | 换源页 + 迁移选项 | IMP-014 | 【部】 | 正文/书名迁移选项缺 |

### 1.8 AI

| 编号 | 参考功能 | 本项目对应 | 状态 | 缺口 / 证据 |
|---|---|---|---|---|
| UI-065 | AI 对话（Markdown/代码/思考卡/推理等级/结果卡片） | IMP-078/079 | 【部】 | 会话 CRUD、前端分段显示已实现；真流式、思考步骤卡、推理等级、图书卡片缺 |
| UI-066 | AI 配置（供应商库、模型库、拉取模型、技能库、任务、提示词） | IMP-081 | 【部】 | 4 预设 + 测试连接/拉模型；Responses/Anthropic/images 协议无 Handler |
| UI-067 | AI 供应商/模型编辑页 | IMP-081 | 【部】 | 基础编辑已有 |
| UI-068 | AI 提示词 / 总结配置 | IMP-083 | 【部】 | 三 tab 已有；单项 Reset/RestoreAll、temperature 等缺 |
| UI-069 | 阅读器内 AI（对话/章节总结/正文重写/AI 配音） | IMP-030 | 【缺】 | 仅对话可达；总结/重写/AI 配音 Sheet 缺 |
| UI-070 | AI 自动分组 | — | 【缺】 | 同 UI-007 |

### 1.9 书源与规则

| 编号 | 参考功能 | 本项目对应 | 状态 | 缺口 / 证据 |
|---|---|---|---|---|
| UI-071 | 书源管理（批量启停/发现、导入四方式、导出、分组、校验、调试、变量） | IMP-041/042/043/044/045 | 【部】 | 主体已实现；二维码导入预填已有；部分菜单未逐项验 |
| UI-072 | 校验配置 Sheet（搜索/发现/信息/正文、快速模式、线程、超时、域名） | IMP-044 | 【部】 | `OnlineSourceChecker` 6 项探测；配置 Sheet 细项缺 |
| UI-073 | 书源编辑（三 Tab、自定义按钮、登录、调试、自动补全、Cookie、变量） | IMP-047 | 【部】 | 三段 Tab + 调试/登录跳转已真机通过；SaveAndDebug/ClearCookie/复制粘贴/帮助缺 |
| UI-074 | 替换规则列表 | IMP-055 | 【齐】 | 真机 V-3/V-4/V-6 通过 |
| UI-075 | 替换规则编辑（scope/excludeScope/正则/超时/分组） | IMP-055 | 【齐】 | 正则校验与超时字段已有 |
| UI-076 | TXT 目录规则管理 | IMP-060 | 【部】 | 见 UI-063 |
| UI-077 | 词典规则（CRUD/导入导出/URL 规则） | IMP-059 | 【部】 | 在线导入、导出、拖拽排序缺 |
| UI-078 | 词典查询面板 | IMP-026 | 【齐】 | `core/DictPanel.ets`，仅真机未验 |
| UI-079 | 高亮标签规则 | IMP-061 | 【部】 | 反选/复制/在线导入/导出/拖拽缺 |
| UI-080 | 标签分组规则 | IMP-062 | 【部】 | 页面存在；高级样式字段不全 |
| UI-081 | 封面规则 / 封面相册 | `CoverAlbumsPage.ets` | 【部】 | 规则配置 Sheet 未对照 |
| UI-082 | 规则编辑通用组件（JsonConfig/JsonRaw/变量编辑器） | `RuleEditSheet` 无对应 | 【部】 | 本项目散落各页，无统一组件 |
| UI-083 | 源登录（表单、登录头、JS 扩展、5 类登录源） | IMP-050 | 【部】 | 仅 book/rss 两类，表单 action 当 URL POST 而非 JS 求值 |

### 1.10 导入 / 关联

| 编号 | 参考功能 | 本项目对应 | 状态 | 缺口 / 证据 |
|---|---|---|---|---|
| UI-084 | 本地导入（文件夹扫描、排序、漫画目录、勾选、删除） | IMP-015 | 【部】 | 批量上限 20；无路径面包屑/搜索/多选删除/压缩包条目 |
| UI-085 | 远程导入（WebDAV 配置、目录浏览、归档提示） | IMP-016 | 【部】 | 路径导航/批量/压缩包条目缺 |
| UI-086 | 在线导入 / URL 关联 / 文件打开关联 | IMP-111/112 | 【部】 | 深链冷启动通过；前台收新深链未复现 |
| UI-087 | 各类规则导入弹窗（URL/剪贴板） | IMP-111 | 【部】 | 部分类型已覆盖 |
| UI-088 | 二维码扫码 | IMP-113 | 【部】 | `QrScanner` 已有；扫码页完整交互未对照 |
| UI-089 | 文件管理（搜索/面包屑/占用汇总） | IMP-116 | 【部】 | 点文件只 Toast 元信息，无预览/打开 |
| UI-090 | 文件选择弹层 | IMP-115 | 【部】 | 使用系统 DocumentViewPicker 替代 |

### 1.11 备份 / Web 服务

| 编号 | 参考功能 | 本项目对应 | 状态 | 缺口 / 证据 |
|---|---|---|---|---|
| UI-091 | 备份配置（WebDAV 地址/账号/子目录/设备名、测试、同步模式、忽略项、旧版导入） | IMP-089/091 | 【部】 | 本地 JSON + 三冲突策略已有；TestWebDav/autoCheck/backupSyncMode/onlyLatestBackup/ignore 缺 |
| UI-092 | 阅读进度同步（获取/覆盖） | — | 【缺】 | 上游 `ReadingProgressSyncDelegate.kt`；本项目无对应链路 |
| UI-093 | Web 服务开关 + 地址 + 复制/浏览器打开 | IMP-095 | 【部】 | 服务单例与开关已有；真机未逐项验 |
| UI-094 | Web 前端 Vue 页面（书架/章节/阅读设置/书源管理/工具栏） | — | 【缺】 | `REF/modules/web/src/` 全套未移植；本项目仅 HTTP API |
| UI-095 | 直链上传配置 | — | 【缺】 | 上游 `DirectLinkUploadBottomSheet.kt` |

### 1.12 设置

| 编号 | 参考功能 | 本项目对应 | 状态 | 缺口 / 证据 |
|---|---|---|---|---|
| UI-096 | 设置导航 13 入口 + 设置内搜索 | IMP-098/102 | 【部】 | 本项目 8 个子页；搜索无项级锚点跳转 |
| UI-097 | 传统偏好 XML 全集（main/read/other/theme/cover/aloud/backup 等） | IMP-098/103 | 【部】 | 自建键体系；Privacy 5 键、Lab 6 键与上游零重合（有消费方，非漏移植） |
| UI-098 | Compose 主题深度设置（卡片圆角、色温、文字动画、分隔线、顶底栏、导航图标、主题包） | IMP-100 | 【部】 | HSL 调色 + 8 预设；12 深度色槽、主题包、日夜独立种子色缺 |
| UI-099 | 主题管理（保存/编辑命名主题） | IMP-100 | 【部】 | 保存/应用/删除已有 |
| UI-100 | 书架设置 / 书架管理页 | IMP-006/098 | 【部】 | 部分覆盖 |
| UI-101 | 气泡配置（增删改、跟随主题、缩放、ZIP 导入导出） | IMP-115 | 【部】 | `SettingsBubblePage` + 包管理已实现；完整编辑项未对照 |
| UI-102 | 下载缓存配置（线程、预下载、清理、Cronet、收缩数据库） | IMP-098 | 【部】 | `SettingsDownloadPage` 自建键 |
| UI-103 | 隐私设置（密码、生物识别、后台宽限期、内容遮罩、权限引导） | IMP-106 | 【缺】 | 核心项全缺，详见 P0-01 |
| UI-104 | 翻译配置（提供方、供应商、目标语言、分块字符） | IMP-098 | 【部】 | `SettingsTranslationPage` 自建键，主要项已接 |
| UI-105 | 实验室（显示区、墨水屏、页码估算诊断） | IMP-098 | 【壳】 | 键体系与上游零重合 |
| UI-106 | 其它设置（语言/更新通道/通知/电池/UserAgent/端口/Cronet 等） | IMP-098 | 【部】 | 自建键覆盖部分 |

### 1.13 阅读记录 / 知识库

| 编号 | 参考功能 | 本项目对应 | 状态 | 缺口 / 证据 |
|---|---|---|---|---|
| UI-107 | 阅读记录（时间轴/最新/聚合三视图、合并、热力图、统计、删除） | IMP-126/127 | 【部】 | 三视图真机通过；周期切换、柱状图、修复报告缺 |
| UI-108 | 阅读统计总览 | IMP-007 | 【部】 | 30 天热力图 + 3 统计 + Top10；周期/封面缺 |
| UI-109 | 知识条目列表/详情 CRUD | IMP-087 | 【部】 | `BookLorePage` 只读 + AI 抽取 |
| UI-110 | 角色列表/详情/关系网络 | IMP-087 | 【部】 | 4 tab 就地展开，无关系图 |
| UI-111 | 事件列表/详情 | IMP-087 | 【部】 | 同上 |
| UI-112 | 角色头像裁剪/来源选择 | — | 【缺】 | 上游 `CharacterAvatarCropDialog.kt` |

### 1.14 我的 / 关于 / 通用 / 组件库

| 编号 | 参考功能 | 本项目对应 | 状态 | 缺口 / 证据 |
|---|---|---|---|---|
| UI-113 | 我的页各入口 | IMP-010 | 【部】 | 入口存在，部分未逐项操作 |
| UI-114 | 关于页（检查更新、渠道、隐私/许可/免责、第三方许可、贡献者、崩溃日志、堆转储） | IMP-118 | 【部】 | 静态卡片 + 仓库入口真机通过；检查更新/许可页/HeapDump 缺 |
| UI-115 | 崩溃报告 Activity | IMP-119 | 【部】 | 本项目为设置内列表页，非崩溃后自动启动 |
| UI-116 | 欢迎页 + 首启隐私门 | — | 【缺】 | 上游 `WelcomeActivity.kt` / `PrivateAppStartGate.kt` |
| UI-117 | 日志弹层（AppLog/LogDetail/CrashLog） | IMP-105/120 | 【部】 | 文件导出已有，弹层形态缺 |
| UI-118 | 通用弹窗组件（ColorPicker/TimePicker/Markdown/Photo/Wait/Code/WebView） | — | 【部】 | 本项目散落实现，无统一套件 |
| UI-119 | 启动更新检查门 | — | 【缺】 | 上游 `ProcessStartupUpdateCheckGate.kt` |
| UI-120 | 平板/双栏自适应、预测性返回、共享元素动画 | — | 【缺】 | 无 HarmonyOS 对应适配 |
| UI-121 | 播放锚点 / 播放器形态变换 | — | 【缺】 | `PlaybackPlayerAnchors.kt` 等 |
| UI-122 | miuix Compose 组件库 | — | 【免】 | Android/MIUI 专属 |
| UI-123 | coui 组件库 | — | 【免】 | Android/ColorOS 专属 |
| UI-124 | mochi 组件库 | — | 【免】 | Android 专属 |
| UI-125 | book 解析模块 | IMP-046/074 | 【齐】 | 本项目 `book/`、`rule/` 覆盖解析职责 |
| UI-126 | rhino JS 引擎 | IMP-130/131 | 【免】 | 替代为纯 TS 解释器 + C++ NAPI 同步 HTTP，见 §4-1 |
| UI-127 | web Vue 前端 | — | 【缺】 | 同 UI-094 |
| UI-128 | 13 套内置配色 + 4 引擎主题 | IMP-100 | 【部】 | 本项目 8 预设 + HSL 调色 |

---

## 2. 参考项目底层能力全景（CAP-001 ~ CAP-050）

| 编号 | 参考能力 | 本项目对应 | 状态 | 缺口 / 证据 |
|---|---|---|---|---|
| CAP-001 | 书源数据结构与 5 类规则字段（搜索/详情/目录/正文/发现/评论） | IMP-046 | 【部】 | `core/BookSource.ets` 等；`ruleReview` 仅装饰，无完整评论管线 |
| CAP-002 | `AnalyzeRule` 6 种 Mode（XPath/Json/CSS/JS/Regex/WebJs） | IMP-046 | 【齐】 | `rule/engine/AnalyzeRule.ets` |
| CAP-003 | 组合规则语法（`&&`/`||`/`%%`/`@put`/`@get`/`{{}}`/正则组） | IMP-046 | 【齐】 | `rule/engine/RuleAnalyzer.ets` |
| CAP-004 | `AnalyzeUrl`（method/charset/body/retry/webView/webJs/js/dnsIp/customIp） | IMP-046/051 | 【部】 | `dnsIp`/自定义 DNS 与 proxy 明确不支持（`AnalyzeUrl.ets:21`） |
| CAP-005 | 搜索流程（登录检测/重定向/列表去重/字段解析） | IMP-011 | 【部】 | 主体已有；内容质量检测流水线缺 |
| CAP-006 | 详情流程（init/字段/简介标记/Web 文件） | IMP-014 | 【部】 | 主链已有；富文本标记保留不全 |
| CAP-007 | 目录流程（preUpdateJs/单页/并发/翻页/格式化/VIP/元数据） | IMP-020 | 【部】 | 并发与 `preserveChapterMetadata` 未对照 |
| CAP-008 | 正文流程（webJs/sourceRegex/正分页/subContent/replaceRegex/净化） | IMP-046 | 【部】 | 主链已有；特殊内容占位保护 `SpecialContentProtector` 缺 |
| CAP-009 | 发现/探索流程 + `exploreKindsJson` | IMP-013 | 【部】 | 多类型视图缺 |
| CAP-010 | 四类解析器（JSoup/XPath/JsonPath/Regex） | IMP-046 | 【齐】 | `rule/` 自研实现，1000+ 断言 |
| CAP-011 | Rhino 脚本引擎模块 | IMP-130 | 【免】 | 替代实现，见 §4-1 |
| CAP-012 | JS 初始化与 Java 对象注入（source/book/chapter/rss 等） | IMP-130 | 【部】 | 注入变量子集；共享作用域/脚本缓存简化 |
| CAP-013 | `java.*` 扩展 API（网络/验证码/文件/编码/字体/文本/主题） | IMP-130/131/132/133 | 【部】 | 网络、base64/hex/md5、TTF 已有；文件解压、验证码、Hutool、主题读取等缺 |
| CAP-014 | 后台 WebView + 验证码 | IMP-134 | 【部】 | `HiddenWebViewHost` 已接生产链；验证码交互缺 |
| CAP-015 | 替换规则模型（scope/excludeScope/timeout/正则校验） | IMP-055 | 【齐】 | 真机通过 |
| CAP-016 | 正文处理管线（重分段/简繁/替换/高亮/占位保护/坐标映射） | IMP-129 | 【部】 | 主链已有；`TextProjection`/`SpecialContentProtector` 缺 |
| CAP-017 | HTML 净化/格式化（script/style/img/dataUri 等） | IMP-046 | 【部】 | `HtmlFormatter` 有对应简化实现 |
| CAP-018 | 字体反爬 TTF 字形映射 | IMP-133 | 【部】 | `rule/TtfDecoder.ets` 1621 行；无 ToUnicode CID 字体未覆盖 |
| CAP-019 | 限流/自定义 DNS/编码探测 | IMP-053/107 | 【部】 | `concurrentRate` 已实现；`dnsIp`/proxy 缺 |
| CAP-020 | 系统 TTS 封装 | IMP-033 | 【齐】 | `SystemTtsEngine.ets` 真机通过 |
| CAP-021 | 朗读服务三实现（系统 TTS/HTTP 流式/BGM 同步/定时/音频焦点） | IMP-032/035/038 | 【部】 | 页内朗读主链齐；HTTP 流式、BGM、音色路由不全 |
| CAP-022 | 音频/视频播放服务（MediaSession/悬浮窗/Media3） | IMP-075/076 | 【部】 | `AVSession` 桥接已有；ExoPlayer/弹幕/小窗缺 |
| CAP-023 | 朗读领域模型（VoicePool/CloudTts/VoiceEffect/BgmPool/ChapterSpeech） | IMP-042 区域 | 【部】 | 部分实体有，完整编辑 UI 缺 |
| CAP-024 | 缓存引擎（并发、区间队列、暂停/恢复、诊断） | IMP-020/061/129 | 【部】 | 章节级暂停/恢复、`ExplicitCacheBookFifo` 缺 |
| CAP-025 | 缓存管理器（LruCache/磁盘缓存/TTF 缓存） | IMP-129 | 【部】 | 简化实现 |
| CAP-026 | WebDAV 客户端 | IMP-092 | 【部】 | `BackupManager` 内实现；独立客户端能力不全 |
| CAP-027 | 备份/恢复/阅读进度同步（WebDAV、AES、忽略项、同步模式） | IMP-089/091/092 | 【部】 | 进度同步 `uploadBookProgress/getBookProgress` 缺 |
| CAP-028 | AI 协议与供应商体系（11 协议、能力标记、预设） | IMP-081 | 【部】 | 仅 OpenAI Chat Completions |
| CAP-029 | AI 任务类型 12 种 + 任务运行器 | IMP-086 | 【部】 | 任务运行器/提示词/抽取已有；图像生成、角色识别、自动分组等缺 |
| CAP-030 | AI 业务 UseCase（聊天/文本工厂/总结/翻译/清洗/配音） | IMP-078/080/086 | 【部】 | 聊天+7 工具已实现；其余 UseCase 缺 |
| CAP-031 | 翻译子系统（供应商、分块、缓存哈希、并发） | IMP-027 | 【部】 | 章节翻译与面板已有；分块缓存/并发策略缺 |
| CAP-032 | 漫画 AI 排版/配音（OCR/气泡检测/图像编辑/布局） | — | 【缺】 | `REF/.../data/repository/manga/translation/` 约 20 文件 |
| CAP-033 | RSS 解析引擎（规则解析/标准 RSS-Atom） | IMP-071 | 【齐】 | `rss/RssParser.ets` 等 |
| CAP-034 | 漫画加载/本地扫描/导出 PDF | IMP-072/074 | 【部】 | 导出 PDF 缺 |
| CAP-035 | 视频内容解析（m3u8/mp4、临时文件） | IMP-075 | 【部】 | `MediaUrlExtractor` 基础抽取 |
| CAP-036 | 本地书解析（TXT/EPUB/MOBI/PDF/UMD/Markdown） | IMP-015/074 | 【部】 | 核心解析已有；加密 PDF/OCR、HUFF/CDIC MOBI 缺 |
| CAP-037 | Ktor HTTP 端点（约 24 个） | IMP-095/096 | 【部】 | 本项目仅书架/目录/正文 3 类 |
| CAP-038 | WebSocket 端点（书源调试/RSS 调试/搜索） | — | 【缺】 | 本项目无 WS |
| CAP-039 | Controller 业务实现 | IMP-096 | 【部】 | 仅 BookController 子集 |
| CAP-040 | ContentProvider + 快捷方式 | IMP-112 | 【免/部】 | Android ContentProvider 不适用；深链冷启动部分通过 |
| CAP-041 | Room 数据库 v137 / 约 60 实体 / 49 DAO | IMP-121/122 | 【部】 | 本项目 66 表 / 21 DAO，数量接近但 DAO 粒度更粗 |
| CAP-042 | 数据实体全集（阅读记录/标注/知识/系列/高亮等） | IMP-128 | 【部】 | 57 核心实体；`book_marks` 无 DAO/写入链 |
| CAP-043 | Repository + Gateway + UseCase 层 | IMP-123 | 【部】 | 4 Repository + 21 DAO；上游约 80 Repository / 60 UseCase |
| CAP-044 | 加密工具集（摘要/HMAC/RSA/AES/签名） | IMP-109 | 【壳】 | `Crypto.ets` 105 断言但全工程无 import；书源 JS 仅可用 base64/hex/md5 |
| CAP-045 | 私密空间 / 生物识别 / 后台宽限期 | IMP-106 | 【缺】 | 详见 P0-01 |
| CAP-046 | 网络安全配置 / Firebase 开关 | IMP-107 | 【部】 | SSRF 拦截有；Firebase 不适用 |
| CAP-047 | 全局崩溃捕获 / 卡顿监控 / HeapDump | IMP-105/119 | 【部】 | `CrashRecorder` + 导出；卡顿监控/HeapDump 缺 |
| CAP-048 | 服务与广播全集（11 Service + 多 Receiver + IntentAction） | IMP-035/095 | 【免/部】 | HarmonyOS 用 AVSession + 后台长任务替代；IntentAction 语义不全 |
| CAP-049 | 书源检测 / 规则订阅 / 旧数据迁移 / 直链上传 | IMP-044/049/070 | 【部】 | 直链上传缺；旧数据迁移未对照 |
| CAP-050 | 应用更新 / 配置存储 | IMP-118 | 【部】 | 检查更新与更新通道缺 |

---

## 3. 缺项明细（按优先级）

### P0 — 主链正确性 / 安全 / 数据完整性

**P0-01 隐私密码与门禁体系缺失** 【UI-009/103/116, CAP-045】
- 现状：仅 `maskTitles` 书名掩码、`blockPrivateNet`/`stripReferer` 网络拦截；`SettingsPrivatePage.ets` 5 键为自建键。
- 缺项：本地密码、Keystore 派生校验、指纹/面容、进入分组/打开书/启动 App 三级门禁、后台宽限期、私密内容遮罩与锁定页。
- 证据：`REF/.../help/security/PrivatePasswordCipher.kt`、`PrivateAccessRepository.kt`、`ui/config/privateConfig/PrivateConfigScreen.kt`；本项目 `APP/entry/src/main/ets/pages/SettingsPrivatePage.ets`。

**P0-02 阅读器动作体系与 Sheet 体系缺失** 【UI-027~032/069, CAP-016】
- 现状：`ReaderPage.ets` 仅 8 个底栏工具；更多菜单 3 入口。
- 缺项：顶栏 11 + 共享 23 动作、长按二级菜单、可拖动排序、20+ 配置 Sheet（换源、刷新、缓存、音频下载、编辑正文、高亮、内容反转、重分段、图片样式、翻页动画、模拟阅读、进度同步、底栏配置、日志等）、文本选择菜单。
- 影响：上游阅读器约一半用户操作不可达。
- 证据：`REF/.../ui/book/read/ReadMenuActionDefs.kt`、`sheet/ReaderMoreActionsSheet.kt`、`APP/entry/src/main/ets/pages/ReaderPage.ets`。

**P0-03 标注 / 笔记写入链缺失** 【UI-033/059/060, CAP-042】
- 现状：`book_marks` 表已建，无 DAO、无划线写入、无笔记 Tab；书签独立可用。
- 缺项：划线/高亮/笔记落库、按段定位、书签角标导航、MarkingSheet、导出深链。
- 证据：`APP/entry/src/main/ets/data/db/Schema.ets`、`APP/entry/src/main/ets/pages/BookmarkPage.ets`；`REF/.../ui/book/read/MarkingSheet.kt`。

**P0-04 AI 协议与工具集不完整** 【UI-065/066, CAP-028~030】
- 现状：仅 OpenAI Chat Completions；7 个已接 DAO 工具；前端逐帧展开模拟流式。
- 缺项：Anthropic Messages、OpenAI Responses、Google Translate、图像生成 6 协议；真流式 SSE；剩余 15 个工具；推理等级/思考卡/图书结果卡片。
- 边界：本工程采取“诚实能力边界”，未接 DAO 的工具不虚报，属有意为之；缺口主要在协议与流式。
- 证据：`APP/entry/src/main/ets/ai/AiProvider.ets`、`ai/AiToolExecutor.ets`；`REF/.../domain/model/AiModels.kt:14-43`。

**P0-05 WebDAV 阅读进度同步缺失** 【UI-092, CAP-027】
- 现状：WebDAV 备份/恢复部分实现；无 `uploadBookProgress` / `getBookProgress` / `downloadAllBookProgress` 对应链路，阅读器无获取/覆盖进度动作。
- 证据：`REF/.../help/AppWebDav.kt:369/421/449`、`ui/book/read/ReadingProgressSyncDelegate.kt`。

**P0-06 JS 扩展 API 子集不足** 【CAP-012~014】
- 现状：纯 TS 解释器 + C++ NAPI 同步 HTTP；支持网络、base64/hex/md5、TTF、部分文本/时间函数。
- 缺项：文件读写/解压（zip/rar/7z）、验证码交互、Hutool `Packages.*`、主题配置读取、共享作用域与脚本缓存完整语义。
- 证据：`APP/entry/src/main/ets/rule/js/JsEvaluatorAdapter.ets`、`rule/js/JavaBridge.ets`；`REF/.../help/JsExtensions.kt:91-1211`。

**P0-07 `dnsIp` / proxy 书源不支持** 【CAP-004/019】
- 现状：`AnalyzeUrl.ets:21` 注释明示不支持。
- 影响：依赖自定义 DNS 或代理的源无法使用。

**P0-08 首页模块化信息流仅剩实体** 【UI-012/013, CAP-041】
- 现状：`core/HomepageModule.ets`、`core/HomepageCustomSet.ets` 无 UI 消费方；`HomePage.ets` 只有最近阅读卡片。
- 缺项：7 类模块卡片、模块管理、自定义集合、来源浏览。

**P0-09 AI 智能分组与书籍知识库不完整** 【UI-007/070/109~112, CAP-029/042】
- 现状：`BookLorePage` 4 tab 只读 + AI 抽取；无 CRUD、关系图、头像裁剪。
- 缺项：`GenerateBookshelfAutoGroupPlanUseCase` 对应链路、知识/角色/事件 CRUD、关系网络。

### P1 — 用户可感知功能缺口

| 编号 | 缺项 | 参考编号 | 本项目现状 |
|---|---|---|---|
| P1-01 | 搜索完整能力（类型过滤、精确搜索、内容质量检测、预览、冲突处理） | UI-014/016 | IMP-011 部分 |
| P1-02 | 发现多类型视图与规则编辑 | UI-017~019 | IMP-013 部分 |
| P1-03 | 目录页 10 项菜单、卷折叠、书签/标注三 Tab、四态下载 | UI-057/058 | IMP-020 部分 |
| P1-04 | 本地/远程导入完整文件管理、压缩包条目选择 | UI-084~090 | IMP-015/016 部分 |
| P1-05 | 漫画设置全集、Webtoon/跨页/灰度/墨水屏/OCR/翻译 | UI-047~050, CAP-032/034 | IMP-072/073 部分 |
| P1-06 | 视频/音频播放完整能力（选集、弹幕、小窗、换源、歌词、模式） | UI-045/051, CAP-022 | IMP-075/076 部分 |
| P1-07 | 多人演播 / 云 TTS 完整管理与配音表 | UI-040~046, CAP-021/023 | 页面存在，链路不全 |
| P1-08 | RSS 完整菜单与阅读页能力 | UI-020~026 | IMP-064~070 部分 |
| P1-09 | 阅读记录周期切换/柱状图/日历/修复报告 | UI-107/108 | IMP-007/126 部分 |
| P1-10 | 规则页通用批量能力推广（拖拽、在线导入、上传导出） | UI-059/061/063/077/079 | 部分页已补 |
| P1-11 | 设置 13 入口与 Compose 深度项（色温、动画、分隔线、顶底栏、导航图标、主题包） | UI-096~098 | IMP-098/100 部分 |
| P1-12 | 关于页检查更新、许可/免责、第三方许可、HeapDump | UI-114~119 | IMP-118 部分 |
| P1-13 | 底栏排序、默认主页、宽屏 rail、播放胶囊锚点 | UI-001/009/121 | IMP-009 部分 |
| P1-14 | 段评气泡完整规则与包管理 | UI-025/031/101 | IMP-025 部分 |
| P1-15 | 备份完整配置（TestWebDav、同步模式、忽略项、旧版导入） | UI-091, CAP-027 | IMP-089 部分 |
| P1-16 | 直链上传配置 | UI-095, CAP-049 | 【缺】 |
| P1-17 | Web 服务完整 API + WebSocket + Vue 前端 | UI-094, CAP-037~040 | IMP-095/096 部分 |
| P1-18 | 启动欢迎页与首启隐私协议门 | UI-116/119 | 【缺】 |
| P1-19 | 平板双栏 / 预测性返回 / 共享元素动画 | UI-120 | 【缺】 |
| P1-20 | 书架系列、冲突 Sheet、空态全局搜索 | UI-004/010/011 | 【缺/部】 |

### P2 — 文档债 / 验证债 / 低优增强

| 编号 | 项 | 说明 |
|---|---|---|
| P2-01 | 文档与代码路径不符 | 见 §4，至少 6 处 |
| P2-02 | 未真机验证项 | 见 §5，17 项 P0/P2 + 6 项 P3 |
| P2-03 | `Crypto.ets` 死代码 | 105 断言但无 import；应接到 JavaBridge 或删除 |
| P2-04 | 平台专属 UI 库 | miuix/coui/mochi 不适用，HarmonyOS 主题体系替代 |
| P2-05 | ContentProvider | Android 专属，深链冷启动已部分替代 |
| P2-06 | 通用弹窗套件 | ColorPicker/TimePicker/Markdown/Photo/Wait/Code 无统一组件 |

---

## 4. 文档与代码不一致（优先修正）

| # | 文档说法 | 代码事实 | 建议 |
|---|---|---|---|
| 1 | `docs/P2.6-js-engine-design.md` / `JsEngine.ets:1-36` 称走 ArkWeb + 同步 JavaScriptProxy、纯 ArkTS 不需要 NAPI | 生产链实际为 `rule/js/JsEvaluatorAdapter.ets` 纯 TS 解释器 + `entry/src/main/cpp/` 的 NAPI 同步 HTTP；`JsEngine.ets` 无生产调用方 | 更新设计文档与 `HANDOFF.md §5.1` 风险描述 |
| 2 | `HANDOFF.md §6` 称系统 TTS 未实现 | `SystemTtsEngine.ets` 已实现，`HANDOFF-VERIFY.md §9.3` 真机通过 | 改为已实现 |
| 3 | `HANDOFF.md §6` 称 webView/webJs 书源未实现 | `HiddenWebViewHost.ets` + `WebViewFetcher.ets` 已接生产链 | 改为已实现、真机待验 |
| 4 | `HANDOFF.md §5.2` / `P4.1` 称一期滚动、不碰分页 | `ReaderPage.ets` 已实现 8 档翻页与仿真折页 | 更新分期说明 |
| 5 | `HANDOFF-PAGES §4.1` 称 `module.json5` 无 scheme、深链死链 | 已注册 `legado://`/`yuedu://`，`HANDOFF-VERIFY §8.4` 冷启动通过 | 更新为部分实现（前台收新深链仍未复现） |
| 6 | `HANDOFF-PAGES §4.7` 头注释宣称部分开关存在 | `AiSettingsPage`/`BookSourcePage` 实际无该开关 | 以代码为准修注释 |

---

## 5. 验证状态说明

- **已真机通过**：书架长按/详情/阅读、阅读记录三视图、阅读概览、更多菜单 + AI 上下文、书源导入预览、替换规则三项、搜索范围过滤、系统 TTS 与后台长播、跟读翻页、定时关闭、深链冷启动、气泡包/云 TTS 入口与文件选择器。
- **有代码未真机验证**：书源在线体检与拖拽排序、并发限流压测、云 TTS 密钥保留与恶意 ZIP 拒绝、AI 配置正例（无 API Key）、外文书翻译、漫画三项、规则页在线导入、WebDAV 连通/上传/拉取。
- **缺前置无法验证**：AI 工具调用（设备无服务商）、段评气泡（无 `ruleReview` 源）、漫画视觉对比（无漫画书）、WebDAV 同步（无服务器）。
- **测试覆盖但无用户链路**：`Crypto.ets`；`homepageModule` 实体；`SettingsLabPage` 自建键。
- **已知设计取舍**：分组恢复不落库（`DEVICE-TEST-HANDOFF §5`）；不接 DAO 的 AI 工具不虚报；http URL 字体静默跳过；`BookLorePage` 只读。

---

## 6. 建议使用方式

1. 先把 §4 的 6 处文档债修掉，否则后续盘点会持续基于错误前提。
2. P0 项按“阅读器动作体系 → 标注链 → AI 协议/流式 → WebDAV 进度同步 → 隐私门禁 → JS API”顺序推进；每一项先补离线测试，再真机验收。
3. P1 项按页面分组批量补齐，优先复用已验证的 `RuleBatch` / `SmallRuleIO` / `SettingsBridge` 模式，避免再产生自建键与上游零重合的情况。
4. 每完成一项，在本文件对应行把状态改为【齐】并补证据路径；真机通过项追加 `HANDOFF-VERIFY.md` 章节号。
