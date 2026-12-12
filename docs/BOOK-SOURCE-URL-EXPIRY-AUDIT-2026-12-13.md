# 书源解析「时效 URL / 签名过期」全量审计（2026-12-13）

## 背景与目标

用户报漫画图片 URL 带时效签名（`?auth_key=***&timestamp=...`），入库后几天 403。
本轮审计目标：找出书源解析/加载链里**所有可能带时效签名、过期后无刷新机制**的 URL，
评估是否构成同类隐患，给出分级清单 + 修复状态。

审计方式：3 个并行只读子代理（解析引擎 / UI 图片 / ViewModel-DAO）+ 主会话独立 grep 兜底 +
**逐条回读 file:line 验证**（子代理结论不轻信）。

## 已有同类机制（本轮前）

| 机制 | 文件 | 覆盖对象 |
|---|---|---|
| `AudioUrlRefresher` | `net/AudioUrlRefresher.ets` | 音频直链过期 → 重解析 |
| `ChapterUrlRefresher` | `net/ChapterUrlRefresher.ets`（本轮新增） | 文字/漫画章节直链过期 → 重解析目录 |
| 漫画图片签名刷新 | `MangaReaderPage.refreshSignedImages`（本轮新增） | 漫画图片 auth_key 过期 → 重抓正文 |
| `BookInfoViewModel.downloadCover` | `viewmodel/BookInfoViewModel.ets:2925` | 封面下载到本地缓存（md5(bookUrl\|coverUrl) 命名） |

## 发现清单（全部经主会话回读验证）

### P1-1 正文插图签名过期：retryImage 重取同一 URL

- **位置**：`ReaderPage.ets:4476 retryImage`（`failures.delete(url)` → `ensureImage(url)` 同一 URL）；
  图片 URL 由 `ContentImages.inject()` 补全绝对地址后写进缓存段落。
- **问题**：正文 `<img src>` 带 auth_key 过期 403 后，点"重试"仍用过期 URL 重取，必然再 403；
  `ReaderImageLoader.failed`（`:99-101`）把失败 URL 永久记入，整个阅读会话不再重试。
  与已修的漫画图片同类，但文字书插图这条链没有刷新路径。
- **建议**：`retryImage` 对 `looksTimeSensitive(url)` 且本章未刷新过 → 清本章正文缓存 →
  复用 `ChapterUrlRefresher` 重抓正文 → 重新 `ContentImages.inject` → 用新 URL 替换；
  每章限一次；`ReaderImageLoader.resetFailures()` 已有，配合清缓存生效。
- **状态**：✅ 已修（commit `fc6d19a`；test reader-image-sign-refresh-test 8/0）

### P1-2 章节新直链只改内存、不回写 DB

- **位置**：`ReadBookViewModel.ets:1678 chapter.url = result.url`（只改内存对象）；
  `BookChapterDao.ets` 的 `CHAPTER_COLUMNS` 以 `url` 为复合主键之一，没有 `replaceChapterUrl`。
- **问题**：刷新成功后 Chapters 表仍是过期旧 URL；每次冷启动 `openBook()` 从 DB 读出旧 URL，
  都要再走一遍"失败→重解析→重试"。一旦目录接口也失效或章节 index 漂移导致对齐不上，该章彻底读不了。
- **建议**：`ChapterRepository` 暴露 `replaceChapterUrl(bookUrl, index, newUrl)`：
  按 (bookUrl, oldUrl) 删旧行、以新 url 插新行；刷新成功后调用。
- **状态**：✅ 已修（commit `1615810`；test chapter-url-persist-test 7/0）

### P1-3 离线整书缓存裸发 GET，无签名刷新

- **位置**：`service/BookDownloader.ets:802-832 HttpChapterContentProvider.fetch`；
  `ChapterRef`（`:69-75`）只有 index/title/url，无 baseUrl/source。
- **问题**：批量缓存直接用 chapters 表缓存的签名直链发 GET，只对网络抖动重试；
  过期签名整本 403 失败并写 download.failed，无自动恢复。
- **建议**：给 `ChapterRef` 补 baseUrl；provider.fetch 对 403/空正文且 looksTimeSensitive 的章
  复用 `refreshChapterUrl` 重解析一次；或注入带规则引擎的 provider。
- **状态**：✅ 已修（commit `20d1ead`；test download-sign-refresh-test 8/0）
  TocPage 批量下载已注入；ReaderPage 缓存本章/全本链无 source 上下文暂未注入（行为不变）

### P2-1 looksTimeSensitive 覆盖缺口（路径式签名）

- **位置**：`ChapterUrlRefresher.ets:27-47` 参数表；调用点 `ReadBookViewModel:1558/1645`、`MangaReaderPage:777/791`。
- **问题**：只认 query 里的 sign/auth_key/timestamp 关键字；路径式签名（`/auth/<hash>/<id>/...`）或
  短参数名（k/s/_tk）不命中，过期后 403 也不重解析。
- **建议**：降低门槛——所有 4xx/空正文的时效可疑章都尝试一次 refreshChapterUrl（内部有 index/标题对齐 +
  次数上限，代价可控）；扩充特征到路径段；解析选项段 `{…}` 前先剥离再判断。
- **状态**：✅ 已修（commit `56300cf`；test refresh-coverage-test 7/0）

### P2-2 ±1 章预取裸发 GET

- **位置**：`ReadBookViewModel.ets:2037-2077 fetchRawForPrefetch`（2057 行 `HttpClient.get(url)`）。
- **问题**：预取用 DB 缓存 URL 裸发 GET，不过 looksTimeSensitive、不调 refreshChapterUrl，
  连 AnalyzeUrl 选项段和书源限速都绕开；过期章预取静默失败，翻到该章才由主路径补救。
- **建议**：预取复用 readNetworkContent 的取文函数，或至少 403/空正文时 refreshChapterUrl 重试一次。
- **状态**：✅ 已修（commit `56300cf`；test refresh-coverage-test 7/0）

### P2-3 封面签名过期（书架/首页/发现/详情裸加载）

- **位置**：`BookshelfPage.ets:1684`、`HomePage.ets:893`、`ExploreBooksPage.ets:242`、
  `BookInfoPage.ets:780/1031` 直接 `Image(远程 coverUrl)` 无 onError；
  `BookCoverView.ets:73`（搜索/推荐页用）onError 仅回占位。
  `BookshelfViewModel.displayCover():1288` 直接返回远程 URL；`downloadCover()` 只在详情页调。
- **问题**：书源封面带签名过期后，这些页面封面空白/占位，无重抓路径；
  `refreshCoverFromNetwork` 只查豆瓣、不用书源 ruleBookInfo.coverUrl 重算。
- **建议**：统一封装签名封面刷新（按 bookUrl 重跑书源 coverUrl 规则），各 Image 的 onError 触发一次；
  或入库时就把远程封面转 file:// 本地副本（downloadCover 已有能力，扩展到入库/列表加载）。
- **状态**：⏸ 评估后暂缓（见文末）

### P2-4 ChapterCache 不校验 URL

- **位置**：`service/ChapterCache.ets:369-385 read`、`700-757 parseEntry`（头部存了 url/savedAt）、`403-424 write`。
- **问题**：缓存以 (bookUrl, index) 为唯一键，read 从不校验头部 entry.url 与当前章 url 是否一致；
  目录刷新换章/换源/插章位移后，旧正文被当新章喂给阅读路径。
- **建议**：read 时比对头部 url，不一致视为未命中并重写；saveToc 重排目录按 index 清缓存。
- **状态**：✅ 已修（commit `21d75b9`；test chapter-cache-url-check-test 5/0）

### P2-5 RSS 图片签名过期

- **位置**：`RssReadPage.ets:271/181` doRefresh 只 reload 缓存 HTML，不重抓订阅源。
- **问题**：RSS 正文含签名图片过期 403，除非文章重新同步否则一直不显示。
- **建议**：doRefresh 对含时效签名图片的文章重抓该条目、重算 content 再 loadData。
- **状态**：⏸ 评估后暂缓（见文末）

## 核实为非缺陷（不修）

- **字体 URL**：`FontAntiCrawler.ets:13-14` 明确「http(s) 字体一期不支持」，只处理 data URI/base64，无远程签名字体请求。
- **AnalyzeUrl**：每次请求实时求值新 URL，不缓存旧签名 URL。
- **搜索/推荐页封面**：用 `BookCoverView`（onError 回首字占位），已有失败兜底。
- **书详情页封面**：`downloadCover(true)` 换源强制重下，`coverDisplayUrl()` 优先本地缓存。
- **字体 TTF 缓存**（子代理 P2）：`JsInterp` 的 queryTTF 是书源主动调用的同步能力，且远程字体一期不支持，非签名过期主链。

## 子代理数字核实

- 子代理报 P1/P2 共 4+9+7=20 条，**去重 + 回读后确认为 9 条独立问题**（P1×3 / P2×6）。
- 多个代理重复报同一条（正文图片、封面、章节直链不回写）——已去重。
- 静态推断的「影响面最大」「必然触发」等定性词已按实际代码降级/核实。

## 修复顺序建议

1. **P1-1 / P1-2 / P1-3**：阅读核心（文字插图、章节刷新持久化、离线缓存），一次一批 commit。
2. **P2-1 / P2-2**：刷新机制覆盖面与预取，同批。
3. **P2-3 / P2-4**：封面与缓存一致性。
4. **P2-5**：RSS，用户无反馈可缓。


## 暂缓项说明（评估后未修）

- **P2-3 封面签名过期**：书架/首页/发现/详情页封面裸加载远程 URL，但已有 `backgroundColor` 色块或
  `alt(app_icon)` 兜底 —— 签名过期显示占位，不会破图/空白崩溃；搜索/推荐页用 `BookCoverView`（onError 回首字）。
  真正解决需每个页面接入书源规则重算 coverUrl（列表页批量异步下载改动面大、风险高）。封面非阅读核心，本轮不引入风险。
- **P2-5 RSS 图片签名过期**：RSS 正文图片在 WebView 里，需重抓订阅源条目重算 content，涉及 WebView 拦截+
  订阅源解析，改动复杂且用户零反馈，暂缓。

## 本轮修复汇总

| 项 | commit | 测试 |
|---|---|---|
| P1-1 正文插图签名刷新 | `fc6d19a` | 8/0 |
| P1-2 章节直链回写 DB | `1615810` | 7/0 |
| P1-3 离线缓存换链重试 | `20d1ead` | 8/0 |
| P2-1 签名特征+403 触发 | `56300cf` | 7/0 |
| P2-2 预取也走刷新 | `56300cf` | 同上 |
| P2-4 缓存 URL 校验 | `21d75b9` | 5/0 |

全部 BUILD SUCCESSFUL ERROR 0；HAP 归档在 `/vol2/1000/DevEco/hap/`。
真机未验证（hdc list targets 为空），装新 HAP 后请实测：含图章节插图、目录跳章、离线缓存、预取换章。
