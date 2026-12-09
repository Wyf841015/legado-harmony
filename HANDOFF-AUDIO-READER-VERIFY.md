# HANDOFF VERIFY：有声 / 阅读 / 播放（接手第一件事）

> ## 🟡 已被更新的一批覆盖 —— 请走新清单
>
> 本文的验收项（V2 音频 URL 来源等）**技术内容仍然有效**，但环境前置已全部作废：
> 里头写的 HEAD `5b8d80e`、版本 1.0.7、产物 `com.wyf.legado-1.0.7-20261209-065527.hap`
> 都不是当前状态。
>
> **当前接手清单** → [`HANDOFF-AUDIT-FIX-VERIFY-2026-12-09.md`](HANDOFF-AUDIT-FIX-VERIFY-2026-12-09.md)
> （V1 环境自检已按现状重写：HEAD `7166300` / 1.0.8 / 必须重编重签 / 真机未连接）
>
> 本文 V2~V7 的**预期行为描述可以照用**，只是别用它的装包步骤。

> 配套状态文档：`HANDOFF-AUDIO-READER.md`。**先读那份的 §0 速览和 §8「刻意不做」**，再执行本清单。

**当前证据状态：零设备证据。** 本轮所有改动只过编译与单测，
`hdc list targets` = `[Empty]`，播放/朗读/高亮/续读**一次都没上过机**。
下面 V2~V7 每一项都必须在真机上走一遍，不能用「单测通过」代替。

**取数时间**：2026-12-09 · 工程 HEAD `5b8d80e` · 版本 1.0.7 · 产物 `com.wyf.legado-1.0.7-20261209-065527.hap`

---

## V1 环境自检（最先做，否则后面全是假 bug）

**为什么最高风险**：装了旧包，报的每个「功能不对」都是假的，双方会互相怀疑代码几轮。

**操作**

```bash
# 1) 确认源码 HEAD 与待推量
git -C /vol3/1000/hermes/legado-harmony log --oneline -1
git -C /vol3/1000/hermes/legado-harmony rev-list --count origin/master..HEAD

# 2) 确认产物含当前代码（两者应同一分钟内，且之后只有文档提交）
stat -c '%y %n' /vol2/1000/DevEco/hap/com.wyf.legado-1.0.7-20261209-065527.hap
git -C /vol3/1000/hermes/legado-harmony log -1 --format=%ad --date=iso -- entry/src/main/ets

# 3) 确认真机已连且装的是新版（连上后）
HDC=/vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/toolchains/hdc
$HDC list targets
$HDC shell "bm dump -n com.wyf.legado | grep -E 'versionName|updateTime'"
```

**预期**：HEAD=`5b8d80e`、待推=1（仅文档）；产物 `06:55:27`、源码 `06:55:28`；
设备上 `versionName=1.0.7` 且 `updateTime` 晚于产物时间。

**修复前行为**：源码权威产物是 `06:55:27` 那个包；更早的 `064139`/`230713` 等包不含搜索页增量渲染。

**边界**：若版本是 1.0.6 或 `updateTime` 早于 06:55，**停止验收，先重装**。
签名 profile 绑 UDID，换真机要重新生成；密码问用户要，不要猜、不要写进文件。

---

## V2 有声书：音频 URL 来源（P0）

**为什么高**：这是「有声书能不能播」的根。原项目 `resourceUrl` 是死字段（全仓零引用），
真源是 `WebBook.kt:402-405` 的「content 规则返回 URL，规则为空用章节 URL」。
照错字段会做出永远空的播放器。

**操作**：在书源里准备两条有声书：A 条配了 `content` 规则返回 `https://.../a.mp3`；
B 条不配 content 规则、章节 URL 本身就是音频直链。分别在 App 里加入书架 → 打开 → 点播放。

**预期**：A、B 都能起播，`AudioPlayPage`（`E/pages/AudioPlayPage.ets:170 createAVPlayer`）出现进度；
地址分别来自 content 规则结果与章节 URL。

**修复前行为**：若实现只读 `resourceUrl` 字段，A、B 都会拿到空 URL，表现为「点播放没反应 / 立刻结束」。

**边界**：
- content 规则返回的是相对路径时能否正确拼 baseUrl；
- 返回 m3u8 时是否退化成普通文件播放（见 V3）；
- 规则里有 `header`/`cookie` 时是否透传到 `AVPlayer`（见 V3）。

---

## V3 HLS / 自定义 header（P0）

**为什么高**：原项目仅靠 URL 含 `.m3u8` 触发（`P/help/exoplayer/ExoPlayerHelper.kt:48-49`），
无扩展名会退化；鸿蒙侧 `AVPlayer` 是否等价，静态代码看不出来，必须真机。

**操作**：用一条 m3u8 有声源 + 一条需要登录 cookie 的音频源，分别播放；
再故意用一条**没有 .m3u8 扩展名**但内容是 HLS 的 URL。

**预期**：前两条正常播；第三条若不支持，应有明确错误提示而不是卡在「加载中」。

**修复前行为**：无扩展名 HLS 在 `AVPlayer` 上可能报格式错或直接静默停；
需要 header 的源若没透传，会 403 → 播放失败但 UI 只显示「播放错误」。

**边界**：切后台再回前台是否继续播；锁屏后 MediaSession 控制是否还在
（`ReadAloudPage.ets:1018 setupMediaSession()`）。

---

## V4 朗读引擎切换与回退（P1）

**为什么高**：原项目 `getReadAloudClass()`（`P/model/ReadAloud.kt:85`）按是否多角色/变声，
在「系统直读 `TTSReadAloudService`」和「文件合成 `HttpReadAloudService`」之间切换；
切回时旧服务必须 stop。鸿蒙侧对应 `SystemTtsEngine` / `TtsEngine` 两条链，
切换残留会导致「关了多角色还在用云 TTS」或双份音频同时出声。

**操作**：设置里先选系统 TTS 朗读一章 → 打开多角色/会话变声再朗读同一章 →
关闭多角色再朗读一次。

**预期**：三次分别走系统、云/文件、系统；关闭后不再产生云请求；无双音叠加。

**修复前行为**：若回退路径没停旧引擎，会听到两段音频重叠或进度跳变。

**边界**：切章时正在合成中的请求要被取消；杀进程重启后引擎配置保持。

---

## V5 朗读游标与高亮（P1）

**为什么高**：原项目服务定位用 `chapterPosition`（`ReaderReadAloudChapter.kt:76`），
Canvas 高亮用 `paragraphIndex`（`ReaderCanvasSurface.kt:3258`）＋ cast 标记偏移，
**两条口径不一致**；「Default 切分」实际是整段（`ReadAloudContentSplit.kt:70-78`）而非句级。
鸿蒙侧对应 `ReaderPage.ets:3165 syncAloudMediaState()` / `:3367 followAloudPosition()`。

**操作**：朗读一章，分别在「默认 / 按符号 / 整段 / 整页」四种切分下，
手动翻页离开朗读位置，再点「回到朗读位置」。

**预期**：高亮段落与正在读的句子一致；手动翻页后跟随断开，点回归后重新对齐；
四种模式下都不串段。

**修复前行为**：若只改了切分模式没同步游标，会出现「读第 3 段、高亮第 1 段」。

**边界**：章首/章末、空段、纯符号段（上一轮已修 `SpeechSplitter.hasSpeakableText()`）、
代理对 emoji 偏移（`readaloud_splitter_test.js` 已覆盖静态逻辑，真机仍要验绘制）。

---

## V6 断点续读（P1）

**为什么高**：原项目写 `bookDao.upReadAloudProgress()`（`ReadAloudBookSession.kt:232`），
鸿蒙侧有声书对应 `AudioPlayPage.persistPosition():274`；
「写入成功」不等于「重启后能恢复」，中间隔着读取链路。

**操作**：播到某章 60% → 记录进度 → 强杀 App → 重开 → 进入同一本书。

**预期**：有声书从 60% 附近续播；朗读从同一章节位置续读；进度条数值一致。

**修复前行为**：只写了没读回，会从 0 或上次缓存位置开始，用户误以为「没记住」。

**边界**：切章后立刻杀进程（最后一章进度可能还没落盘）；
`chapter.end`（原项目用它存时长，`AudioPlay.kt:438-444`）在鸿蒙侧是否有等价字段。

---

## V7 播放失败兜底（P0）

**为什么高**：`AudioPlayPage` 头注释（`:13`）说所有原生调用都包 try/catch，
但**没有「换源 / 下一首」自动化**；原项目靠 `AudioPlay.next()`（`P/model/AudioPlay.kt:342-379`）
驱动章节序列。

**操作**：把当前音频 URL 改成 404 → 点播放；再准备一个正常章节 → 点「下一首」。

**预期**：404 显示人话 Toast（不是原始错误码），不卡死；「下一首」能跳过坏章节继续播。

**修复前行为**：若异常飞到 UI 线程，页面会闪退；若没有章节序列调度，只能手动重开页面。

**边界**：连续 3 个坏章节；播到最后一章点「下一首」；网络从 WiFi 切流量中途。

---

## V8 已知不一致 / 不要重复做

| 现象 | 结论 | 依据 |
|---|---|---|
| `docs/P6-readaloud-handoff.md:4-6` 说「UI 与真机播放器尚未实现」 | **文档过期**，现码已有双引擎 | `AvPlayerSink.ets:64`、`AudioPlayPage.ets:170` 实测✓ |
| `FEATURE-GAP-ANALYSIS.md:114` UI-038「句级控制缺」 | **疑似过时**，`ReadAloudPage.ets:1250/2110` 已有 | 接手先核实再做 |
| `ReadAloudPage.ets:1385 currentEngineName()` 注「没有调用点」 | 死代码，不是功能缺失 | 源码注释 |
| `BookChapter.resourceUrl`（原项目） | 死字段，全仓零引用 | grep 计数 = 1（仅声明） |
| 音频批量下载 | 原项目刻意 `skipAudioBooks=true` | `BatchCacheDownloadUseCase.kt:35` |
| `readaloud_splitter_test.js` 3 失败 | **既有真实 bug**（emoji 代理对切分丢字），连跑 2 轮一致、本轮未改源码 | 接手优先查；**不要放宽断言** |
| `book_source_viewmodel_test.js` 1 失败 | 拼音序口径不符，非本专题 | 439 通过 / 1 失败 |
| `bookshelf_viewmodel_test.js` 1 失败 | 测试环境无真实 RdbStore，非产品 bug | 232 通过 / 1 失败 |

---

## 回报模板

```
代码证据：grep / 单测（写明哪条命令、多少通过）
实测证据：真机操作 + 看到什么（未做就写「真机未验」）
未做项：  明确列出，不用「测试通过」代替
```
