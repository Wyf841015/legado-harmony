/**
 * 阅读页底部栏的收缩决策与锚点计算（纯逻辑，Node 可直接测）。
 *
 * 为什么单独抽一层（对齐 docs/UI-layer-verification-limits.md）：
 *   ReaderPage 的 build() 体在类型检查前会被整体清空，写在里面的计算
 *   「编译期看不见、只能真机试错」。翻页收缩与朗读条锚点都是会算错的逻辑，
 *   必须放进可被静态检查 + 单测覆盖的类里。
 *
 * 效果对齐 lxmusic-harmony 的底部栏，但**手写等价**，不引 HDS：
 *   · lxmusic 用列表滚动增量（onScrollFrameBegin，阈值 2vp）驱动两排↔单排；
 *     本项目真分页下每页 Scroll 都从头显示，onScroll 增量语义弱，
 *     所以改用「pageIndex 连续变化」作为翻页信号，语义更稳。
 *   · lxmusic 的位置调整用 HDS adaptToHandedness（左右跟手），
 *     本项目没有 @kit.UIDesignKit 依赖，改为「朗读条贴底栏 + 菜单展开时让位」，
 *     保留用户已有的 PanGesture 自由拖拽与 clamp 边界。
 *
 * 状态不落盘：与 lxmusic 的 K_BAR_LAYOUT / K_MINI_EXPANDED 一样是运行时形态，
 * 重启回到默认展开，避免"上次收起了、这次找不到菜单"。
 */

/** 宽屏断点（vp）：与 lxmusic 的 BP_MEDIUM 同口径，宽屏下两条栏同时展开，不联动收缩 */
export const READER_BAR_WIDE_BREAKPOINT: number = 600;

/** 连续翻页多少页才触发收缩：滤掉单次误触与目录跳转 */
export const READER_SHRINK_PAGE_THRESHOLD: number = 2;

/** 弹簧动画时长（ms），与 lxmusic 的 ANIMATION_MS 同档 */
export const READER_BAR_ANIMATION_MS: number = 500;

/** 朗读按钮边长（vp），与 ReaderPage 的 FAB 尺寸一致 */
export const READER_FAB_SIZE: number = 56;
/** 朗读按钮贴右边距（vp） */
export const READER_FAB_SIDE: number = 16;
/** 朗读条左右边距（vp） */
export const READER_BAR_SIDE: number = 16;
/** 朗读条与按钮之间的间距（vp） */
export const READER_BAR_GAP: number = 12;
/** 朗读条收纳态高度（vp） */
export const READER_BAR_COLLAPSED_HEIGHT: number = 56;
/** 朗读条展开态高度（vp，不含定时面板） */
export const READER_BAR_EXPANDED_HEIGHT: number = 250;
/** 朗读条展开态 + 定时面板高度（vp） */
export const READER_BAR_SLEEP_HEIGHT: number = 300;

/**
 * 翻页信号的收缩决策。
 * 纯函数：给上一次页数与这一页，返回「是否该收缩」「连续翻了几页」。
 */
export class ReaderShrinkDecision {
  /** 连续同向翻页计数（反向翻页重置） */
  runLength: number = 0;
  /** 上一次的页号（-1 = 还没记过） */
  lastPage: number = -1;
  /** 当前方向（1 向后 / -1 向前 / 0 未知） */
  direction: number = 0;

  /**
   * 喂入一次页号变化。
   * @param page 当前页号
   * @param wide 是否宽屏（宽屏不收缩）
   * @returns true 表示这次变化触发收缩
   */
  onPageChanged(page: number, wide: boolean): boolean {
    if (wide) {
      this.runLength = 0;
      this.direction = 0;
      this.lastPage = page;
      return false;
    }
    if (this.lastPage < 0) {
      this.lastPage = page;
      this.direction = 0;
      this.runLength = 0;
      return false;
    }
    const delta: number = page - this.lastPage;
    this.lastPage = page;
    if (delta === 0) {
      return false;
    }
    const dir: number = delta > 0 ? 1 : -1;
    // 反向翻页：重新计数。目录跳转造成的大跨页也算一次连续翻页，
    // 不额外复杂化 —— 跳转后用户本来就在新位置，收起反而清爽。
    this.runLength = dir === this.direction ? this.runLength + Math.abs(delta) : 1;
    this.direction = dir;
    return this.runLength >= READER_SHRINK_PAGE_THRESHOLD;
  }

  /** 用户主动点开菜单 / 展开控制条后调用：清掉连翻计数，避免刚展开就被下一次翻页收走 */
  reset(): void {
    this.runLength = 0;
    this.direction = 0;
  }
}

/**
 * 朗读条锚点计算。
 * 输入视口、菜单可见性、收纳态、拖拽偏移，输出 FAB 与朗读条的 x/y。
 *
 * 与旧实现的关键差别：
 *   旧：fabY = height * 0.62 + offsetY（悬在屏幕中下部，与底栏无关）
 *   新：贴底栏：bottom - navInset - 底栏预留 - 自身高度 + offsetY
 *   菜单展开时整条让位到按钮上方；收起时只占一条信息条的高度。
 */
export class ReaderBarAnchor {
  /** 视口宽（vp） */
  viewportWidth: number;
  /** 视口高（vp） */
  viewportHeight: number;
  /** 系统导航条避让（vp） */
  navInset: number;
  /** 底部信息条高度（vp）：菜单收起时仍常驻 */
  infoBarHeight: number;
  /** 菜单展开时底栏面板高度（vp） */
  menuPanelHeight: number;
  /**
   * 折叠屏悬停半折态（窗口只剩上半屏）。
   *
   * 半折下窗口高度本来就腰斩，若还按常规把「信息条 + 完整菜单面板」都让出来，
   * 正文只剩一条缝。此时按鸿蒙「上内容 / 下操作」的思路：
   *   ① 信息条不再预留（让位给正文，操作一律贴底）；
   *   ② 菜单面板最多占窗口一半，避免面板把正文全吃掉。
   */
  halfFolded: boolean;

  constructor(viewportWidth: number, viewportHeight: number, navInset: number,
    infoBarHeight: number, menuPanelHeight: number, halfFolded: boolean = false) {
    this.viewportWidth = viewportWidth;
    this.viewportHeight = viewportHeight;
    this.navInset = navInset;
    this.infoBarHeight = infoBarHeight;
    this.menuPanelHeight = menuPanelHeight;
    this.halfFolded = halfFolded;
  }

  /** 菜单面板实际占高：半折时不超过窗口一半（否则正文被吃光） */
  private effectiveMenuPanel(): number {
    if (!this.halfFolded) {
      return this.menuPanelHeight;
    }
    return Math.min(this.menuPanelHeight, Math.floor(this.viewportHeight / 2));
  }

  /** 底部可用区高度：菜单展开时让出整个面板，否则只让出信息条 */
  private reservedBottom(menuVisible: boolean): number {
    if (this.halfFolded) {
      // 半折：信息条不预留，操作区一律贴底
      return this.navInset + (menuVisible ? this.effectiveMenuPanel() : 0);
    }
    return this.navInset + (menuVisible ? this.menuPanelHeight : this.infoBarHeight);
  }

  /** FAB 贴底栏右侧（叠加用户拖拽偏移） */
  fabX(offsetX: number): number {
    return this.viewportWidth - READER_FAB_SIDE - READER_FAB_SIZE + offsetX;
  }

  fabY(menuVisible: boolean, offsetY: number): number {
    const bottom: number = this.viewportHeight - this.reservedBottom(menuVisible);
    return bottom - READER_FAB_SIZE - READER_BAR_GAP + offsetY;
  }

  /** 朗读条高度：收纳一条 / 展开 / 展开 + 定时面板 */
  barHeight(collapsed: boolean, sleepPanelVisible: boolean): number {
    if (collapsed) {
      return READER_BAR_COLLAPSED_HEIGHT;
    }
    return sleepPanelVisible ? READER_BAR_SLEEP_HEIGHT : READER_BAR_EXPANDED_HEIGHT;
  }

  /** 朗读条宽度：贴两侧，留 READER_BAR_SIDE */
  barWidth(): number {
    return Math.max(READER_BAR_SIDE * 2, this.viewportWidth - READER_BAR_SIDE * 2);
  }

  /**
   * 朗读条 x：默认贴左；菜单展开且控制条也展开时向右让位半个按钮，
   * 避免与控制条底下的工具行视觉打架。叠加用户拖拽偏移。
   */
  barX(menuVisible: boolean, collapsed: boolean, offsetX: number): number {
    const yieldX: number = (menuVisible && !collapsed) ? READER_FAB_SIDE : 0;
    return READER_BAR_SIDE + yieldX + offsetX;
  }

  /**
   * 朗读条 y：优先放 FAB 上方；上方空间不够（例如 FAB 被拖到顶部）才挪到下方。
   */
  barY(menuVisible: boolean, collapsed: boolean, sleepPanelVisible: boolean,
    fabOffsetY: number, offsetY: number): number {
    const fab: number = this.fabY(menuVisible, fabOffsetY);
    const height: number = this.barHeight(collapsed, sleepPanelVisible);
    const above: number = fab - height - READER_BAR_GAP;
    const base: number = above > READER_BAR_GAP * 2 ? above : fab + READER_FAB_SIZE + READER_BAR_GAP;
    return base + offsetY;
  }
}
