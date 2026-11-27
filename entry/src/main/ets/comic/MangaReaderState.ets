/**
 * 漫画阅读状态：当前页 / 翻页方向 / 阅读模式 / 进度换算 / 预取窗口
 *
 * 迁移自 legado:
 *   · app/src/main/java/io/legado/app/domain/model/manga/MangaReaderSessionModels.kt
 *       MangaSessionState（chapterIndex / pageIndex / 可见页变更）
 *   · app/src/main/java/io/legado/app/data/repository/manga/DefaultMangaReaderSession.kt
 *       ADJACENT_LOAD_DISTANCE = 5、prefetchNextCount / prefetchPrevCount、页码 clamp
 *   · app/src/main/java/io/legado/app/ui/book/manga/MangaPageSpread.kt
 *       双页跨页的左右页配对（该文件未纳入参考集，按 RTL 日漫惯例重写）
 *
 * 与 Kotlin 侧的差异：
 *   · legado 的会话状态混了协程 Channel / Flow / 落库（DefaultMangaReaderSession 600+ 行）；
 *     这里只保留**纯状态 + 纯换算**：无网络、无 IO、无 DB、无定时器，全部方法同步可测。
 *     「什么时候真的去下载」由 MangaLoader 决定，「什么时候落库」由 ViewModel 决定。
 *   · 阅读模式在 legado 侧散落在 Compose 状态里（单页/双页/纵向/连续 webtoon）；
 *     这里收敛成 MangaReadMode 枚举 + pagesPerScreen()/isScrollMode() 两个派生量。
 *   · 进度换算：legado 漫画进度存的是 pageIndex（另建表）；本项目阅读器统一用
 *     books.durChapterIndex + durChapterPos（章内**字符**偏移），漫画没有字符，
 *     故按「一页 = MANGA_CHARS_PER_PAGE 个模拟字符」折算，让漫画与文字书共用同一套
 *     进度字段与恢复逻辑（见 viewmodel/ReadBookViewModel 的 restoreRatio/durChapterPos）。
 *
 * 不变量（Node 断言里逐条覆盖）：
 *   · page ∈ [0, total-1]（total=0 时恒为 0），任何入口都不产生越界值
 *   · fromCharOffset(toCharOffset(p)) === p（进度往返无损）
 *   · 预取窗口相对当前页「由近及远」：先 +1 后 -1，先 +2 后 -2
 *   · 翻页到章尾/章头时 moved=false 且 overflow=±1，页码不变（由调用方切章）
 */

/** 翻页/排版方向。日漫默认从右往左读 */
export enum MangaReadDirection {
  /** 从右往左（日漫）：首页在右侧，下一页在左边 */
  RIGHT_TO_LEFT = 0,
  /** 从左往右（欧美/国漫） */
  LEFT_TO_RIGHT = 1
}

/** 阅读模式 */
export enum MangaReadMode {
  /** 单页：一屏一页 */
  SINGLE = 0,
  /** 双页：一屏两页（跨页大图依赖 spread() 的左右配对） */
  DOUBLE = 1,
  /** 纵向滚动：上下滑动看完整页，一屏可能看到多页 */
  VERTICAL = 2,
  /** 连续：条漫/长图的无限滚动，页与页首尾相连 */
  CONTINUOUS = 3
}

/** 页面在屏幕哪一侧（单页模式的奇偶定位用） */
export const MANGA_SIDE_LEFT: number = 0;
export const MANGA_SIDE_RIGHT: number = 1;

/**
 * 一页折算多少个「模拟字符」。
 * 取 1000 的理由：普通文字书一章几万字，漫画一章几十页 → 取 1000 让整章字符量与
 * 文字书同量级，进度百分比的显示精度（0.1%）也够用。改这个值不影响往返一致性。
 */
export const MANGA_CHARS_PER_PAGE: number = 1000;

/** 默认预取半径（当前页前后各 2 页，共 5 页在缓存里） */
export const MANGA_PREFETCH_RADIUS: number = 2;

/** clamp 到 [min, max]；min>max 时返回 min */
export function clampNumber(value: number, min: number, max: number): number {
  if (Number.isNaN(value)) {
    return min;
  }
  if (value < min) {
    return min;
  }
  if (value > max) {
    return max;
  }
  return value;
}

/**
 * 把页码规范到 [0, total-1]（total<=0 时返回 0）。
 * 非数字/NaN/±Infinity 一律落到 0，调用方不用事先校验。
 */
export function normalizePage(page: number, total: number): number {
  if (!Number.isFinite(total) || total <= 0) {
    return 0;
  }
  const lastIndex: number = Math.floor(total) - 1;
  if (!Number.isFinite(page)) {
    return 0;
  }
  return clampNumber(Math.floor(page), 0, lastIndex);
}

/** 一次翻页的结果。overflow=1 表示翻过了最后一页（该切下一章），-1 相反 */
export class MangaTurnResult {
  /** 页码是否真的变了 */
  moved: boolean = false;
  /** 翻页后的页码（moved=false 时等于翻页前的页码） */
  page: number = 0;
  /** 1=翻到章尾之后；-1=翻到章头之前；0=没越界 */
  overflow: number = 0;

  constructor(moved: boolean, page: number, overflow: number) {
    this.moved = moved;
    this.page = page;
    this.overflow = overflow;
  }
}

/** 双页模式下的一屏：left/right 为页索引，-1 表示这一侧没有页 */
export class MangaSpread {
  left: number = -1;
  right: number = -1;
  /** 这一屏实际显示几页（1 或 2） */
  visibleCount: number = 0;

  constructor(left: number, right: number, visibleCount: number) {
    this.left = left;
    this.right = right;
    this.visibleCount = visibleCount;
  }
}

/** 进度快照（可直接写进 durChapterPos / durChapterIndex 的组合） */
export class MangaProgress {
  /** 当前页（0 起） */
  page: number = 0;
  /** 总页数 */
  total: number = 0;
  /** 章内字符偏移模拟值（= page * MANGA_CHARS_PER_PAGE，写 durChapterPos） */
  chapterPos: number = 0;
  /** 本章字符总数模拟值（= total * MANGA_CHARS_PER_PAGE，恢复进度时做分母） */
  chapterCharCount: number = 0;
  /** 0..1 的章内进度 */
  ratio: number = 0;
}

/**
 * 预取窗口：相对当前页「由近及远」的页索引，先向后（正在读的方向）再向前。
 * 例：page=5, total=20, radius=2 → [5, 6, 4, 7, 3]
 * 越界项直接丢弃（窗口贴边时自然变短），结果不重复、有序。
 */
export function computePrefetchWindow(page: number, total: number, radius: number): number[] {
  const out: number[] = [];
  if (!Number.isFinite(total) || total <= 0) {
    return out;
  }
  const lastIndex: number = Math.floor(total) - 1;
  const current: number = normalizePage(page, total);
  const radiusValue: number = Number.isFinite(radius) ? Math.floor(radius) : 0;
  out.push(current);
  for (let step = 1; step <= radiusValue; step++) {
    const forward: number = current + step;
    if (forward <= lastIndex) {
      out.push(forward);
    }
    const backward: number = current - step;
    if (backward >= 0) {
      out.push(backward);
    }
  }
  return out;
}

/**
 * 漫画阅读状态机。纯内存、全同步，UI 只读它算出来的值。
 *
 * 典型用法：
 *   const state = new MangaReaderState(MangaReadMode.SINGLE, MangaReadDirection.RIGHT_TO_LEFT);
 *   state.setChapter(pages.length, book.durChapterPos / MANGA_CHARS_PER_PAGE);
 *   const r = state.turnNext();
 *   if (r.overflow === 1) { 打开下一章; state.setChapter(nextTotal, 0); }
 */
export class MangaReaderState {
  private pageValue: number = 0;
  private totalValue: number = 0;
  private modeValue: MangaReadMode = MangaReadMode.SINGLE;
  private directionValue: MangaReadDirection = MangaReadDirection.RIGHT_TO_LEFT;
  /** 上一次算过的预取窗口（prefetchDelta 据此求增量） */
  private windowValue: number[] = [];

  constructor(mode?: MangaReadMode, direction?: MangaReadDirection) {
    if (mode !== undefined) {
      this.modeValue = mode;
    }
    if (direction !== undefined) {
      this.directionValue = direction;
    }
  }

  // ────────────────────────── 只读视图 ──────────────────────────

  get page(): number {
    return this.pageValue;
  }

  get total(): number {
    return this.totalValue;
  }

  get mode(): MangaReadMode {
    return this.modeValue;
  }

  get direction(): MangaReadDirection {
    return this.directionValue;
  }

  /** 最后一页的索引（空章节返回 0） */
  get lastIndex(): number {
    return this.totalValue > 0 ? this.totalValue - 1 : 0;
  }

  /** 当前显示第几页（1 起，UI 角标用；空章节返回 0） */
  get displayPageNumber(): number {
    return this.totalValue > 0 ? this.pageValue + 1 : 0;
  }

  get atFirstPage(): boolean {
    return this.pageValue <= 0;
  }

  get atLastPage(): boolean {
    return this.totalValue <= 0 || this.pageValue >= this.lastIndex;
  }

  /** 一屏显示几页（双页 2，其余 1） */
  pagesPerScreen(): number {
    return this.modeValue === MangaReadMode.DOUBLE ? 2 : 1;
  }

  /** 是否是滚动型模式（纵向/连续）：翻页语义退化成「滚动到下一屏」 */
  isScrollMode(): boolean {
    return this.modeValue === MangaReadMode.VERTICAL || this.modeValue === MangaReadMode.CONTINUOUS;
  }

  // ────────────────────────── 状态变更 ──────────────────────────

  /**
   * 换章：重置页数与当前页（initialPage 会被 clamp）。
   * 预取窗口一并清空，保证下一帧 prefetchDelta 重新给出整窗（新章必须整窗预取）。
   */
  setChapter(totalPages: number, initialPage: number): void {
    this.totalValue = Number.isFinite(totalPages) && totalPages > 0 ? Math.floor(totalPages) : 0;
    this.pageValue = normalizePage(initialPage, this.totalValue);
    this.windowValue = [];
  }

  /** 只改页数（同章内容刷新/重新解析页列表时用），当前页保持不越界 */
  setTotal(totalPages: number): void {
    this.totalValue = Number.isFinite(totalPages) && totalPages > 0 ? Math.floor(totalPages) : 0;
    this.pageValue = normalizePage(this.pageValue, this.totalValue);
    this.windowValue = [];
  }

  /** 直接定位到某页（目录/进度条/书签跳转），不返回 overflow——定位不是翻页 */
  jumpTo(page: number): MangaTurnResult {
    const next: number = normalizePage(page, this.totalValue);
    const moved: boolean = next !== this.pageValue;
    this.pageValue = next;
    return new MangaTurnResult(moved, this.pageValue, 0);
  }

  /**
   * 切阅读模式。页号只做越界规范化，**不**做跨页对齐：
   * 双页跨页按当前页与下一页配对（见 spread()），强行对齐会把用户刚看到的那页跳掉。
   */
  setMode(mode: MangaReadMode): void {
    this.modeValue = mode;
    this.pageValue = normalizePage(this.pageValue, this.totalValue);
  }

  setDirection(direction: MangaReadDirection): void {
    this.directionValue = direction;
  }

  /** 判断某一页在该方向的排版里落在左还是右（单页模式的奇偶定位） */
  pageSideOf(index: number): number {
    const even: boolean = Math.abs(Math.floor(index)) % 2 === 0;
    if (this.directionValue === MangaReadDirection.RIGHT_TO_LEFT) {
      return even ? MANGA_SIDE_RIGHT : MANGA_SIDE_LEFT;
    }
    return even ? MANGA_SIDE_LEFT : MANGA_SIDE_RIGHT;
  }

  // ────────────────────────── 翻页 ──────────────────────────

  /**
   * 下一页。双页模式一次前进两页。
   * 越界时不改页码，返回 overflow=1（调用方据此切下一章）。
   * 判定口径：`page + pagesPerScreen > lastIndex` 即视为已到章尾——
   * 因为最后一屏已经把剩下的页都显示出来了（例如 10 页在双页模式下第 8 页就是最后一屏）。
   */
  turnNext(): MangaTurnResult {
    if (this.totalValue <= 0) {
      return new MangaTurnResult(false, 0, 1);
    }
    const step: number = this.pagesPerScreen();
    const target: number = this.pageValue + step;
    if (target > this.lastIndex) {
      return new MangaTurnResult(false, this.pageValue, 1);
    }
    this.pageValue = target;
    return new MangaTurnResult(true, this.pageValue, 0);
  }

  /** 上一页。双页模式一次后退两页；越界时 overflow=-1 */
  turnPrevious(): MangaTurnResult {
    if (this.totalValue <= 0) {
      return new MangaTurnResult(false, 0, -1);
    }
    const step: number = this.pagesPerScreen();
    const target: number = this.pageValue - step;
    if (target < 0) {
      return new MangaTurnResult(false, this.pageValue, -1);
    }
    this.pageValue = target;
    return new MangaTurnResult(true, this.pageValue, 0);
  }

  /**
   * 滑动手势 → 翻页。deltaX 是手指位移（>0 表示手指往右滑）。
   * 从右往左读（RTL）时，手指往左滑才是「下一页」——方向搞反是漫画阅读器最常见的 bug，
   * 所以这条规则写在这里并被断言覆盖，而不是散落在 UI 的手势回调里。
   */
  turnBySwipe(deltaX: number): MangaTurnResult {
    if (!Number.isFinite(deltaX) || deltaX === 0) {
      return new MangaTurnResult(false, this.pageValue, 0);
    }
    const fingerRight: boolean = deltaX > 0;
    const nextWhenFingerRight: boolean = this.directionValue === MangaReadDirection.LEFT_TO_RIGHT;
    if (fingerRight === nextWhenFingerRight) {
      return this.turnNext();
    }
    return this.turnPrevious();
  }

  /**
   * 双页模式下当前一屏的左右页配对。
   * RTL：右边是较小索引（先读右后读左）；LTR：左边是较小索引。
   * 末尾只剩一页时另一侧为 -1，visibleCount=1。
   */
  spread(): MangaSpread {
    if (this.totalValue <= 0) {
      return new MangaSpread(-1, -1, 0);
    }
    if (this.modeValue !== MangaReadMode.DOUBLE) {
      if (this.directionValue === MangaReadDirection.RIGHT_TO_LEFT) {
        return new MangaSpread(-1, this.pageValue, 1);
      }
      return new MangaSpread(this.pageValue, -1, 1);
    }
    const partner: number = this.pageValue + 1;
    const hasPartner: boolean = partner <= this.lastIndex;
    if (this.directionValue === MangaReadDirection.RIGHT_TO_LEFT) {
      return new MangaSpread(hasPartner ? partner : -1, this.pageValue, hasPartner ? 2 : 1);
    }
    return new MangaSpread(this.pageValue, hasPartner ? partner : -1, hasPartner ? 2 : 1);
  }

  // ────────────────────────── 进度换算（与文字阅读器共用字段） ──────────────────────────

  /** 本章字符总数模拟值（进度分母） */
  chapterCharCount(): number {
    return this.totalValue * MANGA_CHARS_PER_PAGE;
  }

  /** 页码 → 章内字符偏移模拟值（写 books.durChapterPos） */
  toCharOffset(page?: number): number {
    const index: number = page === undefined ? this.pageValue : normalizePage(page, this.totalValue);
    return index * MANGA_CHARS_PER_PAGE;
  }

  /** 章内字符偏移 → 页码（读 books.durChapterPos 恢复进度） */
  fromCharOffset(offset: number): number {
    if (!Number.isFinite(offset) || offset <= 0) {
      return 0;
    }
    return normalizePage(Math.floor(offset / MANGA_CHARS_PER_PAGE), this.totalValue);
  }

  /** 章内进度 0..1（空章节 0） */
  progressRatio(): number {
    const charCount: number = this.chapterCharCount();
    if (charCount <= 0) {
      return 0;
    }
    return clampNumber(this.toCharOffset() / charCount, 0, 1);
  }

  /** 章内进度百分比（0..100 整数，UI 直接显示） */
  progressPercent(): number {
    return Math.round(this.progressRatio() * 100);
  }

  /** 0..1 比例 → 页码（进度条拖动）。比例 1 落到最后一页 */
  pageFromRatio(ratio: number): number {
    if (this.totalValue <= 0) {
      return 0;
    }
    const r: number = Number.isFinite(ratio) ? clampNumber(ratio, 0, 1) : 0;
    return clampNumber(Math.round(r * this.totalValue), 0, this.lastIndex);
  }

  /** 按章内字符偏移恢复（等价 fromCharOffset + jumpTo） */
  restoreFromCharOffset(offset: number): MangaTurnResult {
    return this.jumpTo(this.fromCharOffset(offset));
  }

  /** 进度快照（一次算全，避免调用方漏乘漏除） */
  progress(): MangaProgress {
    const snapshot: MangaProgress = new MangaProgress();
    snapshot.page = this.pageValue;
    snapshot.total = this.totalValue;
    snapshot.chapterPos = this.toCharOffset();
    snapshot.chapterCharCount = this.chapterCharCount();
    snapshot.ratio = this.progressRatio();
    return snapshot;
  }

  // ────────────────────────── 预取 ──────────────────────────

  /** 当前页的预取窗口（不改变内部状态） */
  prefetchWindow(radius?: number): number[] {
    const r: number = radius === undefined ? MANGA_PREFETCH_RADIUS : radius;
    return computePrefetchWindow(this.pageValue, this.totalValue, r);
  }

  /**
   * 预取增量：返回「相对上一次调用新进入窗口」的页，按由近及远排序。
   * 调用时机 = 当前页变化（或换章）之后；重复调用（页没变）返回空数组 → 不会重复下载。
   */
  prefetchDelta(radius?: number): number[] {
    const window: number[] = this.prefetchWindow(radius);
    const delta: number[] = [];
    for (let i = 0; i < window.length; i++) {
      if (this.windowValue.indexOf(window[i]) < 0) {
        delta.push(window[i]);
      }
    }
    this.windowValue = window;
    return delta;
  }

  /** 清空预取窗口记忆（下次 prefetchDelta 会给出整窗） */
  resetPrefetchWindow(): void {
    this.windowValue = [];
  }

  /** 上一次算过的窗口（诊断/断言用，返回副本） */
  lastPrefetchWindow(): number[] {
    return this.windowValue.slice(0);
  }
}
