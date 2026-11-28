/**
 * 自动翻页（上游阅读菜单的「自动翻页」）。
 *
 * 上游：ui/book/read/ReadBookMenuBar* + ReadMenuActionDefs.kt 的 "auto_next_page"
 *   —— 按设定间隔自动往后翻，翻到章末自动进下一章；到全书末尾停止。
 *
 * 拆成纯逻辑的理由：定时器本身没什么可错的，会错的全是「什么时候该停」——
 *   · 用户手动操作（翻页/呼菜单/退出）后不能还在后台自己翻
 *   · 已经在最后一张/最后一章时要停，而不是空转定时器
 *   · 加载中（换章、正文还没出来）要跳过这一拍，不能连翻两页
 * 这些判断放进纯函数，就能被 Node 断言钉住（页面里的定时器逻辑没法测）。
 */

/** 每一拍该做什么 */
export enum AutoTurnAction {
  /** 再等一拍（加载中 / 已暂停 / 未启动） */
  WAIT = 0,
  /** 往后翻一页 */
  TURN = 1,
  /** 已到全书末尾，停止自动翻页 */
  STOP = 2
}

/** 自动翻页的运行时状态（页面每次 tick 传进来） */
export class AutoTurnState {
  /** 是否开启 */
  enabled: boolean = false;
  /** 正文是否加载完成（加载中不翻） */
  ready: boolean = false;
  /** 当前是否已停在章末（再翻就是下一章） */
  atChapterEnd: boolean = false;
  /** 当前章序号 */
  chapterIndex: number = 0;
  /** 总章数 */
  chapterCount: number = 0;
  /** 章末之后是否还有下一章（false = 全书最后一章的末页） */
  hasNextChapter: boolean = false;

  constructor(enabled: boolean = false, ready: boolean = false,
    atChapterEnd: boolean = false, chapterIndex: number = 0,
    chapterCount: number = 0, hasNextChapter: boolean = false) {
    this.enabled = enabled;
    this.ready = ready;
    this.atChapterEnd = atChapterEnd;
    this.chapterIndex = chapterIndex;
    this.chapterCount = chapterCount;
    this.hasNextChapter = hasNextChapter;
  }
}

/**
 * 判定这一拍做什么。
 *
 * 顺序有意为之：
 *   1. 没开启 → WAIT（不停定时器：开关是复用的，停了再开要重建）
 *   2. 没加载好 → WAIT（换章途中翻页会跳过整页内容）
 *   3. 已到全书末尾 → STOP（没有下一页可翻）
 *   4. 其余 → TURN（章末由页面自己转成"进下一章"）
 */
export function decideTurn(state: AutoTurnState): AutoTurnAction {
  if (!state.enabled) {
    return AutoTurnAction.WAIT;
  }
  if (!state.ready) {
    return AutoTurnAction.WAIT;
  }
  if (state.atChapterEnd && !state.hasNextChapter) {
    return AutoTurnAction.STOP;
  }
  return AutoTurnAction.TURN;
}

/** 间隔选项（秒）；页面用它渲染选项行 */
export const AUTO_TURN_INTERVAL_OPTIONS: number[] = [5, 10, 15, 20, 30, 60];

/** 间隔下限/上限（防止手输 0 或离谱值把定时器搞成忙等） */
export const AUTO_TURN_MIN_SECONDS: number = 3;
export const AUTO_TURN_MAX_SECONDS: number = 300;

/** 把任意输入夹到合法区间；非法（NaN/0/负）回落到默认 10 秒 */
export function clampIntervalSeconds(seconds: number): number {
  if (!Number.isFinite(seconds) || seconds <= 0) {
    return 10;
  }
  if (seconds < AUTO_TURN_MIN_SECONDS) {
    return AUTO_TURN_MIN_SECONDS;
  }
  if (seconds > AUTO_TURN_MAX_SECONDS) {
    return AUTO_TURN_MAX_SECONDS;
  }
  return Math.round(seconds);
}

/** 「自动翻页中 · 每 N 秒」之类的状态文案 */
export function autoTurnLabel(enabled: boolean, seconds: number): string {
  if (!enabled) {
    return '自动翻页';
  }
  return `自动翻页 ${clampIntervalSeconds(seconds)}s`;
}
