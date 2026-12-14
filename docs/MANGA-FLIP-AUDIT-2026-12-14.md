# 漫画翻页改造代码审查（2026-12-14）

## 修复状态（2026-12-14 同日）

- P1-1 ~ P1-6：✅ 已修（commit 见下），静态验证 11/11 + BUILD SUCCESSFUL。
- P2-2：✅ 已修（同上）。
- P2-1：⏸ 已回退 —— 原修复在 isFlipMode 里加 ratioOf(0)<=0 判定，但翻页视图的
  Image 没有 onComplete 填 imgRatios，导致翻页模式下 ratio 恒 0、所有漫画被判成
  滚动（真机回归「所有漫画都变成单图模式」）。回退后 isFlipMode 仅看 mangaFlipMode。
- P2-3（折页纸背硬编码浅色）：⏸ 保留未修 —— 漫画页无 isDarkTheme() 方法，
  强行引入主题判断超出审查修复范围；若后续要做深色折页再单独立项。

## 审查范围
`entry/src/main/ets/pages/MangaReaderPage.ets` 最近 4 个 commit 引入的翻页改造：
- 85cdb71 页漫一张图一页 + cover/slide/fade/parallax
- 925d1b2 漫画独立翻页开关（mangaFlipMode）
- b81319c 菜单页码贴底 + 三段点击区
- f5be21b 第二阶段卷曲翻页（仿真/iOS/谷歌，复用 PageCurlOverlay）

方法：子代理派发失败（工具 JSON 解析错误），按 code-audit Phase 3B manual grep 兜底；
每条发现均回读确切代码行确认，对照文字书 ReaderPage 的成熟实现判定。

## 🔴 P0（无）

无崩溃/数据丢失级问题。

## 🟠 P1（重要，需修）

### P1-1 卷曲快照 PixelMap 从不 release —— 翻页几十页堆积数百 MB
- **文件**: `MangaReaderPage.ets:1176-1186`（captureCurlSnapshot）
- **问题**: 每次 `beginCurl` 都 `componentSnapshot.get()` 抓一张整屏 PixelMap 塞进
  `AppStorage('readerCurlSnapshot')`，新的直接覆盖旧的，旧的从不 `release()`。
  对照文字书 `ReaderPage.discardSnapshot()`（1499-1509）每次丢弃都显式 release +
  AppStorage 置 null。漫画版 grep 全文只有 1182 一处 release（还是代际不匹配的分支），
  正常翻页路径零 release。一屏 RGBA 1080×2340 ≈ 10MB，翻 50 页就是 500MB 级原生内存堆积。
- **建议**: 加 `curlSnapshot: image.PixelMap|null` 成员；`captureCurlSnapshot` 成功回调里
  先 release 上一张（排除正在用的）；`discardCurlSnapshot()` 在离页 + 换章时调用并
  `AppStorage.setOrCreate('readerCurlSnapshot', null)`。

### P1-2 离页时 curlCaptureGen 不递增 —— 飞行快照回调写死已销毁页面
- **文件**: `MangaReaderPage.ets:415-430`（aboutToDisappear）、1177-1185
- **问题**: 文字书 aboutToDisappear 做 `pageDestroyed=true; captureGen++`（713-714），
  飞行中的 componentSnapshot 回调靠它判活。漫画版 aboutToDisappear 只有
  clearToolbarTimer + hintTimer，没有 `curlCaptureGen++`。快照异步回调在离页后返回时
  `gen === curlCaptureGen` 成立 → 把 PixelMap 写进 AppStorage（页面已销毁，无人 release）。
- **建议**: aboutToDisappear/jump 加 `this.curlCaptureGen++`，并在回调判活处同时校验。

### P1-3 curlSweepTimer 换章/离页不清 —— 动画中途换章会多翻一页
- **文件**: `MangaReaderPage.ets:1238-1244`（settleCurl）、415-430、1375-1410（jump）
- **问题**: `setInterval` 只在自己 `frame>=steps` 完成时 clear（1242）。如果 280ms 动画
  进行中用户点"下一章"（jump 从工具栏触发）或离页，定时器继续跑，结束时
  `applyFlipCommit(this.curlForward)` 用旧方向再翻一页/再换一章 → 连跳两章。
  grep 确认 curlSweepTimer 仅 4 处出现，aboutToDisappear 与 jump 均无清理。
- **建议**: 抽 `cancelCurlAnimations()`（清 curlSweepTimer + curlActive/curlDir 复位），
  在 aboutToDisappear、jump、toggleFlipMode 开头调用。

### P1-4 flipPage 的 setTimeout 无句柄 —— 动画中换章进度被覆盖
- **文件**: `MangaReaderPage.ets:1343-1369`（flipPage）
- **问题**: `setTimeout(..., 260ms)` 没有保存 timer id。回调闭包用 `cur` 直接写
  `this.mangaPageIndex = cur±1` + `visibleStart` + `saveProgress`。若 260ms 内发生换章
  （jump 把 mangaPageIndex 重置为 0）或离页，回调仍执行 → 把新章页位改回旧章的 ±1，
  进度存错（重进书跳到错误页）。grep：flipAnimating 仅 372/1332/1343/1364 四处，
  无 timer 句柄、无取消。
- **建议**: 加 `flipTimer` 成员保存句柄；换章/离页/切档时 clearTimeout + flipAnimating=false；
  回调执行前校验章号/代际未变。

### P1-5 切档位不清理卷曲残留状态
- **文件**: `MangaReaderPage.ets:1300-1309`（toggleFlipMode）
- **问题**: 从卷曲档切到滚动/其它档时，`curlActive`/`curlDir`/`curlSweepTimer`/快照
  均不清理。若切档瞬间卷曲动画在跑，settleCurl 的回调会在新档位下继续 applyFlipCommit
  翻页，用户没操作却跳页。
- **建议**: toggleFlipMode 开头调 cancelCurlAnimations() + discardCurlSnapshot()。

### P1-6 翻页模式进度恢复仍调用 scrollToIndex（无效且可能覆盖页位）
- **文件**: `MangaReaderPage.ets:750-765`（load 进度恢复）
- **问题**: `if (isFlipMode())` 已正确设 mangaPageIndex/visibleStart（748-750），但随后
  setTimeout 里**无条件**执行 `this.listScroller.scrollToIndex(target, ...)` +
  `this.visibleStart = target`。翻页模式 build 走 flipPageView（1967），根本没有 List，
  listScroller 无绑定 → scrollToIndex 抛错被 catch 吞掉，但 `visibleStart = target` 在
  try 内 scrollToIndex 之后，抛错时不执行；若不抛错则把刚算好的页位重设为 target（值相同，
  暂时无害）。核心问题是不该在翻页模式调用列表 API，属架构残留。
- **建议**: setTimeout 内也用 `if (this.isFlipMode()) { progressReady=true; return; }` 早退，
  不要碰 listScroller。

## 🟢 P2（建议）

### P2-1 isFlipMode 条漫判定依赖尚未加载的 imgRatios
- **文件**: `MangaReaderPage.ets:1311-1320`、`load 748`
- **问题**: `isWidePage(0)` 依赖 `imgRatios[0]`，该数组在图片 onComplete 才填充。
  `load()` 刚解析完 pages 时 imgRatios 可能为空 → 单图长条漫被误判为翻页模式。
  build 每次重绘会重算并纠正，但进度恢复那一刻的 isFlipMode 判定可能不准。
- **建议**: 条漫判定改用预判（文件扩展名/已缓存的 ratio），或在 ratio 未知时保守走滚动。

### P2-2 snapshot 失败只置 curlActive=false，未复位 curlDir
- **文件**: `MangaReaderPage.ets:1187-1190`
- **问题**: captureCurlSnapshot 的 catch 里只 `curlActive=false`，没复位 curlDir。
  之后 onMangaCurlDragEnd 见 `!curlActive` 会复位 curlDir（1287-1291），但中间若用户
  短点点菜单，`curlDir!==0` 会导致点按不弹菜单（1891 的判断）。
- **建议**: catch 里一并 `curlDir=0`。

### P2-3 backPaperColor/edgeHighlightColor 硬编码浅色，深色主题折页背面偏白
- **文件**: `MangaReaderPage.ets:1868-1869`
- **问题**: overlay 的纸背色固定 `rgba(250,246,238,1)`，深色主题下折起的页背是亮白，
  与深色漫画画面割裂。文字书 ReaderPage 有 `backPaperColor()`/`edgeHighlightColor()`
  按主题取值。
- **建议**: 复用主题色方法或按 isDarkTheme() 切深灰。

## 核实为非缺陷（不进修复队列）
- 邻页 Image 索引 `Math.max(0, Math.min(pages.length-1, ...))`（1858）—— 越界防护到位。
- 三段点击区与 PanGesture 同组件共存（1890-1910）—— ArkUI 合法，卷曲档/点击档互斥分支。
- isCurlMode 三档页角差异（1156-1165）—— 与文字书 curlCornerYFor 同口径，正确。
- 快照代际号 gen 校验（1181）—— 存在，但缺离页递增（见 P1-2）。
- 图片 srcOf 本地缓存 + decodeSizeOf 复用（1800 附近）—— 未破坏原有内存优化。

## 修复顺序建议
P1-1/P1-2/P1-3/P1-4/P1-5 同属"卷曲/翻页动画生命周期清理"，建议一次批量修 + 一个 commit；
P1-6 单独小修；P2 视情况。均为静态审查结论，真机未验证。
