/**
 * 书架页 —— 只做属性绑定与事件转发
 *
 * 迁移自 legado: ui/main/bookshelf/BookshelfScreen.kt（108 KB）
 *
 * 结构对应关系：
 *   · 顶部：标题 + 搜索入口 + 布局切换 + 排序入口（legado: BookshelfTopBar）
 *   · 分组 tab 横滑条（legado: 分组下拉 / Pager tab）
 *   · 主体：Grid（网格，响应式列数）或 List（列表），两条都用 LazyForEach + IDataSource
 *      （数据源在 ViewModel 里：ShelfBookDataSource，被类型检查与 Node 断言覆盖）
 *   · 空态 / 加载态 / 错误态：ui/LoadingView 的三态
 *   · 多选：长按进入，底部批量操作条
 *
 * ⚠️ 本文件里**没有任何会算错的逻辑**：排序、过滤、进度换算、多选集合、列数推导全在
 * viewmodel/BookshelfViewModel.ets（普通 class，可被 .compiler 真检查 + Node 断言）。
 * 原因见 docs/UI-layer-verification-limits.md：检查器会清空 build() 体，build() 内零类型检查。
 * 这里留下的非 build 方法只有「取色 token」和「事件转发」两类，属于可检查且不会算错的部分。
 *
 * 两处 ArkUI 组件层声明不在本工程类型集里（.compiler/types 只覆盖 @ohos.* 模块层），
 * 处理方式与 P3 组件一致：不用它们，改用 token 自绘，真机行为等价：
 *   · CustomDialogController（AppDialog 需要它注入）→ 确认弹窗用页面内 Stack 遮罩自绘；
 *     删除确认已改用系统 AlertDialog.show（原自绘 confirmOverlay 已删除）。
 *   · bindMenu（MenuElement[]）→ 排序面板用页面内浮层 + ui/ListItem 行自绘。
 */
import { TOP_BAR_BTN_SIZE as CIRCLE_BTN_SIZE } from '../ui/AppTopBar';
import { TYPO_BODY, TYPO_CAPTION, TYPO_META } from '../theme/Typography';
import { router, SymbolGlyphModifier, uiMaterial } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { HdsNavigation, HdsNavigationTitleMode, ScrollEffectType, hdsMaterial } from '@kit.UIDesignKit';
import { AppPrefs } from '../utils/AppPrefs';
import { CoverAlbumRuntime, COVER_ALBUM_VERSION_KEY } from '../service/CoverAlbumRuntime';
import { ImmersiveMaterialConfig, GlassScene } from '../theme/ImmersiveMaterialConfig';
import { BookshelfViewModel, ShelfBookCell, ShelfGroupTab, ShelfLayoutMode, ShelfPrefsPort, SHELF_GRID_GAP,
  SHELF_GRID_SIDE_PADDING } from '../viewmodel/BookshelfViewModel';
import { BOOK_GROUP_ID_ALL } from '../core/BookGroup';
import { BookRepository, ShelfFilter, ShelfSort } from '../data/repository/BookRepository';
import { BookGroup } from '../core/BookGroup';
import { BookGroupDao } from '../data/dao/BookGroupDao';
import { Md3ColorScheme, ThemeTokens, MD3_RADIUS_MEDIUM, MD3_RADIUS_LARGE, MD3_TOUCH_TARGET_MIN,
  MD3_STATE_PRESS_OPACITY, MD3_ELEVATION_LEVEL1 } from '../theme/ThemeTokens';
import { ResourceColorTokens } from '../theme/ResourceColorTokens';
import { SemanticColors } from '../theme/SemanticColors';
import { LoadingView, LoadingState } from '../ui/LoadingView';
import { ToastHelper } from '../ui/ToastHelper';
// ListItem 与 ArkUI 内建的 ListItem 同名，必须起别名
import { AppListItem as MdListItem } from '../ui/ListItem';
import { BottomSheet } from '../ui/BottomSheet';
import { HIcon } from '../ui/HarmonyIcon';
import { DropDownMenu, DropDownAction } from '../ui/DropDownMenu';
import { BookshelfIO, BookListImportResult, BookListItem } from '../backup/BookshelfIO';
import { Book } from '../core/Book';
import { DbProvider } from '../data/db/DbProvider';
import { relationalStore } from '@kit.ArkData';
import { readerRouteOfFlags } from '../utils/ReaderRoute';
import {
  HMOS_FONT_BODY_M, HMOS_FONT_BODY_S, HMOS_FONT_BODY_L, HMOS_FONT_TITLE_M, HMOS_FONT_TITLE_S, HMOS_FONT_SUBTITLE_L,
  HMOS_GAP_CARD, HMOS_MARGIN_SIDE, HMOS_NAV_FLOAT_RESERVED, HMOS_TITLE_BAR_HEIGHT,
  HMOS_RADIUS_CARD, HMOS_RADIUS_SMALL, HMOS_RADIUS_BUTTON, HMOS_RADIUS_TAG, HMOS_RADIUS_SHEET,
  HMOS_TOUCH_TARGET_MIN
} from '../theme/HmosTokens';
import { picker } from '@kit.CoreFileKit';
import { fileIo as fs } from '@kit.CoreFileKit';

/**
 * 把 AppPrefs（preferences 落盘）接到 BookshelfViewModel 的偏好端口。
 * 这样 VM 不依赖 UIAbilityContext，纯逻辑测试可直接喂内存端口。
 */
class BookshelfPrefsPort implements ShelfPrefsPort {
  private ctx: common.Context;

  constructor(ctx: common.Context) {
    this.ctx = ctx;
  }

  getNumber(key: string, def: number): Promise<number> {
    return AppPrefs.getNumber(this.ctx, key, def);
  }

  setNumber(key: string, value: number): Promise<void> {
    return AppPrefs.setNumber(this.ctx, key, value);
  }
}

/** 全局色板缓存键（P4 主题切换写这里） */
/* 单本书长按菜单的动作序号（@Builder 不能收函数，靠序号分派） */
const BOOK_ACT_PIN: number = 0;
const BOOK_ACT_HIDE: number = 1;
const BOOK_ACT_INFO: number = 2;
const BOOK_ACT_DELETE: number = 3;
/** 调整分组：把书加进/移出自定义分组（`books.group` 是位掩码，可多组共存） */
const BOOK_ACT_GROUP: number = 4;

const APP_COLOR_SCHEME_KEY: string = 'appColorScheme';
/** 沉浸顶栏试点开关：true = HdsNavigation 沉浸渐变顶栏，false = 普通 Navigation */
const USE_HDS_TOP_BAR: boolean = true;

/** 封面宽高比（封面高 = 宽 / 0.72） */
const COVER_ASPECT_RATIO: number = 0.72;
/** 标题字号 / 副标题字号（fp） */
/**
 * 顶栏标题字号。
 *
 * Mini 模式的标题区高度只有 56，20pt 的粗体挤在里面显得笨重（尤其首字是
 * 「书」这种方块字），压得整个顶栏很重。16 + Medium 是 Mini 标题栏的常规
 * 尺寸，也落在工程既有的字号档位里（不为这一处多开一档）。
 */
const PAGE_SUBTITLE_FONT_SIZE: number = TYPO_CAPTION;
const CELL_TITLE_FONT_SIZE: number = TYPO_BODY;
const CELL_META_FONT_SIZE: number = TYPO_CAPTION;
const SECTION_FONT_SIZE: number = TYPO_BODY;

/** 排序与筛选面板高度（12 个选项；BottomSheet 内部会按屏高再钳制一次） */
const SORT_SHEET_HEIGHT: number = 620;
const BOOK_ACTIONS_SHEET_HEIGHT: number = 420;
const EXPORT_SHEET_HEIGHT: number = 460;
const GROUP_SHEET_HEIGHT: number = 620;
const HIDDEN_SHEET_HEIGHT: number = 560;
const IMPORT_SHEET_HEIGHT: number = 420;
const LAYOUT_SHEET_HEIGHT: number = 420;
const MORE_SHEET_HEIGHT: number = 520;
const REMOTE_CHOICE_SHEET_HEIGHT: number = 300;
/** 封面占位字字号（fp） */
const COVER_INITIAL_FONT_SIZE: number = 28;
/** 页面间距（vp） */
const PAGE_PADDING: number = 16;
const CELL_GAP: number = 4;
const HEADER_HEIGHT: number = 56;
const TAB_HEIGHT: number = 40;
/**
 * HDS 标题栏 bottomBuilder（分类条）实际比 HMOS_TITLE_BAR_HEIGHT + TAB_HEIGHT 多占的高度。
 * 分类条挂在 HdsNavigation.titleBar.content.bottomBuilder 内，框架会额外加上下 padding，
 * 实测分类条底 y=528、书卡顶 y=472，不补这段差值就会压住书封上部约 28vp。
 */
const TITLE_BAR_EXTRA_RESERVE: number = 24;
/**
 * HDS 搜索栏浮层顶部避让（vp）：状态栏下内容区起点到分类条底部的距离。
 * 实测分类条底 ≈ y=452px，内容区起点 ≈ y=128px，设备密度 3 → 约 108vp。
 * 浮层用它把搜索栏精确放到分类条正下方，避免与分类条重叠。
 */
const SEARCH_FLOATING_TOP: number = 108;
/** 搜索栏浮层可见行高度（TextInput 44 + 底部间距 8 + 余量），供内容区统一下移避让 */
const SEARCH_BAR_RESERVE: number = 60;
const SELECTION_BAR_HEIGHT: number = 64;
/** 进度条高度 / 圆角（vp） */
/** 角标直径（vp） */
const BADGE_SIZE: number = 16;
/** 顶部圆形按钮尺寸（对齐上游三个/两个圆形按钮） */
/** 遮罩不透明度（M3 scrim 标准值 32%） */
const SCRIM_OPACITY: number = 0.32;
/** 其它不透明度 */
const SECONDARY_TEXT_OPACITY: number = 0.62;
const DISABLED_OPACITY: number = 0.38;
const SHADOW_OPACITY: number = 0.16;

/** 未显式传入色板时的兜底：优先 AppStorage 全局色板，否则 MD3 亮色基准 */
function resolveColors(): Md3ColorScheme {
  const cached: Md3ColorScheme | undefined = AppStorage.get<Md3ColorScheme>(APP_COLOR_SCHEME_KEY);
  return cached !== undefined ? cached : ThemeTokens.forDark(false);
}

/** 取仓储：DB 未初始化时不抛到 UI 线程，交给 ViewModel 的 loadBooks 报错态 */
function tryRepository(): BookRepository | null {
  try {
    return BookRepository.fromProvider();
  } catch (raw) {
    const err = raw as Error;
    const reason: string = err !== null && err !== undefined && err.message !== undefined
      ? err.message : `${raw}`;
    console.warn('[BookshelfPage] 仓储不可用: ' + reason);
    return null;
  }
}

@Component
export struct BookshelfPage {
  /** HdsNavigation 顶栏所需导航栈（本页无子页跳转，仅作构造参数） */
  private navPathStack: NavPathStack = new NavPathStack();
  /**
   * 书架主滚动容器控制器：网格 Grid / 列表 List 共用（二者互斥，不会同时挂载）。
   * HdsNavigation 的沉浸渐变模糊必须 bindToScrollable 绑到真实滚动容器，
   * 否则被 Refresh 包裹的 Grid 采样不到滚动量，标题栏就一直是纯白（见 build 处注释）。
   */
  private shelfScroller: ListScroller = new ListScroller();

  /** 全部派生状态都在这一个 @Observed 对象里（字段扁平，见 ViewModel 文件头） */
  @State private moreMenuExpanded: boolean = false;
  @State private batchGroupMenuExpanded: boolean = false;
  @State private vm: BookshelfViewModel = new BookshelfViewModel(tryRepository());
  /** 主题色板（P4 主题服务写入 AppStorage） */
  @StorageLink('appColorScheme') private colors: Md3ColorScheme = resolveColors();
  /**
   * 待打开的书籍 URL（EntryAbility 从 want 参数写入 AppStorage）。
   *
   * 用 @StorageLink + @Watch 而不是只在 aboutToAppear 读一次：
   * 应用已在前台时又收到新的 want，书架页不会重新执行 aboutToAppear，
   * 只有监听值变化才能接住第二次及以后的深链。
   */
  @StorageLink('pendingOpenBookUrl') @Watch('onPendingBookUrlChanged')
  private pendingBookUrl: string = '';
  /**
   * 卡片点击导航令牌（EntryAbility 每次点击写 Date.now()）。
   * 卡片只显示一本书，重复点同一本时 pendingOpenBookUrl 值不变、@Watch 不触发；
   * 时间戳令牌每次必变，用它兜住「第二次点击没反应」。
   */
  @StorageLink('widgetNavTs') @Watch('onWidgetNavTsChanged')
  private widgetNavTs: number = 0;
  /**
   * 待处理的导入深链（EntryAbility 从 want.uri 写入，形如 legado://import/xxx?src=...）。
   *
   * 与 pendingBookUrl 同一套消费方式：冷启动在 aboutToAppear 显式取一次，
   * 前台再唤起靠 @Watch。目标页统一是在线导入页（它内部按 kind 分流）。
   */
  @StorageLink('pendingImportUri') @Watch('onPendingImportUriChanged')
  private pendingImportUri: string = '';
  /** 标签管理页点标签后带回来的筛选词（BookshelfPage 是嵌入组件，只能走 AppStorage） */
  @StorageLink('pendingShelfFilterTag') @Watch('onPendingFilterTagChanged')
  private pendingShelfFilterTag: string = '';
  /** 页面可用宽度（用于响应式列数；由主体 onAreaChange 更新） */
  @State private viewWidth: number = 360;
  /** 排序浮层是否展开 */
  @State private showSortPanel: boolean = false;
  @State private showLayoutPanel: boolean = false;
  /** 更多菜单浮层（原生菜单无二级子菜单，14 项搬到这里自绘） */
  @State private showMorePanel: boolean = false;
  /** 「远程书籍」二级选择：OPDS 书库 / WebDAV 书库 */
  @State private showRemoteChoice: boolean = false;
  @State private isRefreshing: boolean = false;
  @State private showBookListExport: boolean = false;
  @State private showBookListImport: boolean = false;
  @State private bookListJson: string = '';
  @State private bookImportText: string = '';
  @State private bookImportInfo: string = '';
  /** 「显示隐藏的书」弹窗（隐藏必须可逆：没有出口就等于单向删除） */
  @State private showHiddenBooks: boolean = false;
  @State private hiddenRows: Book[] = [];
  /* 长按单本书弹出的操作菜单（viewmodel 里 deleteBook/pinBook/hideBook 早就有，之前一直没接） */
  @State private showBookActions: boolean = false;
  @State private actionBookUrl: string = '';
  @State private actionBookName: string = '';
  /* 调整分组浮层：pickerMask 是该书当前的自定义分组位集合，点一行改一位 */
  @State private showGroupPicker: boolean = false;
  @State private pickerBookUrl: string = '';
  @State private pickerBookName: string = '';
  @State private pickerMask: number = 0;

  /* ═══════════ 生命周期 ═══════════ */

  /** 紧凑列表（对照上游 setting.other.compactList） */
  @State private compactList: boolean = false;
  /** 删除前二次确认（对照上游 setting.other.confirmDelete），默认开 */
  @State private confirmDelete: boolean = true;
  /** 隐藏书名（对照上游 setting.private.maskTitles）：书架只显示掩码 */
  @State private maskTitles: boolean = false;
  /** 优先自定义封面（对照上游 setting.cover.preferCustom），默认开 */
  @State private preferCustomCover: boolean = true;
  /** 显示阅读时长（对照上游 setting.other.showReadTime），默认开 */
  @State private showReadTime: boolean = true;
  /** 默认封面相册缓存版本（加载/切换后自增，触发 coverOf 重算） */
  @State private albumCoverTick: number = 0;
  @StorageLink(COVER_ALBUM_VERSION_KEY) private coverAlbumVer: number = 0;

  /* ── 数据刷新：Tab 内页面拿不到 onPageShow 生命周期，靠数据总线驱动 ──
   *
   * 本页是 @Component，冻结在 MainTabsPage 的 TabContent 里：
   *   · aboutToAppear 只在首次创建时跑一次
   *   · 自己写的 onPageShow **框架永远不会调用**（那是 @Entry 页面才有的）
   *   · 切 Tab 时组件不重建，什么生命周期都不触发
   * 所以「重新可见」只能由 MainTabsPage 广播、这里订阅。
   */
  @Prop isActive: boolean = false;
  @StorageLink('dcb:tabRevisible') @Watch('onTabRevisible') private tabRevisibleVer: number = 0;
  /** 首次进入时 MainTabsPage 也会广播一次，那时本页 aboutToAppear 刚跑完，跳过 */
  private firstTabRevisible: boolean = true;

  private onTabRevisible(): void {
    if (this.firstTabRevisible) {
      this.firstTabRevisible = false;
      return;
    }
    if (this.isActive) {
      this.showAgain();
    }
  }

  /**
   * 书架内容变更信号（由 BookRepository 的结构性写入广播）。
   *
   * 和上面的「重新可见」互补：
   *   · 重新可见 —— 覆盖所有「离开再回来」的路径，不依赖任何写入口记得广播
   *   · 本信号   —— 覆盖「书架正显示着，数据在别处变了」的路径
   *                （例如后台刷新服务更新书籍、或其他页面直接写库后返回同屏）
   * 只在当前可见时刷，不可见交给重新可见兜底，避免白查库。
   */
  @StorageLink('dcb:books') @Watch('onBooksChanged') private booksVer: number = 0;

  private onBooksChanged(): void {
    if (this.isActive) {
      this.reload();
    }
  }

  /** 「重新可见」时要做的事（原来写在 onPageShow 里，但那个钩子对 @Component 无效） */
  private showAgain(): void {
    this.reload();
  }

  aboutToAppear(): void {
    // 冷启动时本页自己会 reload（下面 awaitStore 那次），所以「首次广播」标记在这里直接清掉。
    // 原来的写法是等信号来了才清，但 MainTabsPage 的启动广播经常早于本页注册监听而丢失，
    // 标记就一直停在 true —— 结果把用户「从详情页返回」的第一次真实广播误当成首次跳过，
    // 表现为换完封面回到书架还是旧封面（实测日志：tabRevisible isActive=true first=true）。
    this.firstTabRevisible = false;
    // 冷启动时 AppStorage 里的值在绑定那一刻就存在，@Watch 不会为初值触发，
    // 所以这里显式消费一次。
    this.consumePendingBookUrl();
    this.consumePendingImportUri();
    this.consumePendingFilterTag();
    // 标签管理页点标签带过来的筛选：sets keyword = 标签名（matchesKeyword 已含标签匹配）
    const tagParams: Record<string, Object> = router.getParams() as Record<string, Object>;
    if (tagParams !== undefined && tagParams !== null && typeof tagParams['filterTag'] === 'string') {
      this.vm.setKeyword(tagParams['filterTag'] as string);
    }
    this.loadCompactPref();
    this.vm.setViewportWidth(this.viewWidth);
    // 书架布局（列表/网格）必须跨冷启动保持：注入 preferences 端口并读回已保存值。
    this.vm.attachPrefsPort(new BookshelfPrefsPort(getContext(this)));
    this.vm.loadLayoutPref().then((): void => {
      this.vm.setViewportWidth(this.viewWidth);
    }).catch((raw: ESObject): void => {
      console.error('[BookshelfPage] 书架布局读取失败: ' + `${raw}`);
    });
    // DB 异步初始化竞态：构造时 getStore() 拿不到 → repo=null → 书架永远失败。
    // 改成 awaitStore() 等 DB 就绪后再注入仓储，然后重拉书架。
    CoverAlbumRuntime.ensureLoaded(getContext(this) as common.Context).then((): void => {
      this.albumCoverTick += 1;
      this.vm.rebuildVisible();
    }).catch((): void => {
    });
    DbProvider.awaitStore().then((store: relationalStore.RdbStore): void => {
      this.vm.attachRepository(new BookRepository(store));
      this.reload();
      this.maybeAutoRefreshToc();
    }).catch((raw: Object): void => {
      console.error('[BookshelfPage] DB 初始化失败: ' + `${raw}`);
      this.reload();
    });
  }

  /** pendingOpenBookUrl 变化（应用前台收到新 want）时消费 */
  onPendingBookUrlChanged(): void {
    this.consumePendingBookUrl();
  }

  /** 标签管理页点标签后返回：把标签词设为书架搜索词 */
  onPendingFilterTagChanged(): void {
    this.consumePendingFilterTag();
  }

  private consumePendingFilterTag(): void {
    const tag: string = this.pendingShelfFilterTag;
    if (tag.length === 0) {
      return;
    }
    this.pendingShelfFilterTag = '';
    this.vm.setKeyword(tag);
  }

  /** 卡片点击令牌变化（即使点的是同一本书也必触发） */
  onWidgetNavTsChanged(): void {
    this.consumePendingBookUrl();
  }

  /**
   * 消费待打开书籍 URL，转交书源页打开详情。
   *
   * 为什么交给 BookSourcePage 而不是直接进阅读器：书籍详情要靠书源规则解析，
   * 书源页已有 openBookUrl 路由参数 + openBookByUrl（含「无匹配书源」兜底提示），
   * 在这里再写一套匹配逻辑就是重复。
   *
   * 取完立刻清空，否则从书源页返回书架时会再次触发跳转，形成来回弹。
   */
  private consumePendingBookUrl(): void {
    const url: string = this.pendingBookUrl;
    if (url.length === 0) {
      return;
    }
    // 服务卡片「继续阅读」：直接进阅读页，不再先落书籍详情
    if (AppStorage.get<boolean>('widgetContinueRead') === true) {
      const cell: ShelfBookCell | undefined = this.vm.cells.find(
        (b: ShelfBookCell): boolean => b.bookUrl === url);
      if (cell !== undefined) {
        AppStorage.setOrCreate<boolean>('widgetContinueRead', false);
        this.pendingBookUrl = '';
        this.openBook(cell);
        return;
      }
      // 冷启动时 aboutToAppear 早于书架加载：保留 URL 与标记，reload() 后重试
      return;
    }
    this.pendingBookUrl = '';
    const params: Record<string, string> = { 'openBookUrl': url };
    router.pushUrl({ url: 'pages/BookSourcePage', params: params })
      .catch((raw: Object): void => {
        console.error('[BookshelfPage] 深链打开书籍详情失败: ' + `${raw}`);
      });
  }

  /** pendingImportUri 变化（应用前台收到新深链）时消费 */
  onPendingImportUriChanged(): void {
    this.consumePendingImportUri();
  }

  /**
   * 消费 legado:// / yuedu:// 深链，交给在线导入页。
   *
   * 分流逻辑不在这里重复：OnlineImportPage 已经按 kind 把书源/订阅源转到各自
   * 导入面板、addToBookshelf 转到书源页打开详情、规则类落库。这里只负责
   * 「把链接原样送进去」并立刻清空，避免返回时重复触发。
   */
  private consumePendingImportUri(): void {
    const uri: string = this.pendingImportUri;
    if (uri.length === 0) {
      return;
    }
    this.pendingImportUri = '';
    const params: Record<string, string> = { 'url': uri };
    router.pushUrl({ url: 'pages/OnlineImportPage', params: params })
      .catch((raw: Object): void => {
        console.error('[BookshelfPage] 深链打开导入页失败: ' + `${raw}`);
        ToastHelper.short('打开导入页失败，链接已复制');
      });
  }

  /**
   * 列表右侧取值：进度 + （可选）累计阅读时长。
   * 时长并进同一行而不是新开一行，避免把列表撑高破坏紧凑模式的意义。
   */
  private valueLabelOf(cell: ShelfBookCell): string {
    const parts: string[] = [];
    if (cell.progressText.length > 0) {
      parts.push(cell.progressText);
    }
    if (this.showReadTime && cell.readTimeText.length > 0) {
      parts.push(cell.readTimeText);
    }
    return parts.join(' · ');
  }

  /**
   * 实际展示的封面。
   * 关掉「优先自定义封面」就退回书源封面；两个都空时返回空串走占位字。
   */
  private coverOf(cell: ShelfBookCell): string {
    const cover: string = this.preferCustomCover ? cell.coverUrl
      : (cell.originCoverUrl.length > 0 ? cell.originCoverUrl : cell.coverUrl);
    if (cover.length > 0) {
      return cover;
    }
    if (this.albumCoverTick >= 0 && this.coverAlbumVer >= 0) {
      const dark: boolean = ((this.colors.surface >> 16 & 0xFF) * 0.299 +
        (this.colors.surface >> 8 & 0xFF) * 0.587 +
        (this.colors.surface & 0xFF) * 0.114) / 255 < 0.5;
      return CoverAlbumRuntime.defaultCoverFor(cell.bookUrl, dark);
    }
    return '';
  }

  /**
   * LazyForEach 的 key。
   *
   * 必须把「会让这一格长得不一样」的字段都编进去：key 不变时框架直接复用旧组件，
   * 数据层就算换成了新 cell 也不会重绘 —— 「详情页补好封面、返回书架还是旧图」
   * 就是栽在这（原来 key 只有 bookUrl + 选中态，封面换了 key 没换）。
   */
  private cellKey(cell: ShelfBookCell): string {
    return `${cell.bookUrl}#${this.coverOf(cell)}#${cell.isSelected ? 1 : 0}` +
      `#${cell.unreadChapterNum}#${cell.progressText}#${cell.name}`;
  }

  /**
   * 书名掩码（对照上游 setting.private.maskTitles）。
   * 每个字换成一个 ●，长度保留——既能看出书名长短，又不泄露内容。
   * 作者与封面占位字一并掩（占位字本身就是书名首字）。
   */
  private maskedTitle(name: string): string {
    if (!this.maskTitles || name.length === 0) {
      return name;
    }
    return '●'.repeat(name.length);
  }

  /** 读取紧凑列表开关 */
  private loadCompactPref(): void {
    AppPrefs.getNumber(getContext(this), 'setting.other.showReadTime.b', 1)
      .then((v: number): void => {
        this.showReadTime = v !== 0;
      }).catch((raw: ESObject): void => {
        console.error('[BookshelfPage] 阅读时长开关读取失败: ' + `${raw}`);
      });
    AppPrefs.getNumber(getContext(this), 'setting.cover.preferCustom.b', 1)
      .then((v: number): void => {
        this.preferCustomCover = v !== 0;
      }).catch((raw: ESObject): void => {
        console.error('[BookshelfPage] 优先自定义封面开关读取失败: ' + `${raw}`);
      });
    AppPrefs.getNumber(getContext(this), 'setting.private.maskTitles.b', 0)
      .then((v: number): void => {
        this.maskTitles = v !== 0;
      }).catch((raw: ESObject): void => {
        console.error('[BookshelfPage] 隐藏书名开关读取失败: ' + `${raw}`);
      });
    AppPrefs.getNumber(getContext(this), 'setting.other.confirmDelete.b', 1)
      .then((v: number): void => {
        this.confirmDelete = v !== 0;
      }).catch((raw: ESObject): void => {
        console.error('[BookshelfPage] 删除确认开关读取失败: ' + `${raw}`);
      });
    AppPrefs.getNumber(getContext(this), 'setting.other.compactList.b', 0)
      .then((v: number): void => {
        this.compactList = v !== 0;
      }).catch((raw: ESObject): void => {
        console.error('[BookshelfPage] 紧凑列表开关读取失败: ' + `${raw}`);
      });
  }

  /**
   * 启动时自动检查书籍更新（对照上游 setting.other.autoRefreshShelf）。
   *
   * 只做「书架里有书的目录刷新」，不主动联网抓正文；
   * 默认关闭（上游默认也是 false），开了才会走这一趟。
   * 失败不提示——启动时静默失败比弹一堆错误更有价值。
   */
  private maybeAutoRefreshToc(): void {
    AppPrefs.getNumber(getContext(this), 'setting.other.autoRefreshShelf.b', 0)
      .then((v: number): void => {
        if (v === 0 || this.vm.books.length === 0) {
          return;
        }
        const targets: string[] = this.vm.books.map((b): string => b.bookUrl);
        this.vm.refreshToc(targets).then((): void => {
          this.reload();
        }).catch((raw: ESObject): void => {
          console.error('[BookshelfPage] 启动刷新目录失败: ' + `${raw}`);
        });
      }).catch((raw: ESObject): void => {
        console.error('[BookshelfPage] 自动刷新开关读取失败: ' + `${raw}`);
      });
  }

  /** 从阅读页/加书流程返回时重拉书架，进度与分组角标不会陈旧（P1） */
  onPageShow(): void {
    this.reload();
  }

  /* ═══════════ 非 build 逻辑（可被类型检查；只做取色与转发） ═══════════ */

  /** 加载书架 + 分组角标 */
  private reload(): void {
    const task: Promise<void> = this.vm.loadBooks();
    task.then((): void => {
      this.onLoaded();
      this.consumePendingBookUrl();
      // 加载完仍找不到那本书（已从书架移除）：清掉续读标记，按普通深链打开详情兜底
      if (AppStorage.get<boolean>('widgetContinueRead') === true) {
        AppStorage.setOrCreate<boolean>('widgetContinueRead', false);
        this.consumePendingBookUrl();
      }
    }).catch((raw: ESObject): void => {
      // loadBooks 内部已把失败写进 vm.loadError（页面画 ERROR 态），这里只兜底日志
      this.reportError(raw);
    });
  }

  /** 统一错误提示：DB/仓储异常以 toast 呈现，不让 reject 静默丢失 */
  private reportError(raw: ESObject): void {
    const err = raw as Error;
    const reason: string = err !== null && err !== undefined && err.message !== undefined
      ? err.message : `${raw}`;
    console.warn('[BookshelfPage] ' + reason);
    ToastHelper.long('操作失败：' + reason);
  }

  /** 多选「分组」菜单：自定义分组（内置分组没有位值，不参与加入/移出） */
  private customGroups(): BookGroup[] {
    const out: BookGroup[] = [];
    const all: BookGroup[] = this.vm.groups;
    for (let i = 0; i < all.length; i++) {
      if (all[i].groupId > 0) {
        out.push(all[i]);
      }
    }
    return out;
  }

  /** 把当前选中的书加入/移出某个分组（位掩码只动目标位） */
  private async applyGroup(group: BookGroup, add: boolean): Promise<void> {
    const books = this.vm.selectedBooks();
    if (books.length === 0) {
      return;
    }
    const urls: string[] = [];
    for (let i = 0; i < books.length; i++) {
      urls.push(books[i].bookUrl);
    }
    try {
      const store: relationalStore.RdbStore = await DbProvider.awaitStore();
      const dao: BookGroupDao = new BookGroupDao(store);
      if (add) {
        await dao.addBooksToGroup(urls, group.groupId);
      } else {
        await dao.removeBooksFromGroup(urls, group.groupId);
      }
      ToastHelper.long(`${add ? '已加入' : '已移出'}「${group.groupName}」${urls.length} 本`);
      await this.vm.loadGroupCounts();
      // 正在看的就是这个分组时刷新列表（否则书已变但界面还是旧的）
      if (this.vm.groupId === group.groupId) {
        await this.vm.refresh();
      }
    } catch (raw) {
      ToastHelper.long(`操作失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`);
    }
  }

  private onLoaded(): void {
    // 内置分组（全部/本地/音频/视频…）+ 自定义分组（book_groups 表）
    const builtIn: BookGroup[] = BookshelfViewModel.builtInGroups();
    this.vm.setGroups(builtIn);
    // 自定义分组异步补上：读不到就只用内置分组，不影响书架
    DbProvider.awaitStore().then((store: relationalStore.RdbStore): Promise<BookGroup[]> => {
      const dao: BookGroupDao = new BookGroupDao(store);
      return dao.all();
    }).then((custom: BookGroup[]): void => {
      if (custom.length === 0) {
        return;
      }
      this.vm.setGroups(builtIn.concat(custom));
    }).catch((e: Error) => {
      console.warn('[BookshelfPage] 读自定义分组失败: ' + e.message);
    });
    const countsTask: Promise<void> = this.vm.loadGroupCounts();
    countsTask.then((): void => {
      this.showSortPanel = false;
    });
  }

  /** 网格列模板：'1fr 1fr …'（列数由 ViewModel 按屏宽算好） */
  private columnTemplate(): string {
    const count: number = this.vm.gridColumns < 1 ? 1 : this.vm.gridColumns;
    const parts: string[] = [];
    for (let i = 0; i < count; i++) {
      parts.push('1fr');
    }
    return parts.join(' ');
  }

  /** 主体宽度变化 → 重算列数（值没变就不写状态，避免 onAreaChange 抖动触发重排） */
  private onBodyWidth(width: number): void {
    if (width <= 0) {
      return;
    }
    const next: number = Math.round(width);
    if (next === Math.round(this.viewWidth)) {
      return;
    }
    this.viewWidth = next;
    this.vm.setViewportWidth(next);
  }

  /** 封面占位底色（token，禁硬编码色值） */
  private coverBackground(tintIndex: number): number {
    const c: Md3ColorScheme = this.colors;
    if (tintIndex === 0) {
      return c.primaryContainer;
    }
    if (tintIndex === 1) {
      return c.secondaryContainer;
    }
    if (tintIndex === 2) {
      return c.tertiaryContainer;
    }
    return c.surfaceVariant;
  }

  /** 封面占位字色 */
  private coverForeground(tintIndex: number): number {
    const c: Md3ColorScheme = this.colors;
    if (tintIndex === 0) {
      return c.onPrimaryContainer;
    }
    if (tintIndex === 1) {
      return c.onSecondaryContainer;
    }
    if (tintIndex === 2) {
      return c.onTertiaryContainer;
    }
    return c.onSurfaceVariant;
  }

  /** 次要文字色（onSurface + 62%） */
  private secondaryTextColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.onSurface, SECONDARY_TEXT_OPACITY);
  }

  /** 遮罩色（scrim + 32%） */
  private scrimColor(): number {
    return Md3ColorScheme.withAlpha(this.colors.scrim, SCRIM_OPACITY);
  }

  /** 按下态底色（state layer） */
  private pressedColor(base: number): number {
    return Md3ColorScheme.withAlpha(base, MD3_STATE_PRESS_OPACITY);
  }

  /* ── 事件转发 ── */

  /** 点一格：多选态切换选中，否则打开阅读 */
  private onCellClick(cell: ShelfBookCell): void {
    if (this.vm.isEditMode) {
      this.vm.toggleSelect(cell.bookUrl);
      return;
    }
    this.openBook(cell);
  }

  /**
   * 长按：编辑态切换选中；普通态弹单本操作菜单。
   *
   * 以前普通态长按直接进详情，「删除」只能走「更多 → 选择模式 → 勾选 → 底部条 → 删除」，
   * 五步才能删一本书，用起来像没有删除功能。改成菜单后长按即见删除。
   * 详情入口收进菜单，能力不丢。
   */
  private onCellLongPress(cell: ShelfBookCell): void {
    console.info('[SHELF] longPress fired: ' + cell.name);
    if (this.vm.isEditMode) {
      this.vm.toggleSelect(cell.bookUrl);
      return;
    }
    this.actionBookUrl = cell.bookUrl;
    this.actionBookName = cell.name;
    this.showBookActions = true;
  }

  /** 单本：置顶 */
  private pinOne(bookUrl: string): void {
    this.showBookActions = false;
    this.vm.pinBook(bookUrl).then((): void => {
      ToastHelper.short('已置顶');
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  /** 单本：隐藏（进私密书架） */
  private hideOne(bookUrl: string): void {
    this.showBookActions = false;
    this.vm.hideBook(bookUrl, true).then((): void => {
      ToastHelper.short('已隐藏，可在书架菜单「显示隐藏的书」里找回');
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  /** 单本：进书籍详情 */
  private openBookInfoOf(url: string, name: string): void {
    this.showBookActions = false;
    const params: Record<string, Object> = { 'bookUrl': url, 'name': name };
    router.pushUrl({ url: 'pages/BookInfoPage', params: params }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  /** 单本删除确认 */
  private showDeleteOneDialog(bookUrl: string, name: string): void {
    this.showBookActions = false;
    AlertDialog.show({
      title: '删除书籍',
      message: `确定从书架删除《${name}》？该书的目录与阅读进度一并删除，本地文件不受影响。`,
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: this.colors.error,
        action: () => {
          this.vm.deleteBook(bookUrl).then((removed: number): void => {
            ToastHelper.short(removed > 0 ? '已删除' : '这本书已不在书架');
          }).catch((raw: ESObject): void => {
            this.reportError(raw);
          });
        }
      }
    });
  }

  /** 打开阅读页：阅读页属 P4.2，尚未落地，这里如实提示而不是假装跳转 */
  /** 点击书籍卡片 → 阅读页（此前是「阅读页尚未实现」Toast，ReaderPage 已实现却无入口） */
  private openBook(cell: ShelfBookCell): void {
    const params: Record<string, Object> = { 'bookUrl': cell.bookUrl };
    // 按类型分发：漫画 → 漫画阅读器、视频 → 播放器、音频 → 音频播放页、其余 → 文字阅读器。
    // 以前只判 isAudio，漫画书会进文字阅读器把图片地址当文本显示。
    const route: string = readerRouteOfFlags(cell.isImage, cell.isVideo, cell.isAudio);
    router.pushUrl({ url: route, params: params }).catch((e: Error): void => {
      ToastHelper.long(`打开失败：${e.message}`);
    });
  }

  private toggleSearch(): void {
    this.vm.setSearchMode(!this.vm.searchMode);
  }

  /** 从书源网络搜索书籍：带当前关键词跳 SearchPage，由它并发请求各启用书源 */
  private openSourceSearch(): void {
    const params: Record<string, Object> = { 'keyword': this.vm.keyword.trim() };
    router.pushUrl({ url: 'pages/SearchPage', params: params }).catch((e: Error) => {
      ToastHelper.short(`打开书源搜索失败：${e.message}`);
    });
  }

  /** 统一跳转，失败给明确提示 */
  private navTo(url: string): void {
    router.pushUrl({ url: url }).catch((e: Error) => {
      ToastHelper.short(`打开失败：${e.message}`);
    });
  }

  /** 书架「远程书籍」→ 弹出 OPDS / WebDAV 二选一 */
  private openRemoteChoice(): void {
    this.showMorePanel = false;
    this.showRemoteChoice = true;
  }

  /** 选中远程书库类型后直接跳转对应页面 */
  private goRemoteBookPage(url: string): void {
    this.showRemoteChoice = false;
    this.navTo(url);
  }

  /** 更新目录：逐本触发目录刷新（上游 RefreshToc），失败书给出提示 */
  private refreshToc(): void {
    const books = this.vm.selectedBooks();
    const targets = books.length > 0 ? books : this.vm.allVisibleBooksForToc();
    if (targets.length === 0) {
      ToastHelper.short('书架为空，无需更新目录');
      return;
    }
    ToastHelper.short(`开始更新 ${targets.length} 本的目录`);
    this.vm.refreshToc(targets.map((b) => b.bookUrl))
      .then((n: number) => { ToastHelper.short(`已更新 ${n} 本目录`); })
      .catch((raw: ESObject) => { this.reportError(raw); });
  }

  /** 导出书单：把当前书架所有书序列化为书单 JSON（上游 ExportSheet） */
  private exportBookshelf(): void {
    const books = this.vm.allVisibleBooks();
    if (books.length === 0) {
      ToastHelper.short('书架为空，无可导出的书单');
      return;
    }
    this.bookListJson = BookshelfIO.serialize(books);
    this.showBookListExport = true;
  }

  /**
   * 书单导出到文件：弹系统文件选择器，位置由用户定。
   *
   * 原来只有「浮层里显示 JSON 文本 + 长按复制」一条路 —— 书架几百本书时
   * JSON 有几十万字符，长按复制基本没法用，也存不到用户能找到的地方。
   */
  private exportBookshelfToFile(): void {
    const books = this.vm.allVisibleBooks();
    if (books.length === 0) {
      ToastHelper.short('书架为空，无可导出的书单');
      return;
    }
    let json: string = '';
    try {
      json = BookshelfIO.serialize(books);
    } catch (raw) {
      ToastHelper.short(`导出失败：${raw}`);
      return;
    }
    if (json.length === 0) {
      ToastHelper.short('书单序列化结果为空');
      return;
    }
    const opts: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
    opts.newFileNames = [`bookshelf_${Date.now()}.json`];
    const pickerInst: picker.DocumentViewPicker = new picker.DocumentViewPicker(getContext(this));
    pickerInst.save(opts).then((uris: string[]): void => {
      if (uris.length === 0) {
        return;                       // 用户取消
      }
      const file: fs.File = fs.openSync(uris[0],
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, json);
      } finally {
        fs.closeSync(file);
      }
      this.showBookListExport = false;
      ToastHelper.long(`已导出 ${books.length} 本书到文件`);
    }).catch((raw: ESObject): void => {
      ToastHelper.short(`导出失败：${raw}`);
    });
  }

  /** 导入书单：粘贴书单 JSON → 解析预览 → 去重落库（上游 ImportSheet） */
  private importBookshelf(): void {
    this.bookImportText = '';
    this.bookImportInfo = '';
    this.showBookListImport = true;
  }

  /** 解析书单 JSON 并预览（不落库） */
  private previewBookList(): void {
    const parsed: BookListImportResult = BookshelfIO.parse(this.bookImportText);
    if (parsed.failures.length > 0) {
      this.bookImportInfo = '解析失败：' + parsed.failures[0];
      return;
    }
    this.bookImportInfo = `可导入 ${parsed.items.length} 本（重复跳过 ${parsed.skipped}）`;
  }

  /** 确认导入：过滤已有书 → addBooks 落库 */
  private confirmBookListImport(): void {
    const parsed: BookListImportResult = BookshelfIO.parse(this.bookImportText);
    if (parsed.items.length === 0) {
      ToastHelper.short('没有可导入的书');
      return;
    }
    const current = this.vm.allVisibleBooks();
    const existing: string[] = current.map((b): string => b.bookUrl);
    const fresh: BookListItem[] = BookshelfIO.excludeExisting(parsed.items, existing);
    if (fresh.length === 0) {
      ToastHelper.short('书单里的书都已在书架');
      this.showBookListImport = false;
      return;
    }
    const repo: BookRepository = BookRepository.fromProvider();
    const books: Book[] = fresh.map((it): Book => BookshelfIO.toBook(it));
    repo.addBooks(books).then((): void => {
      this.showBookListImport = false;
      this.vm.loadBooks().then((): void => {
        ToastHelper.short(`已导入 ${books.length} 本`);
      });
    }).catch((e: Error): void => {
      ToastHelper.long('导入书单失败：' + e.message);
    });
  }

  private toggleLayout(): void {
    this.vm.toggleLayout();
    this.vm.setViewportWidth(this.viewWidth);
  }

  private selectGroup(groupId: number): void {
    const task: Promise<void> = this.vm.setGroup(groupId);
    task.then((): void => {
      this.onLoaded();
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  /**
   * 空态主按钮文案：搜索无结果 → 清空搜索；筛选无结果 → 显示全部；
   * 真空书架 → 添加本地书籍（原先是「刷新」，空书架刷新不出书来，等于死路）。
   */
  private emptyActionLabel(): string {
    if (this.vm.keyword.length > 0) {
      return '清空搜索';
    }
    if (this.vm.filter !== ShelfFilter.ALL) {
      return '显示全部';
    }
    return '添加本地书籍';
  }

  /** 空态主按钮动作：与 emptyActionLabel() 一一对应 */
  private onEmptyAction(): void {
    if (this.vm.keyword.length > 0) {
      this.vm.clearKeyword();
      return;
    }
    if (this.vm.filter !== ShelfFilter.ALL) {
      this.selectFilter(ShelfFilter.ALL);
      return;
    }
    this.navTo('pages/ImportLocalPage');
  }

  private selectFilter(filter: ShelfFilter): void {
    this.showSortPanel = false;
    const task: Promise<void> = this.vm.setFilter(filter);
    task.then((): void => {
      this.onLoaded();
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  private applySort(sort: number): void {
    this.showSortPanel = false;
    this.vm.setSort(sort);
  }

  /** 确认删除（批量 / 单本都走这里） */
  /** 删除确认：系统 AlertDialog（替代自绘遮罩浮层） */
  private showDeleteConfirmDialog(): void {
    // 关闭了「删除前二次确认」就直接删；默认是开着的，这里只是尊重用户选择
    if (!this.confirmDelete) {
      this.confirmDeleteNow();
      return;
    }
    AlertDialog.show({
      title: '删除书籍',
      message: `确定删除选中的 ${this.vm.selectedCount} 本？目录与阅读进度一并删除。`,
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: this.colors.error,
        action: () => {
          this.confirmDeleteNow();
        }
      }
    });
  }

  private confirmDeleteNow(): void {
    const task: Promise<number> = this.vm.deleteSelected();
    task.then((removed: number): void => {
      ToastHelper.short(`已删除 ${removed} 本`);
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  /** 批量置顶 */
  private doPin(): void {
    const task: Promise<number> = this.vm.pinSelected();
    task.then((changed: number): void => {
      ToastHelper.short(`已置顶 ${changed} 本`);
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  /** 批量隐藏（私密语义） */
  private doHide(): void {
    const task: Promise<number> = this.vm.setSelectedHidden(true);
    task.then((count: number): void => {
      ToastHelper.short(`已隐藏 ${count} 本`);
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  /** 批量从当前分组摘除（仅自定义分组可用） */
  private doRemoveFromGroup(): void {
    const groupId: number = this.vm.groupId;
    if (groupId <= 0) {
      ToastHelper.short('当前不是自定义分组');
      return;
    }
    const task: Promise<number> = this.vm.removeSelectedFromGroup(groupId);
    task.then((changed: number): void => {
      ToastHelper.short(`已从分组移除 ${changed} 本`);
    }).catch((raw: ESObject): void => {
      this.reportError(raw);
    });
  }

  @Builder
  navTitle() {
    // 上游固定标题「书架」；多选态切到「已选 N 项」
    // 图标 + 标题，并补左内边距与正文左缘对齐（详见 HomePage.navTitle 注释）。
    // 多选态是动态文案、且顶栏已被「取消/全选/分组」占满，不再塞图标。
    Row({ space: 6 }) {
      if (!this.vm.isEditMode) {
        HIcon({ name: 'bookshelf', iconSize: 22, color: this.colors.primary })
      }
      Text(this.vm.isEditMode ? this.vm.headerTitle() : '书架')
        .fontSize(HMOS_FONT_TITLE_M)
        .fontColor(this.colors.onSurface)
        .fontWeight(FontWeight.Bold)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .height('100%')
    .padding({ left: 16 })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  navMenus() {
    Row({ space: 8 }) {
      if (this.vm.isEditMode) {
        Button() {
          Text('取消')
            .fontSize(HMOS_FONT_BODY_M)
            .fontColor(this.colors.primary)
        }
        .height(MD3_TOUCH_TARGET_MIN)
        .padding({ left: 12, right: 12 })
        .backgroundColor(Color.Transparent)
        .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
        .onClick(() => {
          this.vm.exitEditMode();
        })
      } else {
        // 顶栏统一 44vp 透明圆钮（图标 22vp onSurface）；Stack 包 HIcon 保证居中
        Stack() {
          HIcon({ name: 'search', iconSize: 22, color: this.colors.onSurface })
        }
        .width(CIRCLE_BTN_SIZE)
        .height(CIRCLE_BTN_SIZE)
        .borderRadius(CIRCLE_BTN_SIZE / 2)
        .alignContent(Alignment.Center)
        .accessibilityDescription('搜索')
        .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
        .onClick(() => {
          this.toggleSearch();
        })

        DropDownMenu({
          actions: [
            { id: 'global_search', title: '全局搜索', action: () => { this.openSourceSearch(); } },
            { id: 'remote', title: '远程书籍', action: () => { this.openRemoteChoice(); } },
            { id: 'local', title: '添加本地', action: () => { this.navTo('pages/ImportLocalPage'); } },
            { id: 'update_toc', title: '更新目录', action: () => { this.refreshToc(); } },
            { id: 'layout', title: '布局设置', action: () => { this.showLayoutPanel = true; } },
            { id: 'sort', title: '排序与筛选', action: () => { this.showSortPanel = true; } },
            { id: 'groups', title: '分组管理', action: () => { this.navTo('pages/BookGroupPage'); } },
            { id: 'add_url', title: '添加网址', action: () => { this.navTo('pages/AddBookUrlPage'); } },
            { id: 'select', title: '选择模式', action: () => { this.vm.enterEditMode(); } },
            { id: 'hidden', title: '显示隐藏的书', action: () => { this.openHiddenBooks(); } },
            { id: 'cache', title: '缓存管理', action: () => { this.navTo('pages/CacheManagePage'); } },
            { id: 'export', title: '导出书单', action: () => { this.exportBookshelf(); } },
            { id: 'import', title: '导入书单', action: () => { this.importBookshelf(); } },
            { id: 'import_remote', title: '导入远程', action: () => { this.navTo('pages/ImportRemotePage'); } },
            { id: 'log', title: '日志', action: () => { this.navTo('pages/AppLogPage'); } }
          ] as DropDownAction[],
          expanded: $moreMenuExpanded,
          colors: this.colors,
        }) {
          Stack() {
            HIcon({ name: 'more', iconSize: 22, color: this.colors.onSurface })
          }
          .width(CIRCLE_BTN_SIZE)
          .height(CIRCLE_BTN_SIZE)
          .borderRadius(CIRCLE_BTN_SIZE / 2)
          .alignContent(Alignment.Center)
          .accessibilityDescription('更多菜单')
          .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
        }
      }
    }
    .height('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ right: HMOS_MARGIN_SIDE })
  }

  private currentGroupAllowsRefresh(): boolean {
    const gid: number = this.vm.groupId;
    if (gid <= 0) {
      return true;
    }
    for (let i = 0; i < this.vm.groups.length; i++) {
      if (this.vm.groups[i].groupId === gid) {
        return this.vm.groups[i].enableRefresh;
      }
    }
    return true;
  }

  /** 下拉刷新：对齐上游 AppPullToRefresh —— 更新当前组目录（限量），失败不阻断 */
  private pullRefresh(): void {
    if (this.vm.isEditMode) {
      this.isRefreshing = false;
      return;
    }
    if (!this.currentGroupAllowsRefresh()) {
      this.isRefreshing = false;
      ToastHelper.short('当前分组已关闭下拉刷新');
      return;
    }
    const targets = this.vm.allVisibleBooks();
    if (targets.length === 0) {
      this.isRefreshing = false;
      return;
    }
    this.vm.refreshToc(targets.map((b): string => b.bookUrl)).then((): void => {
      this.isRefreshing = false;
    }).catch((): void => {
      this.isRefreshing = false;
    });
  }

  /* ═══════════ UI ═══════════ */

  /**
   * 返回键：逐层关闭自绘弹窗，都关完了才交还系统。
   *
   * 自绘 Overlay 不进系统弹窗栈，不拦截的话按返回会直接退出当前页，
   * 用户看着像「取消了」，其实页面已经退了 —— 这是 33 个有弹窗的页面共同的坑。
   */
  onBackPress(): boolean {
    if (this.showRemoteChoice) {
      this.showRemoteChoice = false;
      return true;
    }
    if (this.showMorePanel) {
      this.showMorePanel = false;
      return true;
    }
    if (this.showBookActions) {
      this.showBookActions = false;
      return true;
    }
    if (this.showBookListExport) {
      this.showBookListExport = false;
      return true;
    }
    if (this.showBookListImport) {
      this.showBookListImport = false;
      return true;
    }
    if (this.showGroupPicker) {
      this.showGroupPicker = false;
      return true;
    }
    if (this.showHiddenBooks) {
      this.showHiddenBooks = false;
      return true;
    }
    if (this.showLayoutPanel) {
      this.showLayoutPanel = false;
      return true;
    }
    if (this.showSortPanel) {
      this.showSortPanel = false;
      return true;
    }
    return false;
  }

  build() {
    Stack() {
      if (USE_HDS_TOP_BAR) {
        // 照首页/推荐页：HdsNavigation 全原生沉浸渐变顶栏。
        // 编辑态标题动态切到 headerTitle()；原生菜单最多 6 项且无二级，
        // 14 项「更多」改为浮层由菜单项触发（浮层在 Stack 里，不受标题栏命中层影响）。
        HdsNavigation(this.navPathStack) {
          this.bookshelfBody(true)
        }
        .titleBar({
          style: {
            scrollEffectOpts: {
              enableScrollEffect: true,
              scrollEffectType: ScrollEffectType.IMMERSIVE_GRADIENT_BLUR,
              enableRefreshOffsetChange: true
            },
            systemMaterialEffect: {
              materialType: hdsMaterial.MaterialType.IMMERSIVE,
              materialLevel: hdsMaterial.MaterialLevel.EXQUISITE
            },
            originalStyle: {
              contentStyle: {
                titleStyle: {
                  mainTitleColor: this.colors.onSurface,
                  subTitleColor: this.colors.onSurfaceVariant,
                  mainTitleShadowColor: SemanticColors.titleShadowHex(this.colors)
                },
                menuStyle: { iconColor: this.colors.onSurfaceVariant }
              }
            },
            scrollEffectStyle: {
              contentStyle: {
                titleStyle: {
                  mainTitleColor: this.colors.onSurface,
                  subTitleColor: this.colors.onSurfaceVariant,
                  mainTitleShadowColor: SemanticColors.titleShadowHex(this.colors)
                },
                menuStyle: { iconColor: this.colors.onSurfaceVariant }
              }
            }
          },
          content: {
            // 分类条移进标题栏底部自定义区：只有标题栏作用域内 .systemMaterial 才生效，
            // 这样分类条和顶部标题用同一种 HDS 沉浸材质，质感一致（内容区自绘玻璃做不到）。
            bottomBuilder: { builder: (): void => { this.shelfTabsInTitleBar(); } },
            // 编辑态主标题已是 headerTitle()，副标题给书数；否则副标题同步当前分类，
            // 让「全部 / 本地 / 音频 …」成为顶栏的一部分（用户要的「分类纳入顶栏」）。
            title: {
              mainTitle: this.vm.isEditMode ? this.vm.headerTitle() : '书架',
              subTitle: this.vm.isEditMode ? this.vm.headerSubtitle() : this.vm.groupTitle
            },
            menu: {
              value: this.vm.isEditMode
                ? [
                    {
                      content: {
                        icon: new SymbolGlyphModifier($r('sys.symbol.xmark'))
                          .fontColor([this.colors.onSurfaceVariant]),
                        label: '取消',
                        action: (): void => { this.vm.exitEditMode(); }
                      }
                    }
                  ]
                : [
                    {
                      content: {
                        // 原生 SymbolGlyph 不继承 menuStyle.iconColor，显式跟随主题
                        icon: new SymbolGlyphModifier($r('sys.symbol.magnifyingglass'))
                          .fontColor([this.colors.onSurfaceVariant]),
                        label: '搜索',
                        action: (): void => { this.toggleSearch(); }
                      }
                    },
                    {
                      content: {
                        icon: new SymbolGlyphModifier($r('sys.symbol.ellipsis_circle'))
                          .fontColor([this.colors.onSurfaceVariant]),
                        label: '更多',
                        action: (): void => { this.showMorePanel = true; }
                      }
                    }
                  ],
              maxCount: 2
            }
          }
        })
        .hideBackButton(true)
        .titleMode(HdsNavigationTitleMode.MINI)
        .mode(NavigationMode.Stack)
        .width('100%')
        .height('100%')
        // 显式绑定滚动容器：Grid/List 被 Refresh 包裹，HdsNavigation 无法自动采样，
        // 不绑的话沉浸渐变标题栏永远采样不到滚动量 → 一直纯白。
        .bindToScrollable([this.shelfScroller])
      } else {
        Navigation() {
          this.bookshelfBody(false)
        }
        .hideTitleBar(false)
        .hideBackButton(true)
        // 顶栏液态玻璃（BOOKSHELF_TOP_BAR：ULTRA_THIN，深色叠 35% 深底，不投影）。
        .title(this.navTitle, {
          systemMaterial: ImmersiveMaterialConfig.materialFor(GlassScene.BOOKSHELF_TOP_BAR)
        })
        .menus(this.navMenus)
        .titleMode(NavigationTitleMode.Mini)
        .mode(NavigationMode.Stack)
        .navBarWidth('100%')
      }

      if (this.showSortPanel) {
        // 条件挂载：每次打开新建组件，所有入参必是当下值（常驻挂载会让 contentSlot 停在首帧）
        BottomSheet({
          show: true,
          title: '排序与筛选',
          sheetHeight: SORT_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.showSortPanel = false;
          },
        }) {
          this.sortSheetContent()
        }
      }
      if (this.showLayoutPanel) {
        BottomSheet({
          show: true,
          title: '布局设置',
          sheetHeight: LAYOUT_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.showLayoutPanel = false;
          },
        }) {
          this.layoutSheetContent()
        }
      }
      if (this.showBookActions) {
        BottomSheet({
          show: true,
          title: this.actionBookName,
          sheetHeight: BOOK_ACTIONS_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.showBookActions = false;
          },
        }) {
          this.bookActionsSheetContent()
        }
      }
      if (this.showBookListExport) {
        BottomSheet({
          show: true,
          title: '导出书单',
          sheetHeight: EXPORT_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.showBookListExport = false;
          },
        }) {
          this.bookListExportSheetContent()
        }
      }
      if (this.showBookListImport) {
        BottomSheet({
          show: true,
          title: '导入书单',
          sheetHeight: IMPORT_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.showBookListImport = false;
          },
        }) {
          this.bookListImportSheetContent()
        }
      }
      if (this.showHiddenBooks) {
        BottomSheet({
          show: true,
          title: `显示隐藏的书（${this.hiddenRows.length}）`,
          sheetHeight: HIDDEN_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.showHiddenBooks = false;
          },
        }) {
          this.hiddenBooksSheetContent()
        }
      }
      if (this.showGroupPicker) {
        BottomSheet({
          show: true,
          title: '调整分组',
          sheetHeight: GROUP_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.showGroupPicker = false;
          },
        }) {
          this.groupPickerSheetContent()
        }
      }
      if (this.showMorePanel) {
        BottomSheet({
          show: true,
          title: '更多',
          sheetHeight: MORE_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.showMorePanel = false;
          },
        }) {
          this.moreSheetContent()
        }
      }
      if (this.showRemoteChoice) {
        BottomSheet({
          show: true,
          title: '远程书籍',
          sheetHeight: REMOTE_CHOICE_SHEET_HEIGHT,
          showClose: true,
          showEmptyHint: false,
          colors: this.colors,
          onClose: (): void => {
            this.showRemoteChoice = false;
          },
        }) {
          this.remoteChoiceSheetContent()
        }
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 书架页正文（HdsNavigation / 普通 Navigation 两条分支共用） */
  @Builder
  bookshelfBody(useHds: boolean) {
    // HDS 分支的搜索栏必须放在这个 Stack 的浮层里（见下方 useHds && searchMode 分支）：
    // 它若留在标题栏 bottomBuilder，会与内容区 NavBarContent 形成兄弟层级冲突，
    // 空态/加载态一铺满就吞掉搜索栏的点击。浮层与内容同在此 Stack，zIndex 保证命中优先。
    Stack({ alignContent: Alignment.TopStart }) {
      Column() {
        // 普通 Navigation 分支：搜索框在内容区顶部（标题栏不覆盖内容，无层级冲突）。
        if (!useHds && this.vm.searchMode) {
          Row() {
            this.searchBar()
          }
          .width('100%')
          .padding({ left: HMOS_MARGIN_SIDE, right: HMOS_MARGIN_SIDE, bottom: 8 })
        }
        // 搜索模式下内容区整体下移，避开浮层搜索栏（书籍/空态按钮不再被遮挡）
      if (useHds && this.vm.searchMode) {
        Row()
          .width('100%')
          .height(SEARCH_BAR_RESERVE)
      }
        Refresh({ refreshing: this.isRefreshing, offset: 60, friction: 80 }) {
        if (this.vm.isLoading && !this.vm.loadedOnce) {
          Column() {
            LoadingView({
              state: LoadingState.LOADING,
              message: '正在加载书架…',
              colors: this.colors
            })
          }
          .layoutWeight(1)
          .width('100%')
          .justifyContent(FlexAlign.Center)
        } else if (this.vm.loadError.length > 0) {
          Column() {
            LoadingView({
              state: LoadingState.ERROR,
              message: '书架加载失败',
              detail: this.vm.loadError,
              colors: this.colors,
              onRetry: (): void => {
                this.reload();
              }
            })
          }
          .layoutWeight(1)
          .width('100%')
          .justifyContent(FlexAlign.Center)
        } else if (this.vm.shouldShowEmpty()) {
          Column() {
            LoadingView({
              state: LoadingState.EMPTY,
              message: this.vm.emptyText,
              colors: this.colors,
              actionText: this.emptyActionLabel(),
              onAction: (): void => {
                this.onEmptyAction();
              }
            })
          }
          .layoutWeight(1)
          .width('100%')
          .justifyContent(FlexAlign.Center)
        } else if (this.vm.layout === ShelfLayoutMode.GRID) {
          this.gridBody()
        } else {
          this.listBody()
        }
      }
      .layoutWeight(1)
      .width('100%')
      .onRefreshing(() => { this.pullRefresh(); })

      if (this.vm.isEditMode) {
        this.selectionBar()
      }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.colors.background)

      // HDS 搜索栏浮层：与内容区同处一个 Stack，zIndex 高于 Refresh，
      // 搜索栏行始终可命中；None 让浮层空白区透传给分类条，不影响分类条点击。
      if (useHds && this.vm.searchMode) {
        Column() {
          // 占位：把搜索栏顶到分类条下方；自身不参与命中，不挡分类条
          Row()
            .width('100%')
            .height(SEARCH_FLOATING_TOP)
            .hitTestBehavior(HitTestMode.None)
          // 搜索栏行：带实底，避免书封透出造成「重叠」错觉
          Row() {
            this.searchBar()
          }
          .width('100%')
          .backgroundColor(this.colors.surface)
        }
        .width('100%')
        .hitTestBehavior(HitTestMode.Transparent)
        .zIndex(10)
      }
    }
    .width('100%')
    .height('100%')
  }

  /* ── moreSheetContent ──
   * 内容由系统半模态（bindSheet）承载：标题/拖拽把手/关闭按钮/液态玻璃材质/
   * 安全区避让均由框架负责。
   */
  @Builder
  moreSheetContent() {
    Scroll() {
      Column() {
        MdListItem({ title: '全局搜索', colors: this.colors, onItemClick: (): void => {
          this.showMorePanel = false; this.openSourceSearch();
        } })
        MdListItem({ title: '远程书籍', subtitle: '选择 OPDS 或 WebDAV 书库', colors: this.colors, onItemClick: (): void => {
          this.openRemoteChoice();
        } })
        MdListItem({ title: '添加本地', colors: this.colors, onItemClick: (): void => {
          this.showMorePanel = false; this.navTo('pages/ImportLocalPage');
        } })
        MdListItem({ title: '更新目录', colors: this.colors, onItemClick: (): void => {
          this.showMorePanel = false; this.refreshToc();
        } })
        MdListItem({ title: '布局设置', colors: this.colors, onItemClick: (): void => {
          this.showMorePanel = false; this.showLayoutPanel = true;
        } })
        MdListItem({ title: '排序与筛选', colors: this.colors, onItemClick: (): void => {
          this.showMorePanel = false; this.showSortPanel = true;
        } })
        MdListItem({ title: '分组管理', colors: this.colors, onItemClick: (): void => {
          this.showMorePanel = false; this.navTo('pages/BookGroupPage');
        } })
        MdListItem({ title: '添加网址', colors: this.colors, onItemClick: (): void => {
          this.showMorePanel = false; this.navTo('pages/AddBookUrlPage');
        } })
        MdListItem({ title: '选择模式', colors: this.colors, onItemClick: (): void => {
          this.showMorePanel = false; this.vm.enterEditMode();
        } })
        MdListItem({ title: '显示隐藏的书', colors: this.colors, onItemClick: (): void => {
          this.showMorePanel = false; this.openHiddenBooks();
        } })
        MdListItem({ title: '缓存管理', colors: this.colors, onItemClick: (): void => {
          this.showMorePanel = false; this.navTo('pages/CacheManagePage');
        } })
        MdListItem({ title: '导出书单', colors: this.colors, onItemClick: (): void => {
          this.showMorePanel = false; this.exportBookshelf();
        } })
        MdListItem({ title: '导入书单', colors: this.colors, onItemClick: (): void => {
          this.showMorePanel = false; this.importBookshelf();
        } })
        MdListItem({ title: '导入远程', colors: this.colors, onItemClick: (): void => {
          this.showMorePanel = false; this.navTo('pages/ImportRemotePage');
        } })
        MdListItem({ title: '日志', colors: this.colors, showDivider: false, onItemClick: (): void => {
          this.showMorePanel = false; this.navTo('pages/AppLogPage');
        } })
      }
      .width('100%')
    }
    .scrollBar(BarState.Off)
    .constraintSize({ maxHeight: '62%' })
  }

  /* ── remoteChoiceSheetContent ──
   * 「远程书籍」的二级选择：OPDS 书库 / WebDAV 书库，选中后直接跳转对应页面。
   */
  @Builder
  remoteChoiceSheetContent() {
    Column() {
      MdListItem({
        title: 'OPDS 书库',
        subtitle: '连接 OPDS / Calibre 书源，下载书籍加入书架',
        colors: this.colors,
        onItemClick: (): void => {
          this.goRemoteBookPage('pages/OpdsPage');
        }
      })
      MdListItem({
        title: 'WebDAV 书库',
        subtitle: '添加多个 WebDAV 源，加密保存密码，浏览并导入书籍',
        showDivider: false,
        colors: this.colors,
        onItemClick: (): void => {
          this.goRemoteBookPage('pages/RemoteBookPage');
        }
      })
    }
    .width('100%')
  }

  /* ── 搜索输入 ── */
  @Builder
  searchBar() {
    Row() {
      TextInput({ text: this.vm.keyword, placeholder: '搜索书名 / 作者 / 标签（本地过滤）' })
        .fontSize(CELL_TITLE_FONT_SIZE)
        .height(MD3_TOUCH_TARGET_MIN)
        .backgroundColor(this.colors.surfaceVariant)
        .fontColor(this.colors.onSurface)
        .placeholderColor(this.secondaryTextColor())
        .borderRadius(MD3_RADIUS_MEDIUM)
        .layoutWeight(1)
        .onChange((value: string) => {
          this.vm.setKeyword(value);
        })
      // 上游 legado 搜索走「网络搜索页」：书架本地过滤之外，必须能从书源搜书。
      // 之前 SearchPage 已实现却无任何入口（死页），这里补上唯一入口。
      // 用 primary 实心胶囊 + onPrimary 文字（MD3 filled button）：浅色材质底上
      // 纯 primary 文字太淡看不清，实心底才有足够对比度。
      Text('书源搜索')
        .fontSize(HMOS_FONT_BODY_M)
        .fontColor(this.colors.onPrimary)
        .fontWeight(FontWeight.Medium)
        // 第一梯队：热区补到 44vp 无障碍基线（原 36vp 偏小）；圆角同步改半高保持胶囊
        .height(MD3_TOUCH_TARGET_MIN)
        .padding({ left: 14, right: 14 })
        .borderRadius(MD3_TOUCH_TARGET_MIN / 2)
        .backgroundColor(this.colors.primary)
        .margin({ left: 8 })
        .accessibilityDescription('从书源网络搜索书籍')
        .onClick(() => {
          this.openSourceSearch();
        })
        .hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
    .padding({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: 8 })
  }

  /* ── 标题栏内的分类条：挂 HDS 沉浸材质，与顶部同一块玻璃 ──
   * 搜索框不放这里：bottomBuilder 与内容区 NavBarContent 是兄弟分支且 z 序更低，
   * 空态铺满内容区时会吞掉搜索栏命中；已移到 bookshelfBody 的顶层 Stack 浮层。
   */
  @Builder
  shelfTabsInTitleBar() {
    Column() {
      this.groupTabBar()
    }
    .width('100%')
    // 真材质：标题栏作用域内才生效；视觉层级在 backgroundColor 之下，
    // 所以这里不叠任何半透明底 / 模糊，交给材质自己画，才不会盖成一块死白。
    .systemMaterial(new uiMaterial.ImmersiveMaterial({
      style: uiMaterial.ImmersiveStyle.ULTRA_THIN
    }))
  }

  /* ── 分组 tab 横滑条（上游形态：选中项蓝字 + 蓝色短下划线，无胶囊底） ── */
  @Builder
  groupTabBar() {
    Scroll() {
      Row() {
        ForEach(this.vm.groupTabs, (tab: ShelfGroupTab) => {
          Column() {
            Text(tab.groupId === BOOK_GROUP_ID_ALL ? '全部' : tab.title)
              .fontSize(SECTION_FONT_SIZE)
              .fontWeight(tab.groupId === this.vm.groupId ? FontWeight.Medium : FontWeight.Normal)
              .fontColor(tab.groupId === this.vm.groupId ? this.colors.primary : this.colors.onSurfaceVariant)
            Row()
              .width(tab.groupId === this.vm.groupId ? 24 : 0)
              .height(2)
              .borderRadius(HMOS_RADIUS_TAG)
              .backgroundColor(this.colors.primary)
              .margin({ top: 4 })
          }
          .height(TAB_HEIGHT)
          .justifyContent(FlexAlign.Center)
          .padding({ left: 14, right: 14 })
          .onClick(() => {
            this.selectGroup(tab.groupId);
          })
          .hoverEffect(HoverEffect.Highlight)
        }, (tab: ShelfGroupTab) => `${tab.groupId}`)
      }
      .padding({ left: PAGE_PADDING + 4, right: PAGE_PADDING + 4 })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .height(TAB_HEIGHT)
    // 右侧渐变：提示分类栏可横滑，避免末项被裁切时用户不知道还有内容
    .overlay(this.groupTabFade(), { align: Alignment.End })
  }

  @Builder
  groupTabFade() {
    Row()
      .width(24)
      .height(TAB_HEIGHT)
      .linearGradient({
        angle: 90,
        colors: [[Md3ColorScheme.withAlpha(this.colors.surface, 0), 0.0],
                 [Md3ColorScheme.withAlpha(this.colors.surface, 1), 1.0]]
      })
  }

  /* ── 网格主体 ── */
  @Builder
  gridBody() {
    Grid(this.shelfScroller) {
      LazyForEach(this.vm.dataSource, (cell: ShelfBookCell) => {
        GridItem() {
          this.coverCell(cell)
        }
        // 第二层④：书封卡片按压反馈。整卡缩放取 0.98，与搜索结果卡片同一手感。
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
        .onClick(() => {
          this.onCellClick(cell);
        })
        .hoverEffect(HoverEffect.Highlight)
        // duration 必须显式给：无参 LongPressGesture() 在 API 26 真机上不触发 onAction
        .gesture(LongPressGesture({ repeat: false, duration: 450 }).onAction(() => {
          this.onCellLongPress(cell);
        }))
      }, (cell: ShelfBookCell) => this.cellKey(cell))
    }
    .columnsTemplate(this.columnTemplate())
    .columnsGap(SHELF_GRID_GAP)
    .rowsGap(SHELF_GRID_GAP)
    .padding({ left: SHELF_GRID_SIDE_PADDING, right: SHELF_GRID_SIDE_PADDING,
      top: USE_HDS_TOP_BAR ? HMOS_TITLE_BAR_HEIGHT + TAB_HEIGHT + TITLE_BAR_EXTRA_RESERVE : 0,
      bottom: USE_HDS_TOP_BAR ? HMOS_NAV_FLOAT_RESERVED : PAGE_PADDING })
    .layoutWeight(1)
    .width('100%')
    .onAreaChange((oldArea: Area, newArea: Area) => {
      this.onBodyWidth(Number.parseFloat(`${newArea.width}`));
    })
  }

  /* ── 列表主体（ListItem 用别名 MdListItem） ── */
  @Builder
  listBody() {
    List({ scroller: this.shelfScroller }) {
      LazyForEach(this.vm.dataSource, (cell: ShelfBookCell) => {
        ListItem() {
          MdListItem({
            title: this.maskedTitle(cell.name),
            subtitle: cell.author.length > 0 ? cell.author : cell.originName,
            iconText: cell.coverInitial,
            iconColor: this.coverForeground(cell.coverTintIndex),
            value: this.valueLabelOf(cell),
            showDivider: true,
            dense: this.compactList,
            colors: this.colors,
            onItemClick: (): void => {
              this.onCellClick(cell);
            },
            onLongClick: (): void => {
              this.onCellLongPress(cell);
            }
          })
        }
      }, (cell: ShelfBookCell) => this.cellKey(cell))
    }
    .layoutWeight(1)
    .width('100%')
    .divider({ strokeWidth: 0 })
    .padding({ left: SHELF_GRID_SIDE_PADDING, right: SHELF_GRID_SIDE_PADDING,
      top: USE_HDS_TOP_BAR ? HMOS_TITLE_BAR_HEIGHT + TAB_HEIGHT + TITLE_BAR_EXTRA_RESERVE : 0,
      bottom: USE_HDS_TOP_BAR ? HMOS_NAV_FLOAT_RESERVED : 0 })
    .onAreaChange((oldArea: Area, newArea: Area) => {
      this.onBodyWidth(Number.parseFloat(`${newArea.width}`));
    })
  }

  /* ── 单个封面格（网格） ── */
  @Builder
  coverCell(cell: ShelfBookCell) {
    Column() {
      Stack() {
        if (this.coverOf(cell).length > 0) {
          Image(this.coverOf(cell))
            .width('100%')
            .aspectRatio(COVER_ASPECT_RATIO)
            .objectFit(ImageFit.Cover)
            .borderRadius(MD3_RADIUS_MEDIUM)
            .backgroundColor(this.colors.surfaceVariant)
        } else {
          Column() {
            Text(cell.coverInitial)
              .fontSize(COVER_INITIAL_FONT_SIZE)
              .fontColor(this.coverForeground(cell.coverTintIndex))
              .fontWeight(FontWeight.Medium)
          }
          .width('100%')
          .aspectRatio(COVER_ASPECT_RATIO)
          .justifyContent(FlexAlign.Center)
          .backgroundColor(this.coverBackground(cell.coverTintIndex))
          .borderRadius(MD3_RADIUS_MEDIUM)
        }

        // 未读章节数角标（上游形态：封面右上角白底黑字圆角矩形，有未读即显示）
        if (cell.unreadChapterNum > 0) {
          Text(`${cell.unreadChapterNum}`)
            // 角标用最小字号 TYPO_META(10)：4 位数（如 1206）在 12fp 下会撑宽超出封面。
            // translate x:-100%（相对自身宽度）让右边缘贴封面定位点，
            // 再用 offset x:-4 固定内缩 4vp 留呼吸位。
            // 不用 calc：position/translate 里的 calc 百分比在 ArkUI 实测会把角标移出裁剪。
            .fontSize(TYPO_META)
            .fontColor(ResourceColorTokens.font_primary(this.colors))
            .backgroundColor(ResourceColorTokens.card_bg(this.colors))
            .height(BADGE_SIZE + 2)
            .constraintSize({ minWidth: BADGE_SIZE + 6 })
            .padding({ left: 4, right: 4 })
            .borderRadius(HMOS_RADIUS_SMALL)
            .textAlign(TextAlign.Center)
            .position({ x: '100%', y: 0 })
            .translate({ x: '-100%', y: 4 })
            .offset({ x: -4, y: 0 })
        }

        // 多选勾选态
        if (this.vm.isEditMode) {
          Column()
            .width('100%')
            .aspectRatio(COVER_ASPECT_RATIO)
            .backgroundColor(this.scrimColor())
            .borderRadius(MD3_RADIUS_MEDIUM)
            .opacity(cell.isSelected ? 1 : 0)
          if (cell.isSelected) {
            Stack() {
              HIcon({ name: 'check', iconSize: 20, color: this.colors.onPrimary })
            }
            .width(24)
            .height(24)
            .backgroundColor(this.colors.primary)
            .borderRadius(HMOS_RADIUS_CARD)
            .position({ x: 6, y: 6 })
          }
        }
      }
      .width('100%')

      Text(this.maskedTitle(cell.name))
        .fontSize(CELL_TITLE_FONT_SIZE)
        .fontColor(this.colors.onSurface)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: CELL_GAP })
        .width('100%')

    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  /** 「分组」下拉菜单：每个自定义分组两行（加入 / 移出） */
  private groupMenu(): DropDownAction[] {
    const out: DropDownAction[] = [];
    const groups: BookGroup[] = this.customGroups();
    for (let i = 0; i < groups.length; i++) {
      const g: BookGroup = groups[i];
      out.push({
        id: `join_${g.groupId}`,
        title: `加入「${g.groupName}」`,
        action: (): void => {
          this.applyGroup(g, true);
        }
      });
      out.push({
        id: `leave_${g.groupId}`,
        title: `移出「${g.groupName}」`,
        action: (): void => {
          this.applyGroup(g, false);
        }
      });
    }
    return out;
  }

  /* ── 多选操作条 ── */
  @Builder
  selectionBar() {
    Column() {
      Divider().color(this.colors.outlineVariant)
      Row() {
        Text(this.vm.isAllSelected ? '取消全选' : '全选')
          .fontSize(CELL_TITLE_FONT_SIZE)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .height(MD3_TOUCH_TARGET_MIN)
          .onClick(() => {
            if (this.vm.isAllSelected) {
              this.vm.clearSelection();
            } else {
              this.vm.selectAll();
            }
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('反选')
          .fontSize(CELL_TITLE_FONT_SIZE)
          .fontColor(this.colors.onSurface)
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .height(MD3_TOUCH_TARGET_MIN)
          .onClick(() => {
            this.vm.invertSelection();
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('置顶')
          .fontSize(CELL_TITLE_FONT_SIZE)
          .fontColor(this.vm.selectedCount > 0 ? this.colors.onSurface
            : Md3ColorScheme.withAlpha(this.colors.onSurface, DISABLED_OPACITY))
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .height(MD3_TOUCH_TARGET_MIN)
          .onClick(() => {
            if (this.vm.selectedCount > 0) {
              this.doPin();
            }
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('隐藏')
          .fontSize(CELL_TITLE_FONT_SIZE)
          .fontColor(this.vm.selectedCount > 0 ? this.colors.onSurface
            : Md3ColorScheme.withAlpha(this.colors.onSurface, DISABLED_OPACITY))
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .height(MD3_TOUCH_TARGET_MIN)
          .onClick(() => {
            if (this.vm.selectedCount > 0) {
              this.doHide();
            }
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('标签')
          .fontSize(CELL_TITLE_FONT_SIZE)
          .fontColor(this.vm.selectedCount > 0 ? this.colors.onSurface
            : Md3ColorScheme.withAlpha(this.colors.onSurface, DISABLED_OPACITY))
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .height(MD3_TOUCH_TARGET_MIN)
          .onClick(() => {
            if (this.vm.selectedCount > 0) {
              const urls: string[] = this.vm.selectedBooks().map((b): string => b.bookUrl);
              router.pushUrl({ url: 'pages/TagManagePage', params: { bookUrls: urls } })
                .catch((e: Error): void => { ToastHelper.short(`打开失败：${e.message}`); });
            }
          })
          .hoverEffect(HoverEffect.Highlight)
        DropDownMenu({
          actions: this.groupMenu(),
          actionMode: true,
          triggerLayoutWeight: 1,
          expanded: $batchGroupMenuExpanded,
          colors: this.colors,
        }) {
          Text('分组')
            .fontSize(CELL_TITLE_FONT_SIZE)
            .fontColor(this.vm.selectedCount > 0 && this.customGroups().length > 0
              ? this.colors.onSurface
              : Md3ColorScheme.withAlpha(this.colors.onSurface, DISABLED_OPACITY))
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .height(MD3_TOUCH_TARGET_MIN)
        }
        Text('移出')
          .fontSize(CELL_TITLE_FONT_SIZE)
          .fontColor(this.vm.groupId > 0 ? this.colors.onSurfaceVariant
            : Md3ColorScheme.withAlpha(this.colors.onSurface, DISABLED_OPACITY))
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .height(MD3_TOUCH_TARGET_MIN)
          .onClick(() => {
            if (this.vm.selectedCount > 0) {
              this.doRemoveFromGroup();
            }
          })
          .hoverEffect(HoverEffect.Highlight)
        Text('删除')
          .fontSize(CELL_TITLE_FONT_SIZE)
          .fontColor(this.vm.selectedCount > 0 ? this.colors.error
            : Md3ColorScheme.withAlpha(this.colors.error, DISABLED_OPACITY))
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .height(MD3_TOUCH_TARGET_MIN)
          .onClick(() => {
            if (this.vm.selectedCount > 0) {
              this.showDeleteConfirmDialog();
            }
          })
          .hoverEffect(HoverEffect.Highlight)
      }
      .width('100%')
      .height(SELECTION_BAR_HEIGHT)
    }
    .width('100%')
    .backgroundColor(this.colors.surfaceContainer)
  }

  /* ── bookActionsSheetContent ──
   * 内容由系统半模态（bindSheet）承载：标题/拖拽把手/关闭按钮/液态玻璃材质/
   * 安全区避让均由框架负责。
   */
  @Builder
  bookActionsSheetContent() {
    this.actionRow(BOOK_ACT_PIN)
    this.actionRow(BOOK_ACT_GROUP)
    this.actionRow(BOOK_ACT_HIDE)
    this.actionRow(BOOK_ACT_INFO)
    this.actionRow(BOOK_ACT_DELETE)
    Text('取消')
      .fontSize(SECTION_FONT_SIZE)
      .fontColor(this.secondaryTextColor())
      .width('100%')
      .height(MD3_TOUCH_TARGET_MIN)
      .textAlign(TextAlign.Center)
      .margin({ top: 8 })
      .onClick(() => {
        this.showBookActions = false;
      })
      .hoverEffect(HoverEffect.Highlight)
  }

  /**
   * 操作菜单里的一行。参数用序号而不是回调 ——
   * ArkTS 的 @Builder 不能收函数类型参数（CONVENTIONS §0），点击后按序号分派。
   */
  @Builder
  actionRow(id: number) {
    Text(this.bookActionLabel(id))
      .fontSize(CELL_TITLE_FONT_SIZE)
      .fontColor(id === BOOK_ACT_DELETE ? this.colors.error : this.colors.onSurface)
      .width('100%')
      .height(MD3_TOUCH_TARGET_MIN)
      .textAlign(TextAlign.Center)
      .accessibilityDescription(this.bookActionLabel(id))
      .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
      .onClick(() => {
        this.onBookAction(id);
      })
  }

  private bookActionLabel(id: number): string {
    if (id === BOOK_ACT_PIN) {
      return '置顶';
    }
    if (id === BOOK_ACT_GROUP) {
      return '调整分组';
    }
    if (id === BOOK_ACT_HIDE) {
      return '隐藏到私密书架';
    }
    if (id === BOOK_ACT_INFO) {
      return '书籍详情';
    }
    return '删除';
  }

  private onBookAction(id: number): void {
    if (id === BOOK_ACT_PIN) {
      this.pinOne(this.actionBookUrl);
    } else if (id === BOOK_ACT_GROUP) {
      this.openGroupPickerFor(this.actionBookUrl, this.actionBookName);
    } else if (id === BOOK_ACT_HIDE) {
      this.hideOne(this.actionBookUrl);
    } else if (id === BOOK_ACT_INFO) {
      this.openBookInfoOf(this.actionBookUrl, this.actionBookName);
    } else {
      this.showDeleteOneDialog(this.actionBookUrl, this.actionBookName);
    }
  }

  /* ── groupPickerSheetContent ──
   * 内容由系统半模态（bindSheet）承载：标题/拖拽把手/关闭按钮/液态玻璃材质/
   * 安全区避让均由框架负责。
   */
  @Builder
  groupPickerSheetContent() {
    if (this.customGroups().length === 0) {
      Text('没有自定义分组')
        .fontSize(CELL_META_FONT_SIZE)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .textAlign(TextAlign.Center)
        .margin({ top: 16, bottom: 16 })
    } else {
      List({ space: 4 }) {
        ForEach(this.customGroups(), (group: BookGroup) => {
          ListItem() {
            Row() {
              Text(group.groupName)
                .fontSize(CELL_TITLE_FONT_SIZE)
                .fontColor(this.colors.onSurface)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              Text((this.pickerMask & group.groupId) !== 0 ? '已在组内（点此移出）' : '加入')
                .fontSize(CELL_META_FONT_SIZE)
                .fontColor((this.pickerMask & group.groupId) !== 0
                  ? this.colors.primary : this.secondaryTextColor())
                .padding({ left: 10, right: 10 })
            }
            .width('100%')
            .height(MD3_TOUCH_TARGET_MIN)
            .alignItems(VerticalAlign.Center)
            .accessibilityDescription(
              `${group.groupName}${(this.pickerMask & group.groupId) !== 0 ? '，已在组内' : '，未加入'}`)
            .stateStyles({ pressed: { opacity: 0.6 } })
            .onClick(() => {
              this.togglePickerGroup(group);
            })
          }
          .accessibilityGroup(true)
        }, (group: BookGroup) => `${group.groupId}`)
      }
      .height(260)
      .width('100%')
      .scrollBar(BarState.Auto)
    }

    Text('完成')
      .fontSize(SECTION_FONT_SIZE)
      .fontColor(this.secondaryTextColor())
      .width('100%')
      .height(MD3_TOUCH_TARGET_MIN)
      .textAlign(TextAlign.Center)
      .margin({ top: 8 })
      .onClick(() => {
        this.showGroupPicker = false;
      })
      .hoverEffect(HoverEffect.Highlight)
  }

  /* ── layoutSheetContent ──
   * 内容由系统半模态（bindSheet）承载：标题/拖拽把手/关闭按钮/液态玻璃材质/
   * 安全区避让均由框架负责。
   */
  @Builder
  layoutSheetContent() {
    Row() {
      Text('列表')
        .fontSize(CELL_TITLE_FONT_SIZE)
        .fontColor(this.vm.layout === ShelfLayoutMode.LIST ? this.colors.onPrimary : this.colors.onSurface)
        .backgroundColor(this.vm.layout === ShelfLayoutMode.LIST ? this.colors.primary : this.colors.surfaceVariant)
        .borderRadius(MD3_RADIUS_MEDIUM)
        .height(MD3_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .onClick(() => { this.vm.setLayout(ShelfLayoutMode.LIST); this.showLayoutPanel = false; }).hoverEffect(HoverEffect.Highlight)
      Text('网格')
        .fontSize(CELL_TITLE_FONT_SIZE)
        .fontColor(this.vm.layout === ShelfLayoutMode.GRID ? this.colors.onPrimary : this.colors.onSurface)
        .backgroundColor(this.vm.layout === ShelfLayoutMode.GRID ? this.colors.primary : this.colors.surfaceVariant)
        .borderRadius(MD3_RADIUS_MEDIUM)
        .height(MD3_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .margin({ left: 8 })
        .onClick(() => { this.vm.setLayout(ShelfLayoutMode.GRID); this.showLayoutPanel = false; }).hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
    Text('网格列数：' + this.vm.gridColumns + '（跟随屏宽自动计算，切换列表/网格后生效）')
      .fontSize(CELL_META_FONT_SIZE)
      .fontColor(this.secondaryTextColor())
      .width('100%')
      .margin({ top: 10 })
    Text('关闭')
      .fontSize(SECTION_FONT_SIZE)
      .fontColor(this.colors.onPrimary)
      .backgroundColor(this.colors.primary)
      .borderRadius(MD3_RADIUS_MEDIUM)
      .height(MD3_TOUCH_TARGET_MIN)
      .width('100%')
      .textAlign(TextAlign.Center)
      .margin({ top: 12 })
      .onClick(() => { this.showLayoutPanel = false; }).hoverEffect(HoverEffect.Highlight)
  }

  /* ── bookListExportSheetContent ──
   * 内容由系统半模态（bindSheet）承载：标题/拖拽把手/关闭按钮/液态玻璃材质/
   * 安全区避让均由框架负责。
   */
  @Builder
  bookListExportSheetContent() {
    Scroll() {
      Text(this.bookListJson)
        .fontSize(CELL_META_FONT_SIZE)
        .fontColor(this.colors.onSurface)
        .width('100%')
        .textAlign(TextAlign.Start)
    }
    .width('100%')
    .constraintSize({ maxHeight: 300 })
    .margin({ top: 8 })
    .padding(8)
    .backgroundColor(this.colors.surfaceVariant)
    .borderRadius(MD3_RADIUS_MEDIUM)
    Row() {
      Text('关闭')
        .fontSize(SECTION_FONT_SIZE)
        .fontColor(this.colors.onSurfaceVariant)
        .backgroundColor(this.colors.surfaceVariant)
        .borderRadius(MD3_RADIUS_MEDIUM)
        .height(MD3_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .onClick(() => { this.showBookListExport = false; }).hoverEffect(HoverEffect.Highlight)
      Text('导出到文件')
        .fontSize(SECTION_FONT_SIZE)
        .fontColor(this.colors.onPrimary)
        .backgroundColor(this.colors.primary)
        .borderRadius(MD3_RADIUS_MEDIUM)
        .height(MD3_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .margin({ left: 12 })
        .onClick(() => { this.exportBookshelfToFile(); }).hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
    .margin({ top: 12 })
  }

  /* ── 书单导入浮层（上游 ImportSheet） ── */
  /* ── 「显示隐藏的书」：让隐藏可逆 ── */

  /** 打开隐藏书弹窗：先拉列表，再显示（拉取失败也要能关掉） */
  private openHiddenBooks(): void {
    this.showHiddenBooks = true;
    this.hiddenRows = [];
    this.vm.loadHiddenBooks().then((n: number): void => {
      this.hiddenRows = this.vm.hiddenBooks.slice();
      if (n === 0) {
        ToastHelper.short('没有被隐藏的书');
      }
    }).catch((raw: ESObject): void => {
      ToastHelper.short('读取隐藏书失败：' + `${raw}`);
    });
  }

  /* ═══════════ 调整分组（单本） ═══════════ */

  /**
   * 打开「调整分组」浮层。
   *
   * 掩码从库里现查而不是从当前列表取：这本书可能是在搜索结果、别的分组 tab
   * 或从详情页返回后长按的，`vm.books` 里不一定有它，读内存会拿到 0 位，
   * 表现为「明明在分组里，进来却显示没加入」。
   */
  private openGroupPickerFor(bookUrl: string, name: string): void {
    this.showBookActions = false;
    this.pickerBookUrl = bookUrl;
    this.pickerBookName = name.length > 0 ? name : '这本书';
    this.pickerMask = 0;
    if (this.customGroups().length === 0) {
      ToastHelper.short('还没有自定义分组，先去「分组管理」新建一个');
      return;
    }
    this.showGroupPicker = true;
    this.vm.bookGroupMask(bookUrl).then((mask: number): void => {
      // 浮层已打开时才回填，避免用户关掉后状态又跳一下
      if (this.showGroupPicker && this.pickerBookUrl === bookUrl) {
        this.pickerMask = mask;
      }
    }).catch((raw: ESObject): void => {
      ToastHelper.short('读取分组失败：' + `${raw}`);
    });
  }

  /**
   * 切换一本书在某个分组里的归属。
   *
   * `books.group` 是位掩码（group.groupId 即位值），所以「加入」= 置位、
   * 「移出」= 清位，互不影响其它分组。先改本地掩码让浮层立刻有反馈，
   * 失败再回滚 —— 写库失败却留着勾选状态比不刷新更误导人。
   */
  private togglePickerGroup(group: BookGroup): void {
    const prev: number = this.pickerMask;
    const add: boolean = (prev & group.groupId) === 0;
    this.pickerMask = add ? (prev | group.groupId) : (prev & ~group.groupId);
    const bookUrl: string = this.pickerBookUrl;
    const task: Promise<number> = add
      ? this.vm.moveBookToGroup(bookUrl, group.groupId)
      : this.vm.hideBookFromGroup(bookUrl, group.groupId);
    task.then((changed: number): void => {
      if (changed > 0) {
        ToastHelper.short(add ? `已加入「${group.groupName}」` : `已移出「${group.groupName}」`);
      }
    }).catch((raw: ESObject): void => {
      this.pickerMask = prev;
      this.reportError(raw);
    });
  }

  /** 取消隐藏单本 → 放回公开书架（重新查库，顺序/计数都跟着对） */
  private unhideOne(bookUrl: string): void {
    this.vm.unhideBook(bookUrl).then((done: boolean): void => {
      if (!done) {
        return;
      }
      this.hiddenRows = this.vm.hiddenBooks.slice();
      ToastHelper.short('已放回书架');
    }).catch((raw: ESObject): void => {
      ToastHelper.short('取消隐藏失败：' + `${raw}`);
    });
  }
  /* ── hiddenBooksSheetContent ──
   * 内容由系统半模态（bindSheet）承载：标题/拖拽把手/关闭按钮/液态玻璃材质/
   * 安全区避让均由框架负责。
   */
  @Builder
  hiddenBooksSheetContent() {
    if (this.hiddenRows.length === 0) {
      Text('没有被隐藏的书')
        .fontSize(CELL_META_FONT_SIZE)
        .fontColor(this.colors.onSurfaceVariant)
        .width('100%')
        .textAlign(TextAlign.Center)
        .margin({ top: 16, bottom: 16 })
    } else {
      List({ space: 6 }) {
        ForEach(this.hiddenRows, (book: Book) => {
          ListItem() {
            Row() {
              Column() {
                Text(book.name.length > 0 ? book.name : '（未命名）')
                  .fontSize(CELL_META_FONT_SIZE)
                  .fontColor(this.colors.onSurface)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
                Text(book.author.length > 0 ? book.author : '未知作者')
                  .fontSize(CELL_META_FONT_SIZE - 2)
                  .fontColor(this.colors.onSurfaceVariant)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)

              Text('放回书架')
                .fontSize(CELL_META_FONT_SIZE)
                .fontColor(this.colors.primary)
                .height(MD3_TOUCH_TARGET_MIN)
                .padding({ left: 10, right: 10 })
                .onClick(() => { this.unhideOne(book.bookUrl); }).hoverEffect(HoverEffect.Highlight)
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
          }
          .accessibilityGroup(true)
        }, (book: Book) => book.bookUrl)
      }
      .height(240)
      .width('100%')
      .scrollBar(BarState.Auto)
    }

    Text('关闭')
      .fontSize(SECTION_FONT_SIZE)
      .fontColor(this.colors.primary)
      .height(MD3_TOUCH_TARGET_MIN)
      .width('100%')
      .textAlign(TextAlign.Center)
      .margin({ top: 8 })
      .onClick(() => { this.showHiddenBooks = false; }).hoverEffect(HoverEffect.Highlight)
  }
  /* ── bookListImportSheetContent ──
   * 内容由系统半模态（bindSheet）承载：标题/拖拽把手/关闭按钮/液态玻璃材质/
   * 安全区避让均由框架负责。
   */
  @Builder
  bookListImportSheetContent() {
    TextArea({ text: this.bookImportText, placeholder: '粘贴书单 JSON（裸数组或 {books:[...]}）' })
      .fontSize(CELL_META_FONT_SIZE)
      .fontColor(this.colors.onSurface)
      .backgroundColor(this.colors.surfaceVariant)
      .borderRadius(MD3_RADIUS_MEDIUM)
      .width('100%')
      .height(120)
      .onChange((v: string): void => {
        this.bookImportText = v;
        this.bookImportInfo = '';
      })
    if (this.bookImportInfo.length > 0) {
      Text(this.bookImportInfo)
        .fontSize(CELL_META_FONT_SIZE)
        .fontColor(this.colors.primary)
        .width('100%')
        .margin({ top: 6 })
    }
    Row() {
      Text('取消')
        .fontSize(SECTION_FONT_SIZE)
        .fontColor(this.colors.primary)
        .height(MD3_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .onClick(() => { this.showBookListImport = false; }).hoverEffect(HoverEffect.Highlight)
      Text('预览')
        .fontSize(SECTION_FONT_SIZE)
        .fontColor(this.colors.onSurfaceVariant)
        .height(MD3_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .onClick(() => { this.previewBookList(); }).hoverEffect(HoverEffect.Highlight)
      Text('导入')
        .fontSize(SECTION_FONT_SIZE)
        .fontColor(this.colors.onPrimary)
        .backgroundColor(this.colors.primary)
        .borderRadius(MD3_RADIUS_MEDIUM)
        .height(MD3_TOUCH_TARGET_MIN)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .onClick(() => { this.confirmBookListImport(); }).hoverEffect(HoverEffect.Highlight)
    }
    .width('100%')
    .margin({ top: 12 })
  }

  /* ── 排序 / 筛选面板内容 ──
   *
   * 由系统半模态（bindSheet）承载：标题、拖拽把手、关闭按钮、液态玻璃材质、
   * 安全区避让全部由框架负责，这里只提供内容。
   * 与其它页（SearchPage / BookInfoPage / ReplaceRulePage）同一套 ui/BottomSheet。
   */
  @Builder
  sortSheetContent() {
    MdListItem({
      title: '排序方向',
      value: this.vm.sortDescending ? '降序' : '升序',
      showDivider: true,
      colors: this.colors,
      onItemClick: (): void => {
        this.vm.toggleSortDescending();
      }
    })
    MdListItem({
      title: '最近阅读',
      value: this.vm.bookSort === ShelfSort.DUR_CHAPTER_TIME ? '当前' : '',
      showDivider: true,
      colors: this.colors,
      onItemClick: (): void => {
        this.applySort(ShelfSort.DUR_CHAPTER_TIME);
      }
    })
    MdListItem({
      title: '最新更新',
      value: this.vm.bookSort === ShelfSort.LATEST_CHAPTER_TIME ? '当前' : '',
      showDivider: true,
      colors: this.colors,
      onItemClick: (): void => {
        this.applySort(ShelfSort.LATEST_CHAPTER_TIME);
      }
    })
    MdListItem({
      title: '最新或阅读',
      value: this.vm.bookSort === ShelfSort.LATEST_OR_DUR ? '当前' : '',
      showDivider: true,
      colors: this.colors,
      onItemClick: (): void => {
        this.applySort(ShelfSort.LATEST_OR_DUR);
      }
    })
    MdListItem({
      title: '书名',
      value: this.vm.bookSort === ShelfSort.NAME ? '当前' : '',
      showDivider: true,
      colors: this.colors,
      onItemClick: (): void => {
        this.applySort(ShelfSort.NAME);
      }
    })
    MdListItem({
      title: '作者',
      value: this.vm.bookSort === ShelfSort.AUTHOR ? '当前' : '',
      showDivider: true,
      colors: this.colors,
      onItemClick: (): void => {
        this.applySort(ShelfSort.AUTHOR);
      }
    })
    MdListItem({
      title: '自定义序',
      value: this.vm.bookSort === ShelfSort.ORDER ? '当前' : '',
      showDivider: true,
      colors: this.colors,
      onItemClick: (): void => {
        this.applySort(ShelfSort.ORDER);
      }
    })
    MdListItem({
      title: '全部（不筛选）',
      value: this.vm.filter === ShelfFilter.ALL ? '当前' : '',
      showDivider: true,
      colors: this.colors,
      onItemClick: (): void => {
        this.selectFilter(ShelfFilter.ALL);
      }
    })
    MdListItem({
      title: '未读',
      value: this.vm.filter === ShelfFilter.UNREAD ? '当前' : '',
      showDivider: true,
      colors: this.colors,
      onItemClick: (): void => {
        this.selectFilter(ShelfFilter.UNREAD);
      }
    })
    MdListItem({
      title: '在读',
      value: this.vm.filter === ShelfFilter.READING ? '当前' : '',
      showDivider: true,
      colors: this.colors,
      onItemClick: (): void => {
        this.selectFilter(ShelfFilter.READING);
      }
    })
    MdListItem({
      title: '已读完',
      value: this.vm.filter === ShelfFilter.READ_FINISHED ? '当前' : '',
      showDivider: false,
      colors: this.colors,
      onItemClick: (): void => {
        this.selectFilter(ShelfFilter.READ_FINISHED);
      }
    })
  }

}
