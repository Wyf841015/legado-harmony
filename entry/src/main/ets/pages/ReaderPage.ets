/**
 * 阅读页（一期：滚动模式）。逻辑全在 viewmodel/ReadBookViewModel.ets，
 * 本文件只做三件事：布局、把 UI 事件转成 ViewModel 调用、把 ViewModel 字段绑到样式。
 *
 * 为什么不在这里写逻辑（docs/UI-layer-verification-limits.md）：
 *   `build()` 的体在类型检查前会被整体清空（ArkUI 的尾随块语法不是合法 TS），
 *   所以 build() 里写下的任何计算都「编译期看不见、只能真机试错」。
 *   凡是会算错的（进度换算、段落切分、三路章节加载、繁简转换）都放进 ViewModel。
 *
 * 与上游的对应（legado feature/reader + ui/book/read）：
 *   · 顶部 AppBar / 底部菜单的沉浸式显隐 ⇐ ReaderView 的菜单状态
 *   · 正文 Scroll + 逐段 Text     ⇐ 一期的滚动模式（不碰分页，见 P4.1 架构文档）
 *   · 目录 / 设置弹层              ⇐ TocActivity / ReadStyleDialog，这里用已有 BottomSheet 承载
 *
 * 组件层类型说明：`.compiler` 的声明集只覆盖 `@ohos.*` / `@kit.*` 模块层，
 * 没有 `Scroller` / `ClickEvent` 这类 ArkUI 组件层全局类型（实测它们只出现在 build() 体内才不报错）。
 * 因此本页**不使用 Scroller**：进度靠 ViewModel 累计 onScroll 的增量，
 * 章节内位置恢复靠 `Scroll.initialOffset`（只在首次布局生效，语义正好匹配「开章定位」）。
 */
import { router, window } from '@kit.ArkUI';
import {
  ReadBookViewModel,
  TapZone
} from '../viewmodel/ReadBookViewModel';
import { BookChapter } from '../core/BookChapter';
import { ReaderTheme, ReaderThemeMode } from '../theme/ReaderTheme';
import { LoadingState, LoadingView } from '../ui/LoadingView';
import { BottomSheet } from '../ui/BottomSheet';
import { HiddenWebViewHost } from '../components/HiddenWebViewHost';

/** 顶栏 / 底栏高度（vp） */
const TOP_BAR_HEIGHT: number = 56;
const BOTTOM_BAR_HEIGHT: number = 72;
/** 正文左右边距（vp） */
const BODY_PADDING_H: number = 20;
/** 正文上下边距（vp） */
const BODY_PADDING_V: number = 16;
/** 段落间距的额外行距补偿（vp）：段距由 VM 给出，这里只补一个最小值避免段落粘在一起 */
const PARAGRAPH_MIN_GAP: number = 4;
/** 搜索结果/目录里当前章的高亮底色不透明度 */
const TOC_ACTIVE_OPACITY: number = 0.12;
/** 目录窗口半径：只渲染当前章前后各 100 章（一期用普通 ForEach，见 vm.tocWindow 注释） */
const TOC_WINDOW_HALF: number = 100;
/** 取不到布局尺寸时的兜底（vp） */
const FALLBACK_VIEWPORT_WIDTH: number = 360;
/** 顶栏点击带的纵向范围（vp）：菜单可见时该带内按横向比例分发 */
const TOP_BAR_HIT_BAND: number = 500;
/** 顶栏避让窗口顶部触摸死区的下移量（vp） */
const TOP_BAR_SAFE_TOP: number = 56;

/** 矩形区域（窗口坐标，vp）：用于绕开命中测试的点击分发 */
class HitRect {
  x: number = 0;
  y: number = 0;
  w: number = 0;
  h: number = 0;

  static of(x: number, y: number, w: number, h: number): HitRect {
    const r: HitRect = new HitRect();
    r.x = x;
    r.y = y;
    r.w = w;
    r.h = h;
    return r;
  }

  contains(px: number, py: number): boolean {
    return this.w > 0 && this.h > 0 &&
      px >= this.x && px <= this.x + this.w &&
      py >= this.y && py <= this.y + this.h;
  }
}
const FALLBACK_VIEWPORT_HEIGHT: number = 640;
/** 设置面板里主题色块的尺寸（vp） */
const THEME_SWATCH_SIZE: number = 40;
/** 触控目标最小边（vp），与 ThemeTokens.MD3_TOUCH_TARGET_MIN 同值 */
const TOUCH_TARGET: number = 44;
/** 字号步进 */
const FONT_SIZE_STEP: number = 1;
/** 菜单浮层圆角（vp） */
const PANEL_RADIUS: number = 16;
/** 进度条高度（vp） */
const PROGRESS_HEIGHT: number = 4;

@Entry
@Component
export struct ReaderPage {
  /** 书地址。@Entry 根组件没有父级，@Prop 恒为 '' 且触发编译 WARN；
   * 改为普通字段，统一由 router.getParams() 提供（P1） */
  private bookUrl: string = '';

  /** 全部阅读状态 */
  @State vm: ReadBookViewModel = new ReadBookViewModel();
  /** 跨页面实例的诊断阶段：@State vm 被重建时 vm.debugStage 会丢，
   *  AppStorage 里的值能留住，联机看界面即可判断真正走到哪一步 */
  @StorageLink('dbgStage') dbgStage: string = '-';
  /** boot 幂等标记：aboutToAppear / onPageShow 都可能触发 */
  private bootStarted: boolean = false;
  /** 错误文案镜像：@Observed 深层字段变化不保证重建 LoadingView，
   *  这里用原始类型 @State 承接，确保错误一定能刷到屏幕上 */
  @State private statusText: string = '';
  @State private bootTimedOut: boolean = false;
  /** 菜单（顶部 AppBar + 底部进度）是否显示 */
  @State menuVisible: boolean = false;
  /** 目录弹层 */
  @State tocVisible: boolean = false;
  /** 设置弹层 */
  @State settingsVisible: boolean = false;

  /** 正文区可滚动内容高度 / 视口宽高（由 onAreaChange 记录，用于进度换算） */
  @State contentHeight: number = 0;
  /** 正文滚动控制器：支持「章内翻一屏」，翻到章末才进下一章 */
  private pageScroller: Scroller = new Scroller();
  /** 是否已滚到本章末尾：用 onReachEnd 事件判定，避免高度算术误差导致永远进不了下一章 */
  @State private atChapterEnd: boolean = false;

  /**
   * 顶栏按钮的命中矩形（窗口坐标，vp）。
   * 真机实测：顶栏按钮的 onClick 收不到事件（触摸能到页面根节点，ArkUI 命中测试却不派发给它们，
   * 底栏同样写法的按钮却正常）。这里让三个按钮各自上报真实矩形，由根节点的 onTouch 统一分发，
   * 绕开命中测试问题。
   */
  /**
   * 触摸坐标与本页绘制/布局坐标的纵向偏移（vp）。
   * 真机实测：触摸事件报的是「窗口坐标」，而按钮 onAreaChange 上报的矩形是「屏幕坐标」，
   * 两者相差一个状态栏高度（约 38~46vp）。不补这个偏移，点看得见的按钮会全部落空。
   */
  @State private touchOffsetY: number = 0;
  @State private hitBack: HitRect = new HitRect();
  @State private hitToc: HitRect = new HitRect();
  @State private hitFont: HitRect = new HitRect();
  @State viewportWidth: number = FALLBACK_VIEWPORT_WIDTH;
  @State viewportHeight: number = FALLBACK_VIEWPORT_HEIGHT;

  aboutToAppear(): void {
    // 真机实测：aboutToAppear 里 setTimeout(100ms) 的回调不会触发（arkui 页面
    // 首次挂载后定时器被丢），导致 boot() 永不执行、一直停在「目录为空」。
    // 直接同步启动 boot()；它内部第一个 await 之前只有 resetAll/字段赋值，
    // 真正的异步（DB/网络）都在 await 之后，不会阻塞首帧。
    this.dbgStage = 'appear';
    console.info('[LEGADO-BUILD] tag=topbar104');
    this.resolveTouchOffset();
    this.boot();
  }

  onPageShow(): void {
    this.dbgStage = this.dbgStage + '|show';
  }

  /** 系统返回：先落盘进度再退出 */
  onBackPress(): boolean {
    this.persistAndLeave();
    return true;
  }

  /* ─────────────────────────── 生命周期 ─────────────────────────── */

  /** 打开书：先读设置，再走 ViewModel 的 openBook（书信息 + 目录 + 上次章节 + 正文） */
  private async boot(): Promise<void> {
    if (this.bootStarted) {
      return;
    }
    this.bootStarted = true;
    this.dbgStage = 'boot:enter';
    this.vm.debugStage = 'boot:enter';
    const url: string = this.resolveBookUrl();
    if (url.length === 0) {
      this.dbgStage = 'boot:no-url';
      this.vm.debugStage = 'boot:no-url';
      return;
    }
    this.dbgStage = 'boot:url=' + url.substring(0, 36);
    this.vm.debugStage = 'boot:url';
    // 15s 兜底：openBook 若卡在某个 await（慢网络/目录抓取），不能永远停在「正在加载正文」
    const timerId: number = setTimeout((): void => {
      if (this.vm.paragraphs.length === 0 && this.vm.errorText.length === 0) {
        this.bootTimedOut = true;
      }
    }, 15000);
    const ok: boolean = await this.vm.openBook(url);
    clearTimeout(timerId);
    this.statusText = this.vm.errorText;
    this.dbgStage = 'open:' + (ok ? 'ok' : 'fail') + ' ch=' + this.vm.chapterCount
      + ' p=' + this.vm.paragraphs.length + ' err=' + this.vm.errorText.substring(0, 30);
  }

  /** 书地址来源：预留字段优先，其次路由参数 */
  private resolveBookUrl(): string {
    if (this.bookUrl.length > 0) {
      return this.bookUrl;
    }
    const params = router.getParams();
    if (params === undefined || params === null) {
      return '';
    }
    const record = params as Record<string, ESObject>;
    const value: ESObject = record['bookUrl'];
    if (typeof value === 'string') {
      return value as string;
    }
    return '';
  }

  /** 退出前保存进度 */
  private persistAndLeave(): void {
    // 先返回，进度异步保存：onBackPress 同步路径里若有 DB 写会卡住真机返回键。
    router.back();
    this.vm.saveProgress(true).catch((raw: ESObject): void => {
      console.warn('[ReaderPage] 返回时进度保存失败: ' + `${raw}`);
    });
  }

  /** 重试（正文拉取失败时 LoadingView 的按钮） */
  private async retryLoad(): Promise<void> {
    this.statusText = '';
    await this.vm.reloadChapter();
    this.statusText = this.vm.errorText;
  }

  /* ─────────────────────────── 交互 ─────────────────────────── */

  /** 正文区点击：左侧上一章 / 中间显隐菜单 / 右侧下一章（分区判定在 VM 里） */
  /**
   * 顶栏点击分发。
   * 真机问题：顶栏按钮的 onClick 收不到事件（底栏正常），且窗口顶部约 95px 是系统触摸死区，
   * 所以顶栏整体下移，并在这里按「按钮上报矩形 → 顶部带横向比例」两级判定兜底。
   * 返回 true 表示本次点击已被顶栏消费。
   */
  /** 取状态栏高度作为触摸坐标补偿量（失败则退化为 40vp） */
  private async resolveTouchOffset(): Promise<void> {
    try {
      const win: window.Window = await window.getLastWindow(getContext(this));
      const area: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const px: number = area.topRect.height;
      this.touchOffsetY = px > 0 ? px2vp(px) : 38;
    } catch (e) {
      this.touchOffsetY = 38;
    }
  }

  private dispatchTopBar(x: number, y: number, width: number): boolean {
    console.info('[TOP] enter x=' + Math.round(x) + ' y=' + Math.round(y) +
      ' menu=' + this.menuVisible + ' off=' + Math.round(this.touchOffsetY) +
      ' back=' + Math.round(this.hitBack.x) + ',' + Math.round(this.hitBack.y) + ',' +
      Math.round(this.hitBack.w) + 'x' + Math.round(this.hitBack.h) +
      ' toc=' + Math.round(this.hitToc.x) + ',' + Math.round(this.hitToc.y) + ',' +
      Math.round(this.hitToc.w) + 'x' + Math.round(this.hitToc.h) +
      ' font=' + Math.round(this.hitFont.x) + ',' + Math.round(this.hitFont.y) + ',' +
      Math.round(this.hitFont.w) + 'x' + Math.round(this.hitFont.h) +
      ' w=' + Math.round(width));
    if (!this.menuVisible || y < 0) {
      return false;
    }
    // 实测坐标系：onAreaChange 的 globalPosition 是屏幕 vp（含状态栏），
    // 触摸事件是窗口 vp（不含状态栏）→ 必须补一个状态栏高度
    const sy: number = y + this.touchOffsetY;
    if (this.hitBack.contains(x, sy)) {
      console.info('[TOP] hit back(rect) sy=' + Math.round(sy));
      this.persistAndLeave();
      return true;
    }
    if (this.hitFont.contains(x, sy)) {
      console.info('[TOP] hit font(rect) sy=' + Math.round(sy));
      this.settingsVisible = true;
      return true;
    }
    if (this.hitToc.contains(x, sy)) {
      console.info('[TOP] hit toc(rect) sy=' + Math.round(sy));
      this.tocVisible = true;
      return true;
    }
    if (sy > TOP_BAR_HIT_BAND) {
      return false;
    }
    const ratio: number = x / (width > 0 ? width : FALLBACK_VIEWPORT_WIDTH);
    console.info('[TOP] band sy=' + Math.round(sy) + ' ratio=' + ratio.toFixed(2));
    if (ratio < 0.18) {
      this.persistAndLeave();
      return true;
    }
    if (ratio > 0.86) {
      this.settingsVisible = true;
      return true;
    }
    if (ratio > 0.62) {
      this.tocVisible = true;
      return true;
    }
    return false;
  }

  private handleContentTap(x: number, width: number, y: number = -1): void {
    console.info('[TAP] content x=' + Math.round(x) + ' y=' + Math.round(y) +
      ' w=' + Math.round(width));
    const safeWidth: number = width > 0 ? width : FALLBACK_VIEWPORT_WIDTH;
    if (this.dispatchTopBar(x, y, safeWidth)) {
      return;
    }
    const zone: TapZone = this.vm.tapZoneOf(x / safeWidth);
    if (zone === TapZone.MENU) {
      this.menuVisible = !this.menuVisible;
      return;
    }
    if (zone === TapZone.PREV) {
      this.turnPageBackward();
      return;
    }
    this.turnPageForward();
  }

  /**
   * 章内翻页（legado 的翻页语义）：
   * 一章还没读完时，点右侧只往下滚一屏；滚到章末才进下一章。
   * 章首再点左侧才回上一章。
   */
  private turnPageForward(): void {
    // 已经到章末（或本章一屏就能显示完）：进下一章
    if (this.atChapterEnd) {
      this.atChapterEnd = false;
      this.goNext();
      return;
    }
    let offsetY: number = 0;
    try {
      offsetY = this.pageScroller.currentOffset().yOffset;
    } catch (e) {
      offsetY = 0;
    }
    // 章内下翻一屏（不夹边界，避免误判成到底而卡住）
    try {
      this.pageScroller.scrollTo({
        xOffset: 0,
        yOffset: offsetY + this.viewportHeight,
        animation: { duration: 180 }
      });
    } catch (e) {
      console.info('[LEGADO-PAGE] fwd FAIL ' + e);
    }
  }

  /** 章内上翻；章首再点左侧才回上一章 */
  private turnPageBackward(): void {
    let offsetY: number = 0;
    try {
      offsetY = this.pageScroller.currentOffset().yOffset;
    } catch (e) {
      offsetY = 0;
    }
    if (offsetY > 8) {
      const target: number = Math.max(0, offsetY - this.viewportHeight);
      try {
        this.pageScroller.scrollTo({ xOffset: 0, yOffset: target, animation: { duration: 180 } });
      } catch (e) {
        console.info('[LEGADO-PAGE] back FAIL ' + e);
      }
      return;
    }
    this.goPrev();
  }

  /** Scroll.onScroll：只把增量交给 VM，换算在 VM 里做 */
  private onScrollDelta(deltaY: number): void {
    this.vm.accumulateScrollDelta(deltaY, this.contentHeight, this.viewportHeight);
  }

  /** 正文内容尺寸变化（换章 / 换字号后会重新排版） */
  private onContentAreaChange(height: number): void {
    this.contentHeight = height;
  }

  /** 视口尺寸变化 */
  private onViewportAreaChange(width: number, height: number): void {
    this.viewportWidth = width;
    this.viewportHeight = height;
  }

  /** 上一章 */
  /** 翻章反馈：先亮出「正在加载第 N 章」，避免失败章看起来像没响应 */
  private showChapterLoadingHint(index: number): void {
    if (index >= 0 && index < this.vm.chapterCount) {
      const title: string = this.vm.chapterTitleAt(index);
      this.statusText = title.length > 0 ? '正在加载：' + title : '正在加载第 ' + (index + 1) + ' 章…';
    } else {
      this.statusText = '正在加载…';
    }
  }

  private async goPrev(): Promise<void> {
    this.showChapterLoadingHint(this.vm.chapterIndex - 1);
    this.atChapterEnd = false;
    await this.vm.prevChapter();
    this.statusText = this.vm.errorText;
    this.menuVisible = false;
    // 回上一章时落在章末（legado 语义）：否则新章停在章首，
    // 再点左侧会立刻退回更前面一章，连续左翻会一路倒章
    if (this.vm.errorText.length === 0) {
      try {
        this.pageScroller.scrollEdge(Edge.Bottom);
      } catch (e) {
        // Scroll 尚未重建完成时忽略，下一次左翻会继续按章首逻辑处理
      }
    }
  }

  /** 下一章 */
  private async goNext(): Promise<void> {
    this.showChapterLoadingHint(this.vm.chapterIndex + 1);
    this.atChapterEnd = false;
    await this.vm.nextChapter();
    this.statusText = this.vm.errorText;
    this.menuVisible = false;
  }

  /** 底部章节进度条拖动：按百分比跳章（滚动态下没有页号，用章序号定位） */
  private async seekChapter(percent: number): Promise<void> {
    if (this.vm.chapterCount <= 1) {
      return;
    }
    const target: number = Math.round((percent / 100) * (this.vm.chapterCount - 1));
    await this.vm.jumpToChapter(target);
  }

  /** 目录点击 */
  private async pickChapter(index: number): Promise<void> {
    this.tocVisible = false;
    await this.vm.jumpToChapter(index);
  }

  /** 字号 ± */
  private changeFontSize(step: number): void {
    this.vm.stepFontSize(step);
  }

  /** 繁简切换（VM 内部会重算段落，保持章节与位置） */
  private changeChineseConvert(type: number): void {
    this.vm.setChineseConvert(type);
  }

  /** 主题切换 */
  private changeTheme(mode: number): void {
    this.vm.setThemeMode(mode);
  }

  /** 字体切换 */
  private changeFontFamily(family: string): void {
    this.vm.setFontFamily(family);
  }

  /* ─────────────────────────── 取值（绑定用） ─────────────────────────── */

  /** 主题档位列表（设置面板循环渲染） */
  private themeModes(): ReaderThemeMode[] {
    return ReaderTheme.modes();
  }

  private themeLabel(mode: ReaderThemeMode): string {
    return ReaderTheme.displayName(mode);
  }

  /** 主题色块颜色：直接用该档位的正文背景色 */
  private themeSwatch(mode: ReaderThemeMode): number {
    return ReaderTheme.palette(mode).background;
  }

  /** 该主题是否深色（色块描边用） */
  private themeIsDark(mode: ReaderThemeMode): boolean {
    return ReaderTheme.isDark(mode);
  }

  /** 当前章的绝对序号（目录高亮用） */
  private currentChapterIndex(): number {
    return this.vm.chapterIndex;
  }

  /** 段落间距（含最小补偿） */
  private paragraphGap(): number {
    return this.vm.paragraphGap() > PARAGRAPH_MIN_GAP ? this.vm.paragraphGap() : PARAGRAPH_MIN_GAP;
  }

  /** 是否展示错误态 */
  private showError(): boolean {
    if (this.bootTimedOut) {
      return true;
    }
    if (this.vm.errorText.length > 0) {
      return true;
    }
    // 兜底：加载已结束但仍无正文 → 不能永远停在「正在加载正文…」
    return !this.vm.pageLoading && this.vm.paragraphs.length === 0;
  }

  /** 错误/加载提示文案（空正文兜底给明确提示，不改 @State 避免重渲染） */
  private statusMessage(): string {
    return this.statusMessageBase();
  }

  private statusMessageBase(): string {
    if (this.statusText.length > 0) {
      return this.statusText;
    }
    if (this.vm.errorText.length > 0) {
      return this.vm.errorText;
    }
    if (this.bootTimedOut) {
      return '加载超时：书源响应过慢或规则失效，请换源或检查网络';
    }
    if (this.showError()) {
      return this.vm.chapterCount === 0 ? '目录为空：本地文件未解析或书源目录规则失效' : '本书没有可阅读的正文：本地文件缺失或章节区间无效';
    }
    return '正在加载正文…';
  }

  /** 底部进度条当前值（0..100，按全书进度） */
  private progressValue(): number {
    return this.vm.bookPercent() * 100;
  }

  /* ─────────────────────────── 视图 ─────────────────────────── */

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      // ① 正文层（点击：左 = 上一章 / 中 = 显隐菜单 / 右 = 下一章）
      Stack() {
        if (this.vm.paragraphs.length === 0) {
          // 没有正文：加载中或错误（错误带重试）
          Column() {
            LoadingView({
              state: this.showError() ? LoadingState.ERROR : LoadingState.LOADING,
              message: this.statusMessage(),
              detail: this.showError() ? this.vm.contentSourceText() : this.vm.chapterTitle,
              onRetry: () => {
                this.retryLoad();
              }
            })
              .width('100%')
            // 坏章出口：站点不提供本章正文（付费/下架/规则失效）时，
            // 让用户能直接跳到相邻章节，而不是卡在错误页反复重试
            if (this.showError() && this.vm.chapterCount > 0) {
              Row({ space: 12 }) {
                Button('上一章')
                  .buttonStyle(ButtonStyleMode.NORMAL)
                  .enabled(this.vm.chapterIndex > 0)
                  .onClick((): void => {
                    this.showChapterLoadingHint(this.vm.chapterIndex - 1);
                    this.vm.loadChapter(this.vm.chapterIndex - 1, false)
                      .then((): void => { this.statusText = this.vm.errorText; });
                  })
                Button('下一章')
                  .buttonStyle(ButtonStyleMode.NORMAL)
                  .enabled(this.vm.chapterIndex < this.vm.chapterCount - 1)
                  .onClick((): void => {
                    this.showChapterLoadingHint(this.vm.chapterIndex + 1);
                    this.vm.loadChapter(this.vm.chapterIndex + 1, false)
                      .then((): void => { this.statusText = this.vm.errorText; });
                  })
              }
              .width('100%')
              .justifyContent(FlexAlign.Center)
              .margin({ top: 12, bottom: 24 })
            }
          }
          .width('100%')
          .height('100%')
          .margin({ top: BODY_PADDING_V * 4 })
          // 正文没加载出来（加载中/错误）时，左右区域同样能翻章：
          // 否则这一层遮罩会把翻页手势全吃掉，用户只能反复点重试
          .onClick((event: ClickEvent) => {
            this.handleContentTap(event.x, this.viewportWidth);
          })
        } else {
          /**
           * 用 ForEach 的 key = 章节序号，把 Scroll 在换章时**整体重建**：
           * `initialOffset` 只在首次布局生效，重建才能让「开章定位到上次读完的位置」
           * 和「换章回到章首」这两个语义同时成立（一期不引 Scroller，见文件头说明）。
           */
          ForEach([this.vm.chapterIndex], (chapterIndex: number) => {
            Scroll(this.pageScroller) {
              // 逐段 Text：整章塞一个 Text 会在几千字时明显掉帧
              Column({ space: this.paragraphGap() }) {
                ForEach(this.vm.paragraphs, (paragraph: string, index: number) => {
                  Text(paragraph)
                    .width('100%')
                    .fontSize(this.vm.bodyFontSize())
                    .lineHeight(this.vm.bodyLineHeight())
                    .fontColor(index === 0 ? this.vm.titleColor() : this.vm.textColor())
                    .fontFamily(this.vm.fontFamily)
                    .textAlign(TextAlign.Start)
                }, (paragraph: string, index: number) => `${chapterIndex}-${index}`)
              }
              .width('100%')
              .padding({
                left: BODY_PADDING_H,
                right: BODY_PADDING_H,
                top: BODY_PADDING_V,
                bottom: BODY_PADDING_V * 3
              })
              .onAreaChange((oldValue: Area, newValue: Area) => {
                this.onContentAreaChange(Number(newValue.height));
              })
            }
            .width('100%')
            .height('100%')
            .scrollBar(BarState.Off)
            .edgeEffect(EdgeEffect.Spring)
            .initialOffset({ xOffset: 0, yOffset: this.vm.restoreOffsetPercent() })
            .onScroll((xOffset: number, yOffset: number) => {
              this.onScrollDelta(yOffset);
            })
            .onReachEnd(() => {
              this.atChapterEnd = true;
            })
            .onAreaChange((oldValue: Area, newValue: Area) => {
              this.onViewportAreaChange(Number(newValue.width), Number(newValue.height));
            })
            .onClick((event: ClickEvent) => {
              this.handleContentTap(event.x, this.viewportWidth, event.y);
            })
          }, (chapterIndex: number) => `body-${chapterIndex}`)
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.vm.backgroundColor())

      // ③ 底部进度条 + 上/下一章（用 Blank 顶到底部，避免依赖 position 百分比）
      if (this.menuVisible) {
        Column() {
          Blank()
          // 底栏面板：上面一行是常用入口，下面一行是章节进度
          Column() {
            Row({ space: 20 }) {
              Text('← 返回')
                .fontSize(14)
                .fontColor(this.vm.panelForeground())
                .height(TOUCH_TARGET)
                .padding({ left: 4, right: 4 })
                .onClick(() => {
                  this.persistAndLeave();
                })
              Text('目录')
                .fontSize(14)
                .fontColor(this.vm.accentColor())
                .height(TOUCH_TARGET)
                .padding({ left: 4, right: 4 })
                .onClick(() => {
                  this.tocVisible = true;
                })
              Text('Aa 字号')
                .fontSize(14)
                .fontColor(this.vm.accentColor())
                .height(TOUCH_TARGET)
                .padding({ left: 4, right: 4 })
                .onClick(() => {
                  this.settingsVisible = true;
                })
              Blank()
            }
            .width('100%')
            .padding({ left: 8, right: 8, top: 4 })

            Row() {
              Text(this.vm.hasPrevChapter() ? '上一章' : '已是首章')
              .fontSize(14)
              .fontColor(this.vm.hasPrevChapter() ? this.vm.panelForeground() : this.vm.secondaryColor())
              .height(TOUCH_TARGET)
              .padding({ left: 8, right: 8 })
              .onClick(() => {
                this.goPrev();
              })
            Column() {
              Row() {
                Progress({ value: this.progressValue(), total: 100, type: ProgressType.Linear })
                  .width('100%')
                  .height(PROGRESS_HEIGHT)
                  .color(this.vm.accentColor())
                  .backgroundColor(this.vm.dividerColor())
              }
              .layoutWeight(1)
              .padding({ left: 8, right: 8 })

              Slider({ value: this.progressValue(), min: 0, max: 100, step: 1 })
                .width('100%')
                .height(24)
                .selectedColor(this.vm.accentColor())
                .onChange((value: number) => {
                  this.seekChapter(value);
                })

              Row() {
                Text(this.vm.chapterPositionText())
                  .fontSize(12)
                  .fontColor(this.vm.secondaryColor())
                Blank()
                Text(this.vm.bookPercentText())
                  .fontSize(12)
                  .fontColor(this.vm.secondaryColor())
              }
              .width('100%')
              .padding({ left: 8, right: 8 })
            }
            .layoutWeight(1)

            Text(this.vm.hasNextChapter() ? '下一章' : '已是末章')
              .fontSize(14)
              .fontColor(this.vm.hasNextChapter() ? this.vm.panelForeground() : this.vm.secondaryColor())
              .height(TOUCH_TARGET)
              .padding({ left: 8, right: 8 })
              .onClick(() => {
                this.goNext();
              })
          }
          .width('100%')
          .height(BOTTOM_BAR_HEIGHT)
          .padding({ left: 8, right: 8 })
          }
          .width('100%')
          .backgroundColor(this.vm.panelColor())
          .borderRadius({ topLeft: PANEL_RADIUS, topRight: PANEL_RADIUS })
          .shadow({ radius: 6, color: 0x33000000, offsetY: -2 })
        }
        .width('100%')
        .height('100%')
        // 这个全屏容器只用来把底栏贴到底部，但它压在顶栏之上会把顶栏的点击全吃掉，
        // 设为 Transparent：自己不响应，子节点（底栏按钮）照常响应，事件可穿透到下层
        .hitTestBehavior(HitTestMode.Transparent)
      }
      // ② 顶部 AppBar（沉浸式：点正文才出现）
      if (this.menuVisible) {
        Column() {
          Row() {
            Button('←')
              .type(ButtonType.Normal)
              .stateEffect(false)
              .fontSize(24)
              .fontColor(this.vm.panelForeground())
              .backgroundColor(Color.Transparent)
              .width(TOUCH_TARGET)
              .height(TOUCH_TARGET)
              .onAreaChange((oldArea: Area, newArea: Area) => {
              this.hitBack = HitRect.of(Number(newArea.globalPosition.x), Number(newArea.globalPosition.y),
                Number(newArea.width), Number(newArea.height));
            })
              .onClick(() => {
                this.persistAndLeave();
              })
            Column() {
              Text(this.vm.bookName)
                .fontSize(16)
                .fontColor(this.vm.panelForeground())
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .fontColor(this.vm.panelForeground())
              Text(this.vm.chapterPositionText())
                .fontSize(12)
                .fontColor(this.vm.secondaryColor())
                .maxLines(1)
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Center)

            Button('目录')
              .type(ButtonType.Normal)
              .stateEffect(false)
              .fontSize(14)
              .fontColor(this.vm.panelForeground())
              .backgroundColor(Color.Transparent)
              .height(TOUCH_TARGET)
              .padding({ left: 8, right: 8 })
              .onAreaChange((oldArea: Area, newArea: Area) => {
              this.hitToc = HitRect.of(Number(newArea.globalPosition.x), Number(newArea.globalPosition.y),
                Number(newArea.width), Number(newArea.height));
            })
              .onClick(() => {
                console.info('[LEGADO-MENU] 目录 clicked');
                this.tocVisible = true;
              })
            Button('Aa')
              .type(ButtonType.Normal)
              .stateEffect(false)
              .fontSize(16)
              .fontColor(this.vm.panelForeground())
              .backgroundColor(Color.Transparent)
              .width(TOUCH_TARGET)
              .height(TOUCH_TARGET)
              .onAreaChange((oldArea: Area, newArea: Area) => {
              this.hitFont = HitRect.of(Number(newArea.globalPosition.x), Number(newArea.globalPosition.y),
                Number(newArea.width), Number(newArea.height));
            })
              .onClick(() => {
                console.info('[LEGADO-MENU] Aa clicked');
                this.settingsVisible = true;
              })
          }
          .width('100%')
          .height(TOP_BAR_HEIGHT)
          .padding({ left: 4, right: 4 })
          .hitTestBehavior(HitTestMode.Block)
        }
        .width('100%')
        // 真机上窗口顶部约 95px 是触摸死区（系统状态栏拦截），顶栏原来正好压在里面，
        // 导致「看得见但点不到」。整体下移避让。
        .margin({ top: TOP_BAR_SAFE_TOP })
        .backgroundColor(this.vm.panelColor())
        .borderRadius({ bottomLeft: PANEL_RADIUS, bottomRight: PANEL_RADIUS })
        .shadow({ radius: 6, color: 0x33000000, offsetY: 2 })
      }

      // webView:true 书源规则需要后台 WebView 渲染（Nuxt/Vue SPA 正文）
      HiddenWebViewHost()

      // ④ 目录弹层（已有组件 BottomSheet 承载）
      BottomSheet({
        show: this.tocVisible,
        title: `目录（${this.vm.chapterCount}）`,
        sheetHeight: 420,
        showClose: true,
        onClose: () => {
          this.tocVisible = false;
        }
      }) {
        Column() {
          Row() {
            Text(this.vm.chapterPositionText())
              .fontSize(12)
              .fontColor(this.vm.secondaryColor())
            Blank()
            Text('刷新目录')
              .fontSize(13)
              .fontColor(this.vm.accentColor())
              .height(TOUCH_TARGET)
              .padding({ left: 8, right: 8 })
              .onClick(() => {
                this.vm.refreshTocFromSource().catch((raw: ESObject): void => {
                  console.error('[ReaderPage] 刷新目录失败: ' + `${raw}`);
                });
              })
            Text(this.vm.contentSourceText())
              .fontSize(12)
              .fontColor(this.vm.secondaryColor())
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 8 })

          List() {
            ForEach(this.vm.tocWindow(TOC_WINDOW_HALF), (chapter: BookChapter, index: number) => {
              ListItem() {
                Row() {
                  Text(this.vm.chapterLabelAt(this.vm.tocWindowStart(TOC_WINDOW_HALF) + index))
                    .fontSize(16)
                    .fontColor(this.vm.tocWindowStart(TOC_WINDOW_HALF) + index === this.currentChapterIndex()
                      ? this.vm.accentColor() : this.vm.textColor())
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)
                }
                .width('100%')
                .height(TOUCH_TARGET)
                .padding({ left: 16, right: 16 })
                .backgroundColor(this.vm.tocWindowStart(TOC_WINDOW_HALF) + index === this.currentChapterIndex()
                  ? this.vm.accentColor() : 0x00000000)
                .opacity(this.vm.tocWindowStart(TOC_WINDOW_HALF) + index === this.currentChapterIndex()
                  ? TOC_ACTIVE_OPACITY : 1)
                .onClick(() => {
                  this.pickChapter(this.vm.tocWindowStart(TOC_WINDOW_HALF) + index);
                })
              }
            }, (chapter: BookChapter, index: number) => `toc-${chapter.index}-${index}`)
          }
          .width('100%')
          .layoutWeight(1)
          .scrollBar(BarState.Auto)
        }
        .width('100%')
        .height('100%')
      }

      // ⑤ 阅读设置弹层
      BottomSheet({
        show: this.settingsVisible,
        title: '阅读设置',
        sheetHeight: 460,
        showClose: true,
        onClose: () => {
          this.settingsVisible = false;
        }
      }) {
        Scroll() {
          Column({ space: 12 }) {
            // 字号
            Row() {
              Text('字号')
                .fontSize(14)
                .fontColor(this.vm.textColor())
              Blank()
              Text('A-')
                .fontSize(16)
                .fontColor(this.vm.textColor())
                .width(TOUCH_TARGET)
                .height(TOUCH_TARGET)
                .textAlign(TextAlign.Center)
                .onClick(() => {
                  this.changeFontSize(-FONT_SIZE_STEP);
                })
              Text(`${this.vm.bodyFontSize()}`)
                .fontSize(14)
                .fontColor(this.vm.textColor())
                .width(40)
                .textAlign(TextAlign.Center)
              Text('A+')
                .fontSize(16)
                .fontColor(this.vm.textColor())
                .width(TOUCH_TARGET)
                .height(TOUCH_TARGET)
                .textAlign(TextAlign.Center)
                .onClick(() => {
                  this.changeFontSize(FONT_SIZE_STEP);
                })
            }
            .width('100%')

            // 行距
            Column() {
              Row() {
                Text('行距')
                  .fontSize(14)
                  .fontColor(this.vm.textColor())
                Blank()
                Text(`${this.vm.lineSpacing.toFixed(1)} 倍`)
                  .fontSize(12)
                  .fontColor(this.vm.secondaryColor())
              }
              .width('100%')
              Slider({ value: this.vm.lineSpacing, min: 1, max: 3, step: 0.1 })
                .width('100%')
                .selectedColor(this.vm.accentColor())
                .onChange((value: number) => {
                  this.vm.setLineSpacing(value);
                })
            }
            .width('100%')

            // 段距
            Column() {
              Row() {
                Text('段距')
                  .fontSize(14)
                  .fontColor(this.vm.textColor())
                Blank()
                Text(`${this.vm.paragraphGap()} vp`)
                  .fontSize(12)
                  .fontColor(this.vm.secondaryColor())
              }
              .width('100%')
              Slider({ value: this.vm.paragraphGap(), min: 0, max: 32, step: 1 })
                .width('100%')
                .selectedColor(this.vm.accentColor())
                .onChange((value: number) => {
                  this.vm.setParagraphSpacing(value);
                })
            }
            .width('100%')

            // 背景
            Row() {
              ForEach(this.themeModes(), (mode: ReaderThemeMode) => {
                Column() {
                  Row()
                    .width(THEME_SWATCH_SIZE)
                    .height(THEME_SWATCH_SIZE)
                    .borderRadius(THEME_SWATCH_SIZE / 2)
                    .backgroundColor(this.themeSwatch(mode))
                    .border({
                      width: this.vm.themeMode === mode ? 2 : 1,
                      color: this.vm.themeMode === mode ? this.vm.accentColor() : this.vm.dividerColor()
                    })
                  Text(this.themeLabel(mode))
                    .fontSize(12)
                    .fontColor(this.vm.secondaryColor())
                    .margin({ top: 4 })
                }
                .layoutWeight(1)
                .onClick(() => {
                  this.changeTheme(mode);
                })
              }, (mode: ReaderThemeMode) => `theme-${mode}`)
            }
            .width('100%')

            // 字体
            Row() {
              ForEach(this.vm.fontOptions(), (option: object, index: number) => {
                Text(`${this.vm.fontOptions()[index].label}`)
                  .fontSize(14)
                  .fontColor(this.vm.fontFamily === this.vm.fontOptions()[index].family
                    ? this.vm.backgroundColor() : this.vm.textColor())
                  .backgroundColor(this.vm.fontFamily === this.vm.fontOptions()[index].family
                    ? this.vm.accentColor() : this.vm.panelColor())
                  .borderRadius(16)
                  .height(28)
                  .padding({ left: 12, right: 12 })
                  .margin({ right: 8 })
                  .onClick(() => {
                    this.changeFontFamily(this.vm.fontOptions()[index].family);
                  })
              }, (option: object, index: number) => `font-${index}`)
            }
            .width('100%')

            // 繁简
            Row() {
              Text('繁简')
                .fontSize(14)
                .fontColor(this.vm.textColor())
              Blank()
              ForEach([0, 1, 2], (type: number) => {
                Text(type === 0 ? '原文' : (type === 1 ? '简体' : '繁体'))
                  .fontSize(14)
                  .fontColor(this.vm.chineseConvert === type
                    ? this.vm.backgroundColor() : this.vm.textColor())
                  .backgroundColor(this.vm.chineseConvert === type
                    ? this.vm.accentColor() : this.vm.panelColor())
                  .borderRadius(16)
                  .height(28)
                  .padding({ left: 12, right: 12 })
                  .margin({ left: 8 })
                  .onClick(() => {
                    this.changeChineseConvert(type);
                  })
              }, (type: number) => `convert-${type}`)
            }
            .width('100%')

            // 正文净化 / 重新分段
            Row() {
              Text('替换净化')
                .fontSize(14)
                .fontColor(this.vm.textColor())
              Blank()
              Toggle({ type: ToggleType.Switch, isOn: this.vm.replaceRuleEnabled })
                .selectedColor(this.vm.accentColor())
                .onChange((isOn: boolean) => {
                  this.vm.setReplaceRuleEnabled(isOn);
                })
            }
            .width('100%')

            Row() {
              Text('重新分段')
                .fontSize(14)
                .fontColor(this.vm.textColor())
              Blank()
              Toggle({ type: ToggleType.Switch, isOn: this.vm.reSegmentEnabled })
                .selectedColor(this.vm.accentColor())
                .onChange((isOn: boolean) => {
                  this.vm.setReSegmentEnabled(isOn);
                })
            }
            .width('100%')
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 24 })
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.vm.backgroundColor())
    // 顶栏点击分发：顶栏按钮的 onClick 在真机上收不到事件（底栏正常），
    // 但触摸一定能到根节点，所以按按钮上报的矩形在这里统一判定。
    .onTouch((event: TouchEvent) => {
      if (event.type !== TouchType.Up) {
        return;
      }
      if (event.touches.length === 0) {
        return;
      }
      if (!this.menuVisible) {
        return;
      }
      this.dispatchTopBar(event.touches[0].x, event.touches[0].y, this.viewportWidth);
    })
  }
}
