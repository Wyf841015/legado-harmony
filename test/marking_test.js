/**
 * 划线/高亮/笔记断言测试（GAP-P0-03）
 *
 * 运行：node test/marking_test.js
 *
 * 覆盖重点（都是「真机上会出错」的地方）：
 *   · 同一段文字在章内出现多次 → 必须取离 chapterPosition 最近的一处
 *   · 正文被替换规则改过、空白不一致 → 去空白兜底后仍要定位到，且下标映射回原文
 *   · 定位失败必须返回 null 而不是抛异常（否则一条坏标记会让整章渲染失败）
 *   · 样式/锚点的 JSON 往返、脏数据降级
 *   · 效果 ↔ 样式互推（改了 underlineMode 后重新编辑要能认出是哪种效果）
 *   · 颜色用 undefined 而非哨兵值（0xFFFFFFFF 有符号就是 -1，用 -1 当空会误判）
 *   · 去重键的分隔符不能让不同组合撞键
 */
'use strict';

const path = require('path');
const U = require('./ai_test_util');
const { eq, ok, loadEts, ETS } = U;

const M = loadEts(path.join(ETS, 'core/MarkingModels.ets'));
const {
  MARK_SOLID, MARK_WAVE, MARK_DASHED, MARK_STRIKE, MARK_HIGHLIGHT, MARK_BG, MARK_TEXT,
  MARKING_EFFECTS, MARKING_DEFAULT_COLOR,
  UNDERLINE_NONE, UNDERLINE_SOLID, UNDERLINE_DASHED, UNDERLINE_WAVE,
  UNDERLINE_STRIKE, UNDERLINE_HIGHLIGHT,
  TextProcessStyle, TextProcessAnchor, AnchorRange,
  effectToStyle, effectFromStyle, styleDisplayColor, isEmptyStyle,
  normalizeProcessText, resolveAnchorRange, findAllAnchorRanges,
  serializeAnchor, parseAnchor, serializeStyle, parseStyle,
  markingDedupKey, anchorDedupKey, normalizeForDedup,
  MarkingInput, MarkingSpan, resolveMarkingSpans, countResolvable,
  clipSpansToParagraph, splitByMarkingSpans,
} = M;

function anchorOf(selectedText, chapterPosition) {
  const a = new TextProcessAnchor();
  a.chapterIndex = 0;
  a.chapterPosition = chapterPosition === undefined ? 0 : chapterPosition;
  a.selectedText = selectedText;
  return a;
}

async function main() {
  /* ═══════════ 1. 常量完整性 ═══════════ */
  eq(MARKING_EFFECTS.length, 7, '效果共 7 种');
  eq(MARKING_DEFAULT_COLOR, 0xFF63C37D, '默认色对齐上游 0xFF63C37D（绿色）');
  ok(MARKING_EFFECTS.indexOf(MARK_BG) >= 0 && MARKING_EFFECTS.indexOf(MARK_TEXT) >= 0,
    '包含背景色与字体色两种效果');

  /* ═══════════ 2. normalizeProcessText ═══════════ */
  eq(normalizeProcessText(''), '', '空串规范化仍为空');
  eq(normalizeProcessText('  abc  '), 'abc', '剥两端半角空白');
  eq(normalizeProcessText('\u3000abc\u3000'), 'abc', '剥两端全角空格');
  eq(normalizeProcessText('a\n  b  \nc'), 'a\nb\nc', '逐行剥空白');
  eq(normalizeProcessText('a\r\nb'), 'a\nb', 'CRLF 归一成 LF');
  eq(normalizeProcessText('a\rb'), 'a\nb', '单独 CR 也归一');
  eq(normalizeProcessText('\n\nabc\n\n'), 'abc', '首尾空行剥掉');
  eq(normalizeProcessText('a\u3000b'), 'a\u3000b', '中间的全角空格保留（只剥两端）');

  /* ═══════════ 3. 效果 ↔ 样式 ═══════════ */
  const COLOR = 0xFF3366CC;
  const cases = [
    [MARK_SOLID, UNDERLINE_SOLID],
    [MARK_WAVE, UNDERLINE_WAVE],
    [MARK_DASHED, UNDERLINE_DASHED],
    [MARK_STRIKE, UNDERLINE_STRIKE],
    [MARK_HIGHLIGHT, UNDERLINE_HIGHLIGHT],
  ];
  for (const [effect, mode] of cases) {
    const s = effectToStyle(effect, COLOR);
    eq(s.underlineMode, mode, `${effect} → underlineMode ${mode}`);
    eq(s.underlineColor, COLOR, `${effect} → 线色正确`);
    eq(effectFromStyle(s), effect, `${effect} 能被反推回来`);
  }

  const bgStyle = effectToStyle(MARK_BG, COLOR);
  ok(bgStyle.bgColor !== undefined, '背景色效果写出 bgColor');
  eq((bgStyle.bgColor & 0x00FFFFFF), (COLOR & 0x00FFFFFF), '背景色保留 RGB');
  eq(((bgStyle.bgColor >>> 24) & 0xFF), 0x33, '背景色叠加 20% 透明（0x33）');
  eq(effectFromStyle(bgStyle), MARK_BG, '背景色能被反推');

  const textStyle = effectToStyle(MARK_TEXT, COLOR);
  eq(textStyle.textColor, COLOR, '字体色效果写出 textColor');
  eq(effectFromStyle(textStyle), MARK_TEXT, '字体色能被反推');

  const unknown = effectToStyle('不存在的效果', COLOR);
  eq(unknown.underlineMode, UNDERLINE_SOLID, '未知效果回退单实线（不能返回空样式）');
  eq(unknown.underlineColor, COLOR, '回退时仍带上颜色');

  eq(effectFromStyle(undefined), MARK_SOLID, '无样式时回退单实线');
  const emptyS = new TextProcessStyle();
  eq(effectFromStyle(emptyS), MARK_SOLID, '空样式回退单实线');
  eq(styleDisplayColor(undefined), MARKING_DEFAULT_COLOR, '无样式时展示色用默认色');

  /* 展示色：背景剥 alpha */
  eq(styleDisplayColor(bgStyle), ((COLOR & 0x00FFFFFF) | 0xFF000000) >>> 0,
    '背景展示色剥掉 alpha');
  eq(styleDisplayColor(textStyle), COLOR >>> 0, '字体展示色取字色');

  ok(isEmptyStyle(undefined) === true, 'undefined 视为空样式');
  ok(isEmptyStyle(new TextProcessStyle()) === true, '全默认值视为空样式');
  ok(isEmptyStyle(effectToStyle(MARK_SOLID, COLOR)) === false, '有下划线不算空样式');

  /* 全不透明白色不能被当成「未设置」 */
  const white = effectToStyle(MARK_TEXT, 0xFFFFFFFF);
  eq(white.textColor, 0xFFFFFFFF, '不透明白（有符号 -1）能正确存为已设置');
  eq(styleDisplayColor(white), 0xFFFFFFFF >>> 0, '不透明白展示色正确');

  /* ═══════════ 4. 锚点定位：精准匹配 ═══════════ */
  const content1 = '第一段内容。第二段内容。第三段内容。';
  const r1 = resolveAnchorRange(content1, anchorOf('第二段内容。', 0));
  ok(r1 !== null, '精准匹配命中');
  eq(r1.start, 6, '起点正确');
  eq(r1.end, 12, '终点正确');
  eq(r1.slice(content1), '第二段内容。', '切出的片段与选中一致');
  eq(r1.length(), 6, '区间长度正确');

  const miss = resolveAnchorRange(content1, anchorOf('完全不存在的句子', 0));
  eq(miss, null, '找不到时返回 null 而不是抛异常');

  eq(resolveAnchorRange('', anchorOf('abc', 0)), null, '空正文返回 null');
  eq(resolveAnchorRange(content1, anchorOf('', 0)), null, '空选中返回 null');
  eq(resolveAnchorRange(content1, anchorOf('   ', 0)), null, '纯空白选中返回 null');

  /* ═══════════ 5. 锚点定位：多处出现取最近 ═══════════ */
  const content2 = 'abcXYZabcXYZabc';
  const near0 = resolveAnchorRange(content2, anchorOf('abc', 0));
  eq(near0.start, 0, 'chapterPosition=0 取第一处');

  const near6 = resolveAnchorRange(content2, anchorOf('abc', 6));
  eq(near6.start, 6, 'chapterPosition=6 取第二处');

  const near12 = resolveAnchorRange(content2, anchorOf('abc', 14));
  eq(near12.start, 12, 'chapterPosition=14 取第三处（最近的）');

  /* ═══════════ 6. 锚点定位：空白兜底 ═══════════ */
  const content3 = '前 文abc  中间 xyz后文';
  const r3 = resolveAnchorRange(content3, anchorOf('abc 中间xyz', 0));
  ok(r3 !== null, '空白不一致时靠去空白兜底命中');
  eq(r3.slice(content3), 'abc  中间 xyz', '下标映射回原文（含原文里的多个空格）');

  /* 换行差异也应命中 */
  const content4 = '第一行\n第二行内容\n第三行';
  const r4 = resolveAnchorRange(content4, anchorOf('第二行内容', 0));
  ok(r4 !== null, '跨行内容能命中');
  eq(r4.slice(content4), '第二行内容', '跨行切出的片段正确');

  /* 选中文本本身带换行（用户跨段选） */
  const r5 = resolveAnchorRange(content4, anchorOf('第一行\n第二行内容', 0));
  ok(r5 !== null, '选中文本自带换行也能命中');
  eq(r5.slice(content4), '第一行\n第二行内容', '跨行选中的片段正确');

  /* 全角空格差异 */
  const content6 = '甲乙\u3000丙丁';
  const r6 = resolveAnchorRange(content6, anchorOf('甲乙 丙丁', 0));
  ok(r6 !== null, '全角空格与半角空格视为等价');

  /* ═══════════ 7. findAllAnchorRanges ═══════════ */
  const all = findAllAnchorRanges(content2, 'abc');
  eq(all.length, 3, '找出全部 3 处');
  eq(all[0].start, 0, '第 1 处起点');
  eq(all[1].start, 6, '第 2 处起点');
  eq(all[2].start, 12, '第 3 处起点');
  eq(findAllAnchorRanges(content2, 'zzz').length, 0, '找不到返回空数组');
  eq(findAllAnchorRanges('', 'abc').length, 0, '空正文返回空数组');

  /* ═══════════ 8. JSON 往返 ═══════════ */
  const a1 = anchorOf('选中的文字', 42);
  a1.chapterIndex = 3;
  a1.contextBefore = '前文';
  a1.contextAfter = '后文';
  a1.normalizedTextHash = 'abc123';
  const aJson = serializeAnchor(a1);
  const a2 = parseAnchor(aJson);
  eq(a2.chapterIndex, 3, '锚点往返：章节序号');
  eq(a2.chapterPosition, 42, '锚点往返：章内位置');
  eq(a2.selectedText, '选中的文字', '锚点往返：选中文本');
  eq(a2.contextBefore, '前文', '锚点往返：前文');
  eq(a2.contextAfter, '后文', '锚点往返：后文');
  eq(a2.normalizedTextHash, 'abc123', '锚点往返：哈希');

  /* 锚点脏数据降级 */
  for (const dirty of ['', '{}', 'null', '不是JSON', '[]', '{"chapterIndex":"字符串"}']) {
    let threw = '';
    let res;
    try {
      res = parseAnchor(dirty);
    } catch (e) {
      threw = String(e && e.message);
    }
    eq(threw, '', `parseAnchor(${JSON.stringify(dirty)}) 不抛异常`);
    ok(res !== undefined && res !== null, `parseAnchor(${JSON.stringify(dirty)}) 有返回值`);
    if (res !== undefined && res !== null) {
      eq(res.selectedText, '', `parseAnchor(${JSON.stringify(dirty)}) 选中文本降级为空`);
    }
  }

  const s1 = effectToStyle(MARK_WAVE, COLOR);
  const sJson = serializeStyle(s1);
  const s2 = parseStyle(sJson);
  ok(s2 !== undefined, '样式往返有结果');
  eq(s2.underlineMode, UNDERLINE_WAVE, '样式往返：下划线模式');
  eq(s2.underlineColor, COLOR, '样式往返：线色');
  eq(s2.underlineWidth, 1, '样式往返：线宽默认值');
  eq(s2.textColor, undefined, '样式往返：未设的字体色仍是 undefined（不能变 null）');
  eq(parseStyle(''), undefined, '空串样式返回 undefined');
  eq(parseStyle('坏JSON'), undefined, '坏 JSON 样式返回 undefined');

  /* 未设字段不应写进 JSON */
  ok(sJson.indexOf('textColor') < 0, '未设的字体色没写进 JSON');
  ok(sJson.indexOf('bgColor') < 0, '未设的背景色没写进 JSON');

  /* ═══════════ 9. 去重键 ═══════════ */
  const k1 = markingDedupKey('书名', '作者', 1, 100, '选中');
  const k2 = markingDedupKey('书名', '作者', 1, 100, '选中');
  eq(k1, k2, '同参数去重键相同');

  ok(markingDedupKey('书名', '作者', 1, 100, 'A') !==
     markingDedupKey('书名', '作者', 1, 100, 'B'), '文本不同则键不同');
  ok(markingDedupKey('书名', '作者', 1, 100, 'X') !==
     markingDedupKey('书名', '作者', 2, 100, 'X'), '章节不同则键不同');
  ok(markingDedupKey('书名', '作者', 1, 100, 'X') !==
     markingDedupKey('书名', '作者', 1, 200, 'X'), '位置不同则键不同');

  /* 分隔符不能让不同组合撞键 */
  ok(markingDedupKey('a|b', 'c', 1, 0, 'x') !== markingDedupKey('a', 'b|c', 1, 0, 'x'),
    '书名/作者里的竖线不会撞键');

  /* 规范化后判同一处 */
  const ak1 = anchorOf('第一行  第二行', 10);
  const ak2 = anchorOf('第一行\n第二行', 10);
  eq(anchorDedupKey('书', '作', 0, ak1), anchorDedupKey('书', '作', 0, ak2),
    '换行差异规范化后视为同一处（不会重复插入）');

  /* normalizeForDedup：折叠空白但保留「有无空格」的区别 */
  eq(normalizeForDedup('第一行  第二行'), '第一行 第二行', '多空格折成一个');
  eq(normalizeForDedup('第一行\n第二行'), '第一行 第二行', '换行折成空格');
  eq(normalizeForDedup('第一行\t第二行'), '第一行 第二行', '制表符折成空格');
  eq(normalizeForDedup('第一行\u3000第二行'), '第一行 第二行', '全角空格折成半角');
  eq(normalizeForDedup('  a  \n\n  b  '), 'a b', '首尾与空行都清掉');
  ok(normalizeForDedup('第一行 第二行') !== normalizeForDedup('第一行第二行'),
    '有空格与无空格仍是不同文本（不过度合并）');
  eq(normalizeForDedup(''), '', '空串仍为空');

  /* ═══════════ 10. resolveMarkingSpans ═══════════ */
  const body = '开头一句。中间要划线的内容。结尾一句。';
  const valid1 = new MarkingInput();
  valid1.markId = 'm1';
  valid1.anchorJson = serializeAnchor(anchorOf('中间要划线的内容', 0));
  valid1.styleJson = serializeStyle(effectToStyle(MARK_SOLID, COLOR));
  valid1.note = '这里要注意';

  const valid2 = new MarkingInput();
  valid2.markId = 'm2';
  valid2.anchorJson = serializeAnchor(anchorOf('开头一句', 0));
  valid2.styleJson = '';

  const broken = new MarkingInput();
  broken.markId = 'm3';
  broken.anchorJson = serializeAnchor(anchorOf('这段正文里没有', 0));

  const spans = resolveMarkingSpans(body, [valid1, valid2, broken]);
  eq(spans.length, 2, '定位失败的标记被跳过（3 条进 2 条出）');
  eq(spans[0].markId, 'm2', '按 start 升序排序（开头一句在前）');
  eq(spans[1].markId, 'm1', '划线内容在后');
  eq(spans[0].start, 0, '第一条起点为 0');
  eq(body.substring(spans[1].start, spans[1].end), '中间要划线的内容', '第二条切出的文本正确');
  eq(spans[1].hasNote, true, '带备注的条目标记 hasNote');
  eq(spans[0].hasNote, false, '无备注的条目标记 hasNote=false');
  ok(spans[1].style !== undefined, '样式被解析出来');
  eq(spans[1].style.underlineMode, UNDERLINE_SOLID, '样式下划线模式正确');
  eq(spans[0].style, undefined, '空 styleJson 解析成 undefined');

  eq(resolveMarkingSpans(body, []).length, 0, '空标记列表返回空数组');
  eq(resolveMarkingSpans('', [valid1]).length, 0, '空正文返回空数组');

  /* 同一位置开始的两条：长的排前面（外层先画） */
  const outer = new MarkingInput();
  outer.markId = 'outer';
  outer.anchorJson = serializeAnchor(anchorOf('开头一句。中间要划线的内容', 0));
  const inner = new MarkingInput();
  inner.markId = 'inner';
  inner.anchorJson = serializeAnchor(anchorOf('开头一句', 0));
  const nested = resolveMarkingSpans(body, [inner, outer]);
  eq(nested[0].markId, 'outer', 'start 相同时 end 大的排前面');
  eq(nested[1].markId, 'inner', '内层在后');

  /* countResolvable */
  eq(countResolvable(body, [valid1, valid2, broken]), 2, '可定位计数正确');
  eq(countResolvable(body, [broken]), 0, '全部失效时计数为 0');

  /* ═══════════ 11. AnchorRange ═══════════ */
  const ar = new AnchorRange();
  ar.start = 2;
  ar.end = 5;
  eq(ar.length(), 3, 'AnchorRange.length');
  eq(ar.slice('0123456789'), '234', 'AnchorRange.slice');

  /* ═══════════ 12. 段落级切分（渲染桥） ═══════════ */
  function span(s, e, note) {
    const sp = new MarkingSpan();
    sp.markId = `id-${s}-${e}`;
    sp.start = s;
    sp.end = e;
    sp.style = effectToStyle(MARK_SOLID, COLOR);
    sp.note = note === undefined ? '' : note;
    sp.hasNote = sp.note.length > 0;
    return sp;
  }

  /* clipSpansToParagraph */
  const clip1 = clipSpansToParagraph([span(10, 20)], 0, 30);
  eq(clip1.length, 1, '完全落在段内的保留');
  eq(clip1[0].start, 10, '段内起点');
  eq(clip1[0].end, 20, '段内终点');

  const clip2 = clipSpansToParagraph([span(10, 20)], 15, 30);
  eq(clip2.length, 1, '跨段左边界被裁剪');
  eq(clip2[0].start, 0, '裁剪后起点贴到段首');
  eq(clip2[0].end, 5, '裁剪后终点保持相对距离');

  eq(clipSpansToParagraph([span(10, 20)], 25, 30).length, 0, '完全在段后 → 不保留');
  eq(clipSpansToParagraph([span(0, 5)], 10, 30).length, 0, '完全在段前 → 不保留');
  eq(clipSpansToParagraph([span(10, 20)], 0, 0).length, 0, '空段 → 空结果');

  const clip3 = clipSpansToParagraph([span(0, 100)], 20, 30);
  eq(clip3[0].start, 0, '跨整段：起点到段首');
  eq(clip3[0].end, 30, '跨整段：终点到段尾');

  /* splitByMarkingSpans */
  const frag1 = splitByMarkingSpans('0123456789', [span(2, 5)]);
  eq(frag1.length, 3, '中间一段被标记 → 切成 3 片');
  eq(frag1[0].text, '01', '前片是普通正文');
  ok(frag1[0].plain(), '前片 plain');
  eq(frag1[1].text, '234', '中片是命中内容');
  eq(frag1[1].plain(), false, '中片不是 plain');
  eq(frag1[1].markId, 'id-2-5', '中片带上标记 id');
  ok(frag1[1].style !== undefined, '中片带上样式');
  eq(frag1[2].text, '56789', '后片是普通正文');
  ok(frag1[2].plain(), '后片 plain');

  const fragWhole = splitByMarkingSpans('abc', []);
  eq(fragWhole.length, 1, '无标记 → 单片段（调用方走快路径）');
  eq(fragWhole[0].text, 'abc', '单片段就是全文');
  ok(fragWhole[0].plain(), '单片段 plain');

  const fragEmpty = splitByMarkingSpans('', [span(0, 5)]);
  eq(fragEmpty.length, 1, '空文本 → 单片段');
  eq(fragEmpty[0].text, '', '空片段');

  /* 从段首开始标记 */
  const fragHead = splitByMarkingSpans('abcdef', [span(0, 3)]);
  eq(fragHead.length, 2, '段首标记 → 2 片');
  eq(fragHead[0].text, 'abc', '第一片就是标记内容');
  eq(fragHead[0].plain(), false, '第一片非 plain');
  eq(fragHead[1].text, 'def', '第二片为余下正文');

  /* 到段尾结束 */
  const fragTail = splitByMarkingSpans('abcdef', [span(3, 6)]);
  eq(fragTail.length, 2, '段尾标记 → 2 片');
  eq(fragTail[0].text, 'abc', '前片普通');
  eq(fragTail[1].text, 'def', '后片标记');
  eq(fragTail[1].plain(), false, '后片非 plain');

  /* 整段标记 */
  const fragAll = splitByMarkingSpans('abc', [span(0, 3)]);
  eq(fragAll.length, 1, '整段标记 → 1 片');
  eq(fragAll[0].plain(), false, '整段片非 plain');

  /* 越界裁剪 */
  const fragOob = splitByMarkingSpans('abc', [span(1, 999)]);
  eq(fragOob.length, 2, '越界终点被裁剪');
  eq(fragOob[1].text, 'bc', '裁剪到文本末尾');

  /* 重叠：先到先得，不重复画 */
  const fragOverlap = splitByMarkingSpans('abcdefgh', [span(1, 5), span(3, 7)]);
  const markedText = fragOverlap.filter((f) => !f.plain()).map((f) => f.text).join('|');
  eq(markedText, 'bcde', '重叠时只画第一条命中，第二条整体跳过');
  eq(fragOverlap.map((f) => f.text).join(''), 'abcdefgh', '所有片段拼起来等于原文（不丢字）');

  /* 多段不重叠 */
  const fragMulti = splitByMarkingSpans('abcdefghij', [span(1, 3), span(6, 8)]);
  eq(fragMulti.length, 5, '两处标记 → 5 片');
  eq(fragMulti.map((f) => f.text).join(''), 'abcdefghij', '拼起来仍等于原文');
  eq(fragMulti.filter((f) => !f.plain()).length, 2, '两片命中');

  /* 带备注的片段 */
  const fragNote = splitByMarkingSpans('abcdef', [span(2, 4, '这里有话说')]);
  const noted = fragNote.find((f) => !f.plain());
  eq(noted.hasNote, true, '带备注片段 hasNote=true');
  eq(noted.note, '这里有话说', '备注内容透传');
}

main().then(() => U.finish(), U.guard);
