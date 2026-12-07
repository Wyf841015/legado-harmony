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

/**
 * 非人民币币种标记。命中即整条忽略（返回 0）。
 *
 * 注意 `¥` 是人民币、`$` 按美元处理 —— 豆瓣的定价字段里两者都会出现。
 */
const FOREIGN_CURRENCY: RegExp =
  /(台币|台幣|新台幣|新台币|港元|港币|港幣|HK\$|NT\$|美元|美金|USD|US\$|\$)/i;

/** 从豆瓣定价文本里取**人民币**数值；非人民币或无定价返回 0 */
export function parsePriceValue(text: string): number {
  if (text === null || text === undefined || text.length === 0) {
    return 0;
  }
  // 只认人民币。豆瓣对港台/外文版会返回「240台币」「HK$58」「USD 20」，
  // 直接取数字当地人民币会虚高（实测《白话易经》240 台币被算成 240 元）。
  // 不做汇率换算：汇率需长期维护，且会让"总价"含义变模糊；直接跳过更诚实。
  if (FOREIGN_CURRENCY.test(text)) {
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
