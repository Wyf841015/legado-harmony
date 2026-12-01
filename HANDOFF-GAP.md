# 参考项目功能差距 — 交接清单

>
> ## 🗄 历史存档 —— 不是当前状态
>
> 本文是参考项目功能差距清单（P0/P1/P2 任务定义仍有效），其中「测试文件数（64）」「HEAD（cdd6d6f）」「包名（com.hermes.legado）」
> **均与现状不符**（现状：85 个测试文件 / `2c8d4d4` / `com.wyf.legado`）。
>
> **判断当前状态只看 [`HANDOFF-INDEX.md`](HANDOFF-INDEX.md)；上手验收只看 [`HANDOFF-VERIFY.md`](HANDOFF-VERIFY.md)。**
> 本文保留是因为任务定义、设计决策与踩坑经验仍有参考价值 —— 但任何**路径、命令、计数**都要重新核实。

> 生成日期：2026-12-01
> 基线：`HEAD bbbc9a9`（工作区此前干净，master）
> 配套文档：`FEATURE-GAP-ANALYSIS.md`（178 个参考功能点完整对照矩阵）
> 参考项目：`/d/HarmonyOS/Workspace/legado-ref`（Legado with MD3 / Compose 分支）

---

## 1. 交接目标

把 `FEATURE-GAP-ANALYSIS.md` 识别出的缺项转成**可执行、可验收**的任务包。接手人按本清单顺序推进，每完成一项在 `FEATURE-GAP-ANALYSIS.md` 对应行把状态改为【齐】并补证据路径；真机通过项追加 `HANDOFF-VERIFY.md` 章节号。

## 2. 交接包内容

| 文件 | 作用 |
|---|---|
| `FEATURE-GAP-ANALYSIS.md` | 盘点矩阵：UI-001~128 + CAP-001~050 对照本项目 134 个实现点，含状态与证据路径 |
| `HANDOFF-GAP.md`（本文件） | 交接清单：P0/P1/P2 任务、文档债、验证债、环境与验收口径 |
| `HANDOFF-VERIFY.md` | 既有真机验收记录（§15 为最新） |
| `HANDOFF-PAGES.md` | 逐页核对表（§5 含双方文件行号） |

## 3. 当前状态快照

| 维度 | 状态 |
|---|---|
| 代码规模 | 76 个 `.ets` 页面 / 74 条路由 / 21 个 ViewModel / 约 240 个 ets 文件 |
| 测试规模 | `test/` 下 75 个 `*_test.js`，AI 相关 873 条全通过；历史基线 64/64（`bookinfo_viewmodel_test.js` 偶发 flaky） |
| 构建 | `assembleHap` BUILD SUCCESSFUL（最近一次为 §14.8 验收前构建） |
| 真机 | `4DT0224C18033421` / HBN-AL00 / HarmonyOS 7.0.0.111 / API 26，已签名装包 |
| 已真机通过 | 阅读记录三视图、更多菜单 + AI 上下文、编辑页三段 Tab、云 TTS/气泡包入口与文件选择器、系统 TTS 与后台长播、跟读翻页、定时关闭、深链冷启动 |
| 已知缺前置 | AI 工具调用（设备无服务商配置）、段评气泡（无 `ruleReview` 源）、漫画视觉（无漫画书）、WebDAV 同步（无服务器） |

---

## 4. P0 任务（主链正确性 / 安全 / 数据完整性）

> 建议顺序：GAP-P0-02 → GAP-P0-03 → GAP-P0-04 → GAP-P0-05 → GAP-P0-01 → GAP-P0-06 → GAP-P0-07 → GAP-P0-08 → GAP-P0-09

### GAP-P0-02 阅读器动作体系与 Sheet 体系 —— ✅ 代码已完成（真机待验）
- **目标**：补齐上游顶栏 11 + 共享 23 动作、长按二级菜单、可拖动排序、20+ 配置 Sheet、文本选择菜单。
- **参考证据**：`REF/app/src/main/java/io/legado/app/ui/book/read/ReadMenuActionDefs.kt`、`sheet/ReaderMoreActionsSheet.kt`、`ui/book/read/sheet/`（25+ 文件）
- **本项目改造前**：`ReaderPage.ets` 四条平行 if 链（toolLabel/toolIcon/toolAccent/onReaderTool）+ 硬编码 3 项 bindMenu。
- **交付物（已完成，commit `fe3e67a`）**：
  | 文件 | 内容 |
  |---|---|
  | `core/ReaderActions.ets`（新增 595 行） | 26 个动作定义 + `ReaderActionRegistry`（查询/分组/排序/序列化）+ `TEXT_SELECT_ACTIONS` |
  | `ReaderPage.ets` | 顶栏 4 条 if 链收敛为 `toolActionId()` 映射 + 注册表查询；更多菜单改 BottomSheet 浮层（6 分组）；文本选择动作条 |
  | `test/reader_actions_test.js`（新增 86 断言） | id 唯一 / 图标真实存在 / implemented 与代码逐一比对 / 排序边界 / setOrder 原子性 / 持久化往返 / 脏数据容错 |
  | `test/reader_bottom_menu_test.js` | 同步到新实现（原断言绑死旧 if 链），54/13 失败 → 75/0 通过 |
- **验收状态**：
  - ✅ `assembleHap` BUILD SUCCESSFUL，0 错误（HAP 20M，SHA256 `7a4d01fe…`）
  - ✅ 全量 76 个测试文件 0 失败
  - ⏳ **真机逐项点开未做** —— `hdc list targets` 为 `[Empty]`，设备未连接
- **诚实边界**：7 项动作如实标 `implemented=false` 并灰显 + 「未实现」徽章：
  缓存本章、缓存全本、替换净化、换源、沉浸模式、屏幕常亮、分享、进度同步。
- **前置**：无。此项是后续 AI 阅读能力（UI-069）、进度同步（UI-092）的载体，**已先行完成**。

#### P0-02 遗留（接手人继续）
1. **真机验收**：连接设备后逐项点开更多菜单，确认 6 分组渲染、未实现项灰显可 toast、
   文本选择动作条窄屏换行、7 个顶栏按钮行为与改造前一致。
2. **可拖动排序 UI 未做**：`ReaderActionRegistry.moveUp/moveDown/setOrder/serialize/restore`
   已实现且有单测，但页面里还没有拖动交互与 prefs 落盘（注册表能力已就绪，接 UI 即可）。
3. **20+ 配置 Sheet 只做了「更多菜单」这一组**：字号/行距/背景等仍走既有
   `bindSheet` + `sheetMode` 1~4，未拆成独立 Sheet 组。
4. **`TOOL_MORE` 是死代码**（定义后零引用），可删。

### GAP-P0-03 标注 / 笔记写入链 —— ✅ 代码已完成（真机待验）
- **目标**：接通 `book_marks` 表写入、划线/高亮/笔记落库、按段定位、书签角标导航、MarkingSheet。
- **参考证据**：`REF/.../ui/book/read/MarkingSheet.kt`、`MarkingDelegate.kt`、`BookmarkBadgeDelegate.kt`、
  `domain/model/BookContentProcessModels.kt`、`domain/model/BookContentProcessEngine.kt`、`domain/usecase/SaveMarkingUseCase.kt`
- **改造前实况（比原清单记的更严重）**：表与实体 `core/BookMarking.ets` 都在，但
  `TextProcessAnchor` / `TextProcessStyle` / `MarkingEffect` **只在注释里被提到、代码中根本不存在**；
  无 DAO、无 ViewModel、无入口。
- **交付物（已完成，commit `7abb464`）**：
  | 文件 | 内容 |
  |---|---|
  | `core/MarkingModels.ets`（新增 840 行） | anchor/style/effect 模型 + 三级锚点定位 + JSON 编解码 + 段落级切分桥 |
  | `data/dao/BookMarkingDao.ets`（新增 341 行） | 全量 CRUD + 按书/章/笔记查询 + 去重粗筛 |
  | `viewmodel/MarkingViewModel.ets`（新增 606 行） | 保存去重、编辑态、区间解析、统计 |
  | `pages/MarkingSheet.ets`（新增 298 行） | 可嵌入 @Component（非路由页）：7 效果 + 7 色板 + 备注 |
  | `ReaderPage.ets` | segStart 贯通、paragraphView 标记分支、换章重载、菜单接通 |
  | `test/marking_test.js`（新增 177 断言） | 定位容错 / 样式互推 / 去重键 / 渲染切分 / 脏数据 |
- **验收状态**：
  - ✅ 单测覆盖插入/查询/按段定位/删除 —— 177 条断言全过
  - ✅ `assembleHap` BUILD SUCCESSFUL，0 错误（HAP 20M，SHA256 `77006723…`）
  - ✅ 全量 77 个测试文件 0 失败
  - ⏳ **真机「划线后退出重进仍在」未验** —— `hdc list targets` 为 `[Empty]`
  - ⏳ 导出深链定位未做（等设备）
- **命名坑（踩过）**：DAO 文件最初叫 `BookMarkDao.ets`，与已有的 `BookmarkDao.ets`
  在模块解析时撞车（`has no exported member named 'BookMarkDao'. Did you mean 'BookmarkDao'?`）。
  已改回上游名 `BookMarkingDao`。
- **有意偏离上游**：去重文本用「空白折叠」而非上游的「逐行 trim」——
  上游会让跨行/多空格的两次框选变成两条重复标记。

#### P0-03 遗留（接手人继续）
1. **真机验证**：划线 → 退出 → 重进，标记是否仍在且位置准确。
   位置精度依赖 `segStart` 与 `paragraphText` 缩进口径一致（代码已按「用实际渲染文本切分」处理，
   但缩进差异只能真机比对）。
2. **书签角标导航**（`BookmarkBadgeDelegate`）未做：目前只有书签列表，没有正文角标。
3. **标记列表页**未做：`MarkingViewModel.loadBook()` / `rows` / `summaryText()` 已就绪，
   缺一个「目录 Sheet → 笔记页」的 UI。
4. **波浪/虚线/荧光视觉退化**：ArkUI `TextDecorationType` 只有 Underline/LineThrough，
   三者统一画实线（颜色正确），要真波浪需自绘 Canvas 装饰。

### GAP-P0-04 AI 协议与流式
- **目标**：新增 Anthropic Messages、OpenAI Responses、Google Translate、图像生成 6 协议；真流式 SSE；扩展工具集。
- **参考证据**：`REF/.../domain/model/AiModels.kt:14-43`（11 协议、12 任务类型）、`data/repository/ai/AiProtocolHandler.kt`
- **本项目现状**：`APP/entry/src/main/ets/ai/AiProvider.ets` 仅 OpenAI Chat Completions；`ai/AiToolExecutor.ets` 7 个已接 DAO 工具；前端逐帧展开模拟流式。
- **交付物**：协议 Handler 注册表 + SSE 流式解析 + 工具扩展；`test/ai_provider_test.js` 扩展用例。
- **验收**：单测覆盖各协议请求/响应映射与 SSE 分片；真机有服务商配置时验证真流式与思考卡。
- **边界**：本工程采取“诚实能力边界”，未接 DAO 的工具不虚报；缺口主要在协议与流式，不要为凑数暴露假工具。

### GAP-P0-05 WebDAV 阅读进度同步
- **目标**：实现 `uploadBookProgress` / `getBookProgress` / `downloadAllBookProgress`，阅读器提供获取/覆盖进度动作。
- **参考证据**：`REF/.../help/AppWebDav.kt:369/421/449`、`ui/book/read/ReadingProgressSyncDelegate.kt`
- **本项目现状**：WebDAV 备份/恢复部分实现（`APP/entry/src/main/ets/backup/BackupManager.ets`），无进度同步链路。
- **交付物**：`backup/ProgressSync.ets` + 阅读器动作入口 + `test/progress_sync_test.js`。
- **验收**：单测覆盖上传/拉取/冲突覆盖；真机两台设备 WebDAV 互相同步进度。
- **前置**：依赖 GAP-P0-02 的阅读器动作入口；验证需 WebDAV 服务器。

### GAP-P0-01 隐私密码与门禁体系
- **目标**：本地密码、Keystore 派生校验、指纹/面容、启动/分组/书籍三级门禁、后台宽限期、内容遮罩。
- **参考证据**：`REF/.../help/security/PrivatePasswordCipher.kt`、`PrivateAccessRepository.kt`、`ui/config/privateConfig/PrivateConfigScreen.kt`
- **本项目现状**：仅 `maskTitles` 书名掩码、`blockPrivateNet`/`stripReferer` 网络拦截；`SettingsPrivatePage.ets` 5 键为自建键。
- **交付物**：`security/PrivateVault.ets` + 门禁组件 + 设置页完整项 + `test/private_vault_test.js`。
- **验收**：单测覆盖密码派生/校验/宽限期；真机验证启动门、分组门、书籍门、后台回前台锁定。
- **注意**：HarmonyOS 生物识别用 `@kit.UserAuthentication`，与 Android Biometric 不同，先做可用性探测。

### GAP-P0-06 JS 扩展 API 子集
- **目标**：补齐文件读写/解压、验证码交互、主题配置读取、共享作用域与脚本缓存完整语义。
- **参考证据**：`REF/.../help/JsExtensions.kt:91-1211`
- **本项目现状**：纯 TS 解释器 + C++ NAPI 同步 HTTP；支持网络、base64/hex/md5、TTF、部分文本/时间函数。
- **交付物**：`rule/js/JavaBridge.ets` 扩展方法 + `test/java_bridge_test.js`。
- **验收**：单测对照上游 API 签名；真机跑至少一个依赖 `java.getFile`/`unzipFile` 的实际书源。
- **约束**：Hutool `Packages.*` 无法在 ArkTS 复刻，需评估用等价内置函数替代并记录差异。

### GAP-P0-07 `dnsIp` / proxy 书源
- **目标**：支持自定义 DNS 与代理。
- **本项目现状**：`APP/entry/src/main/ets/rule/engine/AnalyzeUrl.ets:21` 注释明示不支持。
- **交付物**：`AnalyzeUrl` 扩展 + `test/analyze_url_dns_test.js`。
- **验收**：单测覆盖 dnsIp 解析与请求路由；真机用一个依赖自定义 DNS 的源验证。
- **风险**：HarmonyOS `@kit.NetworkKit` 自定义 DNS 能力与 Android OkHttp `dns()` 不等价，需先探 API。

### GAP-P0-08 首页模块化信息流
- **目标**：7 类模块卡片（Banner/Card/Grid/GridRanking/Ranking/Waterfall/ButtonGroup）+ 模块管理 + 自定义集合 + 来源浏览。
- **本项目现状**：`core/HomepageModule.ets`、`core/HomepageCustomSet.ets` 实体存在，`pages/` 无消费方；`HomePage.ets` 只有最近阅读卡片。
- **交付物**：`pages/HomePage.ets` 重构 + `viewmodel/HomepageViewModel.ets` + `test/homepage_module_test.js`。
- **验收**：单测覆盖模块增删改排序；真机验证至少 3 类卡片渲染与跳转。

### GAP-P0-09 AI 智能分组 + 书籍知识库
- **目标**：书架 AI 自动分组；知识条目/角色/事件 CRUD 与关系网络、头像裁剪。
- **本项目现状**：`BookLorePage` 4 tab 只读 + AI 抽取；无 CRUD、关系图、头像裁剪。
- **交付物**：`pages/BookLoreEditPage.ets`、`pages/BookCharacterNetworkPage.ets`、`viewmodel/AutoGroupViewModel.ets` + 测试。
- **验收**：单测覆盖分组计划解析与 CRUD；真机验证新建知识条目与关系图渲染。
- **前置**：依赖 GAP-P0-04 的 AI 协议与工具能力。

---

## 5. P1 任务（用户可感知功能缺口）

| 编号 | 任务 | 目标 | 参考编号 | 本项目现状 |
|---|---|---|---|---|
| GAP-P1-01 | 搜索完整能力 | 类型过滤、精确搜索、内容质量检测、预览、冲突处理 | UI-014/016 | IMP-011 部分 |
| GAP-P1-02 | 发现多类型视图 | banner/ranking/grid/card/filter + 规则编辑 | UI-017~019 | IMP-013 部分 |
| GAP-P1-03 | 目录页完整能力 | 10 项菜单、卷折叠、书签/标注三 Tab、四态下载 | UI-057/058 | IMP-020 部分 |
| GAP-P1-04 | 导入与文件管理 | 本地/远程完整文件管理、压缩包条目选择 | UI-084~090 | IMP-015/016 部分 |
| GAP-P1-05 | 漫画完整能力 | 设置全集、Webtoon/跨页/灰度/墨水屏/OCR/翻译 | UI-047~050, CAP-032/034 | IMP-072/073 部分 |
| GAP-P1-06 | 音视频播放完整能力 | 选集、弹幕、小窗、换源、歌词、模式 | UI-045/051, CAP-022 | IMP-075/076 部分 |
| GAP-P1-07 | 多人演播与云 TTS | 引擎/语音池/BGM 池/角色识别/配音表完整链路 | UI-040~046, CAP-021/023 | 页面存在，链路不全 |
| GAP-P1-08 | RSS 完整菜单 | 阅读页收藏/朗读/验证码/JS，源管理拖拽排序 | UI-020~026 | IMP-064~070 部分 |
| GAP-P1-09 | 阅读记录统计增强 | 周期切换、柱状图、热力日历、修复报告 | UI-107/108 | IMP-007/126 部分 |
| GAP-P1-10 | 规则页批量能力推广 | 拖拽排序、在线导入、上传导出推广到全部规则页 | UI-059/061/063/077/079 | 部分页已补 |
| GAP-P1-11 | 设置深度项 | 13 入口 + 色温/动画/分隔线/顶底栏/导航图标/主题包 | UI-096~098 | IMP-098/100 部分 |
| GAP-P1-12 | 关于页增强 | 检查更新、许可/免责、第三方许可、HeapDump | UI-114~119 | IMP-118 部分 |
| GAP-P1-13 | 底栏与导航 | 底栏排序、默认主页、宽屏 rail、播放胶囊锚点 | UI-001/009/121 | IMP-009 部分 |
| GAP-P1-14 | 段评气泡 | 完整规则与包管理 | UI-025/031/101 | IMP-025 部分 |
| GAP-P1-15 | 备份配置完整 | TestWebDav、同步模式、忽略项、旧版导入 | UI-091, CAP-027 | IMP-089 部分 |
| GAP-P1-16 | 直链上传 | 直链上传配置 | UI-095, CAP-049 | 缺失 |
| GAP-P1-17 | Web 服务完整化 | 完整 HTTP 端点 + WebSocket + Vue 前端 | UI-094, CAP-037~040 | IMP-095/096 部分 |
| GAP-P1-18 | 首启流程 | 欢迎页 + 首启隐私协议门 | UI-116/119 | 缺失 |
| GAP-P1-19 | 平板适配 | 双栏、预测性返回、共享元素动画 | UI-120 | 缺失 |
| GAP-P1-20 | 书架增强 | 书架系列、冲突 Sheet、空态全局搜索 | UI-004/010/011 | 缺失/部分 |

---

## 6. P2 任务（文档债 / 验证债 / 低优增强）

| 编号 | 任务 | 说明 |
|---|---|---|
| GAP-P2-01 | ~~修 6 处文档与代码不符~~ **✅ 已完成（2026-12-01）** | 原 6 项 + 新发现 3 项共 **9 项**全部处理，明细见 §7 |
| GAP-P2-02 | 清验证债 | 17 项 P0/P2 + 6 项 P3 仅过编译/单测，见 §8 |
| GAP-P2-03 | `Crypto.ets` 死代码 | 105 断言但全工程无 import；接到 JavaBridge 或删除 |
| GAP-P2-04 | 平台专属 UI 库 | miuix/coui/mochi 不适用，HarmonyOS 主题体系替代；文档标【免】即可 |
| GAP-P2-05 | ContentProvider | Android 专属，深链冷启动已部分替代 |
| GAP-P2-06 | 通用弹窗套件 | ColorPicker/TimePicker/Markdown/Photo/Wait/Code 无统一组件 |

---

## 7. 文档债明细（GAP-P2-01）—— ✅ 已全部清理（2026-12-01）

> 原 6 项 + 核对中新发现 3 项，**9 项全部处理完毕**。每项均先 grep/read 代码核实，再改文档或源码注释。

| # | 文档说法 | 代码事实（核实方式） | 处理结果 |
|---|---|---|---|
| 1 | `docs/P2.6-js-engine-design.md` / `JsEngine.ets:1-36` 称走 ArkWeb + 同步 JavaScriptProxy、纯 ArkTS 不需要 NAPI | 生产链实为 `EntryAbility.ets:69` → `SourceJsRuntimeImpl` → `interp/JsInterp.evalJsSync`（纯 TS）+ `cpp/sync_http.cpp`（NAPI）。`JsEngine.ets` 仅被 `jsrt.ets` 引用，`JsRuntime` 无外部调用方（grep 确认） | ✅ `P2.6-js-engine-design.md` 顶部加「结论已被推翻」横幅 + 新旧对照表；`HANDOFF.md §5.1` 整节重写为真实五层链路 |
| 2 | `HANDOFF.md §6` 称系统 TTS 未实现 | `readaloud/SystemTtsEngine.ets` 存在；`HANDOFF-VERIFY.md §9.3` 真机通过 | ✅ 从「不支持」表移除，移入「已实现」表 |
| 3 | `HANDOFF.md §6` 称 webView/webJs 书源未实现 | `net/WebViewFetcher.ets` + `components/HiddenWebViewHost.ets` 存在且接生产链 | ✅ 同上，标注「真机待验」 |
| 4 | `HANDOFF.md §5.2` / `P4.1` 称一期滚动、不碰分页 | `ReaderPage.ets:386` 真分页（Stack 三层 + translate）；`cyclePageFlip()` 用 `% 8` → **8 档** | ✅ `HANDOFF.md §5.2` 重写并附八档表；`P4.1` §3 加过期横幅；`docs/P2.6` 同步 |
| 5 | `HANDOFF-PAGES §4.1` 称 `module.json5` 无 scheme、深链死链 | `module.json5:32-34` 已注册 `legado`/`yuedu`；`HANDOFF-VERIFY §8.4` 冷启动通过 | ✅ 改为「已部分修复」，保留 `pendingOpenBookUrl` 消费方待查 + 通用路由分发缺口 |
| 6 | `HANDOFF-PAGES §4.7` 头注释宣称部分开关存在 | **原文措辞本身有误**：`BookSourcePage.ets:1301` 有 `row.enabled` Toggle（启停存在，另有 3 个）；真正为 0 的是 `AiSettingsPage.ets`（`Toggle(` 计数 = 0） | ✅ `HANDOFF-PAGES §4.7` 更正措辞并区分两页；`AiSettingsPage.ets` 头注释去掉「启停」并写明补法 |

### 7.1 核对中新发现的 3 项（原清单未列）

| # | 问题 | 处理结果 |
|---|---|---|
| 7 | **`HANDOFF-GAP.md §9` 整节仍是 Windows 路径**（`/d/HarmonyOS/...`、`hdc.exe`、`MSYS_NO_PATHCONV`），而 `HANDOFF-VERIFY.md §0` 已改 Linux。接手人照 §9 敲命令会全失败 | ✅ §9 重写为 Linux 实际路径（`/vol3/1000/hermes/legado-harmony`、`/vol2/1000/DevEco/scripts/build.sh`、`/vol2/1000/DevEco/toolchains/.../hdc`），补 hdc 自动化不可靠、测后 `aa force-stop` 收尾 |
| 8 | **`ReaderPage.ets` 头注释仍写「一期：滚动模式」「不碰分页」**，与同文件 `:386` 的真分页实现自相矛盾 | ✅ 头注释改为「滚动 + 真分页，8 档翻页动画」 |
| 9 | **`HANDOFF-GAP.md §9` 真机设备号 `4DT0224C18033421` 已不可用**（`hdc list targets` → `[Empty]`，`tconn 192.168.1.62:41389` → `Connect failed`） | ⚠️ 已在 §9 改为通用 `hdc tconn <ip:port>` 流程；**设备需重新确认 IP:端口** |

### 7.2 核实过程中确认的额外事实（供后续任务参考）

- `BookSourcePage.ets` 共 **4 个 Toggle**：单条启停(1301) / 快速模式(1886) / 在线体检项(1901) / 保留原名(2167)
- `AiSettingsPage.ets` 的 `enabled` 只用于**读**已启用模型档案(131)，无写开关
- `JsEvaluatorAdapter` 被 **7 处**生产代码引用；`SourceJsRuntimeImpl` 是 `@js:` 唯一注入点
- `BookReadConfigPage.ets:42` `PAGE_ANIM_LABELS` 列 9 项（含「平移」），与 `ReaderPage` 的 8 档口径不完全一致 —— 已记为已知小瑕疵，未改（避免动 UI 行为）

---

## 8. 验证债清单（GAP-P2-02）

**有代码未真机验证**：书源在线体检与拖拽排序、并发限流压测、云 TTS 密钥保留与恶意 ZIP 拒绝、AI 配置正例（无 API Key）、外文书翻译、漫画三项、规则页在线导入、WebDAV 连通/上传/拉取。

**缺前置无法验证**：AI 工具调用（无服务商）、段评气泡（无 `ruleReview` 源）、漫画视觉对比（无漫画书）、WebDAV 同步（无服务器）。

**测试覆盖但无用户链路**：`Crypto.ets`、`homepageModule` 实体、`SettingsLabPage` 自建键。

---

## 9. 环境与操作要点（复用）

> ⚠️ **本节旧版是按 Windows 写的，已按当前 Linux 实际环境更正**（原 Windows 命令仅备查）。
> 路径对照详见 `HANDOFF-VERIFY.md §0`。

### 构建与测试
```bash
cd /vol3/1000/hermes/legado-harmony
bash /vol2/1000/DevEco/scripts/build.sh     # assembleHap，最终判据；产物落 /vol2/1000/DevEco/hap/
cd test && bash run_ai_tests.sh             # AI 873 条；或 node <单个>_test.js
```
- **磁盘约束**：`/vol3` 仅约 17G，`/vol2` 有 3.5T。**构建产物一律落 `/vol2`**，不要占 `/vol3`。
- 真编译判据是 `assembleHap`，自制 TS 检查器不能替代（历史上有"自制 0 错误、真编译 63 错误"）。
- 未签名 HAP 由 build.sh 产出；签名工具 `hap-sign-tool.jar` 在
  `/vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/toolchains/lib/`，
  签名材料在 `/vol2/1000/DevEco/sign/`（别名 `xiaobai`）。

### 真机
- hdc：`/vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/toolchains/hdc`
- 连接：`hdc tconn <ip:port>`，然后 `hdc list targets` 确认；显示 `Unauthorized` 时执行
  `hdc kill` 后重连，并在设备上点「允许」。
- 鸿蒙设备无 `getprop`，查属性用
  `hdc shell param get const.product.model|const.product.software.version|const.ohos.apiversion`。
- 截图：`uitest screenCap -p /data/local/tmp/x.png` 后 `hdc file recv`。
- `dumpLayout` 输出 JSON，解析 `attributes.text/description`。
- 熄屏/亮屏：`uinput -K -d 18 -u 18`；亮屏后上滑 `uinput -T -m 630 2400 630 400 300`。
- 冻结判据：`hilog -x | grep -iE 'FROZEN_BY_SILENT|DOZE_BY_SILENT|freeze.*legado'`，
  关键看是否带 `ERR_HAS_CONTINUOUS_TASK`。
- ⚠️ **hdc 自动点击不可靠**：`uitest uiInput click` 注入后焦点可能被最近活跃窗口抢走，
  应用退后台；`aa start` 返回 success 但不一定切前台。深页面导航**需人工点**，
  自动化只能做只读验证（dumpLayout / screenCap / hilog）。
- **收尾**：每次真机测完必须 `hdc shell aa force-stop com.hermes.legado`，别让应用挂后台。

### 设计取舍（不要当作 bug 反复修）
- 分组恢复不落库（`DEVICE-TEST-HANDOFF §5`）
- 未接 DAO 的 AI 工具不虚报
- http URL 字体静默跳过
- `BookLorePage` 当前只读

---

## 10. 完成标准与记录方式

1. 每完成一个任务：代码 + 单测 + `assembleHap` 通过。
2. 在 `FEATURE-GAP-ANALYSIS.md` 对应行把状态改为【齐】，补证据路径。
3. 真机通过项在 `HANDOFF-VERIFY.md` 追加章节，写明设备、时间、操作路径、判据、截图编号。
4. 提交信息格式：`feat/fix/docs(模块): 简要说明（GAP-P0-xx / GAP-P1-xx）`。
5. 推送前确认工作区无未预期的临时文件；`.workbuddy/` 为项目数据目录，不要删除。

## 11. 风险提示

- **平台不等价**：Android Service/Broadcast、ContentProvider、miuix/coui/mochi、Hutool、Firebase、ExoPlayer 在 HarmonyOS 无直接对应，需替代实现或标【免】。
- **上游规模**：参考项目约 55–60 万行 Kotlin、Room v137 / 约 60 实体 / 49 DAO、约 80 Repository / 60 UseCase；本项目 66 表 / 21 DAO / 4 Repository，粒度更粗，补齐时注意数据一致性。
- **不要把自建键误判为漏移植**：Privacy 5 键、Lab 6 键虽与上游零重合，但有消费方，属有意设计；补的是缺失能力，不是强行对齐 key。
