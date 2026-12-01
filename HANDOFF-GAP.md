# 参考项目功能差距 — 交接清单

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

### GAP-P0-02 阅读器动作体系与 Sheet 体系
- **目标**：补齐上游顶栏 11 + 共享 23 动作、长按二级菜单、可拖动排序、20+ 配置 Sheet、文本选择菜单。
- **参考证据**：`REF/app/src/main/java/io/legado/app/ui/book/read/ReadMenuActionDefs.kt`、`sheet/ReaderMoreActionsSheet.kt`、`ui/book/read/sheet/`（25+ 文件）
- **本项目现状**：`APP/entry/src/main/ets/pages/ReaderPage.ets` 仅 8 个 `TOOL_` 常量（BACK/TOC/TRANSLATE/BOOKMARK/SEARCH/FONT/READALOUD/MORE），更多菜单 3 入口。
- **交付物**：`ReaderActions` 动作注册表 + 配置 Sheet 组 + 文本选择菜单；`test/reader_actions_test.js`。
- **验收**：`assembleHap` 成功；单测覆盖动作注册/排序/长按分发；真机逐项点开至少 10 个动作并截图。
- **前置**：无。此项是后续 AI 阅读能力（UI-069）、进度同步（UI-092）的载体，**必须先做**。

### GAP-P0-03 标注 / 笔记写入链
- **目标**：接通 `book_marks` 表写入、划线/高亮/笔记落库、按段定位、书签角标导航、MarkingSheet。
- **参考证据**：`REF/.../ui/book/read/MarkingSheet.kt`、`MarkingDelegate.kt`、`BookmarkBadgeDelegate.kt`
- **本项目现状**：`APP/entry/src/main/ets/data/db/Schema.ets` 已建 `book_marks` 表，无 DAO、无写入链；书签独立可用。
- **交付物**：`data/dao/BookMarkDao.ets`、`viewmodel/MarkingViewModel.ets`、`pages/MarkingSheet.ets`、`test/marking_test.js`。
- **验收**：单测覆盖插入/查询/按段定位/删除；真机划线后退出重进仍在；导出深链可定位。
- **前置**：依赖 GAP-P0-02 的文本选择菜单入口。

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
| GAP-P2-01 | 修 6 处文档与代码不符 | 见 §7，**建议最先做**，否则后续盘点基于错误前提 |
| GAP-P2-02 | 清验证债 | 17 项 P0/P2 + 6 项 P3 仅过编译/单测，见 §8 |
| GAP-P2-03 | `Crypto.ets` 死代码 | 105 断言但全工程无 import；接到 JavaBridge 或删除 |
| GAP-P2-04 | 平台专属 UI 库 | miuix/coui/mochi 不适用，HarmonyOS 主题体系替代；文档标【免】即可 |
| GAP-P2-05 | ContentProvider | Android 专属，深链冷启动已部分替代 |
| GAP-P2-06 | 通用弹窗套件 | ColorPicker/TimePicker/Markdown/Photo/Wait/Code 无统一组件 |

---

## 7. 文档债明细（GAP-P2-01）

| # | 文档说法 | 代码事实 | 处理 |
|---|---|---|---|
| 1 | `docs/P2.6-js-engine-design.md` / `JsEngine.ets:1-36` 称走 ArkWeb + 同步 JavaScriptProxy、纯 ArkTS 不需要 NAPI | 生产链实际为 `rule/js/JsEvaluatorAdapter.ets` 纯 TS 解释器 + `entry/src/main/cpp/` NAPI 同步 HTTP；`JsEngine.ets` 无生产调用方 | 更新设计文档与 `HANDOFF.md §5.1` |
| 2 | `HANDOFF.md §6` 称系统 TTS 未实现 | `SystemTtsEngine.ets` 已实现，`HANDOFF-VERIFY.md §9.3` 真机通过 | 改为已实现 |
| 3 | `HANDOFF.md §6` 称 webView/webJs 书源未实现 | `HiddenWebViewHost.ets` + `WebViewFetcher.ets` 已接生产链 | 改为已实现、真机待验 |
| 4 | `HANDOFF.md §5.2` / `P4.1` 称一期滚动、不碰分页 | `ReaderPage.ets` 已实现 8 档翻页与仿真折页 | 更新分期说明 |
| 5 | `HANDOFF-PAGES §4.1` 称 `module.json5` 无 scheme、深链死链 | 已注册 `legado://`/`yuedu://`，`HANDOFF-VERIFY §8.4` 冷启动通过 | 改为部分实现 |
| 6 | `HANDOFF-PAGES §4.7` 头注释宣称部分开关存在 | `AiSettingsPage`/`BookSourcePage` 实际无该开关 | 以代码为准修注释 |

---

## 8. 验证债清单（GAP-P2-02）

**有代码未真机验证**：书源在线体检与拖拽排序、并发限流压测、云 TTS 密钥保留与恶意 ZIP 拒绝、AI 配置正例（无 API Key）、外文书翻译、漫画三项、规则页在线导入、WebDAV 连通/上传/拉取。

**缺前置无法验证**：AI 工具调用（无服务商）、段评气泡（无 `ruleReview` 源）、漫画视觉对比（无漫画书）、WebDAV 同步（无服务器）。

**测试覆盖但无用户链路**：`Crypto.ets`、`homepageModule` 实体、`SettingsLabPage` 自建键。

---

## 9. 环境与操作要点（复用）

### 构建与测试
```bash
cd /d/HarmonyOS/Workspace/legado-harmony
bash ./scripts/build.sh            # assembleHap，最终判据
cd test && bash run_ai_tests.sh    # AI 873 条
```
- 真编译判据是 `assembleHap`，自制 TS 检查器不能替代（历史上有“自制 0 错误、真编译 63 错误”）。
- 签名：JDK `D:/HarmonyOS/jdk-17.0.2`，`hap-sign-tool.jar` 在 DevEcoStudio/sdk/.../toolchains/lib，`sign-app localSign` 用 `xiaobai-debug.cer` + `com_hermes_legado.p7b` + `rebuilt.p12`（密码见历史验证记录，别名 xiaobai）。

### 真机
- 设备：`4DT0224C18033421`；`HDC=/d/HarmonyOS/command-line-tools/sdk/default/openharmony/toolchains/hdc.exe`；Git Bash 下需 `export MSYS_NO_PATHCONV=1`。
- 鸿蒙设备无 `getprop`，查属性用 `hdc shell param get const.product.model|const.product.software.version|const.ohos.apiversion`。
- `hdc install` 在 Git Bash 下必须用相对路径，绝对路径 `/d:/...` 会被拼成 `C:\...\D:/...`。
- 截图/dump 走 PowerShell 内联（`hdc` 在 Git Bash 下把 `/data/...` 当相对路径）；`uitest screenCap -p /data/local/tmp/x.png` 后 `hdc file recv`。
- `dumpLayout` 输出 JSON，用 `.workbuddy/verify/dump.js` 解析 `attributes.text/description`。
- 熄屏/亮屏：`uinput -K -d 18 -u 18`；亮屏后上滑 `uinput -T -m 630 2400 630 400 300`。
- 冻结判据：`hilog -x | grep -iE 'FROZEN_BY_SILENT|DOZE_BY_SILENT|freeze.*legado'`，关键看是否带 `ERR_HAS_CONTINUOUS_TASK`。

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
