/**
 * CssSelector 语义测试（对照 jsoup 的 Evaluator 家族）。
 *
 * 这个文件存在的原因：CssSelector.ets 有 1200+ 行手写选择器引擎，
 * 长期零测试覆盖 —— `[attr~=regex]` 把正则语义做成整词匹配就是那样漏掉的。
 * 因此这里专门锁「容易漂移的语义」，而不是重复 rule_conformance_test 里的常规选择。
 *
 * 运行：node test/css_selector_semantics_test.js
 */
'use strict';
const U = require('./rule_test_util');
const { loadEts, ok, eq, report } = U;

const { HtmlParser } = loadEts('rule/html/HtmlParser.ets');
const { CssSelector, AttributeSelector, AttributeMatchKind } = loadEts('rule/html/CssSelector.ets');

function parse(html) {
  return HtmlParser.parse('<html><body>' + html + '</body></html>');
}

const TWO_LISTS = '<ul class="a"><li class="x">甲</li><li class="x">乙</li><li class="x">丙</li></ul>'
  + '<ul class="b"><li class="x">丁</li><li class="x">戊</li></ul>';

function main() {
  /* ── :eq / :lt / :gt 是**兄弟下标**，不是结果集下标 ── */
  console.log('\n[1] 下标伪类的语义（jsoup: elementSiblingIndex）');
  {
    const root = parse(TWO_LISTS);
    eq(CssSelector.select(root, 'li:eq(0)').map((n) => n.text()), ['甲', '丁'],
      ':eq(0) = 每个父节点下第一个（两个 ul 各取一个）');
    eq(CssSelector.select(root, 'li:eq(2)').map((n) => n.text()), ['丙'],
      ':eq(2) = 每个父节点下第三个（第二个 ul 不够 3 个）');
    eq(CssSelector.select(root, 'li:lt(2)').map((n) => n.text()), ['甲', '乙', '丁', '戊'],
      ':lt(2) = 每个父节点下前两个');
    eq(CssSelector.select(root, 'li:gt(0)').map((n) => n.text()), ['乙', '丙', '戊'],
      ':gt(0) = 每个父节点下第 2 个起');
  }

  /* ── 属性选择器语义 ── */
  console.log('\n[2] 属性选择器（jsoup AttributeWithValue 家族）');
  {
    const root = parse('<a href="/book/12">甲</a><a href="/news/345">乙</a><a>丙</a>');
    // ~= 是纯正则：反斜杠必须保留
    eq(CssSelector.select(root, 'a[href~=/book/\\d+]').length, 1, '[~=] 正则含 \\d');
    eq(CssSelector.select(root, 'a[href~=\\d+]').length, 2, '[~=] 无锚点 → 子串命中');
    eq(CssSelector.select(root, 'a[href~=^/book/]').length, 1, '[~=] ^ 锚点');
    // 非法正则不炸整条选择器
    eq(CssSelector.select(root, 'a[href~=(unclosed]').length, 0, '[~=] 非法正则不抛错、退化为字面量');
    // != 把缺失属性当 '' 参与比较（jsoup AttributeWithValueNot）
    eq(CssSelector.select(root, 'a[href!=/book/12]').length, 2, '[!=] 缺失属性也算 != 命中');
    eq(CssSelector.select(root, 'a[href*=book]').length, 1, '[*=]');
    eq(CssSelector.select(root, 'a[href^=/news]').length, 1, '[^=]');
    eq(CssSelector.select(root, 'a[href$=345]').length, 1, '[$=]');
    eq(CssSelector.select(root, 'a[href]').length, 2, '[attr] 存在性');
  }

  /* ── 三个文本伪类（本轮新增） ── */
  console.log('\n[3] :matches / :matchesOwn / :containsData');
  {
    const root = parse('<div class="d">外层<b>内层</b>尾巴</div><div class="e">只有文字</div>'
      + '<script>var s = "脚本数据";</script><style>.a{color:red}</style>');
    const texts = (sel) => CssSelector.select(root, sel).map((n) => n.tagName);
    eq(texts('div:matches(内层)').length, 1, ':matches 看子孙文本');
    eq(texts('div:matchesOwn(尾巴)').length, 1, ':matchesOwn 看直接文本');
    eq(texts('div:matchesOwn(内层)').length, 0, ':matchesOwn 不看 <b> 里的文本');
    eq(texts('div:matches(^外层.*尾巴$)').length, 1, ':matches 正则可锚定');
    // jsoup 的 :containsData 用 element.data()，能命中 script/style 内容
    eq(texts('script:containsData(脚本数据)').length, 1, ':containsData 命中 script 数据');
    eq(texts('style:containsData(color)').length, 1, ':containsData 命中 style 数据');
    eq(texts('div:containsData(脚本数据)').length, 0, ':containsData 不跨元素');
    // 非法正则降级为字面量包含（宁可多匹配也不让整条规则失效）
    eq(texts('div:matches(a{2,1})').length, 0, ':matches 非法正则不抛错、降级字面量');
    eq(texts('div:matchesOwn(只有文字)').length, 1, ':matchesOwn 字面量仍可用');
  }

  /* ── 组合与结构 ── */
  console.log('\n[4] 组合符与结构伪类');
  {
    const root = parse('<div id="p"><span class="s1">1</span><span class="s2">2</span>'
      + '<em><span class="s3">3</span></em></div>');
    eq(CssSelector.select(root, 'div > span').length, 2, '子代 >');
    eq(CssSelector.select(root, 'div span').length, 3, '后代空格');
    eq(CssSelector.select(root, 'span.s1 + span').map((n) => n.text()), ['2'], '相邻兄弟 +');
    // s3 在 <em> 里，不是 s1 的兄弟 → 只有 s2
    eq(CssSelector.select(root, 'span.s1 ~ span').length, 1, '一般兄弟 ~（只算同父级）');
    eq(CssSelector.select(root, 'div:has(> em)').length, 1, ':has 相对选择器只在本子树内');
    eq(CssSelector.select(root, 'span:not(.s1)').length, 2, ':not');
    eq(CssSelector.select(root, ':root').length, 1, ':root');
    eq(CssSelector.select(root, '*|span').length, 3, '*|E 命名空间前缀（等价 span）');
  }

  /* ── 编译缓存不改变结果 ── */
  console.log('\n[5] 编译缓存');
  {
    const root = parse(TWO_LISTS);
    const a = CssSelector.select(root, 'ul.a > li.x').length;
    const b = CssSelector.select(root, 'ul.a > li.x').length;
    eq(b, a, '同一选择器第二次结果一致');
    eq(a, 3, '结果正确');
    CssSelector.clearCache();
    eq(CssSelector.select(root, 'ul.a > li.x').length, 3, '清缓存后结果不变');
  }

  /* ── 非法选择器要显式报错，不能静默返回空 ── */
  console.log('\n[6] 非法选择器');
  {
    const root = parse(TWO_LISTS);
    const throws = (sel) => {
      try {
        CssSelector.select(root, sel);
        return false;
      } catch (e) {
        return true;
      }
    };
    ok(throws('li['), '未闭合的属性选择器抛错');
    ok(throws('li:unknownpseudo'), '未知伪类抛错');
    ok(throws(':contains'), ':contains 缺参数抛错');
    ok(!throws('li'), '合法选择器不抛错');
  }

  /* ── AttributeSelector 直接构造（供上层复用时的契约） ── */
  console.log('\n[7] AttributeSelector 契约');
  {
    const root = parse('<a href="/book/12">甲</a>');
    const node = CssSelector.select(root, 'a')[0];
    ok(new AttributeSelector('href', '/book/\\d+', AttributeMatchKind.REGEX).matches(node),
      'REGEX 分支按正则匹配');
    ok(!new AttributeSelector('href', '^/news', AttributeMatchKind.REGEX).matches(node),
      'REGEX 锚定不命中');
    ok(new AttributeSelector('href', 'book', AttributeMatchKind.CONTAINS).matches(node),
      'CONTAINS 子串');
  }

  /* ── 第二波：对照 jsoup 1.16 补齐的伪类 ── */
  console.log('\n[8] jsoup 1.16 对齐的伪类');
  {
    const root = parse('<ul id="u"><li class="a">甲</li><li class="a b">乙</li><li class="c">丙</li></ul>'
      + '<div id="d1"><span>s1</span><span class="x">s2</span></div>');
    eq(CssSelector.select(root, 'li:is(.c)').map((n) => n.text()), ['丙'], ':is(单个)');
    eq(CssSelector.select(root, 'li:is(.b, .c)').map((n) => n.text()), ['乙', '丙'],
      ':is(选择器列表) 命中任一');
    eq(CssSelector.select(root, ':is(ul, #d1) > span').length, 2, ':is 挂在组合符前');
    eq(CssSelector.select(root, 'li:nth-last-of-type(1)').map((n) => n.text()), ['丙'],
      ':nth-last-of-type(1)');
    eq(CssSelector.select(root, 'li:nth-last-of-type(odd)').map((n) => n.text()), ['甲', '丙'],
      ':nth-last-of-type(odd)');
    eq(CssSelector.select(root, 'li:nth-last-of-type(2)').map((n) => n.text()), ['乙'],
      ':nth-last-of-type(2)');
  }
  {
    // Whole* 系列与普通版的唯一差别：不折叠空白
    const spaced = parse('<p>甲   乙</p><p>丙 丁</p>');
    eq(CssSelector.select(spaced, 'p:containsWholeText(甲   乙)').length, 1,
      ':containsWholeText 保留原始空白（三空格能匹配）');
    // 注意：这里是**有意放宽**的差异 —— 我们把 :contains 的参数也折叠空白，
    // 所以 `甲   乙` 也能匹配到 text() 已折叠成 `甲 乙` 的元素。
    // jsoup 只折叠元素文本、不折叠参数（同样写法在 jsoup 里匹配不到）。
    // 书源规则里的空白往往是随手打的，放宽比严格更实用，故保留并显式登记。
    eq(CssSelector.select(spaced, 'p:contains(甲   乙)').length, 1,
      ':contains 参数也折叠空白（有意放宽，jsoup 为 0）');
    eq(CssSelector.select(spaced, 'p:matchesWholeText(^甲   乙$)').length, 1,
      ':matchesWholeText 不折叠空白');
    eq(CssSelector.select(spaced, 'p:containsWholeOwnText(甲   乙)').length, 1,
      ':containsWholeOwnText');
    eq(CssSelector.select(spaced, 'p:matchesWholeOwnText(^丙 丁$)').length, 1,
      ':matchesWholeOwnText');
  }
  {
    // jsoup 里**没有**的伪类必须继续抛错：实现了反而会让书源行为跟 legado 分叉
    const root = parse('<a href="/x">a</a><input type="checkbox" checked>');
    ['a:parent', 'a:header', 'a:text', 'input:checked', 'a:link'].forEach((bad) => {
      let threw = false;
      try {
        CssSelector.select(root, bad);
      } catch (e) {
        threw = true;
      }
      ok(threw, 'jsoup 也没有的伪类应继续抛错: ' + bad);
    });
  }

  report('CssSelector 语义');
}

main();
