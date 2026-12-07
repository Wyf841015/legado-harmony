/**
 * 豆瓣「定价」文本 → 数值。
 *
 * 豆瓣返回的是人可读文本，实测形态包括：
 *   "45.00元" / "CNY 45.00" / "¥45.00" / "45.00" / "1,280.00元" / ""（无定价）
 * 所以不能直接 Number()，要先去掉千分位逗号、再取第一个数。
 *
 * 为什么要单独抽出来：首页「累计阅读书籍价格」要对几十上百本书求和，
 * 一本解析错就整体偏差；而且这段逻辑要能在 Node 单测里跑（不依赖 ArkTS）。
 */

/** 从豆瓣定价文本里取数值（元）；取不到返回 0 */
export function parsePriceValue(text: string): number {
  if (text === null || text === undefined || text.length === 0) {
    return 0;
  }
  // 去掉千分位逗号与空白，避免 "1,280.00元" 被解析成 1
  const cleaned: string = text.replace(/,/g, '').replace(/\s/g, '');
  const m: RegExpMatchArray | null = cleaned.match(/\d+(?:\.\d+)?/);
  if (m === null) {
    return 0;
  }
  const v: number = parseFloat(m[0]);
  if (!isFinite(v) || v < 0) {
    return 0;
  }
  return v;
}

/** 合计金额显示：固定两位小数，超过万元加千分位（¥1,280.00 比 ¥1280 好读） */
export function formatPriceSum(sum: number): string {
  const safe: number = isFinite(sum) && sum > 0 ? sum : 0;
  const fixed: string = safe.toFixed(2);
  if (safe < 10000) {
    return fixed;
  }
  const dot: number = fixed.indexOf('.');
  const intPart: string = fixed.substring(0, dot);
  const decPart: string = fixed.substring(dot);
  let out: string = '';
  let count: number = 0;
  for (let i = intPart.length - 1; i >= 0; i--) {
    out = intPart.charAt(i) + out;
    count++;
    if (count % 3 === 0 && i > 0) {
      out = ',' + out;
    }
  }
  return out + decPart;
}

/** 单本价格显示：有小数补两位，整数不显示 .00（¥45 比 ¥45.00 清爽） */
export function formatPriceOne(value: number): string {
  if (!isFinite(value) || value <= 0) {
    return '';
  }
  return Number.isInteger(value) ? `${value}` : value.toFixed(2);
}
