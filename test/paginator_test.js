/**
 * 分页引擎测试。
 *
 * 三条硬约束（错了就是丢字或排版崩）：
 *   1. 不丢字：所有页拼起来 === 原文
 *   2. 不溢出：每页累计高度 <= pageHeight
 *   3. 不死循环：页面比一行还矮也能收敛
 *
 * Paginator.ets 是 ArkTS 不能在 node 里 require，这里复刻同一套逻辑跑断言，
 * 末尾再校验 .ets 源码里关键分支存在，防止两边改漂。
 */
const fs = require('node:fs');
const path = require('node:path');

const SRC = fs.readFileSync(
  path.join(__dirname, '..', 'entry/src/main/ets/util/Paginator.ets'), 'utf8');

let pass = 0, fail = 0;
function ok(cond, name, extra) {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}${extra ? ' → ' + extra : ''}`); }
}

/* ── 与 Paginator.ets 等价的实现 ── */
const MIN_SPLIT_LEN = 2;
const MAX_LOOP = 500;

class ApproxMeasurer {
  constructor(widthRatio = 0.98) { this.widthRatio = widthRatio; }
  measureHeight(text, fontSize, lineHeight, maxWidth, letterSpacing) {
    if (maxWidth <= 0 || lineHeight <= 0) return 0;
    const perLine = Math.max(1, Math.floor(maxWidth / (fontSize * this.widthRatio)));
    const lines = Math.max(1, Math.ceil(text.length / perLine));
    return lines * lineHeight;
  }
}

function splitParagraph(text, measurer, opt, height) {
  if (height <= 0 || text.length === 0) return ['', text];
  if (measurer.measureHeight(text, opt.fontSize, opt.lineHeight, opt.pageWidth) <= height) return [text, ''];
  let lo = 0, hi = text.length, best = 0;
  while (lo < hi) {
    const mid = Math.floor((lo + hi + 1) / 2);
    const h = measurer.measureHeight(text.substring(0, mid), opt.fontSize, opt.lineHeight, opt.pageWidth);
    if (h <= height) { best = mid; lo = mid; } else { hi = mid - 1; }
  }
  if (best === 0) return ['', text];
  return [text.substring(0, best), text.substring(best)];
}

function paginate(paragraphs, measurer, opt) {
  const pages = [];
  let current = [];
  let used = 0;
  const heightOf = (t) => measurer.measureHeight(t, opt.fontSize, opt.lineHeight, opt.pageWidth);
  const flush = () => { if (current.length > 0) pages.push(current); current = []; used = 0; };
  const tryPush = (text) => {
    const gap = current.length > 0 ? opt.paragraphGap : 0;
    const h = heightOf(text);
    if (used + gap + h > opt.pageHeight) return false;
    current.push(text); used += gap + h; return true;
  };
  for (let i = 0; i < paragraphs.length; i++) {
    let rest = paragraphs[i];
    if (rest.length === 0) continue;
    let guard = 0;
    while (rest.length > 0 && guard < MAX_LOOP) {
      guard++;
      if (tryPush(rest)) { rest = ''; break; }
      const gap = current.length > 0 ? opt.paragraphGap : 0;
      const avail = opt.pageHeight - used - gap;
      const parts = splitParagraph(rest, measurer, opt, avail - opt.lineHeight * 0.5);
      const head = parts[0];
      if (head.length > 0) { current.push(head); used += gap + heightOf(head); rest = parts[1]; flush(); continue; }
      if (current.length > 0) { flush(); continue; }
      const take = Math.min(MIN_SPLIT_LEN, rest.length);
      current.push(rest.substring(0, take));
      used = heightOf(rest.substring(0, take));
      rest = rest.substring(take);
      flush();
    }
  }
  flush();
  if (pages.length === 0) pages.push(['']);
  return pages;
}

/* ── 夹具 ── */
const measure = new ApproxMeasurer();
const OPT = { fontSize: 18, lineHeight: 30, pageWidth: 320, pageHeight: 600, paragraphGap: 8 };
const CN = '天地玄黄宇宙洪荒日月盈昃辰宿列张寒来暑往秋收冬藏闰余成岁律吕调阳';

function pageHeightOf(page, opt = OPT) {
  let h = 0;
  page.forEach((p, i) => {
    h += measure.measureHeight(p, opt.fontSize, opt.lineHeight, opt.pageWidth);
    if (i > 0) h += opt.paragraphGap;
  });
  return h;
}
const joinedText = (pages) => pages.map((p) => p.join('')).join('');

console.log('【1】基本分页');
{
  const p1 = paginate(['短句。'], measure, OPT);
  ok(p1.length === 1, '短章 → 1 页', `实得 ${p1.length}`);
  ok(joinedText(p1) === '短句。', '短章内容完整');
}
{
  const many = Array.from({ length: 40 }, () => CN);
  const p2 = paginate(many, measure, OPT);
  ok(p2.length > 1, '长章 → 多页', `实得 ${p2.length}`);
  ok(joinedText(p2) === many.join(''), '不丢字、不重复');
  const overflow = p2.filter((pg) => pageHeightOf(pg) > OPT.pageHeight + 0.001);
  ok(overflow.length === 0, '每页高度都不超过 pageHeight',
    overflow.length ? `第 ${p2.indexOf(overflow[0])} 页高 ${pageHeightOf(overflow[0])}` : '');
}
{
  // 混合长度段落：短段 + 长段 + 超长段
  const mixed = [];
  for (let i = 0; i < 30; i++) {
    mixed.push(i % 3 === 0 ? CN : (i % 3 === 1 ? CN.repeat(2) : CN.repeat(5)));
  }
  const p = paginate(mixed, measure, OPT);
  ok(joinedText(p) === mixed.join(''), '混合长度段落不丢字');
  const ov = p.filter((pg) => pageHeightOf(pg) > OPT.pageHeight + 0.001);
  ok(ov.length === 0, '混合长度每页都不溢出',
    ov.length ? `第 ${p.indexOf(ov[0])} 页高 ${pageHeightOf(ov[0])}` : '');
}

console.log('\n【2】超长单段落跨页');
{
  const huge = [CN.repeat(30)];
  const p3 = paginate(huge, measure, OPT);
  ok(p3.length > 1, '单段超长拆成多页', `实得 ${p3.length}`);
  ok(joinedText(p3) === huge[0], '切分后不丢字');
  ok(p3.every((pg) => pg.length > 0), '没有空页');
  ok(p3.every((pg) => pageHeightOf(pg) <= OPT.pageHeight + 0.001), '每页都不溢出');
}

console.log('\n【3】极端参数不死循环');
{
  const tiny = { ...OPT, pageHeight: 30 };
  const p4 = paginate([CN, CN, CN], measure, tiny);
  ok(p4.length >= 3, '一行高页面也收敛', `Page 数 ${p4.length}`);
  ok(joinedText(p4) === CN + CN + CN, '极端参数不丢字');
}
{
  const weird = { ...OPT, pageHeight: 5 };   // 比一行还矮
  const p = paginate([CN], measure, weird);
  ok(joinedText(p) === CN, '页面比一行矮也不丢字');
  ok(p.length > 1, '强制推进（按最少字符切）', `Page 数 ${p.length}`);
}
{
  const wide = { ...OPT, pageHeight: 100000 };
  ok(paginate([CN, CN, CN], measure, wide).length === 1, '超高大页面 → 1 页');
}

console.log('\n【4】边界情况');
{
  ok(paginate([], measure, OPT).length === 1, '空章返回 1 个空页');
  ok(paginate([''], measure, OPT).length === 1, '只有空段落也不崩');
  const withEmpty = paginate(['甲', '', '乙'], measure, OPT);
  ok(joinedText(withEmpty) === '甲乙', '空段落被跳过，不影响内容');
}

console.log('\n【5】源码与测试同步');
ok(/export function paginate\(/.test(SRC), 'Paginator.ets 导出 paginate');
ok(/export interface TextMeasurer/.test(SRC), '导出 TextMeasurer 接口');
ok(/measureHeight\(text: string, fontSize: number, lineHeight: number, maxWidth: number\): number/.test(SRC),
  'TextMeasurer 签名一致');
ok(/const MIN_SPLIT_LEN: number = 2/.test(SRC), 'MIN_SPLIT_LEN 与测试一致');
ok(/const MAX_LOOP: number = 500/.test(SRC), 'MAX_LOOP 与测试一致');
ok(/avail - opt\.lineHeight \* 0\.5/.test(SRC), '切分留半行余量');
ok(/if \(used \+ gap \+ h > opt\.pageHeight\) \{/.test(SRC),
  'push 前逐次校验总高（空页也不放行，否则超长段落整段塞满一页）');
ok(/class ApproxMeasurer implements TextMeasurer/.test(SRC), '保留 ApproxMeasurer 兜底');

console.log(`\n结果：${pass} 通过 / ${fail} 失败`);
if (fail > 0) process.exit(1);
