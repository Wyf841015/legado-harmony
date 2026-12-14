# 参考项目漫画阅读实现分析（2026-12-14）

来源：`/vol2/1000/legado-ref/app/src/main/java/io/legado/app/ui/book/manga/`

## 1. 5 种阅读模式，用户显式选择，不自动判定
`config/MangaScrollMode.kt`：PAGE_LEFT_TO_RIGHT(1)/PAGE_RIGHT_TO_LEFT(2)/
PAGE_TOP_TO_BOTTOM(3)/WEBTOON(4)/WEBTOON_WITH_GAP(5)。
`MangaReaderScreen.kt:330-343` 用 when(scrollMode) 分派：前3档走 Pager 翻页，
后2档走 LazyColumn 条漫。两条渲染路径完全独立。

→ 验证：我们的 isFlipMode 自动判定（靠 imgRatios 猜条漫）是错误方向，
  已回退为「仅看 mangaFlipMode 档位」，与参考项目一致。

## 2. 3×3 九宫格点击 + 每格动作可配置
`mangaClickRegionIndex()` 切 9 格；`performMangaClickAction()`：
-1=无 0=菜单 1=下一页 2=上一页 3=下一章 4=上一章。
默认 TR=1/ML=2/MC=0/MR=1/BL=2/BC=1/BR=1，全部可在设置改（PreferKey.mangaClickAction*）。
我们的三段点击（左30/中40/右30）是简化版，缺上下章点击区、不可配置。

## 3. 跨章用过渡项 + 预加载
ChapterTransition/ChapterEdge 作为真实 item 插进 pages；翻到过渡卡自动
RequestAdjacentChapter 预加载相邻章；nextPageItemIndex() 跳非页项防卡章末。
我们是章末直接 jump()，无过渡卡/预加载。

## 4. 条漫精细处理
- buildMangaWebtoonRows：超长条图按 Constraints 上限拆多行（issue #2475）
- MangaWebtoonViewportAnchor：存 图片key+项内偏移+宽高比，配置变化/跨章前插后精确还原
- NestedScrollConnection.onPostScroll 检测章边界滚动换章
- telephoto 双击缩放 + clampZoomPan 平移钳制
- 预加载按像素距离（前4屏/后2屏）非页数

## 对比表
| 维度 | 参考 | 我们 |
|---|---|---|
| 模式 | 5档显式 | 8档翻页方式，条漫靠切滚动档 |
| 点击 | 3×3可配置 | 三段固定 |
| 章末 | 过渡卡+预加载 | 直接jump |
| 超长图 | 分段渲染 | 整张Image |
| 进度 | key+项内偏移锚点 | visibleStart页码 |
| 缩放 | telephoto双击 | 简单版 |

## 实施结果（2026-12-14）
- ✅ P1-A 进度锚点：按「书+章」存图片 URL key（AppPrefs），恢复时按 key 精确定位，页码兜底
- ✅ P1-B 九宫格点击：3×3 分区，每格动作可配置（无/菜单/上下页/上下章），
  更多菜单「九宫格点击设置」循环切换；条漫下上下页=滚动一屏
- ✅ P2-A 章末过渡卡：翻到章末先显示预告卡 + 预加载相邻章，再翻才换章（点击/卷曲档一致）
- ⏸ P2-B 超长图分段渲染：评估后不做。参考项目分段是为 Compose Constraints 硬上限
  （issue #2475）；本工程已有 MAX_DECODE_SIDE=4096 + decodeSizeOf 纹理上限压缩的等价防护，
  且分段会把「一页一项」变成多项、牵动进度/预取/缩放全部索引语义，风险大于收益。

## 可借鉴优先级（原始评估）
P1：进度锚点改为 key+偏移（解决我们 P1-4 那类页位错乱的根源）
P1：九宫格点击（加上下章区 + 可配置）
P2：章末过渡卡 + 相邻章预加载（平滑跨章）
P2：超长条图分段渲染（超大图内存/渲染上限）
