/**
 * 搜索页 —— 只做属性绑定与事件转发
 *
 * 迁移自 legado:
 *   · ui/main/search/SearchScreen.kt（搜索框 + 历史/热词 + 结果列表 + 每源进度）
 *   · ui/widget/components/book/SearchBookItem.kt（结果行：封面 / 书名 / 作者 / 来源徽标 / 最新章节）
 *   注：`.reference/legado-with-MD3` 未同步 `ui/main/search/` 目录，界面语义按 SearchBookItem.kt
 *   与 SearchRepository.kt 的字段口径重写。
 *
 * 结构对应关系：
 *   · 顶部：复用 ui/SearchBar（自带历史下拉 + 防抖 + 清空/取消/回车）
 *   · 未搜索时：搜索历史 + 热词面板（点一下直接搜）
 *   · 搜索中：进度行（已完成源数/总数 + 命中书数）+ 可展开的「每源状态」面板
 *   · 主体：结果列表（书名 / 作者+分类+字数 / 来源徽标 / 最新章节），点击进详情
 *   · 空态 / 错误态：ui/LoadingView 三态组件
 *
 * ⚠️ 本文件里**没有任何会算错的逻辑**：并发调度、限流、逐步合并去重、取消、错误隔离、
 * 关键字历史全在 viewmodel/SearchViewModel.ets（普通 class，可被 .compiler 真检查 +
 * Node 断言，验证脚本 test/search_viewmodel_test.js）。
 * 原因见 docs/UI-layer-verification-limits.md：检查器会清空 build() 体，build() 内零类型检查。
 * 这里留下的非 build 方法只有「取色 token」「派生文案判定」「事件转发」三类。
 */

import { router } from '@kit.ArkUI';
import {
  RdbSearchKeywordStore,
  SearchListener,
  SearchResultCell,
  SearchSnapshot,
  SearchSourceRow,
  SearchSourceStatus,
  SearchState,
  SearchSummary,
  SearchViewModel,
} from '../viewmodel/SearchViewModel';
import { SearchBar, SearchChangeSource, SearchHistoryEvent, SearchQueryEvent } from '../ui/SearchBar';
import { LoadingState, LoadingView } from '../ui/LoadingView';
import { ToastHelper } from '../ui/ToastHelper';
import {
  Md3ColorScheme,
  MD3_ELEVATION_LEVEL1,
  MD3_RADIUS_LARGE,
  MD3_RADIUS_MEDIUM,
  MD3_RADIUS_FULL,
  MD3_STATE_PRESS_OPACITY,
  MD3_TOUCH_TARGET_MIN,
  ThemeTokens,
} from '../theme/ThemeTokens';
import { BookSourceRepository } from '../data/repository/BookSourceRepository';
import { BookRepository } from '../data/repository/BookRepository';

/** 全局色板缓存键（P4 主题切换写这里） */
const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';

/** 页面内边距（vp） */
const PAGE_PADDING: number = 16;
/** 结果行间距（vp） */
const ROW_GAP: number = 8;
/** 结果行内边距（vp） */
const ROW_PADDING: number = 8;
/** 封面尺寸（vp） */
const COVER_WIDTH: number = 52;
const COVER_HEIGHT: number = 72;
const COVER_RADIUS: number = 8;
/** 字号（fp） */
const TITLE_FONT_SIZE: number = 16;
const SUBTITLE_FONT_SIZE: number = 12;
const CHAPTER_FONT_SIZE: number = 12;
const BADGE_FONT_SIZE: number = 10;
const SECTION_FONT_SIZE: number = 13;
const PROGRESS_FONT_SIZE: number = 12;
const COVER_INITIAL_FONT_SIZE: number = 22;
/** 徽标尺寸（vp） */
const BADGE_HEIGHT: number = 18;
const BADGE_PADDING_H: number = 6;
/** 每源状态面板最大高度（vp） */
const SOURCE_PANEL_MAX_HEIGHT: number = 200;
/** 每源状态行高（vp） */
const SOURCE_ROW_HEIGHT: number = 32;
/** 未命中颜色/不透明度 */
const SECONDARY_TEXT_OPACITY: number = 0.62;
const DISABLED_OPACITY: number = 0.38;
/** 封面占位底色有几种（页面把它映射到容器色 token） */
const COVER_TINT_COUNT: number = 4;
/** 热词/历史 chip 高度（vp） */
const CHIP_HEIGHT: number = 32;
const CHIP_PADDING_H: number = 12;
/** 详情页路由（由书籍详情任务提供；未注册时 push 会被 catch 住） */
const BOOK_INFO_PAGE_URL: string = 'pages/BookInfoPage';
/** 文案 */
const TEXT_HISTORY: string = '搜索历史';
const TEXT_HOT_WORD: string = '大家都在搜';
const TEXT_CLEAR: string = '清空';
const TEXT_SOURCE_PANEL: string = '书源状态';
const TEXT_RETRY: string = '重试';
const TEXT_SHELF_BADGE: string = '已在书架';
const TEXT_PROGRESS_TAP: string = '查看';

/** 未显式传入色板时的兜底：优先 AppStorage 全局色板，否则 MD3 亮色基准 */
function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 取书源仓储：DB 未初始化时不抛到 UI 线程，交给 ViewModel 报错态 */
function trySourceRepository(): BookSourceRepository | null {
  try {
    return BookSourceRepository.fromProvider();
  } catch (raw) {
    const err = raw as Error;
    const reason: string = err !== null && err !== undefined && err.message !== undefined
      ? err.message : `${raw}`;
    console.warn('[SearchPage] 书源仓储不可用: ' + reason);
    return null;
  }
}

/** 取书籍仓储（查重 / 加入书架）；不可用时返回 null */
function tryBookRepository(): BookRepository | null {
  try {
    return BookRepository.fromProvider();
  } catch (raw) {
    console.warn('[SearchPage] 书籍仓储不可用');
    return null;
  }
}

/**
 * 页面挂的 listener：VM 每源结束都会推一次。
 * 这里只做「搜索结束后提示一次汇总」，其余交给 @Observed 字段驱动 UI ——
 * 逐步返回本身不依赖 listener（listener 是给非绑定型副作用的出口）。
 */
class PageSearchListener implements SearchListener {
  onStateChanged(state: number): void {
    console.info(`[SearchPage] 搜索态 → ${state}`);
  }

  onSourceSettled(row: SearchSourceRow): void {
    console.info(`[SearchPage] ${row.name} ${row.statusText()} ${row.detailText()}`);
  }

  onResultsChanged(snapshot: SearchSnapshot): void {
    console.info(`[SearchPage] 逐步返回 ${snapshot.finished}/${snapshot.total} 源，${snapshot.resultCount} 本`);
  }

  onSearchFinished(summary: SearchSummary): void {
    if (summary.state === SearchState.CANCELLED) {
      ToastHelper.short('已取消搜索');
      return;
    }
    ToastHelper.short(summary.summaryText());
  }
}

@Entry
@Component
struct SearchPage {
  /** 全部派生状态都在这一个 @Observed 对象里（字段扁平，见 ViewModel 文件头） */
  @State private vm: SearchViewModel = new SearchViewModel(trySourceRepository(), tryBookRepository());
  /** 主题色板（P4 主题服务写入 AppStorage） */
  @StorageLink('appColorScheme') private colors: Md3ColorScheme = resolveColors();
  /** 搜索框文本（SearchBar 用 @Link 双向绑定） */
  @State private query: string = '';
  /** 每源状态面板是否展开 */
  @State private showSourcePanel: boolean = false;

  /* ═══════════ 生命周期 ═══════════ */

  aboutToAppear(): void {
    this.vm.setKeywordStore(RdbSearchKeywordStore.fromProvider());
    this.vm.setListener(new PageSearchListener());
    this.loadHistory();
  }

  aboutToDisappear(): void {
    // 离开页面就停手：取消只置标志位，不抛异常
    this.vm.cancel();
    this.vm.setListener(null);
  }

  /* ═══════════ 非 build 逻辑（取色 + 派生判定 + 事件转发） ═══════════ */

  /** 读搜索历史（异步，失败只记日志；VM 内部已兜底） */
  private loadHistory(): void {
    this.vm.loadHistory().catch((raw: ESObject): void => {
      console.warn('[SearchPage] 读取历史失败: ' + `${raw}`);
    });
  }

  /** 发起搜索：关键字为空给提示，不打扰 ViewModel */
  private doSearch(word: string): void {
    const trimmed: string = word.trim();
    if (trimmed.length === 0) {
      ToastHelper.short('请输入搜索关键字');
      return;
    }
    this.showSourcePanel = false;
    const task: Promise<SearchSummary> = this.vm.search(trimmed);
    task.then((): void => {
      // 收尾提示由 PageSearchListener.onSearchFinished 负责，这里只兜底日志
      console.info('[SearchPage] 搜索结束');
    }).catch((raw: ESObject): void => {
      console.error('[SearchPage] 搜索异常: ' + `${raw}`);
    });
  }

  /** 搜索框输入变化（已防抖）：只做「清空时回初始态」这一件事，不自动搜索 */
  private handleQueryChange(event: SearchQueryEvent): void {
    if (event.query.length === 0 && event.source === SearchChangeSource.CLEAR) {
      this.vm.reset();
      this.showSourcePanel = false;
    }
  }

  /** 回车/搜索键：立刻搜 */
  private handleSubmit(event: SearchQueryEvent): void {
    this.doSearch(event.query);
  }

  /** 点「取消」：收起搜索态 */
  private handleCancel(): void {
    this.vm.cancel();
    this.showSourcePanel = false;
  }

  /** 点历史/热词：直接搜 */
  private handleHistoryPick(event: SearchHistoryEvent): void {
    this.doSearch(event.keyword);
  }

  /** 点「清空历史」 */
  private handleHistoryClear(): void {
    this.vm.clearHistory().then((): void => {
      ToastHelper.short('已清空搜索历史');
    }).catch((raw: ESObject): void => {
      console.warn('[SearchPage] 清空历史失败: ' + `${raw}`);
    });
  }

  /** 点结果行：进书籍详情（详情页由书籍详情任务提供，未注册时提示） */
  private openBook(cell: SearchResultCell): void {
    const params: Record<string, ESObject> = {
      bookUrl: cell.bookUrl,
      origin: cell.origin,
      name: cell.name,
      author: cell.author,
    };
    const options: router.RouterOptions = { url: BOOK_INFO_PAGE_URL, params: params };
    router.pushUrl(options).catch((raw: ESObject): void => {
      console.warn('[SearchPage] 打开详情页失败: ' + `${raw}`);
      ToastHelper.short(`书籍详情页尚未接入：${cell.name}`);
    });
  }

  /** 重试：拿当前关键字再搜一次 */
  private retry(): void {
    this.doSearch(this.vm.keyword.length > 0 ? this.vm.keyword : this.query);
  }

  /** 展开/收起每源状态面板 */
  private toggleSourcePanel(): void {
    this.showSourcePanel = !this.showSourcePanel;
  }

  /** 是否显示历史/热词面板（还没开始搜、也没有结果时） */
  private showSuggest(): boolean {
    if (this.vm.state !== SearchState.IDLE) {
      return false;
    }
    return this.vm.historyWords.length > 0 || this.vm.hotWords.length > 0;
  }

  /** 空态/错误态：有错误文案或全部失败时画错误态（带重试），否则画空态 */
  private emptyState(): LoadingState {
    if (this.vm.errorText.length > 0) {
      return LoadingState.ERROR;
    }
    if (this.vm.totalSources > 0 && this.vm.failedCount === this.vm.totalSources) {
      return LoadingState.ERROR;
    }
    return LoadingState.EMPTY;
  }

  /** 加载态文案：「正在搜索 12/20 源…」 */
  private loadingText(): string {
    return `正在搜索 ${this.vm.finishedSources}/${this.vm.totalSources} 源…`;
  }

  /** 每源状态圆点颜色 */
  private sourceStatusColor(row: SearchSourceRow): number {
    if (row.status === SearchSourceStatus.SUCCESS) {
      return this.colors.primary;
    }
    if (row.status === SearchSourceStatus.FAILED) {
      return this.colors.error;
    }
    if (row.status === SearchSourceStatus.RUNNING) {
      return this.colors.tertiary;
    }
    return this.colors.onSurfaceVariant;
  }

  /** 进度条颜色：取消态灰掉 */
  private progressColor(): number {
    return this.vm.state === SearchState.CANCELLED ? this.colors.onSurfaceVariant : this.colors.primary;
  }

  /** 结果行封面占位底色（按书名散列到容器色 token，避免一片同色） */
  private coverTint(cell: SearchResultCell): number {
    const name: string = cell.name;
    let hash: number = 0;
    for (let i = 0; i < name.length; i++) {
      hash = (hash * 31 + name.charCodeAt(i)) | 0;
    }
    const index: number = Math.abs(hash) % COVER_TINT_COUNT;
    if (index === 0) {
      return this.colors.primaryContainer;
    }
    if (index === 1) {
      return this.colors.secondaryContainer;
    }
    if (index === 2) {
      return this.colors.tertiaryContainer;
    }
    return this.colors.surfaceContainerHighest;
  }

  /** 封面占位字的颜色 */
  private coverInitialColor(cell: SearchResultCell): number {
    return this.colors.onSurfaceVariant;
  }

  /** 来源徽标文字色 */
  private badgeTextColor(): number {
    return this.colors.onPrimaryContainer;
  }

  /** 来源徽标底色 */
  private badgeBackground(): number {
    return this.colors.primaryContainer;
  }

  /** 结果行按下态底色 */
  private rowPressedBackground(): number {
    return Md3ColorScheme.withAlpha(this.colors.onSurface, MD3_STATE_PRESS_OPACITY);
  }

  /** chip 底色 */
  private chipBackground(): number {
    return this.colors.surfaceContainerHigh;
  }

  /* ═══════════ UI 片段（纯声明，无逻辑） ═══════════ */

  @Builder
  suggestPanel() {
    Column() {
      if (this.vm.historyWords.length > 0) {
        Row() {
          Text(TEXT_HISTORY)
            .layoutWeight(1)
            .fontSize(SECTION_FONT_SIZE)
            .fontColor(this.colors.onSurfaceVariant)

          Text(TEXT_CLEAR)
            .fontSize(SECTION_FONT_SIZE)
            .fontColor(this.colors.primary)
            .constraintSize({ minHeight: MD3_TOUCH_TARGET_MIN })
            .onClick(() => {
              this.handleHistoryClear();
            })
        }
        .width('100%')
        .height(MD3_TOUCH_TARGET_MIN)
        .alignItems(VerticalAlign.Center)

        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.vm.historyWords, (word: string) => {
            Text(word)
              .fontSize(SUBTITLE_FONT_SIZE)
              .fontColor(this.colors.onSurface)
              .height(CHIP_HEIGHT)
              .padding({ left: CHIP_PADDING_H, right: CHIP_PADDING_H })
              .backgroundColor(this.chipBackground())
              .borderRadius(MD3_RADIUS_FULL)
              .margin({ right: ROW_GAP, bottom: ROW_GAP })
              .onClick(() => {
                this.query = word;
                this.doSearch(word);
              })
          }, (word: string) => `h-${word}`)
        }
        .width('100%')
      }

      if (this.vm.hotWords.length > 0) {
        Text(TEXT_HOT_WORD)
          .width('100%')
          .fontSize(SECTION_FONT_SIZE)
          .fontColor(this.colors.onSurfaceVariant)
          .margin({ top: ROW_GAP, bottom: ROW_GAP })

        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.vm.hotWords, (word: string) => {
            Text(word)
              .fontSize(SUBTITLE_FONT_SIZE)
              .fontColor(this.colors.primary)
              .height(CHIP_HEIGHT)
              .padding({ left: CHIP_PADDING_H, right: CHIP_PADDING_H })
              .backgroundColor(this.chipBackground())
              .borderRadius(MD3_RADIUS_FULL)
              .margin({ right: ROW_GAP, bottom: ROW_GAP })
              .onClick(() => {
                this.query = word;
                this.doSearch(word);
              })
          }, (word: string) => `hot-${word}`)
        }
        .width('100%')
      }
    }
    .width('100%')
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: ROW_GAP })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  progressBar() {
    Row() {
      Text(this.vm.progressText())
        .layoutWeight(1)
        .fontSize(PROGRESS_FONT_SIZE)
        .fontColor(this.progressColor())
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      Text(this.vm.stateText())
        .fontSize(PROGRESS_FONT_SIZE)
        .fontColor(this.colors.onSurfaceVariant)
        .margin({ right: ROW_GAP })

      if (this.vm.sources.length > 0) {
        Text(this.showSourcePanel ? TEXT_SOURCE_PANEL + ' ▴' : TEXT_SOURCE_PANEL + ' ▾')
          .fontSize(PROGRESS_FONT_SIZE)
          .fontColor(this.colors.primary)
          .constraintSize({ minHeight: MD3_TOUCH_TARGET_MIN })
          .onClick(() => {
            this.toggleSourcePanel();
          })
      }
    }
    .width('100%')
    .constraintSize({ minHeight: MD3_TOUCH_TARGET_MIN })
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  sourceRow(row: SearchSourceRow) {
    Row() {
      Text('●')
        .fontSize(BADGE_FONT_SIZE)
        .fontColor(this.sourceStatusColor(row))
        .margin({ right: ROW_GAP })

      Text(row.name)
        .layoutWeight(1)
        .fontSize(PROGRESS_FONT_SIZE)
        .fontColor(this.colors.onSurface)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      Text(row.detailText())
        .fontSize(BADGE_FONT_SIZE)
        .fontColor(this.colors.onSurfaceVariant)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(SOURCE_ROW_HEIGHT)
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  sourcePanel() {
    Scroll() {
      Column() {
        ForEach(this.vm.sources, (row: SearchSourceRow) => {
          this.sourceRow(row)
        }, (row: SearchSourceRow) => `${row.url}-${row.status}`)
      }
      .width('100%')
    }
    .width('100%')
    .constraintSize({ maxHeight: SOURCE_PANEL_MAX_HEIGHT })
    .scrollBar(BarState.Auto)
    .backgroundColor(this.colors.surfaceContainer)
    .borderRadius(MD3_RADIUS_MEDIUM)
    .margin({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: ROW_GAP })
  }

  @Builder
  resultRow(cell: SearchResultCell) {
    Row() {
      // 封面：有图先不引入网络图片组件（主题/token 自绘，缺图时用首字占位）
      Stack() {
        Text(cell.coverInitial())
          .fontSize(COVER_INITIAL_FONT_SIZE)
          .fontColor(this.coverInitialColor(cell))
      }
      .width(COVER_WIDTH)
      .height(COVER_HEIGHT)
      .backgroundColor(this.coverTint(cell))
      .borderRadius(COVER_RADIUS)

      Column() {
        Row() {
          Text(cell.name)
            .layoutWeight(1)
            .fontSize(TITLE_FONT_SIZE)
            .fontColor(this.colors.onSurface)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })

          if (cell.inShelf) {
            Text(TEXT_SHELF_BADGE)
              .fontSize(BADGE_FONT_SIZE)
              .fontColor(this.colors.onSurfaceVariant)
              .margin({ left: ROW_GAP })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Text(cell.subtitle())
          .width('100%')
          .fontSize(SUBTITLE_FONT_SIZE)
          .fontColor(Md3ColorScheme.withAlpha(this.colors.onSurfaceVariant, SECONDARY_TEXT_OPACITY))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 2 })

        Row() {
          Text(cell.originBadge())
            .fontSize(BADGE_FONT_SIZE)
            .fontColor(this.badgeTextColor())
            .height(BADGE_HEIGHT)
            .padding({ left: BADGE_PADDING_H, right: BADGE_PADDING_H })
            .backgroundColor(this.badgeBackground())
            .borderRadius(MD3_RADIUS_FULL)
            .margin({ right: ROW_GAP })

          Text(cell.lastChapterText())
            .layoutWeight(1)
            .fontSize(CHAPTER_FONT_SIZE)
            .fontColor(Md3ColorScheme.withAlpha(this.colors.onSurfaceVariant, SECONDARY_TEXT_OPACITY))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ top: 4 })
      }
      .layoutWeight(1)
      .height(COVER_HEIGHT)
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: ROW_GAP * 1.5 })
    }
    .width('100%')
    .padding(ROW_PADDING)
    .borderRadius(MD3_RADIUS_LARGE)
    .backgroundColor(this.colors.surfaceContainerLow)
    .shadow({
      radius: MD3_ELEVATION_LEVEL1,
      color: Md3ColorScheme.withAlpha(this.colors.scrim, 0.08),
      offsetX: 0,
      offsetY: MD3_ELEVATION_LEVEL1,
    })
    .onClick(() => {
      this.openBook(cell);
    })
  }

  @Builder
  resultList() {
    List({ space: ROW_GAP }) {
      ForEach(this.vm.results, (cell: SearchResultCell) => {
        ListItem() {
          this.resultRow(cell)
        }
      }, (cell: SearchResultCell) => `${cell.origin}-${cell.bookUrl}`)
    }
    .layoutWeight(1)
    .width('100%')
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING })
    .scrollBar(BarState.Auto)
    .edgeEffect(EdgeEffect.Spring)
  }

  build() {
    Column() {
      // ① 搜索条（历史下拉由组件自带）
      Column() {
        SearchBar({
          query: $query,
          placeholder: '搜索书名或作者',
          history: this.vm.historyWords,
          debounceMs: 300,
          showHistory: true,
          onQueryChange: (e: SearchQueryEvent) => {
            this.handleQueryChange(e);
          },
          onSubmit: (e: SearchQueryEvent) => {
            this.handleSubmit(e);
          },
          onCancel: () => {
            this.handleCancel();
          },
          onHistoryPick: (e: SearchHistoryEvent) => {
            this.handleHistoryPick(e);
          },
          onHistoryClear: () => {
            this.handleHistoryClear();
          },
          colors: this.colors,
        })
      }
      .width('100%')
      .padding({ left: PAGE_PADDING, right: PAGE_PADDING })

      // ② 未搜索时的历史 / 热词
      if (this.showSuggest()) {
        this.suggestPanel()
      }

      // ③ 进度行（搜过就显示）
      if (this.vm.state !== SearchState.IDLE) {
        this.progressBar()
      }

      // ④ 每源状态面板
      if (this.showSourcePanel && this.vm.sources.length > 0) {
        this.sourcePanel()
      }

      // ⑤ 主体：加载态 / 空态 / 结果列表
      if (this.vm.shouldShowLoading()) {
        Column() {
          LoadingView({
            state: LoadingState.LOADING,
            message: this.loadingText(),
            colors: this.colors,
          })
        }
        .layoutWeight(1)
        .width('100%')
        .justifyContent(FlexAlign.Center)
      } else if (this.vm.shouldShowEmpty()) {
        Column() {
          LoadingView({
            state: this.emptyState(),
            message: this.vm.emptyText(),
            detail: this.vm.failedSources.length > 0 ? '失败书源：' + this.vm.failedSources.join('、') : '',
            retryText: TEXT_RETRY,
            showRetry: true,
            onRetry: () => {
              this.retry();
            },
            colors: this.colors,
          })
        }
        .layoutWeight(1)
        .width('100%')
        .justifyContent(FlexAlign.Center)
      } else if (this.vm.hasResults()) {
        this.resultList()
      } else {
        // 初始态：什么提示都不给，等用户输入（历史/热词已在上面）
        Blank()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.colors.background)
    .alignItems(HorizontalAlign.Start)
  }
}
