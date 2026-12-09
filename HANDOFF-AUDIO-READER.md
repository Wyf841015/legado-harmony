# HANDOFF：有声读物解析 / 阅读页解析 / 播放逻辑（专题）

> ## 🟡 状态：技术结论有效，环境数字已被更新的一批覆盖
>
> 本文的**设计与根因分析仍然准确**（音频 URL 来源、`resourceUrl` 是死字段、播放器状态机时序、
> 阅读页解析链路）。但下面的 **HEAD `5b8d80e`、版本 1.0.7、产物 `065527` 已作废**。
>
> **接手请走最新批**：
> - 状态 → [`HANDOFF-AUDIT-FIX-2026-12-09.md`](HANDOFF-AUDIT-FIX-2026-12-09.md)
> - 验收 → [`HANDOFF-AUDIT-FIX-VERIFY-2026-12-09.md`](HANDOFF-AUDIT-FIX-VERIFY-2026-12-09.md)
>
> 当前事实：HEAD `7166300`、版本 1.0.8 / 1000008、真机未连接、零设备证据。

> **状态文档。接手第一件事是读 `HANDOFF-AUDIO-READER-VERIFY.md` 并逐条验收**，
> 本文件只回答「现在到哪一步、差在哪、为什么这么设计」。

整理时间：2026-12-09 · 只读研究，**未改动任何代码** · 本文所有行号已在本机实测复核。

---

## 0. 速览（先看这里）

| 项 | 实测值 |
|---|---|
| 工程 | `/vol3/1000/hermes/legado-harmony`，版本 1.0.7（1000007） |
| HEAD | `5b8d80e`（docs 提交），源码最后提交 `a2b46d8`（增量渲染） |
| 工作树 | 干净；待推 origin/master **1 个提交**（文档） |
| 产物 | `/vol2/1000/DevEco/hap/com.wyf.legado-1.0.7-20261209-065527.hap`，22.7MB |
| 产物新鲜度 | 产物 `06:55:27`、源码最后改动 `06:55:28`（同一秒，仅 1s 差），此后**只有文档提交**，产物代表 HEAD 代码 ✓ |
| 设备状态 | **零设备证据** —— `hdc list targets` 返回 `[Empty]`，本轮及此前多轮 UI/播放改动一次都没上过机 |
| 测试基线 | 2026-12-09 fail-closed 实测：**156 文件，8853 通过 / 3 失败**（脚本口径；3 个 EXIT1 文件的真实失败共 5 项，见下表） |
| 本轮性质 | **研究 + 交接文档**，无代码变更、无新构建、无真机验证 |

**已知测试失败（既有，非本轮引入）**：fail-closed 基线中 3 个文件稳定失败，
连跑 2 轮数字一致，且本轮未改任何源码 → 判定为既有失败。**不要放宽断言**。

| 文件 | 真实结果 | 失败项 | 性质 |
|---|---|---|---|
| `test/readaloud_splitter_test.js` | 131 通过 / 3 失败 | `a😀×10` 正文结尾丢字、emoji 长串被切、拼回与原文不一致 | **真实 bug**，与朗读切分直接相关，接手优先查 |
| `test/book_source_viewmodel_test.js` | 439 通过 / 1 失败 | 拼音序期望 `丙丁甲乙` 实际 `丁甲丙乙` | 排序口径不符，非本专题 |
| `test/bookshelf_viewmodel_test.js` | 232 通过 / 1 失败 | `ReadRecordRepository.fromProvider: STUB: 测试里没有真实 RdbStore` | 测试环境限制，非产品 bug |

**证据口径**：下文的「已实现」= 代码中有真实调用链；「仅定义」= 只找到类/字段无调用方；
「缺口」= 原项目有、鸿蒙侧未找到。**编译通过只证明语法，不证明行为**；所有播放/UI 项必须按验收清单上机确认。

---

## 1. 文档地图（旧文档不删，先辨权威）

本工程已有 7 份 HANDOFF，彼此重叠且部分过期。**不要照最旧那份执行**。

| 文档 | 状态 | 说明 |
|---|---|---|
| `HANDOFF-INDEX.md`（12-08） | ✅ 当前总入口 | 总览与索引，先看它 |
| `HANDOFF-REALDEVICE-VERIFY-2026-12-03.md`（12-08） | ✅ 真机验收权威 | 内容较新，与当前机器一致 |
| 本文 + `HANDOFF-AUDIO-READER-VERIFY.md` | ✅ 本专题权威 | 有声/阅读/播放专题，2026-12-09 |
| `HANDOFF.md` / `HANDOFF-GAP.md` / `HANDOFF-VERIFY.md`（均 12-02） | 🗄 历史存档 | 早于 12-08~09 的多轮搜索页与朗读修复，任务定义/踩坑仍有参考价值，但**环境数字与完成状态已作废**。（同批的 `HANDOFF-NEXT.md` / `HANDOFF-PAGES.md` 已于 2026-12-09 清理，内容见 git 历史） |
| `docs/P6-readaloud-handoff.md:4-6` | ⚠ 过期结论 | 仍称「UI 与真机播放器尚未实现」，与现码不符（`AvPlayerSink`/`AudioPlayPage` 已实现），**不要据此重做播放器** |

---

## 2. 环境事实（2026-12-09 本机实测，命令均可直接复制）

- 工程根：`/vol3/1000/hermes/legado-harmony`（分支 `master`）
- 原项目（只读参考）：`/vol2/1000/legado-ref`（Java/Kotlin）

**构建**（脚本 `PROJ` 硬编码为本工程，不要改用它编别的项目）：

```bash
bash /vol2/1000/DevEco/scripts/build.sh
# 内部：CLT=/vol2/1000/DevEco/toolchains/v26/command-line-tools
#       hvigorw assembleHap --no-daemon
# 判据：BUILD SUCCESSFUL + ERROR 数: 0
```

**产物落点**：`/vol2/1000/DevEco/hap/`，命名 `com.wyf.legado-<版本>-<时间>.hap`；
复制后须 `chmod 644`（/vol2 是 btrfs trimacl，权限会变 000）。

**签名材料**（已对 `/vol2/1000/DevEco` 全树按扩展名搜索，非只看工程内）：

```
/vol2/1000/DevEco/sign/selfsign-com.hermes.legado.p7b
/vol2/1000/DevEco/sign/com_hermes_legado.p7b
/vol2/1000/DevEco/sign/selfsign-chain.p12
/vol2/1000/DevEco/sign/xiaobai.p12 / xiaobai-debug.p7b / xiaobai-debug.cer
```

调试 profile 绑设备 UDID，换真机要重新生成；签名密码**问用户要，不要猜、不要写进任何文件**。

**真机**：`hdc` = `/vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/toolchains/hdc`；
当前 `list targets` = `[Empty]`，用户真机历史上是 `192.168.1.62:41389`（端口每次重连会变）。
`hdc` 自动点击不可靠（飞书抢前台），深页面导航必须用户手点。

**测试基线取数**（必须 fail-closed，不要用 shell 循环自己统计）：

```bash
cd /vol3/1000/hermes/legado-harmony
node /home/admin/.hermes/skills/project-handoff-documentation/scripts/fail-closed-test-baseline.js \
  --dir=test --pattern=_test.js --timeout=60000
```

---

## 3. 原项目链路 A：有声读物解析

路径前缀 `P = app/src/main/java/io/legado/app/`（相对 `/vol2/1000/legado-ref`）。

### 3.1 音频书怎么被识别

- `Book.type` 位掩码：`P/data/entities/Book.kt:85`；`BookType.audio = 0b100000`：`P/constant/BookType.kt:31`（实测✓）
- 判定与映射：`Book.isAudio()` `P/utils/BookExtensions.kt:60`；`upType()` `同文件:370-383` → `BookSourceType.audio`
- 源类型：`P/constant/BookSourceType.kt:9`；`BookSource.getBookType()` `P/utils/BookSourceExtensions.kt:129-136`
- 搜索/详情/目录写入 type：`P/model/webBook/BookList.kt:173,212`、`WebBook.kt:246-248,323-325`

### 3.2 音频 URL 从哪来（最关键）

**不是**从 `BookChapter.resourceUrl` 来 —— 该字段虽然注释写「音频真实URL」
（`P/data/entities/BookChapter.kt:53`），但**全仓仅此 1 处声明、零引用**（实测 grep 计数 = 1）。

真实链路：

```
WebBook.getContentAwait()            P/model/webBook/WebBook.kt:395
  └─ 书源 content 规则为空 → return bookChapter.url   (:402-405，实测✓)
  └─ 有规则 → AnalyzeUrl.getStrResponseAwait() (:422-433)
       → BookContent.analyzeContent() P/model/webBook/BookContent.kt:45/214
       → getString(contentRule.content) (:234)
       → 音视频跳过 HTML 格式化 (:235)
AudioPlay.loadPlayUrl()               P/model/AudioPlay.kt:166（注意：实测在 model/ 下，非 model/webBook/）
  └─ durPlayUrl = 解析出的 content (:196)
AudioPlayService.play()               P/service/AudioPlayService.kt:246
  └─ analyzeUrl.getMediaItem()        P/model/analyzeRule/AnalyzeUrl.kt:868-871
  └─ ExoPlayerHelper.createMediaItem() P/help/exoplayer/ExoPlayerHelper.kt:41（实测路径）
  └─ exoPlayer.setMediaItem(...)      P/service/AudioPlayService.kt:271（实测✓）
```

### 3.3 播放列表 / 续播 / 下载

- **HLS**：`ExoPlayerHelper.kt:48-49` 按 URL 含 `.m3u8`（忽略大小写）设 `APPLICATION_M3U8`；
  `.mpd` 在 `:46-47`。**无扩展名会退化**，交 Media3 自动判断。无自写分段合并。
- **无 ExoPlayer 播放列表**：只 `setMediaItem` 单条（`:271`）。「列表」= 章节序列，由
  `AudioPlay.next()/skipTo()/prev()`（`P/model/AudioPlay.kt:342-379 / 328-336 / 338-340`）驱动。
- **播放模式** 4 种：`AudioPlay.PlayMode` `P/model/AudioPlay.kt:52-66`
- **续播**：`resetData()` `:120-142`、`saveRead()` `:409-433`、`seekPositionChanged()` 300ms 防抖 `:449-459`；
  服务端 `publishPlayPosition()` `P/service/AudioPlayService.kt:528-556`；片尾跳过 `:530-546`；
  `STATE_ENDED → next()` `:427-432`。`chapter.end` 存时长（`AudioPlay.kt:438-444`）。
- **批量下载明确跳过有声书**：`P/domain/usecase/BatchCacheDownloadUseCase.kt:14-24,35`
  `if (skipAudioBooks && book.isAudio) return null`，调用方均传 true。
  `CacheDownloadRepository` 只缓存 URL 文本，**不缓存音频二进制**。
- **歌词**：`BookContent.kt:160` 写入 chapter 变量 `lyric`，`AudioPlay.loadPlayUrl()` `:197` 读取，不落 DB。

### 3.4 关键类清单（原项目·有声）

| 职责 | 类 / 函数 | 位置 |
|---|---|---|
| 模型 | `Book` / `BookChapter` | `P/data/entities/Book.kt:41`、`BookChapter.kt:42` |
| 类型判定 | `BookExtensions.isAudio/upType` | `P/utils/BookExtensions.kt:60/370` |
| 规则解析 | `AnalyzeRule.getString` | `P/model/analyzeRule/AnalyzeRule.kt:304` |
| URL→MediaItem | `AnalyzeUrl.getMediaItem` | `P/model/analyzeRule/AnalyzeUrl.kt:868` |
| 网络/正文入口 | `WebBook.getContentAwait` | `P/model/webBook/WebBook.kt:395` |
| 播放状态机 | `AudioPlay` | `P/model/AudioPlay.kt:45` |
| 播放服务 | `AudioPlayService` | `P/service/AudioPlayService.kt:80` |
| MediaItem/缓冲 | `ExoPlayerHelper` | `P/help/exoplayer/ExoPlayerHelper.kt:33` |
| UI | `AudioPlayViewModel` / `AudioPlayCoordinator` / `AudioPlayScreen` | `P/ui/book/audio/` 下 |

**不要混淆**：`ReadAloudAudioDownload`、`HttpReadAloudService` 属于 **TTS 朗读**，不是有声书播放。

---

## 4. 原项目链路 B：阅读页正文解析

```
GetChapterContentUseCase.getContent (:32)
  → WebBook.getContentAwait()                    P/model/webBook/WebBook.kt:395
  → BookContent.analyzeContent()                 P/model/webBook/BookContent.kt:45/214
      ├─ AnalyzeRule.getString(contentRule.content)  (:234)
      ├─ HtmlFormatter.formatKeepImg + unescapeHtml4 (:244-246)
      ├─ 多页 nextContentUrl 顺序(:92)/并发(:121-142)，按 \n 拼接(:70)
      ├─ subContent(:144) / titleRule(:165) / replaceRegex(:190-195)
      └─ BookHelp.saveContent(:208)
→ ReadBook.loadContent()                          P/model/ReadBook.kt:1491
  └─ contentLoadFinish(:1711) → layoutLoadedChapter(:1740)
      ├─ ContentProcessor.getContent()            P/help/book/ContentProcessor.kt:179
      │    去重复标题(:227)/替换规则(:282-335)/净化(:379)
      └─ ReaderChapterSourceParser.parse()        P/feature/reader/core/source/ReaderChapterSource.kt:129
→ 分页：LegacyReaderChapterPaginator.paginate()   P/feature/reader/legacy/LegacyReaderChapterPaginator.kt:115
      → ReaderPaginator.paginateBlocks()          P/feature/reader/core/layout/ReaderPaginator.kt:259
      → ReaderPage → ReaderCanvasSurface 绘制
```

`AnalyzeRule` 分派 JSoup / XPath / Regex / JsonPath + `evalJS`（`P/model/analyzeRule/AnalyzeRule.kt:98/291/419/975`）。

---

## 5. 原项目链路 C：朗读（ReadAloud）与阅读页同步

### 5.1 触发与引擎选择

- 入口 `ReadBook.readAloud()` `P/model/ReadBook.kt:1333` → `ReadAloud.play()` `:206`
  → `playRequest():220` → `startPlayback():242`（`Intent(action=play)` 启服务）
- UI 入口 `ReadBookViewModel.ToggleReadAloud` `P/ui/book/read/ReadBookViewModel.kt:901`、
  `ReadAloudDelegate` `P/ui/book/read/ReadAloudDelegate.kt:207`
- 引擎：`ReadAloud.getReadAloudClass()` `P/model/ReadAloud.kt:85`
  - 云 / 数字 ID → `HttpReadAloudService`（文件合成 + ExoPlayer）
  - 否则 → `TTSReadAloudService`（系统 `TextToSpeech` 直读，`P/service/TTSReadAloudService.kt:143/306`）
  - 多角色/会话变声 → `findCoordinatorHttpSeed()` `:129` 升级为文件服务
  - 云 provider 7 家注册 `P/help/readaloud/playback/CloudTtsProvider.kt:22-30`

### 5.2 切分、队列、缓存、断点

- 切分：`BaseReadAloudService.newReadAloud()` `P/service/BaseReadAloudService.kt:470`
  → `ReaderReadAloudChapter.create()` `P/feature/reader/core/readaloud/ReaderReadAloudChapter.kt:91`
  → `ReadAloudContentSplitter.splitLines()` `P/domain/model/readaloud/ReadAloudContentSplit.kt:176`
  - **口径陷阱**：`Default` 实际解析为**整段 Paragraph**（`同文件:70-78`），
    不是句级；句切分只在「按符号」或 `SentenceLevel`（`:44`）
- 队列：`buildSpeechPlan():661` → `PrepareChapterSpeechPlanUseCase` `P/domain/usecase/PrepareChapterSpeechPlanUseCase.kt:44`
  （规则 `RuleBasedSpeechSegmenter.segment():50` + AI `RefineSpeechWithAiUseCase:193`）
  → `ReadAloudPlaybackQueue.from()` `P/domain/model/readaloud/ReadAloudPlaybackQueue.kt:117`，`cursorAt():64`
- 缓存：`ReadAloudAudioStore` `P/help/readaloud/playback/ReadAloudAudioStore.kt:69`（`downloadedFile():97`/`record():150`）；
  ExoPlayer `SimpleCache` `HttpReadAloudService.kt:348`；`cacheBurnAfterRead():759`
- 断点：`ReadAloudStartPosition` `P/domain/model/readaloud/ReadAloudStartPosition.kt:12`；
  `ReadAloudBookSession.updateProgress()` `P/service/readaloud/ReadAloudBookSession.kt:210`
  → `bookDao.upReadAloudProgress():232`；`captureReader():279` 恢复

### 5.3 阅读页 ↔ 播放器同步机制

- 阅读页→服务：`Intent` 带 `pageIndex/startPos/sessionGeneration`（`ReadAloud.kt:255-261`）；
  服务也监听 `EventBus.READ_ALOUD_PLAY`（`BaseReadAloudService.kt:360-361`）
- 服务→阅读页：直接调 `ReadBook.syncReadAloudPage()`（`ReadBook.kt:1339`）/ `openChapter():1272`
  驱动翻页；`syncReaderToPlaybackPage` `BaseReadAloudService.kt:960`、`moveToReadAloudPage():1015`
- 手动翻页脱离跟随：`ReadAloudSessionStore` `P/model/ReadAloudSessionStore.kt:33`；
  「回到朗读位置」`ReadAloudDelegate.backToSpeakingPosition():231`
- 高亮：`upTtsProgress()` `BaseReadAloudService.kt:846` → `postEvent(TTS_PROGRESS)`:879
  → `ReadBookViewModel` 用 `eventFlowSticky` 收集 `:1893` → `ReadAloudDelegate.updateProgress():207`
  → Canvas 按 anchor / paragraphIndex 绘制 `P/feature/reader/ReaderCanvasSurface.kt:1605,3258`
- 状态真源：**进程内 StateFlow**（`ReadAloudSessionStore.kt:11`、`ReadAloudBookSession.state():70`），
  不是跨进程单例。**这是鸿蒙侧移植时最容易照错的地方。**

### 5.4 定义但无调用方（不要当已实现）

- `ReadAloud.playByEventBus()` `P/model/ReadAloud.kt:276` 全仓仅定义处；实际启动走 `startPlayback Intent:242`
- `help.TTS` `P/help/TTS.kt:12` **不是**主朗读引擎，只服务「朗读选中文本」与 RSS

---

## 6. 鸿蒙侧现状（2026-12-09 实测）

路径前缀 `E = entry/src/main/ets/`。**关键 file:line 已逐条 grep 命中**，不是仅凭 subagent 报告。

### 6.1 有声与朗读页面（均非占位）

| 文件 | 关键实现 | 位置 |
|---|---|---|
| `E/pages/AudioPlayPage.ets`（639 行） | `startPlayback()`→`media.createAVPlayer()` | `:169/170` ✓ |
| | `bindPlayerEvents()` / `applySpeed()` / `persistPosition()` / `switchChapter()` / `setSleepTimer()` | `:189/220/274/307/521` |
| `E/pages/ReadAloudPage.ets`（2153 行） | `boot()` / `wireListener()` / `downloadChapterAudio()` / `switchChapter()` / `setupMediaSession()` / `onPickSegment()` | `:337/449/706/789/1018/1250` |
| `E/pages/TtsEnginePage.ets`（1487 行） | `aboutToAppear():173` / `onSave():432` / `onTest():505`；文件头注「无业务逻辑」是**分层委托** `TtsEngine`/`TtsEngineStore`，非占位（推断） | |
| `E/pages/TtsCachePage.ets` / `CloudTtsEnginesPage.ets` / `BookVoiceCastingPage.ets` | `refresh():99`+`doClear():127`；`load():154`+`import/export`；`aboutToAppear():114` | |
| `E/core/*` | `ReadAloudSpeech`/`HttpTTS`/`CloudTtsEngineEntity`/`ReadAloudAudioDownload`/`ReaderActions:349` 实体与规则层 | |

### 6.2 阅读页

- `E/pages/ReaderPage.ets`（6702 行）文件头注「逻辑全在 `ReadBookViewModel.ets`」
- 正文解析：`E/viewmodel/ReadBookViewModel.ets:1282` `new AnalyzeRule(SHARED_JS_EVALUATOR)` ✓ →
  `:1288 setContent()` → `:1289 getStringAsync(rule)`；`:1887 splitParagraphs()`
- 分页：`E/util/Paginator.ets:25 PaginateOptions` / `:93 paginate()` / `:179 ApproxMeasurer`；
  `ReaderPage.ets:1998 repaginate()`、`:459` 真分页块
- 朗读入口：`ReaderPage.ets:2988 startInPageAloud()` / `:3005 openReadAloud()` ✓ /
  `:3029 toggleReadAloud()`；路由 `E/utils/ReaderRoute.ets:19 ROUTE_AUDIO`
- 状态同步：`:759 AloudSessionHolder.get()/owns()`、`:3165 syncAloudMediaState()`、
  `:3367 followAloudPosition()`、`:655 stopReadAloud()`

### 6.3 播放引擎（已找到，非「只有 UI」）

- 有声书：`AudioPlayPage.ets:21 import media`、`:170 createAVPlayer()` ✓、`:181 play()`
- 朗读：`E/playback/AvPlayerSink.ets:64 class AvPlayerSink implements AudioSink` ✓、
  `:102 play()`、`:123 createAVPlayer()`、`:301 player.play()`
- 系统合成：`E/readaloud/SystemTtsEngine.ets:23 import textToSpeech from '@kit.CoreSpeechKit'`、
  `:168 createEngine()` ✓、`:329 speak()`（只产 PCM）
- HTTP/云 TTS：`E/readaloud/TtsEngine.ets:614/767 synthesize()` 返 ArrayBuffer；
  `HttpTtsTransport.ets:21 @kit.NetworkKit`
- PCM→WAV：`E/readaloud/WavEncoder.ets:5 wavFromPcm`（`SystemTtsEngine.ets:26` 引用）
- 抽象：`E/readaloud/ReadAloudController.ets:56 AudioSink.play()`、`:669 sink.play(audio)`
- **未找到**：`AudioRenderer`、第三方播放器

### 6.4 测试覆盖（test/ 下 156 个 `*_test.js`）

直接相关：`readaloud_splitter_test.js`（切句标点/引号/代理对与偏移）、
`readaloud_engine_test.js`（TTS 模板、语速换算、header/base64、错误与缓存 key）、
`readaloud_store_test.js`（配置/引擎 key/占位符）、`audio_download_test.js`（下载 DAO）、
`cloud_tts_io_test.js`（导入导出密钥脱敏）、`wav_encoder_test.js`、
`paginator_test.js`、`reader_aloud_bar_test.js`、`reader_actions_test.js` +
`reader_actions_wired_test.js`、`reader_route_test.js:15`（AUDIO→AudioPlayPage）、
`media_url_extractor_test.js`、`video_playback_prefs_test.js`；入口 `run_readaloud_ui_tests.sh`。

**未覆盖**：`AudioPlayPage` / `ReadAloudPage` 页面级 UI 自动化（`build()` 无法静态检查）。

---

## 7. 差距清单（按接手优先级；只列真缺口）

来源：`FEATURE-GAP-ANALYSIS.md:114-122,277-278`（仓库根，非 docs/）+ 本次对照实测。

### P0（影响能否播起来）
1. **有声 URL 来源口径**：原项目「content 规则返回 URL，无规则用章节 URL」（`WebBook.kt:402-405`），
   鸿蒙侧需确认 `media_url_extractor` 是否覆盖这两种；`BookChapter.resourceUrl` 是死字段不要照抄。
2. **M3U8 与自定义 header**：原项目靠 URL 含 `.m3u8` 触发（`ExoPlayerHelper.kt:48`），
   鸿蒙 `AVPlayer` 需真机验证 HLS + 源登录 header/cookie 传递（`MediaUrlExtractor` 是另一条路径）。
3. **播放失败兜底**：`AudioPlayPage` 每个原生调用已有 try/catch + Toast（文件头 `:13`），
   但无「换源 / 重试下一首」自动化；原项目靠 `next()` 驱动，鸿蒙需确认等价实现。

### P1（体验与稳定性）
4. `FEATURE-GAP-ANALYSIS.md:121` UI-045：循环模式 / 片头尾跳过 / 增益 / 换源 / 登录 —— 鸿蒙侧目前只有
   `setSleepTimer():521`，其余未找到。
5. `FEATURE-GAP-ANALYSIS.md:115` UI-039：音频焦点 / 来电暂停 / 按页朗读未覆盖。
6. 朗读游标与高亮双口径：原项目服务用 `chapterPosition`、Canvas 用 `paragraphIndex` + cast 偏移，
   鸿蒙 `ReaderPage:3165/3367` 需真机走一遍切「按符号/整段/整页」后是否错位。
7. 断点续读：原项目 `upReadAloudProgress()` 写 `durChapterPos`（`ReadAloudBookSession.kt:232`），
   鸿蒙 `AudioPlayPage.persistPosition():274` 需验证杀进程重启后能否恢复。

### P2（对齐度）
8. `FEATURE-GAP-ANALYSIS.md:116` UI-040：云 TTS 情绪 / 人格 / 批量缺失；`:117` UI-041 缓存项级未验；
   `:118-119` UI-042/043 语音池 / BGM 池 / 音效胶囊不全；`:122` UI-046 朗读投射到语音池缺。
9. `FEATURE-GAP-ANALYSIS.md:277` CAP-021 HTTP 流式 / BGM / 音色路由不全；`:278` CAP-022 小窗缺。
10. `FEATURE-GAP-ANALYSIS.md:114` UI-038 标「句级控制缺」，但 `ReadAloudPage.ets:1250 onPickSegment()`、
    `:2110 segmentList()` 已有 —— **该条疑似过时**，接手先核实再决定是否做。
11. `ReadAloudPage.ets:1385 currentEngineName()` 注释「暂时没有调用点」—— 死代码，不要当成功能缺失。

---

## 8. 刻意不做 / 已否决（保留理由，别被下一个 agent「补上」）

1. **不照 `docs/P6-readaloud-handoff.md:4-6` 重做播放器** —— 该文件写于播放器实现之前，
   现码已有 `AvPlayerSink` + `AudioPlayPage` 双引擎，照它做会产生并存两套实现。
2. **不引入 ExoPlayer 播放列表模型** —— 原项目本身就没有（`AudioPlayService.kt:271` 只 set 单条），
   「列表」是章节序列驱动；照搬播放列表是过度设计。
3. **不实现音频二进制批量下载** —— 原项目显式 `skipAudioBooks=true`（`BatchCacheDownloadUseCase.kt:35`），
   这是刻意选择而非遗漏；补它要先解决版权与存储口径。
4. **不把 `BookChapter.resourceUrl` 当音频真源** —— 全仓零引用，注释误导。
5. **不改搜索页 / 搜索结果增量渲染** —— `a2b46d8` 刚修完卡顿闪退，本专题与它无关。
6. **不打包源信息 / 不把书源规则写进仓库** —— 用户明确要求按需下载+校验，规避版权风险。
7. **不按 subagent 报告里的路径直接动手** —— 本轮实测发现两处路径错误：
   `AudioPlay.kt` 实际在 `P/model/`（非 `P/model/webBook/`）、
   `ExoPlayerHelper.kt` 实际在 `P/help/exoplayer/`（非 `P/help/book/`）。**行号正确、目录写错**，
   所有路径以本文实测为准。

---

## 9. 接手顺序建议

1. 先读 `HANDOFF-AUDIO-READER-VERIFY.md`，按 V1 做环境自检（尤其确认装的是含 `a2b46d8` 的包）。
2. 按 V2~V5 上机验证播放与朗读真实行为（本轮零设备证据，这一步不能省）。
3. 确认 P0 三项是否真缺；只有确认后才动代码，**一次只做一项**。
4. P1/P2 按用户拍板范围推进，不要一次全做。

**交付回报要求**：分别报「代码证据」（grep/单测）与「实测证据」（真机操作），
未上机的项明确写「真机未验」，不要用「测试通过」代替。
