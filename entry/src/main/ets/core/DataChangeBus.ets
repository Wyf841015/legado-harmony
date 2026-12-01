/**
 * 跨页面数据变更总线。
 *
 * ## 为什么需要它
 *
 * ArkUI 里页面的「重新可见」和「数据变更」是两回事：
 *   · `aboutToAppear` 只在**首次创建**时执行一次
 *   · `onPageShow` 只对 **@Entry 页面**生效 —— 而本应用的 5 个主 Tab
 *     （书架/发现/RSS/我的/首页）是 `@Component`，冻结在 `MainTabsPage` 的
 *     `TabContent` 里，它们身上写的 `onPageShow` **永远不会被调用**
 *   · 切 Tab 时组件不重建，什么生命周期都不触发
 *
 * 结果就是：在子页加了一本书，返回书架 —— 书架还是旧数据，必须重启应用才看到。
 *
 * ## 做法
 *
 * 用 AppStorage 里的一组**版本号**做信号：
 *   · 写数据的一方（仓储/页面）改完之后 `DataChangeBus.bump(域)`
 *   · 展示数据的一方 `@StorageLink('dcb:books') @Watch('onXxx')` 收到就重新拉
 *
 * 选版本号而不是事件回调：`@StorageLink` 是 ArkUI 原生能跨组件/跨页面生效的机制，
 * 不依赖生命周期，也不需要在页面之间传引用。本项目的 `pendingOpenBookUrl`、
 * `appColorScheme` 已经是这个套路，这里只是把「版本号」这个用法补齐。
 *
 * ## 两条纪律
 *
 * 1. **只在结构变化时 bump**：新增/删除/改名/换组/排序。
 *    「阅读进度」「最后阅读时间」这类高频写入**不要** bump ——
 *    否则每翻一页都会让所有观察者重新查库。
 * 2. **bump 必须发生在写库成功之后**。先 bump 再写，观察者可能查到旧数据，
 *    而且不会再有第二次信号来纠正。
 */
export class DataChangeDomain {
  /** 书籍（书架增删改、分组、排序、系列） */
  static readonly BOOKS: string = 'books';
  /** 书源 */
  static readonly SOURCES: string = 'sources';
  /** 阅读记录 */
  static readonly READ_RECORDS: string = 'records';
  /** 书签 / 划线笔记 */
  static readonly BOOKMARKS: string = 'bookmarks';
  /** 订阅源与文章 */
  static readonly RSS: string = 'rss';
  /** 书籍分组 */
  static readonly GROUPS: string = 'groups';
  /** 替换净化规则、词典规则、TTS 规则等「规则表」 */
  static readonly RULES: string = 'rules';
  /** TTS 引擎 / 音色 */
  static readonly TTS: string = 'tts';
  /** 主题 / 封面 / 阅读配置 */
  static readonly APPEARANCE: string = 'appearance';
}

export class DataChangeBus {
  /** AppStorage 键前缀。带前缀是为了不与设置项（appColorScheme 等）混在一起 */
  private static readonly PREFIX: string = 'dcb:';

  /**
   * 某个域的当前版本号（0 = 从未变更）。
   *
   * AppStorage 在「非 UI 上下文」不存在或不可用 —— 例如 Node 单测里跑仓储，
   * 或者后台服务线程直接调仓储。那种情况下当作「从未变更」，不能让调用方崩。
   */
  static version(domain: string): number {
    try {
      const v: number | undefined = AppStorage.get<number>(DataChangeBus.PREFIX + domain);
      return v === undefined ? 0 : v;
    } catch (raw) {
      return 0;
    }
  }

  /**
   * 广播「某个域变了」。观察者通过 @StorageLink 自动收到。
   *
   * **绝不能因为广播失败而让写库失败。**
   * 这个方法的调用点全在仓储的写路径上（addBook / deleteBook / …）。
   * 一旦 AppStorage 不可用就抛出去，会被仓储的 try/catch 包成
   * 「BookRepository.addBook: xxx」把用户的新增书籍操作带崩 ——
   * 刷新不及时是小问题，写不进去才是大问题。所以这里吞掉所有异常。
   */
  static bump(domain: string): void {
    try {
      const next: number = DataChangeBus.version(domain) + 1;
      AppStorage.setOrCreate<number>(DataChangeBus.PREFIX + domain, next);
    } catch (raw) {
      // 无 UI 上下文（单测 / 后台线程）时静默：数据已写好，只是没人需要被通知
    }
  }

  /**
   * 主框架（含 5 个 Tab）重新获得焦点时用的信号。
   *
   * 单独一个域而不复用业务域，是因为它不仅表示「数据变了」，
   * 还表示「页面刚回到前台」—— Tab 内的页面需要重新查一次库，
   * 哪怕这段时间里没有发生任何可识别为业务变更的写入
   * （例如书籍由后台刷新服务更新、或写入走了没有接总线的老代码路径）。
   *
   * 它是「兜底网」：业务域信号负责精确失效，这个负责不遗漏。
   */
  static readonly TAB_REVISIBLE: string = 'tabRevisible';

  static bumpTabRevisible(): void {
    DataChangeBus.bump(DataChangeBus.TAB_REVISIBLE);
  }

  /** AppStorage 键名（给 @StorageLink 用） */
  static keyOf(domain: string): string {
    return DataChangeBus.PREFIX + domain;
  }
}
