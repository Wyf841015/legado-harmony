/**
 * 正文搜索页（书籍详情 → 正文搜索 / 上游 MainRouteSearchContent）。
 *
 * 迁移来源（GPL-3.0，legado 上游）：
 *   ui/book/searchContent/SearchContentActivity.kt + SearchContentViewModel.kt
 *
 * 覆盖：
 *   · 关键词在**章节正文**里搜索，返回「章节 + 命中片段」
 *   · 展示进度（已扫描 / 总数），可中途停止
 *   · 点结果直接跳到阅读页对应章节
 *
 * 搜索范围（重要且诚实）：
 *   正文存在 service/ChapterCache（一章一个文件），所以本页**只搜已缓存章节**。
 *   未缓存章节需要先发网络请求拉正文 —— 那是「在线搜索」语义，属书源能力，
 *   本页不伪装成能搜全网：扫描结束后会明确写明「已扫描 N 章（仅缓存）」。
 *
 * 为什么不做整本流式扫描：缓存是文件粒度、无索引，逐章读 + 匹配已是 O(总字数)；
 * 一次把全部章节正文读进内存会在大书上 OOM。这里按章处理完即释放。
 */
import { TOP_BAR_BTN_SIZE as CIRCLE_BTN_SIZE } from '../ui/AppTopBar';
import { router } from '@kit.ArkUI';
import { relationalStore } from '@kit.ArkData';
import { ToastHelper } from '../ui/ToastHelper';
import { DbProvider } from '../data/db/DbProvider';
import { BookChapterDao } from '../data/dao/BookChapterDao';
import { BookChapter } from '../core/BookChapter';
import { ChapterCache } from '../service/ChapterCache';
import { BP_WIDTH, contentMaxWidthOf } from '../theme/BreakpointObserver';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import {
  HMOS_TITLE_BAR_HEIGHT, HMOS_MARGIN_SIDE, HMOS_GAP_CARD, HMOS_GAP_SECTION,
  HMOS_RADIUS_CARD, HMOS_FONT_TITLE_S, HMOS_FONT_CAPTION_M, HMOS_FONT_CAPTION_L,
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_L, HMOS_FONT_BODY_S, HMOS_TOUCH_TARGET_MIN,
  HMOS_RADIUS_BUTTON, HMOS_RADIUS_TAG
} from '../theme/HmosTokens';
import { Md3ColorScheme, ThemeTokens } from '../theme/ThemeTokens';
import { HIcon } from '../ui/HarmonyIcon';
import { readerRouteOf } from '../utils/ReaderRoute';
import { BookDao } from '../data/dao/BookDao';
import { Book } from '../core/Book';
import { AppButton, APP_BTN_DANGER, APP_BTN_LG, APP_BTN_PRIMARY } from '../ui/AppButton';

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
/** 单章最多保留的命中片段数（防止某章刷屏） */
const MAX_HITS_PER_CHAPTER: number = 3;
/** 片段前后保留的上下文长度 */
const SNIPPET_PAD: number = 24;

function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 一条命中结果 */
class ContentHit {
  chapterIndex: number = 0;
  chapterTitle: string = '';
  /** 命中上下文（含关键词） */
  snippet: string = '';
  /** 该章命中次数 */
  count: number = 0;

  constructor(chapterIndex: number, chapterTitle: string, snippet: string, count: number) {
    this.chapterIndex = chapterIndex;
    this.chapterTitle = chapterTitle;
    this.snippet = snippet;
    this.count = count;
  }
}

class SearchParams {
  bookUrl: string = '';
  bookName: string = '';
}

@Entry
@Component
struct SearchContentPage {
  @StorageLink(APP_COLOR_SCHEME_KEY) private colors: Md3ColorScheme = resolveColors();

  @State private bookUrl: string = '';
  /** 书籍类型位（点章节时选阅读器路由用） */
  private bookType: number = 0;
  private bookDao: BookDao | null = null;
  @State private bookName: string = '';
  @State private keyword: string = '';
  @State private hits: ContentHit[] = [];
  @State private isSearching: boolean = false;
  @State private scanned: number = 0;
  @State private total: number = 0;
  @State private searched: boolean = false;
  @State private statusText: string = '';
  /** 停止标志（用普通成员而非 @State，避免 UI 抖动） */
  private stopRequested: boolean = false;

  private chapterDao: BookChapterDao | null = null;

  aboutToAppear(): void {
    const params = router.getParams() as SearchParams;
    if (params !== undefined && params !== null) {
      this.bookUrl = params.bookUrl !== undefined ? params.bookUrl : '';
      this.bookName = params.bookName !== undefined ? params.bookName : '';
    }
    if (this.bookUrl.length === 0) {
      this.statusText = '缺少 bookUrl 参数';
      return;
    }
    DbProvider.awaitStore().then((store: relationalStore.RdbStore) => {
      this.chapterDao = new BookChapterDao(store);
      this.bookDao = new BookDao(store);
      return this.bookDao.getBook(this.bookUrl);
    }).then((b: Book | null) => {
      // 点章节时要按类型选阅读器（漫画/视频/音频各走各的），先把 type 读出来
      this.bookType = b === null ? 0 : b.type;
      return this.chapterDao === null ? 0 : this.chapterDao.getChapterCount(this.bookUrl);
    }).then((n: number) => {
      this.total = n;
      this.statusText = `共 ${n} 章，仅搜索已缓存章节`;
    }).catch((e: Error) => {
      this.statusText = `读取目录失败：${e.message}`;
    });
  }

  /** 提取关键词上下文片段 */
  private snippetOf(text: string, kw: string, at: number): string {
    const start: number = Math.max(0, at - SNIPPET_PAD);
    const end: number = Math.min(text.length, at + kw.length + SNIPPET_PAD);
    // 把换行压成空格，避免片段占多行
    let seg: string = text.substring(start, end).replace(/\s+/g, ' ').trim();
    if (start > 0) {
      seg = `…${seg}`;
    }
    if (end < text.length) {
      seg = `${seg}…`;
    }
    return seg;
  }

  private async startSearch(): Promise<void> {
    const kw: string = this.keyword.trim();
    if (kw.length === 0) {
      ToastHelper.short('请输入关键词');
      return;
    }
    if (this.chapterDao === null) {
      ToastHelper.short('数据层未就绪');
      return;
    }
    this.stopRequested = false;
    this.isSearching = true;
    this.searched = false;
    this.hits = [];
    this.scanned = 0;
    this.statusText = '搜索中…';

    try {
      const chapters: BookChapter[] = await this.chapterDao.getChapterList(this.bookUrl);
      const lowerKw: string = kw.toLowerCase();
      let scanned: number = 0;
      const found: ContentHit[] = [];

      for (let i = 0; i < chapters.length; i++) {
        if (this.stopRequested) {
          break;
        }
        const c: BookChapter = chapters[i];
        if (c.isVolume) {
          continue;
        }
        scanned++;
        this.scanned = scanned;

        // 只处理已缓存章节（文件粒度，读完即释放）
        const has: boolean = await ChapterCache.has(this.bookUrl, c.index);
        if (!has) {
          continue;
        }
        const content: string = await ChapterCache.readContent(this.bookUrl, c.index);
        if (content.length === 0) {
          continue;
        }
        const lower: string = content.toLowerCase();
        let at: number = lower.indexOf(lowerKw);
        if (at < 0) {
          continue;
        }
        // 统计该章命中次数 + 取前 MAX_HITS_PER_CHAPTER 个片段
        let count: number = 0;
        const snippets: string[] = [];
        while (at >= 0) {
          count++;
          if (snippets.length < MAX_HITS_PER_CHAPTER) {
            snippets.push(this.snippetOf(content, kw, at));
          }
          const next: number = lower.indexOf(lowerKw, at + lowerKw.length);
          if (next <= at) {
            break;
          }
          at = next;
        }
        for (let k = 0; k < snippets.length; k++) {
          found.push(new ContentHit(c.index, c.title, snippets[k], count));
        }
      }

      this.hits = found;
      this.searched = true;
      const stopped: boolean = this.stopRequested;
      this.statusText = `已扫描 ${scanned} 章${stopped ? '（中途停止）' : ''}，`
        + `命中 ${found.length} 处（仅缓存章节）`;
    } catch (raw) {
      this.statusText = `搜索失败：${raw instanceof Error ? raw.message : String(raw)}`;
    } finally {
      this.isSearching = false;
      this.stopRequested = false;
    }
  }

  /** 当前窗口宽度（vp），由 BreakpointObserver 统一发布 → 宽屏限宽居中 */
  @StorageProp(BP_WIDTH) winWidth: number = 360;

  // HarmonyOS 7 标准页面转场：新页淡入并轻微上移，返回时加速淡出
  pageTransition() {
    PageTransitionEnter({ type: RouteType.None, duration: 300, curve: Curve.FastOutSlowIn })
      .opacity(0)
      .translate({ y: 16 })
    PageTransitionExit({ type: RouteType.None, duration: 200, curve: Curve.FastOutSlowIn })
      .opacity(0)
      .translate({ y: -8 })
  }

  build() {
    Navigation() {
      Column() {
        this.searchBar()
        this.statusBar()

        Scroll() {
          Column() {
            if (this.hits.length === 0) {
              Column() {
                Stack() {
                    HIcon({ name: 'search', iconSize: 20,
                      color: this.colors.onSurfaceVariant })
                  }
                  .animation({ duration: 150, curve: Curve.FastOutSlowIn })
                  .margin({ bottom: 12 })
                Text(this.searched
                  ? '没有命中\n试试更短的关键词，或先把更多章节缓存到本地'
                  : '在章节正文里搜索\n只搜索已缓存章节（缓存是文件粒度，未缓存的需要先打开一次）')
                  .fontSize(HMOS_FONT_BODY_M)
                  .fontColor(this.colors.onSurfaceVariant)
              }
              .width('100%')
              .padding({ top: 72 })
              .alignItems(HorizontalAlign.Center)
            } else {
              ForEach(this.hits, (h: ContentHit, idx: number) => {
                Column() {
                  Row() {
                    Text(h.chapterTitle.length > 0 ? h.chapterTitle : `第 ${h.chapterIndex + 1} 章`)
                      .fontSize(HMOS_FONT_CAPTION_L)
                      .fontColor(this.colors.primary)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .layoutWeight(1)
                    Text(`${h.count} 处`)
                      .fontSize(HMOS_FONT_CAPTION_L)
                      .fontColor(this.colors.onSurfaceVariant)
                      .height(20)
                      .padding({ left: 6, right: 6 })
                      .borderRadius(HMOS_RADIUS_TAG)
                      .backgroundColor(this.colors.surfaceContainerHigh)
                  }
                  .width('100%')
                  Text(h.snippet)
                    .fontSize(HMOS_FONT_BODY_M)
                    .fontColor(this.colors.onSurface)
                    .maxLines(3)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                    .margin({ top: 6 })
                }
                .width('100%')
                .padding(HMOS_GAP_CARD)
                .margin({ bottom: 8 })
                .borderRadius(HMOS_RADIUS_CARD)
                .backgroundColor(this.colors.surfaceContainerLow)
                .onClick((): void => {
                  router.pushUrl({
                    url: readerRouteOf(this.bookType),
                    params: { bookUrl: this.bookUrl, chapterIndex: h.chapterIndex }
                  }).catch((e: Error) => {
                    ToastHelper.short(`打开失败：${e.message}`);
                  });
                })
                .hoverEffect(HoverEffect.Highlight)
              }, (h: ContentHit) => `${h.chapterIndex}|${h.snippet}`)
            }
            Blank().height(HMOS_GAP_SECTION)
          }
          .width('100%')
          .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: HMOS_GAP_SECTION })
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)
      .constraintSize({ maxWidth: contentMaxWidthOf(this.winWidth) })
    }
    .hideTitleBar(false)
    .title(this.navTitle, {
      systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.APP_TOP_BAR)
    })
    .titleMode(NavigationTitleMode.Mini)
    .mode(NavigationMode.Stack)
    .navBarWidth('100%')
  }

  /**
   * 标题栏（含副标题）。
   *
   * 原为自绘顶栏里的 Column{主标题 + 副标题}。自绘顶栏拿不到系统返回手势与标题动效，
   * 且 `.systemMaterial()` 挂普通 Row 不生效（`Material inactive: out of scope`）。
   * Navigation 的 .title() 接受 CustomBuilder，所以副标题原样保留、信息不丢。
   */
  @Builder
  navTitle() {
    Column() {
      Text('正文搜索')
        .fontSize(HMOS_FONT_TITLE_S)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.colors.onSurface)
        .width('100%')
      if (this.bookName.length > 0) {
        Text(this.bookName)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
    }
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  searchBar() {
    Row() {
      TextInput({ text: this.keyword, placeholder: '输入要查找的文字' })
        .layoutWeight(1)
        .height(HMOS_TOUCH_TARGET_MIN)
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.colors.onSurfaceVariant)
        .backgroundColor(this.colors.surfaceContainerHigh)
        .borderRadius(HMOS_RADIUS_BUTTON)
        .onChange((v: string): void => {
          this.keyword = v;
        })
        .onSubmit(() => {
          if (!this.isSearching) {
            this.startSearch().catch((e: Error) => {
              ToastHelper.short(`搜索失败：${e.message}`);
            });
          }
        })
      AppButton({
        label: this.isSearching ? '停止' : '搜索',
        colors: this.colors,
        variant: this.isSearching ? APP_BTN_DANGER : APP_BTN_PRIMARY,
        sizeTier: APP_BTN_LG,
        marginLeft: 8,
        onTap: (): void => {
          if (this.isSearching) {
            this.stopRequested = true;
            this.statusText = '正在停止…';
          } else {
            this.startSearch().catch((e: Error) => {
              ToastHelper.short(`搜索失败：${e.message}`);
            });
          }
        }
      })
    }
    .width('100%')
    .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 8 })
  }

  @Builder
  statusBar() {
    if (this.statusText.length > 0) {
      Row() {
        Text(this.statusText)
          .fontSize(HMOS_FONT_CAPTION_M)
          .fontColor(this.colors.onSurfaceVariant)
          .layoutWeight(1)
        if (this.isSearching && this.total > 0) {
          Text(`${this.scanned}/${this.total}`)
            .fontSize(HMOS_FONT_CAPTION_M)
            .fontColor(this.colors.primary)
        }
      }
      .width('100%')
      .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 8 })
    }
  }
}
