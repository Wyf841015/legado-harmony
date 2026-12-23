/**
 * 分页引擎：把一章的段落数组切成一页一页的文本。
 *
 * 为什么需要它：
 * 原实现用 Scroll + scrollTo(offset + 视口高度) 模拟翻页，本质是「滚动一格」，
 * 不是真正的分页 —— 没有页的概念，就没办法做官方 PageFlip 那种
 * Stack 三层（上一页 / 当前页 / 下一页）+ translate 的跟手翻页动画。
 *
 * 参考：华为官方最佳实践「阅读器翻页」
 * https://developer.huawei.com/consumer/cn/doc/doccenter-scenario/bpta-reader-page-flip
 * 官方示例 PageFlip 的 CoverFlipPage 就是三层 ReaderPage 互相位移。
 *
 * 测量方式做成接口注入：
 * 运行时用 UIContext.getMeasureUtils().measureTextSize()，
 * node 单测里用等宽估算的假测量器，纯逻辑照样能测。
 */

/** 文本测量器：返回给定文本在指定宽度下占多高 */
export interface TextMeasurer {
  measureHeight(text: string, fontSize: number, lineHeight: number, maxWidth: number,
    letterSpacing: number, fontWeight?: number): number;
}

/** 分页参数 */
export interface PaginateOptions {
  fontSize: number;
  lineHeight: number;
  /** 正文可用宽度（已扣掉左右 padding） */
  pageWidth: number;
  /** 正文可用高度（已扣掉上下 padding） */
  pageHeight: number;
  /** 段落之间的额外间距 */
  paragraphGap: number;
  /** 字间距（必须和渲染一致，否则行数会算少、页装不下） */
  letterSpacing: number;
  /** 字重（400/500/700，与渲染一致；缺省 400） */
  fontWeight?: number;
}

/** 分页结果：pages[i] 是第 i 页的段落数组 */
export type Pages = string[][];

/** 每次强制推进的最少字符数，避免死循环 */
const MIN_SPLIT_LEN: number = 2;

/** 一刀最多循环多少次（防御异常参数） */
const MAX_LOOP: number = 500;

/**
 * 把一段按「能塞进 height 高度」切成两半。
 * 返回 [能放下的前缀, 剩下的]；一个字都放不下时前缀是空串。
 */
function splitParagraph(
  text: string,
  measurer: TextMeasurer,
  opt: PaginateOptions,
  height: number
): [string, string] {
  if (height <= 0 || text.length === 0) {
    return ['', text];
  }
  if (measurer.measureHeight(text, opt.fontSize, opt.lineHeight, opt.pageWidth,
    opt.letterSpacing, opt.fontWeight !== undefined ? opt.fontWeight : 400) <= height) {
    return [text, ''];
  }
  // 二分找最长可放下前缀
  let lo: number = 0;
  let hi: number = text.length;
  let best: number = 0;
  while (lo < hi) {
    const mid: number = Math.floor((lo + hi + 1) / 2);
    const h: number = measurer.measureHeight(text.substring(0, mid), opt.fontSize,
      opt.lineHeight, opt.pageWidth, opt.letterSpacing,
      opt.fontWeight !== undefined ? opt.fontWeight : 400);
    if (h <= height) {
      best = mid;
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  if (best === 0) {
    return ['', text];
  }
  return [text.substring(0, best), text.substring(best)];
}

/**
 * 主入口：段落 → 页。
 *
 * 硬约束（测试逐条验）：
 * · 不丢字：所有页拼起来 === 原文
 * · 不溢出：每页累计高度 <= pageHeight（push 前逐次校验，不靠估算）
 * · 不死循环：页面再窄也保证每次推进至少一个字
 */
export function paginate(
  paragraphs: string[],
  measurer: TextMeasurer,
  opt: PaginateOptions
): Pages {
  const pages: Pages = [];
  let current: string[] = [];
  let used: number = 0;

  const heightOf = (text: string): number =>
    measurer.measureHeight(text, opt.fontSize, opt.lineHeight, opt.pageWidth,
      opt.letterSpacing, opt.fontWeight !== undefined ? opt.fontWeight : 400);

  const flush = (): void => {
    if (current.length > 0) {
      pages.push(current);
    }
    current = [];
    used = 0;
  };

  /**
   * push 前逐次校验总高。放不下就返回 false 交给外面处理 ——
   * 注意这里不能因为「当前页是空的」就放行，否则超长段落会被整段塞进一页。
   */
  const tryPush = (text: string): boolean => {
    const gap: number = current.length > 0 ? opt.paragraphGap : 0;
    const h: number = heightOf(text);
    if (used + gap + h > opt.pageHeight) {
      return false;
    }
    current.push(text);
    used += gap + h;
    return true;
  };

  for (let i: number = 0; i < paragraphs.length; i++) {
    let rest: string = paragraphs[i];
    if (rest.length === 0) {
      continue;
    }
    let guard: number = 0;
    while (rest.length > 0 && guard < MAX_LOOP) {
      guard++;
      if (tryPush(rest)) {
        rest = '';
        break;
      }
      // 整段放不下：切出这一页还能装下的部分
      const gap: number = current.length > 0 ? opt.paragraphGap : 0;
      const avail: number = opt.pageHeight - used - gap;
      const parts: [string, string] = splitParagraph(rest, measurer, opt,
        avail - opt.lineHeight * 0.5);
      const head: string = parts[0];
      if (head.length > 0) {
        // splitParagraph 已保证 head 高度 <= avail - 半行，直接收下
        current.push(head);
        used += gap + heightOf(head);
        rest = parts[1];
        flush();      // 切过的页立即收尾，下一段从新页开始
        continue;
      }
      if (current.length > 0) {
        // 这一页已经装不下这段的任何内容了，先收页再重算可放空间
        flush();
        continue;
      }
      // 空页都放不下（页面比一行还矮）→ 强制推进最少字符数，保证不死循环
      const take: number = Math.min(MIN_SPLIT_LEN, rest.length);
      current.push(rest.substring(0, take));
      used = heightOf(rest.substring(0, take));
      rest = rest.substring(take);
      flush();
    }
  }
  flush();
  if (pages.length === 0) {
    pages.push(['']);
  }
  return pages;
}

/**
 * 等宽估算测量器 —— 只用于 node 单测与兜底。
 * 真实排版必须用 UIContext 的 measureTextSize，否则中英文混排会偏。
 */
export class ApproxMeasurer implements TextMeasurer {
  /** 一个字符约占 fontSize 的多少倍宽 */
  private readonly widthRatio: number;
  constructor(widthRatio: number = 0.98) {
    this.widthRatio = widthRatio;
  }
  measureHeight(text: string, fontSize: number, lineHeight: number, maxWidth: number): number {
    if (maxWidth <= 0 || lineHeight <= 0) {
      return 0;
    }
    const perLine: number = Math.max(1, Math.floor(maxWidth / (fontSize * this.widthRatio)));
    const lines: number = Math.max(1, Math.ceil(text.length / perLine));
    return lines * lineHeight;
  }
}
