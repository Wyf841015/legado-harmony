# 书源解析「时效 URL / 签名过期」全量审计（2026-12-13）

## 背景与目标

用户报漫画图片 URL 带时效签名（`?auth_key=***&timestamp=...`），入库后几天 403。
本轮审计目标：找出书源解析/加载链里**所有可能带时效签名、过期后无刷新机制**的 URL，
评估是否构成同类隐患，给出分级清单。

## 已有同类机制（本轮前）

| 机制 | 文件 | 覆盖对象 |
|---|---|---|
| `AudioUrlRefresher` | `net/AudioUrlRefresher.ets` | 音频直链过期 → 重解析 |
| `ChapterUrlRefresher` | `net/ChapterUrlRefresher.ets`（本轮新增） | 文字/漫画章节直链过期 → 重解析目录 |
| 漫画图片签名刷新 | `MangaReaderPage.refreshSignedImages`（本轮新增） | 漫画图片 auth_key 过期 → 重抓正文 |
| `BookInfoViewModel.downloadCover` | `viewmodel/BookInfoViewModel.ets:2925` | 封面下载到本地缓存（md5(bookUrl\|coverUrl) 命名，签名变了路径也变） |

## 发现清单（持续更新）

> 状态：审计进行中；3 个并行子代理（解析引擎 / UI 图片 / ViewModel-DAO）结果待汇总。
> 本文件先记录主会话独立验证的发现，代理结果回来后交叉验证补充。

### 待确认-1 【P1 候选】书架/首页/发现页封面不走 downloadCover，签名过期后显示空白

- **位置**：
  - `viewmodel/BookshelfViewModel.ets:1288 displayCover()` 直接返回 `item.coverUrl`（远程签名 URL）
  - `pages/BookshelfPage.ets:1684 Image(this.coverOf(cell))` 无 onError
  - `pages/HomePage.ets:893 Image(row.coverUrl)` 无 onError
  - `pages/ExploreBooksPage.ets:242 Image(row.book.coverUrl)` 无 onError
- **问题**：`downloadCover()` 只在 `BookInfoPage:339/623` 调用，书架/首页/发现页从不下载封面到本地。
  这些页面直接加载远程封面 URL；若书源封面带签名且过期，403 → 封面空白。
  对比 `BookCoverView`（搜索/推荐页用）有 onError 回首字占位，上述页面连占位都没有（有 alt 兜底但 alt 常是 app_icon）。
- **评估**：封面不是阅读核心，显示空白不影响读；且缓存开关默认开、详情页会缓存。定 P1（体验退化），非 P0。
- **建议**：选项 A —— 给这几个 Image 补 `onError` 切首字占位（最小改动，跟 BookCoverView 一致）；
  选项 B —— 复用 downloadCover 做后台缓存（改动大，封面缓存命中率提升但签名过期本身仍需详情页刷新）。

### 核实为非缺陷

- 字体 URL：`FontAntiCrawler.ets:13-14` 明确「http(s) 字体一期不支持」，只处理 data: URI/base64，不存在远程签名字体请求。
- `AnalyzeUrl.ets`：每次请求都发新 URL（书源规则实时求值），不缓存旧的签名 URL；HttpClient 负责请求。
- 搜索页 `SearchPage` / 推荐页 `RecommendPage`：用 `BookCoverView`（onError 回首字），已有失败兜底。
- 书详情 `BookInfoPage`：`downloadCover(true)` 换源时强制重下，且 `coverDisplayUrl()` 优先 `cachedCoverPath`（本地）。

## 待补充

- 3 个并行子代理的发现（解析引擎 / UI 图片 / ViewModel-DAO），回来后逐条回读验证再合并。
