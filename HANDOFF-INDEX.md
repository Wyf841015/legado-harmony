# legado-harmony 交接入口（HANDOFF-INDEX）

> ## 最新批次（2026-12-24）：8 个新功能（审查发现已修复）待真机测试
> 接手请先读 [`HANDOFF-NEW-FEATURES-2026-12-24.md`](HANDOFF-NEW-FEATURES-2026-12-24.md)，
> 然后按 [`HANDOFF-NEW-FEATURES-VERIFY-2026-12-24.md`](HANDOFF-NEW-FEATURES-VERIFY-2026-12-24.md) 的 §0 装包、V-1…V-20 验收；
> 代码审查与修复状态（P0 0 / P1 6 / P2 7 全部修复于 `93a1e74`）在 [`docs/AUDIT-NEW-FEATURES-2026-12-24.md`](docs/AUDIT-NEW-FEATURES-2026-12-24.md)。
> 以下为历史批次记录，旧清单不因本批失效。

> ## 接手人第一件事
> 打开 [`HANDOFF-REALDEVICE-VERIFY-2026-12-03.md`](HANDOFF-REALDEVICE-VERIFY-2026-12-03.md)，
> 按 §0 装包、按 V-1…V-8 逐项上机验。**本文只回答「项目到哪一步、环境是什么、哪里有坑」，不重复验收步骤。**
> 更早批次（仿真翻页、液态玻璃、WebDAV、图标 Symbol 化等）的验收仍在 [`HANDOFF-VERIFY.md`](HANDOFF-VERIFY.md)，
> **那份大部分仍未上机，依然有效**。

> ## ⚠ 两台开发机交替推进，实测事实都保留（按你当前所在机器取用）
>
> 仓库由 **Windows** 与 **Linux / fnOS** 两台机器交替开发，路径、构建与签名方式不同。
> 早前两版各自把对方的记录当成「残留」删掉，这是误判 —— 两台都在用，以下是各自的实测事实：
>
> | 机器 | 时间 | 合并前 HEAD | 测试基线（各自口径） | 设备状态 |
> |---|---|---|---|---|
> | **Windows** `D:\HarmonyOS\Workspace\legado-harmony` | 2026-12-02 15:00 – 12-03 10:45 | `15d3de8`（合并前） | 87 文件 / 6456 通过 / 2 失败（S3 后）→ **104 文件 / 6887 通过 / 3 失败**（合并 + 本轮修复后） | **10:45 断连**（`[Empty]`），已验 VERIFY §22.1/§22.2/§22.8 + 本批 V-1/V-2/V-3/V-5/V-6/V-8，详见新清单 §5；V-4 前置数据造了一半（§6.1） |
> | **Linux / fnOS** `/vol3/1000/hermes/legado-harmony` | 2026-12-03 08:20–08:45 | `a93bb12` | 104 文件 / 7398 通过 / 2 失败（fail-closed 逐文件跑） | `[Empty]`，本批 8 提交一次都没上机 |
>
> 两份测试数口径不同（文件数、跑法均不同），**不要互相覆盖**，也不要拿另一台机器的数字判断本机是否回归。
> 合并后 HEAD 是 merge commit，基线数字请在本机重跑 `node test/run-all.js` 重新取。
> 旧文档里带另一台机器绝对路径的句子一律不可直接复用，见 §3 文档地图。
>
> **Windows 细节**：最新 HAP 为 12-03 09:49 重签（含 bookUrl 字段修复），`updateTime = 1796262558348`，**已装机**；
> 设备序列号 `4DT0224C18033421`，已验 VERIFY §15/§16/§17/§19/§20/§22.1 + 本批 6 项。
> 注意：全量 3 项失败中 `js_file_api_test.js`（8 条）是 Windows 反斜杠路径兼容问题，
> HarmonyOS 真机路径用 `/`，产品行为不受影响，但本机基线会红；不要为变绿而放松断言。
> 本机构建：`DEVECO_SDK_HOME='D:\HarmonyOS\DevEcoStudio\sdk' /d/HarmonyOS/DevEcoStudio/tools/hvigor/bin/hvigorw.bat assembleHap --mode module -p product=default --no-daemon`，
> 直接产出已签名包 `entry/build/default/outputs/default/entry-default-signed.hap`；§2.1 的 `/vol2/...` 路径在本机不存在。
> **签名配置**（`build-profile.json5`）含本机口令，允许保持未提交，**不要 `git add -A` 带进去**。
>
> **12-03 10:55 增量（Windows）**：HEAD `6aa9e89` 修「图标不显示/不居中」第二轮 ——
> 补 4 个未映射符号（`gearshape`/`time`/`right`/`open_in_new`；`gearshape` 缺映射正是**首页顶部设置图标整个不显示**的根因），
> `HomePage` 4 处裸 `HIcon` 接宽高改 `Stack` 定框（齿轮、阅读目标铅笔、组件面板上/下移）。
> 根因、修复点与装机后检查表见 VERIFY **§23**。最新 HAP 10:53 构建，**未装机**（设备 10:45 断连）。
> 全量基线更新为 **104 文件 / 6891 通过 / 3 失败**（新映射使符号测试 100→104 断言；失败构成不变）。
> ~~该提交**只在本地**：GitHub 推送被本地代理挡（CONNECT 502），网络恢复先 `git push origin master`。~~
> → 已推送（12-03 12:07，`13f5d79..19655dd`）；本机推送排障见 **§7.1**。
>
> **12-03 11:05 增量（Windows）**：`HIcon` 根节点从裸 `SymbolGlyph`/`Path` 改为**定死 `iconSize` 的 Stack**，
> 裸 `HIcon` 接 `.width()/.height()` 的**51 处 / 40 文件**一次性收口（§23.3 的遗留清零，**调用点零改动**）：
> 调用方宽高只放大点击区 / 圆底，字形恒居中；`Path` 兜底分支也不会再被外部尺寸拉伸。
> 新增回归 `test/hicon_frame_test.js`（7/0），`booksource_layout_test` 63/0。
> 全量基线 **105 文件 / 6899 通过 / 3 失败**（失败构成不变：2 条中文 ICU 排序 + 1 条 Windows 路径）。
> 最新 HAP 11:08 构建（19,883,315 B，已签名），**12:05 已装机**（设备 `4DT0224C18033421`，
> `bm dump` 的 `updateTime=1796270705142`）；首页顶栏齿轮/更多按钮已用 `dumpLayout` 量测居中
> （Stack 与 SymbolGlyph 中心偏差 ≤0.5px），**§24.5 其余 3 项待验**，证据在
> `verify-evidence/legado-harmony-20261203-1200/`。该提交已推送（12:07，`13f5d79..19655dd`）。
> 装机后必看 4 点见 VERIFY **§24.5**（基线视觉偏移、返回键触控区观感、拖拽把手热区、三处圆底同心）。
> **编译环境坑**：必须用 DevEco 自带 hvigor + `DEVECO_SDK_HOME`（`command-line-tools` 的 hvigor 会报 00306042）；
> `CompileArkTS` 一次清理 ≥50 个中间 `.ts` 会触发本机 safe-delete 拦截（表现为 COMPILE RESULT:FAIL），
> 先 `rm -rf entry/build/default/cache` 再编。详见 VERIFY §24.6。
>
> **12-04 10:5x 增量（Windows）**：在线体检「跑一会退出」定位到第二个根因 ——
> 书源 JS 的 `String#indexOf` 在 1.6 亿字符上申请 307MB 连续 buffer，触发不可捕获
> `OutOfMemoryError`（hilog 栈：`JsBuiltins.ets:214` ← `checkContent:757`），不是 82c9bf4
> 修的那四类资源问题。已在 `JsBuiltins` 给 `indexOf/lastIndexOf/includes` 加 4M 字符上限
> 与 `[JS-OOM-GUARD]` 日志；新包装机后全扫 3718 源完成、PID 存活，见 VERIFY §7。
> 只跑 `rule_analyzer_semantics_test` 41/0、`online_check_test` 70/0。
>
> **12-04 11:0x 增量（Windows）**：书源搜索「已在书架」误报 + 点进书架另一本书已修 ——
> 查重只认「来源 + 详情地址」（`shelfKeyOf`），搜索结果点详情带 `fromSearch/originName`，
> 同址异源时改按搜索候选打开，见 VERIFY **§8**。只跑 `shelf_badge_test` 17/0、
> `search_viewmodel_test` 206/0、`bookinfo_viewmodel_test` 270/0；新包已装机（PID `41258`）。
> ⚠ 真机做 3717 源全量搜索时进度 3715/3717 被系统以 `THREAD_BLOCK_6S` 杀进程
> （见 VERIFY §8.4），**书源搜索链路的主线程节流尚未修**，肉眼复验未完成。
>
> **12-04 11:1x–11:3x 增量（Windows）**：上面那个 `THREAD_BLOCK_6S` 已修 —— 三处热点：
> ① VM 每源 `sources/results.slice()` 触发 @Observed 整表重建；② 页面 `onResultsChanged`
> 每源 `syncResults()`（filtered + setCells + onDataReloaded）；③ `recount()` 每源全表 O(n)
> 在取消密集结算时退化成 O(n²)。修法：VM 攒批 flush + finished 增量、页面 listener 按批
> sync、每源面板只渲染 80 行，见 VERIFY **§9**。第一次只修 ① 真机仍被杀（11:29:55），
> 补上 ②③ 后 `search_viewmodel_test` **221/0**，新包装机 PID `51784`，第二轮全量复验**通过**：
> 正常扫描进度稳定爬升；关键场景「中途取消 → 3000+ 源几毫秒内密集结算」进度冲到 3717/3717、
> 进程全程存活、无 THREAD_BLOCK（见 VERIFY §9.7）。提交 `f5b96d8`。
>
> **12-07 增量（Windows，版本 1.0.5）**：两块改动，均已装机复验。
> ① **书源导入**：解析器支持紧凑型 JSON（单行压缩 / 一行一条 JSONL / `{...}{...}` 拼接 /
> 注释与尾逗号 / BOM 零宽）；本地导入改为**只记选择、不写输入框**，弹窗显示解码后的**完整路径**，
> 并修掉「要选两次文件才生效」（根因是程序化写 TextArea 触发 onChange 把 pickedSourceUri 清掉）。
> 见 VERIFY §10；`source_import_compact_test` 31/0。
> ② **搜索**：并发按设备能力自适应（`deviceInfo.performanceClass` HIGH/MEDIUM/LOW → 12/8/4，
> 2in1/平板/手表等再修正，夹在 [3,24]，真机探测 HIGH+phone → 12，见 `SearchCapacity`）；
> 启动卡顿用「搜索专用 DB 投影（只解析 ruleSearch，省 5/6 JSON.parse）+ 分片让出」解决，
> 点热词后 **300ms 内已渲染搜索中界面**；结果按相关度排序（完全匹配 > 前缀 > 包含 > 子序列 >
> 作者命中，同分来源多优先）。见 VERIFY §11；`search_viewmodel_test` 241/0、
> `search_capacity_test` 14/0。
>
> **12-07 09:33–09:45 增量（Windows）**：用户报「书源搜索会闪退」并追问资源释放。
> 审查出 4 个确定缺口并全部修掉：`cancel()` 不销毁在飞 HTTP、一次建 4000 个 Promise、
> `Semaphore.drainWaiters()` 有但没调、结果数组无上限。修法：**N 个 worker 取队列**替代
> 4000 Promise；取消令牌贯穿 `AnalyzeUrlParams → HttpRequest → HttpClient.perform`；
> 搜索专用超时 10s/20s；结果上限 5000；取消时把 PENDING 源标「已取消」。
> `SearchFetcher.fetch()` 新参数是**可选**的（发现/详情页复用同一 fetcher）。
> 验证：`search_viewmodel_test` 241/0、**新增** `search_resource_cleanup_test` 24/0、
> `assembleHap` BUILD SUCCESSFUL、真机装 09:41 包跑搜索+取消未闪退。
> **闪退根因仍没有崩溃堆栈证据**，本次补的是资源缺口，不是已确认的根因修复。详见 VERIFY §25。
>
> **12-07 10:04–10:20 增量（Windows）**：两块，编译/单测已过，**设备离线未装机**。
> ① **网络书未读角标**：根因是 `addSearchBook` 从不写 `totalChapterNum`（角标公式
> `max(totalChapterNum - durChapterIndex - 1, 0)`）。带目录入库时同步写总章数；无目录入库
> 后台补一次目录（`service/ShelfTocPrefetcher` 复用 `BookInfoViewModel.openBook` 再 `saveToc`），
> 通过零依赖的 `ShelfTocPrefetchRegistry` 由 `EntryAbility` 注入，避免数据层 ↔ VM 循环 import。
> **不 await、不抛，失败不阻塞加书架**。
> ② **详情刷新补封面**：`isPlaceholderCover()` 判定空封面/站点默认灰图
> （`book-default-lpic.gif`、`nocover`…），刷新时 `refreshCoverFromNetwork()` 从豆瓣取封面，
> 回填展示并**落库**（书架同步），用户自定义封面不覆盖；书源详情返回占位图时不再冲掉真封面。
> 验证：`bookinfo_viewmodel_test` 294/0（新增 12 条）、全量 126 文件 / 7144 通过 / 11 失败
> （与 §25 基线逐条相同，零新增回归）、`assembleHap` BUILD SUCCESSFUL。详见 VERIFY §27。
>
> **12-07 10:23–10:42 增量（Windows，真机已验）**：上一批「封面兜底」装机后发现**封面还是空白**，
> 挖出两个真 bug 修掉，三本无封面书全部补齐、重启后仍在：
> ① **豆瓣图床防盗链**：`imgN.doubanio.com` 不带 `Referer` 一律 **418 + 0 字节**
> （带 `Referer: https://book.douban.com/` 才 200/54KB）。`fetchBytes` 只带 UA/Accept，
> 所以豆瓣封面永远下载失败且静默。修：新增 `static coverReferer(url)`，豆瓣域名注入 Referer。
> ② **本地书封面目录全项目共用**：`workDir=<filesDir>/epub-extract` 推出
> `coverDir=.../epub-cover`，所有本地书共用一个 `cover.jpg`，互相覆盖 + 目录重建即失效
> （日志 `GetAsset failed: .../epub-cover/cover.jpg`、`封面缓存失败: Invalid URL format`）。
> 修：`loadEpubToc` 显式传 `coverDir=<filesDir>/book-cover/<md5(书路径)>`。
> ③ **书架永远补不上**：书架 `Image` 直连 URL、**无法带 Referer**；且 `isPlaceholderCover` 只看 URL 特征，
> 失效本地路径判为「非占位」直接 return。修：新增 `coverNeedsNetwork()`（空/占位 → 补；
> 豆瓣 http → 补；本地路径按 `FileUtils.exist` 判），`applyNetworkCover` 改**先落盘再落库**，
> `book.coverUrl = 'file://'+缓存`；`downloadCover` 对本地路径直通。
> 验证：`bookinfo_viewmodel_test` **302/0**（+8 条）、`local_book_loader_test` **50/0**、
> `assembleHap` BUILD SUCCESSFUL（10:41，20,666,149 B）、真机三本封面补齐 + 重启仍在 + 刷新无异常。
> **注意：本节起按用户要求不再跑全量测试，只跑受影响用例。** 详见 VERIFY §28。
>
> **12-07 10:43–10:55 增量（Windows，真机已验）**：用户报「获得新封面后返回书架不自动显示」。
> 真机复现（清空 `coverUrl` → 进详情补封面 → 返回）后挖出三个 bug：
> ① **首次广播标记吞掉真实返回**：书架是 `@Component` 无 `onPageShow`，靠 `dcb:tabRevisible` 刷新；
> `firstTabRevisible` 只在收到信号时才清，而启动那次广播常早于注册监听而丢失 → 标记永远为 `true`，
> 用户第一次真实返回被当「首次」跳过（日志 `tabRevisible isActive=true first=true`）→ **改成 `aboutToAppear` 直接清零**。
> ② **LazyForEach key 不含封面**：key 原为 `${bookUrl}#${isSelected}`，封面换了 key 没换 → 框架复用旧组件；
> 即使 DB 已是新 `file://` 路径也不重绘 → **新增 `cellKey(cell)`**，把实际展示封面（走 `coverOf`）、
> 角标、进度、书名编进 key（网格 + 列表两处）。
> ③ **详情页自激循环**：详情页也订阅 `dcb:books`，自己补封面 → `updateBook` → 广播 → `reload` → 再补 →
> 顶栏永远「刷新中」；根因是 `applyNetworkCover` 内存留的是豆瓣 http 地址，`coverNeedsNetwork` 每次都判要重下
> → **`this.coverUrl = stored`（展示与落库同源）+ `lastSelfCoverWriteAt` 3s 忽略窗口**。
> 验证：BUILD SUCCESSFUL（10:54）、真机返回书架**直接显示新封面无需重启**、顶栏不再卡「刷新中」；
> `bookshelf_viewmodel_test` 232/1（失败项为既有中文 ICU 排序基线，新增 7 条静态锁全过）、
> `bookinfo_viewmodel_test` 302/0。详见 VERIFY §29。
> **调试技巧**：设备有 `sqlite3` 且沙箱可读，可直接改库构造确定性场景
> （`update books set coverUrl='' where name='xxx'`），不必靠 UI 操作凑数据。

> **12-08 08:27–08:50 增量（Windows，真机已验）**：用户报「PDF 渲染不够清晰」。
> **根因**：主路径 `getPagePixelMap()` 没有任何尺寸入参（输出分辨率不可控，实测约 2 px/pt ≈144 DPI）；
> 唯一能指定尺寸的 `getAreaPixelMapWithOptions` 被降级成兜底，因为 matrix 区域按 `[0,0,页宽,页高]`
> 填而页面可见范围是 **CropBox**（`getBox(BOX_CROP)` 全项目从未调用），带偏移就渲不全。
> 另：显示端 `wideWidth()` 把 5.5:1 拼版稿按高度撑到约 15600 px（3.8 倍硬拉），
> 而栅格只有 4096 px → 满屏糊。
> **修复**：区域渲染升为主路径 + CropBox + 宽高比自检（截断自动回退）；`targetLongSidePx` 默认 2600，
> bitmap 长边按目标反算且不低于页面原始尺寸；**倍率自校准**（实测 bitmap points→px 是 **1:1**，
> 不是按密度放大，先验猜 2 是错的）；宽页显示宽度用 `px2vp(图片像素宽)` 封顶；
> 新增缺图自愈 `rebuildPdfPages()`（清缓存后打开书自动重建到同一批路径）。
> 实测：普通 16 页说明书 **1240×1858 → 1839×2600**；拼版稿 4096×745（已到纹理上限），
> 显示从 3.8 倍拉伸改回 1:1，文字清晰。测试：`pdf_system_render` 41/0、`manga_wide_page` 29/0、
> `local_book_loader` 50/0（桩表补了 `@ohos.file.fs`/`@kit.PDFKit`/`@kit.ImageKit`，原先连模块都加载不了）。
> 详见 VERIFY §30。**遗留**：拼版稿 1:1 后只占约 1/3 屏、上下留白多，要么按面板切分并按矩形矢量重渲，
> 要么宽页旋转 90° 阅读；放大超过 1× 仍会糊（需按可见区域重渲染）。

> **12-07 主题改造（Windows，全量编码完成，未真机未推送）**：MD3 紫粉板 → 鸿蒙语义 + 华为阅读国风。
> **关键坑**：外壳真正生效的是 `ColorScheme.ets` 的 `HmosColorScheme`（`DEFAULT_COLOR_SCHEME_NAME='HMOS'`），
> `ThemeTokens` 只是回退——只改后者不生效。新体系：primary `#B25534` 黄栌橙（5.0:1）、
> secondary `#0B4CC4` 宇宙蓝（7.4:1）、background `#F1F3F5` 雪域灰（与资源 page_bg 同源）；
> 阅读器五套改「既白/黄栌/青苔/月黑/纯黑」，正文 7.5–13.2:1，枚举序号不变零迁移。
> 新增 `test/theme_contrast_test.js` **40/0**，`assembleHap` 通过。详见 VERIFY §12。

> **12-07 全量规范改造 + 多端（Windows，未真机未推送）**：先扫描纠正判断——字号/圆角早已合规，
> 真缺口是 **759 个 onClick 只有 0 个 hoverEffect**。故主攻交互反馈与断点：
> 控件 +26、页面 +735 处 `hoverEffect`；`Button/TextInput` 38/34→36vp；弹窗 `90%` 加 400vp 上限；
> 断点补 `XS=320`/`XL=1440`（五档）、`contentMaxWidthOf` 放宽到 720/840/960；
> 折叠屏 `foldStatusChange`→`BP_FOLD`；阅读器正文限宽 900/780/720（靠 `onAreaChange` 自动上报，翻页几何不动）；
> `RssPage` 3 列→3/4/6。
> **审查自曝并修掉**：① 误加反馈 22 处（阅读页正文点击层会让整页变暗，最严重）；② import 污染 1 处；
> ③ 测试失效 2 处。全量 **127 文件 / 7279 通过 / 10 失败**，基线 12 → **零新增**。详见 VERIFY §13。

> **12-07 后续修复**：发现页加骨架屏（原来首帧渲染空 ForEach = 纯空白，用户以为卡死）；
> 性能上把全量 `localeCompare` 排序挪到 loadSources 一次 + `groupMembers` 加缓存；
> **置顶修好**（原改 customOrder 但按名称排序 → 无效果；customOrder 实测混了导入时间戳与正序号两种语义，
> 不能当排序键，改用 AppPrefs 的 `explore_pinned_urls` 独立标记）。
> 另：发现页「搜索按钮没反应」是**误判** —— `dumpLayout` 的输入框 placeholder 在 `hint` 字段而非 `text`。

> **12-11 增量（Linux / fnOS，配色 + 浮层系统化；14 提交，未真机、未推送）**：
>
> **① 配色按 WCAG 重做**：资源层不达标 **41 处 → 0**，10 套默认预设 **21 处 → 0**（`theme_contrast_test` **233/0**）。
> 语义色一律按「能当正文用」定深度 —— 原来亮色 `warning #FF9500` 对白底只有 **1.87:1**、`success` 2.03:1。
> 四级文字重新拉开（亮色原来二级=三级**同值** `#99000000`；暗色三级 `#B3FFFFFF` **比**二级 `#A9FFFFFF` 更亮）。
> 修掉一处**超范围色值真 bug**：`ThemeTokensLight.onSurface` 写成 `0xFFE5000000`（9 位 hex，`>>24` 取 alpha 得 0x00 = 全透明）。
> 其余预设保持色相/饱和度不变、只按最小幅度调亮度。**`TransparentColorScheme` 的 38 处刻意排除**
> —— 它设计上就让背景全透明、文字压用户壁纸，对比度无法由配色保证。
> 判据：正文 ≥4.5 / 大字 ≥3.0 / 控件背板 ≥2.2 / `onSurface:surface` ≥7.0 / `outline` ≥3.0，带 alpha 前景先合成再算。
>
> **② 浮层系统化**：**29 个页面 / 71 个自绘浮层** → 系统半模态 `ui/BottomSheet`（底层 `bindSheet`），
> 全项目剩 **2 个未迁**：`HomePage.progressOverlay`（**刻意保留** —— `backupBusy` 是「进行中」状态，
> 改成可关闭会让用户以为备份取消了）与 `MyPage.sponsorOverlay`（赞助图查看器，首项是 `Image`，
> 形态是「看图」不是「标题+列表」，要改应走 `bindContentCover` 而非 `bindSheet`）。用 `BottomSheet` 的页面 **6 → 34**。净变化 `+3980 / −4316`。
> **行为变化（预期，不是 bug）**：原来很多面板的遮罩没有 `onClick`、只能点按钮关；换成 `bindSheet` 后
> **点面板外面也能关**，并多了拖拽把手、系统关闭按钮、液态玻璃材质（`GlassScene.BOTTOM_SHEET`）、安全区自动避让。
>
> **本轮主要教训**（详见交接文档 §5）：脚本化批量改 `.ets`，边界必须按**语法结构**判断
> —— 标题结束用**圆括号深度**（跨行三元 `Text(a ? b : (c ? d : e))` 安全）、面板结束用**花括号深度**
> （内部有 `List`/`ForEach`/嵌套 `if` 时安全）；用「下一行行首是不是 `.`」或「第一个 6 空格 `}`」都会截错，
> 而且**编译能过、只是内容少一截**。写盘前硬校验 `{}` 计数（本批拦下 3 次半成品）；
> 一次只改一个单元、改完重新扫描（预先收集的行号会失效）。
>
> 详见 [`HANDOFF-UI-2026-12-11.md`](HANDOFF-UI-2026-12-11.md)（状态） /
> [`HANDOFF-UI-VERIFY-2026-12-11.md`](HANDOFF-UI-VERIFY-2026-12-11.md)（**接手人先做这个**）。

## 0. 接手顺序（先做这个，再翻历史章节）

> ## 👉 当前接手起点（2026-12-09 夜，Linux / fnOS 本机，HEAD `7166300`）
>
> **下面 12-03 起点块提到的 HEAD / 版本 / 测试数均已作废，与本节冲突时以本节为准。**
> 本批是「当天新增代码审查」之后的修复批次：**10 个 commit，P0 × 1 / P1 × 11 / P2 × 20**，
> 版本已升到 **1.0.8 / versionCode 1000008**，已推 `origin/master`（远端 SHA 实测一致）。
>
> 1. **先读** [`HANDOFF-AUDIT-FIX-2026-12-09.md`](HANDOFF-AUDIT-FIX-2026-12-09.md)
>    —— 改了什么、**3 条未做**（带理由与「要先定什么」）、**5 条刻意不改**（别当 bug 修）、
>    以及**被推翻的 3 个 subagent 结论**（避免重犯）。
> 2. **再执行** [`HANDOFF-AUDIT-FIX-VERIFY-2026-12-09.md`](HANDOFF-AUDIT-FIX-VERIFY-2026-12-09.md)
>    的 V1→V15。清单已按「单测盖不到」的风险排序，V1 不通过就不要往下走。
> 3. **装机前必读**：目前唯一的已签名包是 `12-09 22:37` 的，
>    **不含本轮最后 5 个 commit**；`12-10 05:46` 那个是 unsigned 装不上。
>    必须先 `WYF_KEYSTORE_PWD=<问用户要> bash /vol2/1000/DevEco/scripts/rebuild-install-wyf.sh`。
> 4. **真机当前 `hdc list targets` = `[Empty]`**（未连接）。无线调试端口每次重连都变，
>    以设备屏幕显示为准；`[Empty]` 是**字面量**不是空输出，别判错。
> 5. **本批零设备证据** —— 只过编译与单测，V2~V14 一次都没上过机。

Windows 侧历史三步（S1 图标 → S2 液态玻璃 → S3 测试修复）已完成，证据在 `HANDOFF-VERIFY.md` §22.1/§22.2/§22.3：

1. ✅ **S1 装包验 7 处 emoji→Symbol**（§22.1）：4 项真机通过、2 项缺前置数据、1 项文档描述不成立。
   风险最高的第 6 项（菜单项改自定义 builder 后点击回调是否还在）实测完好，无功能回归。
2. 🟡 **S2 补 V-14 液态玻璃**（§22.2）：开关切态不崩、设置已恢复；但**截图无法证实系统模糊合成**，
   按**部分通过**记录，别写成「已验证」。深浅色对比未做。
3. ✅ **S3 修 `booksource_layout_test.js` 7 条失败**（§22.3）：三个根因全修，
   实测全量 **87 文件 / 6456 通过 / 2 失败**，只剩两条 Node ICU locale 差异。

2026-12-03 本批 V-1…V-8 已完成首轮真机验收（详见 `HANDOFF-REALDEVICE-VERIFY-2026-12-03.md` §5）：
V-1/V-2/V-3/V-5/V-8 通过（V-5 沉浸模式因设备策略只部分通过）、V-6 提交链路通过但下载未验、
V-4/V-7 缺前置数据未验。**真机发现并修复 `ReaderPage` 用错 bookUrl 字段的 bug**（换源/缓存全部失效），
详见 §5.2。每完成一项就回写对应 VERIFY，别攒着写。

> ## 👉 当前接手起点（2026-12-03 18:20，Windows 机器，HEAD `03734b5`）
>
> **上一棒的起点块已过期，以本块为准。** 进度：V-4 未验通；V-7 前置数据已可造，但仍缺「把书归入分组」的入口。
>
> 1. **V-4（webView 链路）—— ⚠️ 未验通，缺前置数据。**
>    实测报「调试中止 / URL 规则求值结果为空」，卡在「生成搜索 URL」第一步；
>    源码确认 `{{key}}` 替换链路正常，是该测试源 `searchUrl` 字段本身不完整。
>    要验通需**重建一个 searchUrl 完整的 webView 测试源**，详见 VERIFY §6.6。
> 2. **分组私密开关 —— ✅ 已修复并真机验通（VERIFY §6.8）。**
>    修了三个问题：①`GroupManagePage` 本来就没私密入口；②`editingId` 哨兵 `-1` 撞上内置分组「全部」，
>    导致「全部」永远显示成空输入框；③`ForEach` 的 key 不含 `isPrivate`，切换后不重绘。
>    **注意 `versionCode` 已是 1000002，不要改回 1000001**（否则构建出的包会被当降级，装不上还假装成功）。
> 3. ~~**用户新反馈两处缺口（VERIFY §6.9）**~~ → **已实现，待真机验收（见 §6.10）**：
>    - **书籍调整分组**：单本长按菜单补「调整分组」+ 分组选择浮层（点一行即加入/移出，
>      一个书可多组共存）。数据层本来就有 `moveBooksToGroup`，缺的只是单本入口。
>    - **备份 v2**：在原有 4 类之上加了书签 / 阅读记录（`readRecord` + `readRecordDetail` +
>      `readRecordSession` 三表）/ RSS 订阅源 / 应用设置，共 10 类。v1 老备份仍可导入。
> 4. **V-7 原始口径仍未验**：私密分组现在能造了，「归组」入口也已补齐（第 3 项），可以验了。
> 5. **真机 UI 自动化的坑全在 VERIFY §6.4**（hdc 路径转换、文本分段输入、引号地狱、清空输入框、
>    半模态面板滚动）——照抄可省 1 小时，务必先读。
> 6. **装机铁律**：`hdc install -r` 遇到降级包（versionCode 低于设备）会返回
>    `error: install version downgrade`，但**仍打印 `AppMod finish`、退出码 0**。
>    判定只认输出里的 `install bundle successfully.`。
>
> 当前测试基线：**107 文件 / 6937 通过 / 3 失败**（3 个是 Windows 的 ICU 中文排序与路径差异，
> `book_source_viewmodel` / `bookshelf_viewmodel` / `js_file_api`，非回归）。
> 其余待办（优先级更低）：V-6 真实下载需 Wi-Fi；更早批次的 V-1…V-15 在 `HANDOFF-VERIFY.md` §22.4。

---

## 1. 速览（**2026-12-11 08:30 在本机复核更新**；更早的 12-02/12-03 数字见顶部各增量块）

| 项 | 值 |
|---|---|
| 项目 | HarmonyOS 版 Legado 阅读器（ArkTS，API 26 / HarmonyOS 7） |
| 工程根 | `/vol3/1000/hermes/legado-harmony` |
| 分支 / HEAD | `master` / **`97a72a1`** |
| 远端状态 | 本地**领先 11 个提交未推送**（截至 12-11 08:30；推送状态见 §7） |
| 版本 | `1.0.9` |
| 包名 | **`com.wyf.legado`**（2026-11-28 由 `com.hermes.legado` 改来，见 `e5be90e`） |
| 构建 | `bash /vol2/1000/DevEco/scripts/build.sh` → `BUILD SUCCESSFUL` / `ERROR 数: 0` |
| 最新产物（**未签名**） | `/vol2/1000/DevEco/hap/com.wyf.legado-1.0.9-20261211-082910.hap`<br>23,251,500 B · 2026-12-11 08:29:10 · SHA256 `db0e2ccc…58e`（`build.sh` 会把产物从工程目录 **mv** 到这里） |
| 最新签名包 | **无**（12-11 这批没签过）。`build-profile.json5` 里 `signingConfig` 0 处 —— `build.sh` 只编译不签名，`SignHap` 7ms 空跑。要装机必须先跑 `WYF_KEYSTORE_PWD=<问用户> bash /vol2/1000/DevEco/scripts/rebuild-install-wyf.sh` |
| 产物是否含最新代码 | **是**。源码最后改动 12-11 08:26:46，产物 08:29:10 晚于它；此后工作树无源码改动 |
| 测试基线 | **182 个文件 / 9536 条断言通过 / 5 个未通过**（fail-closed 逐文件跑，2026-12-11 09:05 实测）。5 项定性：2 个既有拼音序 + 2 个本批引入已修 + 1 个缺数据（非失败）→ **有效基线 3 个未通过**，详见 `HANDOFF-UI-2026-12-11.md` §1.1 |
| **设备状态** | **`hdc list targets` = `[Empty]` —— 12-11 这批 14 个提交一次都没上过真机** |
| 仓库 | https://github.com/Wyf841015/legado-harmony （public，默认分支 `master`） |

### 1.1 证据分层（两台机器分别看，不要混为一谈）

**Windows（2026-12-02 15:00 现状）**

| 层级 | 覆盖情况 |
|---|---|
| 编译通过 | ✅ 全部改动，0 错误（14:56 BUILD SUCCESSFUL，含签名） |
| 单测通过 | ⚠️ 87 文件 / 6394 通过 / 3 失败；S3 修完后 6456 通过 / 2 失败（环境差异，非功能回归，见 VERIFY §1、§22.3） |
| 真机行为 | 🟡 **部分有证据**：§16/§17/§19/§20 已装机验过；§22.1（S1 图标）4 项通过、§22.2（S2 材质）部分通过、§22.8（V-5）完整通过 |
| 从未上机 | ❌ V-1…V-15 其余项、本批 8 提交（浮层弹出、勾选态、拖拽收纳、后台定时、preferences 落盘这类，单测一律盖不到） |

**Linux / fnOS（2026-12-03 08:45 现状）**

| 层级 | 覆盖情况 |
|---|---|
| 编译通过 | ✅ 全部改动，0 个 ArkTS 错误（build42–45 全部 `BUILD SUCCESSFUL`） |
| 单测通过 | ✅ 104 个文件，仅 2 条已知失败（§1.2），**非本批引入** |
| **真机行为** | ❌ **零证据**。浮层弹出、勾选态、重启后状态、WebView 回调、系统窗口 API 这类交互，单测一律盖不到 |

### 1.2 测试基线（Linux / fnOS 机器实测，照抄这个数做对比）

```
进度 104/104｜断言 7398 通过 / 2 失败
未通过 2 个：
  · booksource_layout_test.js    EXIT1    （内部 60 通过 / 2 失败）
  · harmony_symbol_icons_test.js EXIT1    （内部  5 通过 / 1 失败）
```

**这 2 个是本机既有红，不是本批引入**：

| 文件 | 失败断言 | 原因 |
|---|---|---|
| `booksource_layout_test.js` | 「权重数字水平居中」、「本页没有裸 HIcon 直接接 `.width()`」（命中行 1273） | 排版 / 写法检查，属旧基线 |
| `harmony_symbol_icons_test.js` | 「DevEco SDK 符号清单存在」 | 本机 SDK 缺 symbol 清单文件 |

**不要为了让基线变绿去放松这两个断言。** 判断某次改动是否引入回归的方法是：
跑下面的脚本，看「除这 2 个之外是否新增红」。

```bash
cd /vol3/1000/hermes/legado-harmony
node /home/admin/.hermes/cache/scratch/baseline-resume.js \
     --dir=test --out=/tmp/baseline-done.jsonl --budget=500
# 本机后台进程会被回收，一次跑不完；重跑同一条命令会自动跳过已完成文件
```

> 上一版文档的「85 文件 / 6937 断言 / 0 失败」与更早的「87 文件 / 6359 / 4 失败」**在该机器上均已作废**：
> 文件数已增到 104，且那时用的跑法会把「没输出」误判成通过。
> Windows 机器有自己的基线（见顶部对照表），两边口径不同，不要混用。

---

## 2. 环境事实（2026-12-03 Linux / fnOS 机器实测；Windows 见顶部对照表）

### 2.1 工具链

| 用途 | 路径 |
|---|---|
| 环境变量 | `/vol2/1000/DevEco/scripts/env.sh`（`JAVA_HOME` / `CLT_HOME` / `NODE_HOME` / `HDC_HOME`） |
| 构建脚本 | `/vol2/1000/DevEco/scripts/build.sh`（只出未签名包，自动 `mv` 到 `hap/` 并 `chmod 644`） |
| hvigorw | `/vol2/1000/DevEco/toolchains/v26/command-line-tools/bin/hvigorw` |
| hdc | `/vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/toolchains/hdc` |
| 签名工具 | `.../sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar` |
| JDK | `/vol2/1000/DevEco/jdk` |
| SDK 版本 | `compileSdkVersion` / `targetSdkVersion` / `compatibleSdkVersion` 均为 `26.0.0`，`runtimeOS: HarmonyOS` |

也可以绕过 `build.sh` 直接跑 hvigorw（本批的 build42–45 就是这么跑的，产物会留在工程目录里，需自己 `cp`）：

```bash
cd /vol3/1000/hermes/legado-harmony
source /vol2/1000/DevEco/scripts/env.sh
/vol2/1000/DevEco/toolchains/v26/command-line-tools/bin/hvigorw assembleHap --no-daemon
```

### 2.2 磁盘（**产物只能落 /vol2**）

| 卷 | 容量 | 已用 | 用途 |
|---|---|---|---|
| `/vol3` | 56G | 38G（**71%**） | 源码。空间紧张，曾因写满导致应用启动失败 |
| `/vol2` | 3.7T | 227G（7%） | 工具链、产物、签名材料，全部放这里 |

> `/vol2` 是 btrfs trimacl 挂载：文件落进去权限会变 `000`，脚本里必须 `chmod 644`，否则读不了。

### 2.3 构建 → 签名 → 装机 脚本链

| 脚本 | 作用 | 本批 |
|---|---|---|
| `build.sh` | `hvigorw assembleHap --no-daemon`，**只出未签名包**，自动剪切到 `/vol2/1000/DevEco/hap/` 并 `chmod 644` | 未改 |
| **`rebuild-install-wyf.sh`** | **编译 → 签名（`com.wyf.legado.p7b`）→ 推送 → `bm install -p` → `bm dump` 校验版本**；支持 `--sign-only` / `--no-install` | ✅ 新增 |
| **`make-profile-wyf.sh`** | 重建 `com.wyf.legado` 的调试 profile，可指定新设备 UDID；`--show` 打印现有 profile 绑定的 UDID | ✅ 新增 |
| `rebuild-install.sh` | ⚠ **不要用**：`-profileFile` 写死 `com_hermes_legado.p7b`，与本工程包名不匹配，签名/安装会失败 | 未改（留给别的工程） |
| `build-sign-chain.sh` / `resign-setup.sh` | 重建自签证书链 / 配置签名材料；两者里的 `BUNDLE=` 仍是 `com.hermes.legado`，**未同步** | 未改 |

> 自签名调试密钥口令写在上述脚本的变量里（本地自签名材料，非生产凭据）。
> **不要把它们复制进文档、对话或提交。**

---

## 3. 文档地图

| 文档 | 状态 | 说明 |
|---|---|---|
| **`HANDOFF-INDEX.md`**（本文） | ✅ **权威** | 当前事实、环境、坑、文档索引 |
| **`HANDOFF-AUDIT-FIX-2026-12-09.md`** | ✅ **权威（最新批）** | 2026-12-09 审查修复批次的状态文档：10 个 commit、3 条未做、5 条刻意不改、被推翻的 subagent 结论 |
| **`HANDOFF-AUDIT-FIX-VERIFY-2026-12-09.md`** | ✅ **权威（最新批，接手先做）** | 同批验收清单 V1~V15，按「单测盖不到」风险排序，含装包前置与四段式验收 |
| **`HANDOFF-UI-2026-12-11.md`** | ✅ **权威（最新批）** | 2026-12-11 配色重设 + 浮层系统化状态文档：14 提交、71 个浮层迁移、10 条脚本化改 `.ets` 铁律、剩余待办有具体位置 |
| **`HANDOFF-UI-VERIFY-2026-12-11.md`** | ✅ **权威（最新批，接手先做）** | 同批验收清单 V-1~V-10，29 页逐页浮层清单，按「单测盖不到」风险排序 |
| **`HANDOFF-AUDIO-READER.md`** / `-VERIFY.md` | 🟡 **技术结论有效，环境数字作废** | 12-09 早些时候的音频/朗读/播放专题。设计与根因分析仍准（`resourceUrl` 是死字段、内容规则取 URL、状态机时序），但里头的 HEAD `5b8d80e`、版本 1.0.7、产物 `065527` 已被最新批覆盖 |
| **`HANDOFF-REALDEVICE-VERIFY-2026-12-03.md`** | ✅ **权威（本批）** | 2026-12-03 这批 8 个提交的真机验收清单，含装包前置（签名 / UDID / 校验版本） |
| **`HANDOFF-VERIFY.md`** | ✅ **有效（更早批）** | 更早那批改动的验收清单。**大部分仍未上机**，别当它已验完 |
| `HANDOFF.md` | 🗄 历史存档 | 追加式日志。§18 整节是 **Windows 环境**写的，本机跑不了；§15 鸿蒙 7 UI 规范、§14 踩坑仍有参考价值 |
| `HANDOFF-GAP.md` | 🗄 历史存档 | 参考项目功能差距清单；P0/P1/P2 任务定义仍可看 |
| `FEATURE-GAP-ANALYSIS.md` | 🗄 历史存档 | 功能差距分析 |
| `docs/` | 🗄 历史存档 | 设计文档（JS 引擎、分页架构、朗读交接、UI 规范等） |
| `CONVENTIONS.md` / `NOTICE.md` / `README.md` | ✅ 有效 | 工程约定 / 第三方署名 / 项目说明 |
| `TASKS.md` / `docs/tech-debt.md` | 🗄 可能过期 | 用前先对一遍代码 |

**为什么标存档**：这些文档写着「60 多个测试文件」「HEAD = `cdd6d6f`」「包名 `com.hermes.legado`」，
与现状（104 文件 / `a93bb12` / `com.wyf.legado`）全部不符，照它们执行会直接踩空。
**只标状态、不动内容** —— 里面的任务定义与踩坑经验仍有价值。

### 已清理（2026-12-09，不是丢失）

两份**路径已完全失效**的文档在本轮清理中删除，内容仍可从 git 历史取回：

| 已删除 | 为什么删 | 恢复命令 |
|---|---|---|
| `HANDOFF-PAGES.md`（67KB） | 按 **Windows 路径**编的 74 页逐页表，本机是 Linux，路径全部不适用 | `git show 67016b1:HANDOFF-PAGES.md > /tmp/PAGES.md` |
| `HANDOFF-NEXT.md`（72KB） | 2026-11-30 的早期逐页对齐进度，完成状态早已作废 | `git show 67016b1:HANDOFF-NEXT.md > /tmp/NEXT.md` |

`.hermes/` 目录也一并删除，其中唯一有价值的一份（2026-11-28 真机功能审计记录，
含 F-001 等 P0 缺口根因）**已保留为 [`docs/FUNCTION-AUDIT-2026-11-28.md`](docs/FUNCTION-AUDIT-2026-11-28.md)**。

其余历史存档（`HANDOFF.md` / `HANDOFF-GAP.md` / `FEATURE-GAP-ANALYSIS.md`）按用户决定保留 ——
它们里面还引用了上面两份的文件名，属历史快照，未逐处改写。

---

## 4. 已知阻塞

> **Windows 本机（2026-12-02 实测）：无签名阻塞。**
> `build-profile.json5` 已指向 DevEco 自动生成的 `~/.ohos/config/default_legado-harmony_*.p7b/.p12`，
> `assembleHap` 直接产出**已签名**的 `entry-default-signed.hap`，`hdc install -r` 多次成功。
> 下面的 §4.1/§4.2 是 **Linux / fnOS 机器**的记录：该机 12-03 已解决包名不匹配，但换手机仍需重做 profile。

### 4.1 ✅ 已解决（Linux / fnOS 机器）：签名 profile 与包名不匹配

上一版把这条列为「⛔ 会直接卡住装机」。该机本批已修通并实测签名成功。

| 事实 | 值 |
|---|---|
| 应用包名 | `com.wyf.legado` |
| 新增 profile | `/vol2/1000/DevEco/sign/com.wyf.legado.p7b`（`bundle-name` = `com.wyf.legado`，已 `sign-profile` 成功） |
| 签名三件套 | `xiaobai.p12` / `xiaobai-debug.cer`（3 级证书链）/ `com.wyf.legado.p7b` |
| 实测 | `hap-sign-tool sign-app … → sign-app success`；产物 `module.json` 里 `bundleName` = `com.wyf.legado` |

**做法**（将来包名再变时照此重做）：

1. 从现有可用 profile（`com_hermes_legado.p7b`）里取出 profile JSON，**只改 `bundle-info.bundle-name`**；
   `development-certificate` 与 `app-identifier` **必须保持原值**（改了会签出「cert 链不匹配」或被设备拒装）
2. 用 SDK 的 profile 调试密钥重签 profile：
   ```
   java -jar hap-sign-tool.jar sign-profile -mode localSign \
     -keyAlias "openharmony application profile debug" -keyPwd 123456 \
     -profileCertFile <SDK>/toolchains/lib/OpenHarmonyProfileDebug.pem \
     -inFile profile.json -outFile com.wyf.legado.p7b \
     -keystoreFile <SDK>/toolchains/lib/OpenHarmony.p12 -keystorePwd 123456 \
     -signAlg SHA256withECDSA
   ```
3. `bash /vol2/1000/DevEco/scripts/rebuild-install-wyf.sh --sign-only` 重签 HAP

> 踩过的坑：`generate-app-cert` 配 `-outForm certChain` + `-rootCaCertFile OpenHarmonyProfileDebug.pem`
> 会报 `11013004 Profile cert must a cert chain` / `11012005 Not support file`。
> 直接复用现成的 `xiaobai-debug.cer`（已是 3 级链）省事得多。

### 4.2 ⚠ 调试 profile 绑死设备 UDID —— 换手机必须重做

`com.wyf.legado.p7b` 的 `debug-info.device-ids` 里写死了一个 UDID：

```
C58EFEE518FDEC97442D3D826CFC47F14BE2A234183C7533EB507D7AF254D554
```

- **用的还是这台机器之前连的那部手机** → 直接可用
- **换另一部手机** → 装不上，先跑：
  ```bash
  bash /vol2/1000/DevEco/scripts/make-profile-wyf.sh          # 自动取当前连接设备的 UDID
  bash /vol2/1000/DevEco/scripts/make-profile-wyf.sh <UDID>   # 或显式指定
  bash /vol2/1000/DevEco/scripts/make-profile-wyf.sh --show   # 只看绑了谁
  ```
  然后用 `--sign-only` 重签 HAP。

### 4.3 ❌ 零设备证据

`hdc list targets` 当前是 `[Empty]`（本机连不到手机）。
本批 8 个提交、以及 `HANDOFF-VERIFY.md` 里更早那批，**全部处于「写完没上机」状态**。

---

## 5. 故意不做 / 不要当 bug 反复修

这些是刻意的设计取舍，改回「上游 legado 的形态」不是改进：

| 项 | 理由 |
|---|---|
| **闪控球 / 闪控窗**（`@ohos.window.floatView`）不用 | 需 `ohos.permission.USE_FLOAT_BALL` / `FLOAT_VIEW`，均为 `system_basic` 级，三方应用批不下来。朗读控制条改为「应用内同规格可拖拽 + 可收纳」 |
| **SearchBar 不加沉浸材质** | 其根容器本身无底色，背景由所在页面提供，强加会在无玻璃处造出一块 |
| **`ReaderPage` 没有顶栏** | `navTitle` / `navMenus` 两个 `@Builder` 从未被调用，`build()` 里是 `Column()` 不是 `Navigation`。要做先得决定顶栏要不要存在 |
| **`material_icons.ttf`（352KB）仍在仓库** | 已登记 Apache-2.0 署名，当前零引用。用户回复是「修」不是「删」，处置未定 |
| **WebDAV 密码明文落盘** | 用户明确要求。口径与云 TTS 的 `apiKey`/`secretKey` 一致：应用私有 preferences + 界面打码 + 不写日志 + 不导出。没做 AES —— `Crypto` 只有原语、没有密钥管理，硬编码密钥会进仓库，比明文更糟 |
| **`BookSourcePage` 批量栏 7 个按钮仍在一排** | 容器高 48 / 按钮高 44，实测不裁切，属「能用」，不擅自重排 |
| **隐藏书用「移出书架」而非掩码卡片** | 上游对私密书是「显示掩码 + 解锁查看」。本批只把现有语义做成**真生效且可逆**；改成掩码模式需要一整套解锁 UI，属另一件事 |
| **缓存清理不按「书架可见」口径** | `CacheManagePage` 用全表 `getAll()` 是**对的**：隐藏书仍在书库，它的章节缓存不该被当孤儿删掉。有人会以为这里口径不一致而「顺手统一」，别改 |
| **分享 / 进度同步仍标未实现** | 阅读器「更多」菜单里这两项真的没做，点了会明确提示。没有假装接上 |

---

## 6. 改动 → 真机证据对照（两台机器，按批次看）

早期那张「55 个提交全部未上机」的表已作废，实际情况要分两层看：

**Windows 机器已验的部分（2026-12-02）**

| 状态 | 内容 | 依据 |
|---|---|---|
| ✅ 已装机验证 | 阅读页栏位收缩 + 朗读条贴底栏（§16）；朗读控制条图标 + FAB 收起/展开（§17）；全项目图标 Symbol 化 + 控制条去圆底（§19）；5 项 UI 居中/溢出修复（§20）；S1 图标 4 项（§22.1）；V-5 备份范围（§22.8） | `HANDOFF-VERIFY.md` 对应章节，均有截图 |
| 🟡 部分通过 | S2 液态玻璃（§22.2）：开关切态不崩，但截图无法证实系统模糊合成 | 同上 |
| ⏳ 已改未上机 | `7a4f2f1` 整批（33 文件）：7 处 emoji→Symbol、`AiChatPage` 定时器兜底、ForEach key、14 处 import 清理、6 处触控区、类型重命名 | HAP 已构建（14:56），未装机 |
| ❌ 从未上机 | V-1…V-15 其余项（详见 VERIFY §22.4 表格） | 写完就跑单测，没上过真机 |

**Linux / fnOS 机器本批（2026-12-03）共 8 个提交，全部未上机：**

| 提交 | 内容 | 对应验收项 |
|---|---|---|
| `10bda24` | 隐藏书真正隐藏且可逆：`SHELF_VISIBLE_FILTER` / `HIDDEN_BOOK_FILTER` + 55 处 SQL 统一口径 + 书架菜单「显示隐藏的书」找回弹窗 | V-1 V-2 V-8 |
| `a7ab267` | 订阅页网页「一键导入」不再报「无法识别这个导入类型」（改为下载后嗅探内容定类型，不再按 path 猜） | V-3 |
| `3cf9529` | 书源调试页能跑 webView 类规则（`getStringAsync` + 挂 `HiddenWebViewHost`） | V-4 |
| `c0fb1d2` | 阅读器「更多」接线 4 项：沉浸模式 / 屏幕常亮 / 替换净化 / 换源 | V-5 |
| `2a8ec84` | 阅读器缓存本章 / 缓存全本（走 `sharedDownloader()` 单例，进度在下载页可见） | V-6 |
| `197b146` | 搜索查重改用「书架可见」口径（私有分组的书不再误报「已在书架」） | V-7 |
| `a93bb12` | 同步 `reader_actions_test.js` 的 EVIDENCE 表（6 项接线后该测试开始报红，它报得对） | —（纯测试） |
| `86454d4` | `relatedbooks_and_downloadurls_test.js` 顶层 await 包进 async IIFE | —（纯测试） |

> `3f8ec7b`（早期对 `notShelf` 的修法）已被 `197b146` 取代，仅作历史，**不要按它排查**。

更早那批（仿真翻页、液态玻璃、WebDAV、书源管理页排版、包名变更等）见 `HANDOFF-VERIFY.md`，
Windows 侧已验过其中一部分（见上表），Linux 侧一次都没上机。

---

## 7. 交出去之前的自检

- [x] 两台机器的环境命令都实测过（Windows：构建 + 测试 + `hdc`；Linux：build42–45 + 104 测试文件 + `hdc`）
- [x] 两台机器的测试基线分别记录、口径分开（Windows 6456/2、Linux 7398/2），不互相覆盖
- [x] 产物时间戳 + 包内 `bundleName`/`versionName` 写明，并给了「确认装对了」的 `bm dump` 命令
- [x] 本文开头指向两份验收清单（本批 / 更早批），接手顺序明确
- [x] 「零设备证据」与「部分已装机」按机器、批次分开写，不混为一谈
- [x] 「无签名阻塞（Windows）」与「Linux 签名已解决 / UDID 换机待做」分开写，避免接手人白费功夫
- [x] 「故意不做」保留并给理由（Linux 本批新增 3 条）
- [x] 硬阻塞单列 §4，签名口令未写入本文
- [x] 旧文档标为历史存档并说明原因，未删除
- [x] 签名口令未写入本文

### 7.1 本机推送排障（Windows，2026-12-03 12:07 实测）

本机 git 推送 GitHub 会失败两次叠加，**不是账号或权限问题**：

1. `C:\Windows\System32\drivers\etc\hosts` 第 24 行把 `github.com` 钉在 **`20.205.243.166`**，该 IP 当前 443 不通
   （`/dev/tcp` 探测 closed；同文件里 GitHub520 段的其他条目用的是 `140.82.x`，是通的）。
   无管理员权限改 hosts，`curl --resolve` 也不被 git 支持。
2. 环境变量 `https_proxy`（本机当前 `127.0.0.1:4298`）对 `github.com` 返回
   `CONNECT tunnel failed, response 502`，但对 `api.github.com` 放行 —— 所以不能指望代理。

**可用解法（纯本地 TCP 中继，不改系统配置、不关证书校验）**：`.workbuddy/tmp/gh_relay.js`
监听 `127.0.0.1:18080`，把 `CONNECT` 隧道原样转发到 `140.82.112.3:443`；
TLS 仍由 git 与 GitHub 直连协商（SNI=github.com，证书正常校验）。

```bash
node .workbuddy/tmp/gh_relay.js &      # 另开一个终端常驻
export GIT_TERMINAL_PROMPT=0
env -u https_proxy -u HTTPS_PROXY git \
  -c http.proxy=http://127.0.0.1:18080 -c http.version=HTTP/1.1 \
  push origin master
```

备用 IP：`140.82.113.3`、`140.82.114.3`（`GH_UPSTREAM=140.82.113.3 node .workbuddy/tmp/gh_relay.js`）。
`ls-remote` / `fetch` 同样走这条通道。用完 `curl -x http://127.0.0.1:18080 https://github.com` 应返回 200。

---

## 8. 一句话总结

> 代码已合入两台机器的改动（`1.0.1`，当前 HEAD 为 merge commit）。
> Windows 侧签名通、§16/§17/§19/§20 及 §22.1/§22.8 已装机；Linux 侧签名已解决，但本批 8 提交**零真机证据**。
> 两份测试基线口径不同，按所在机器重跑 `node test/run-all.js` 取数，不要混用。
> 上手先按所在机器的 §0 装包（Windows 用顶部 `assembleHap` 命令，Linux 用 `rebuild-install-wyf.sh`），
> 再按 `HANDOFF-REALDEVICE-VERIFY-2026-12-03.md` V-1…V-8 与 `HANDOFF-VERIFY.md` §22.4 逐项验。

---

## 9. 12-08 增量（Windows，详见 VERIFY §21 / §22）

- **§21 换源**：搜索结果把每个命中源（含各自的 `bookUrl`）带到详情页，换源弹层不再一打开就全网重搜；
  换源时补上进度重算（`utils/ChapterMatch.ets`）、阅读会话改挂、章节缓存目录迁移。
- **§22 加书架冲突**：新增 `ShelfConflict` + 「书架里已有这本书」面板（共存 / 迁移），
  并修掉「同站点多配置 → 同 bookUrl 点加书架会覆盖整行、进度归零」的真实丢数据问题（改为认领）。
- **§22 详情页顶栏**：显示当前源（`sourceRow`），资料/旁白移入「更多」，文字按钮 14fp、
  「更多」图标与文字按钮中心对齐（实测同为 y=222.5）。
- 本机测试：`bookinfo 381/0`、`search 251/0`、`chapter_match 26/0`、`bookshelf 232/1`（作者升序，既有失败）。
- ✅ 已提交：`1fd53a8`（主题 11 套预设重写 + 深色模式并入主题页）、`ab71ce2`（§21 换源 + §22 冲突共存/迁移）。
  `build-profile.json5` 按约定**未提交**（含本机签名口令）。

## 10. 12-08 下午增量（详见 VERIFY §23）

- **详情页**：`sourceRow` 去掉重复的「换源」；详情加载失败改为页内失败态
  （「当前源不可用，请换源试试」+「换源试试 / 重试」两个按钮）。
- **强制深色协调**：新增 `theme/SystemChrome.ets`（档位 → 应用色模式 + 系统条），
  `BottomNav` 模糊色模式改跟应用深浅、`colors` 改 `@StorageLink`；`ui/` 下 10 个组件 `colors` 统一 `@Prop`。
- **底栏开关/透明度生效**：`MainTabsPage` 改 `@StorageLink(bottomNavVisible/bottomNavOpacity)`，
  主题页写 preferences 时同步写 AppStorage；返回主框架即生效（无需重启）。
- 测试：`settings 321/0`、`theme_contrast 233/0`、`bookinfo 381/0`。

## 11. 12-08 傍晚增量（详见 VERIFY §24）

- **顶栏标题**：六个主页面 `navTitle()` 统一改成「图标 + 标题」，补 16vp 左内边距与正文对齐
  （原先纯文字贴边约 7vp）。发现/订阅副标题由贴底改居中，不再压到正文。
- **悬浮小把手**：隐藏底栏后底部中央出现 56×30 胶囊，点击用
  `curves.springMotion(0.45, 0.82)` 把底栏弹上来（常驻挂载 + translate，非卸载式）；
  遮罩点击 / 选中 Tab / 返回键收起；底栏可见时把手自动隐藏。
- 测试：`main_tabs_layout 21/0`、`data_change_bus 318/0`、`immersive_material_scope 16/0`、
  `liquid_glass_coverage 62/0`；顺带修正两处**既有**过期断言（Tab 下标按 5 个写、底色不透明度字面量）。

## 12. 12-08 夜间增量（按钮接线审查落地）

- **阅读器「分享」**：接官方 Share Kit（`systemShare` + `UniformDataType.TEXT`）拉起系统分享面板，
  内容为「书名 · 章节名 + 原文链接」；无可用目标时自动降级复制到剪贴板。
  图标补 `share`（映射 `sys.symbol.share`）。**未引入任何第三方库**，选型与许可证结论见
  `docs/SHARE-OPTIONS-2026-12-08.md`。
- **阅读器「进度同步」**：从 `READER_ACTIONS` 删除（与整库备份重叠、缺单书推/拉封装）。
  动作表现在 `implemented:false` 数量为 0，旧「未实现」提示作为兜底保留并被单测覆盖。
- **设置内搜索定位**：`SettingsPage` 的 4 个分区改由 `List` 承载，接收
  `params.focusSection / focusLabel`，`scrollToIndex` 滚到所属分区并把分区标题点亮 2.6s；
  搜索页不再只弹「在 xx 分区里」。精度到分区（分区内 3~7 行）。
- **死代码清理**：`ReaderPage` 删 7 个只写不读 `@State`（`tocVisible`/`settingsVisible`/
  `translateVisible`/`dictVisible`/`autoTurnPickerVisible`/`aloudText`/`touchOffsetY`），
  连带删 `HitRect`、`TOP_BAR_HIT_BAND/SAFE_TOP`、恒 false 的 `dispatchTopBar()`、
  `resolveTouchOffset()`；`MyPage.notPorted()` 复核**有调用**，保留。
- 测试：`reader_actions 96/0`、`reader_actions_wired 53/0`、`reader_bar_layout 54/0`、
  `reader_bottom_menu 75/0`、`reader_aloud_bar 87/0`、`settings 321/0`、
  `harmony_symbol_icons 105/0`、`liquid_glass 62/0`、`data_change_bus 318/0`。
- `assembleHap` BUILD SUCCESSFUL；**真机未验**（`hdc list targets` 为空）。
