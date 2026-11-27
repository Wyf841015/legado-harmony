# P4 UI 层实施方案

> P4 是**整个重写里工作量最大的一块**：legado 的 `ui/` 是 837 文件 / 9122 KB，占源码一半以上。
> 本文定的是「怎么在 ArkUI 里把它做出来」，不是逐文件搬运计划。

---

## 1. 与 Compose 的根本差异

| 维度 | legado (Compose) | 鸿蒙 (ArkUI) | 影响 |
|---|---|---|---|
| 声明式 UI | `@Composable` 函数 | `@Component struct` + `build()` | 结构可对应，但 ArkTS 的 `build()` 是**唯一** UI 构建入口，其他方法不能叫这个名字（检查器会把方法体当 UI 树清空） |
| 状态 | `mutableStateOf` / `StateFlow` | `@State` / `@Observed`+`@ObjectLink` / `@Watch` | 嵌套对象需要 `@Observed` 类 + `@ObjectLink` 子组件，不能像 Compose 那样随便 `copy()` |
| 主题 | `CompositionLocal` 隐式传递 | 显式传参 / `@StorageLink` 全局 | 颜色必须从 `theme/ThemeTokens.ets` 显式取 |
| 导航 | Navigation-Compose | `Navigation` + `NavPathStack` | 路由栈需显式管理 |
| 绘制 | `Canvas` DrawScope | `Canvas` + `CanvasRenderingContext2D` | 都支持，但 API 不同 |
| 列表 | `LazyColumn` | `List` + `ListItemGroup` / `LazyForEach` | 大列表必须 `LazyForEach` + `IDataSource`，否则卡 |

---

## 2. 阅读器分页引擎（最难的一块）

`ReaderCanvasSurface.kt` 197KB 是自绘 Canvas 的仿真翻页，**不可能一次照搬**。分三期：

### 一期（P4.1）：能读、能翻、位置准确
**分页算法**——用系统文本测量，不要自己算字宽：

```typescript
// @ohos.arkui.UIContext 提供 MeasureUtils
const measureUtils = uiContext.getMeasureUtils();
const size = measureUtils.measureTextSize({
  textContent: chunk,
  fontSize: fontSize,          // vp
  fontFamily: fontFamily,
  constraintWidth: pageWidth,  // 页宽
  lineHeight: lineHeight,
  maxLines: 10000,
});
// size.height 与页高比较，二分查找「正好填满一页」的字符数
```

**要点**：
- `measureText` 只测单行宽度；**必须用 `measureTextSize`**（支持 `constraintWidth` + `maxLines`）
- 二分查找：`lo=0, hi=剩余字符数`，每次测 `text.slice(0, mid)` 的高度，找到 ≤ 页高的最大 mid
- **分页结果必须缓存**（每章一次），否则每次翻页都重算，长章节会卡
- 页码位置（`durChapterPos`）在 legado 里是**字符索引**，不是页号 → 分页缓存必须能反查「某字符索引在第几页」

### 二期（P4.2）：翻页动画
- 覆盖/滑动/无动画：`Swiper` 容器直接搞定（3 种 `SwiperDisplayMode` 或自定义 transform）
- 仿真翻页（卷曲）：`Canvas` 自绘 + `Matrix4` 变换，或对着 `ReaderCanvasSurface.kt` 移植几何算法
- **建议先做 Swiper 版**，仿真翻页留到二期末

### 三期（P4.3）：排版高级特性
段距/首行缩进/字间距/标点悬挂/图片混排/自定义字体/繁简转换

---

## 3. 页面清单与优先级

| 页面 | 参考源 | 优先级 | 依赖 |
|---|---|---|---|
| 书架 | `ui/main/bookshelf/BookshelfScreen.kt` 106KB | **P4.1** | BookRepository ✅ |
| 阅读页 | `feature/reader/*` + `ReadBookController.kt` 165KB | **P4.1** | ChapterRepository ✅ |
| 目录/书签 | `ui/book/read/*` | P4.2 | BookmarkRepository |
| 书籍详情 | `ui/book/info/BookInfoScreen.kt` 108KB | P4.2 | BookRepository + AnalyzeRule ✅ |
| 搜索 | `ui/main/search/*` | P4.2 | BookSourceRepository + AnalyzeRule ✅ |
| 书源管理 | `ui/config/bookSource/*` | P4.3 | BookSourceRepository |
| 设置 | `ui/config/*` 87 文件 698KB | P4.3 | — |
| 发现/订阅 | `ui/rss/*` | P4.4 | P6 |

---

## 4. 数据流约定

```
UI (@Component)
   ↓ 只调 Repository 的公开方法
Repository (data/repository/)   ← P1，已就绪
   ↓ 只调 DAO
DAO (data/dao/)                 ← P1，已就绪（RdbStore 注入）
   ↓ SQL
relationalStore
```

**规则**：
- UI 层**不许**出现 SQL、不许 `new XxxDao(store)`
- 耗时操作（解析书源、加载章节）必须 `async`，UI 用 `@State` + `await` 更新
- 大列表（书架 > 200 本、目录 > 5000 章）必须 `LazyForEach` + 实现 `IDataSource`

---

## 5. ArkUI 组件库先行

P4 依赖 P3 的组件库（`ui/AppDialog` / `ToastHelper` / `BottomSheet` / `LoadingView` / `ListItem`）。
这些已在 P3 派发中。缺的后续补：
- `DropDownMenu`（排序/筛选）
- `SearchBar`
- `SegmentedControl`（Tab 切换）
- `Slider`（字号/亮度调节）
- `ColorPicker`（阅读背景色）
- `NumberStepper`

---

## 6. 已知风险（真机才能验的）

| 风险 | 说明 |
|---|---|
| `measureTextSize` 精度 | 声明说返回 `SizeOptions`，但真机字体度量与预期可能有偏差，会导致分页多/少一字 |
| `LazyForEach` 性能 | 5000 章目录滑动是否流畅需实测 |
| 长文本 `Text` 组件性能 | 单章 3 万字一次性塞 `Text` 可能卡，必要时按页切分渲染 |
| Canvas 仿真翻页帧率 | 60fps 目标，需真机验证 |
| `@Observed` 嵌套刷新 | 书籍对象嵌套 `ReadConfig` 时更新可能不触发重绘，需拆成扁平状态 |

---

## 7. 交付策略

**能跑通的主线优先**：书架 → 阅读（Swiper 版翻页）→ 目录 → 详情 → 搜索。
装饰性/高级功能（仿真翻页、AI、朗读 UI、漫画）放最后。

每完成一个页面：跑类型检查 → commit → 记录到 `TASKS.md` 进度台账。
