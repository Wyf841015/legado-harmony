/**
 * XPath 语义测试（对照 W3C XPath 1.0 + jsoup-xpath 扩展）。
 *
 * 重点锁两类东西：
 *   ① 位置语义 —— `//li[1]` 是「每个父节点下第一个」，不是「结果集第一个」；
 *      书源靠这个语义取「每章的第一段」之类，弄错就是错内容而不是空内容。
 *   ② 取值语义 —— 属性节点 / text() / node() 三种结果的区别，以及标量函数的返回类型。
 *
 * 运行：node test/xpath_semantics_test.js
 */
'use strict';
const U = require('./rule_test_util');
const { loadEts, ok, eq, report } = U;

const { HtmlParser } = loadEts('rule/html/HtmlParser.ets');
const { XPath } = loadEts('rule/xpath/XPath.ets');

function parse(html) {
  return HtmlParser.parse('<html><body>' + html + '</body></html>');
}

const TWO_LISTS = '<ul><li>A</li><li>B</li><li>C</li></ul><ul><li>D</li><li>E</li></ul>';

function main() {
  /* ── ① 位置语义 ── */
  console.log('\n[1] 位置与上下文');
  {
    const root = parse(TWO_LISTS);
    eq(XPath.selectStrings(root, '//li[1]'), ['A', 'D'], '//li[1] = 每个父节点下第一个');
    eq(XPath.selectStrings(root, '//li[last()]'), ['C', 'E'], '//li[last()] = 每个父节点下最后一个');
    eq(XPath.selectStrings(root, '//li[position()=2]'), ['B', 'E'], 'position() 按父节点编号');
    eq(XPath.selectStrings(root, '(//li)[1]'), ['A'], '括号把结果集当整体 → 全局第一个');
    eq(XPath.selectStrings(root, '(//li)[last()]'), ['E'], '括号 + last() = 全局最后一个');
    eq(XPath.selectStrings(root, '//ul[2]/li[1]'), ['D'], '//ul[2] 再取第一个');
  }

  /* ── ② 取值语义 ── */
  console.log('\n[2] 属性 / text() / node()');
  {
    const root = parse('<div id="d"><p>前<b>粗</b>后</p><a href="/x">链</a><!--注释--></div>');
    eq(XPath.selectStrings(root, '//a/@href'), ['/x'], '属性节点取字符串');
    eq(XPath.selectStrings(root, '//p/text()'), ['前', '后'], 'text() 只取直接文本节点');
    eq(XPath.selectStrings(root, '//p/node()'), ['前', '粗', '后'], 'node() 含元素子节点');
    eq(XPath.selectString(root, '//p'), '前粗后', '元素取字符串 = 折叠后的全文本');
    eq(XPath.selectStrings(root, '//div/comment()').length, 1, 'comment() 可取注释');
    eq(XPath.selectStrings(root, '//div/@*').length, 1, '@* 取全部属性');
  }

  /* ── ③ 标量函数返回类型 ── */
  console.log('\n[3] 标量函数');
  {
    const root = parse(TWO_LISTS);
    eq(XPath.selectNumber(root, 'count(//li)', 0), 5, 'count() 返回数字');
    eq(XPath.selectString(root, 'count(//li)'), '5', 'count() 转字符串');
    eq(XPath.selectNumber(root, 'count(//nope)', -1), 0, 'count() 空节点集 = 0');
    eq(XPath.selectNumber(root, 'string-length("abc")', -1), 3, 'string-length 字面量');
    eq(XPath.selectString(root, 'concat("a", 1, "b")'), 'a1b', 'concat 混合类型');
    eq(XPath.selectString(root, 'substring("12345", 2, 3)'), '234', 'substring 起始 1 基');
    eq(XPath.selectString(root, 'substring-before("a/b", "/")'), 'a', 'substring-before');
    eq(XPath.selectString(root, 'substring-after("a/b", "/")'), 'b', 'substring-after');
    eq(XPath.selectString(root, 'normalize-space("  a   b  ")'), 'a b', 'normalize-space 折叠');
    eq(XPath.selectString(root, 'translate("abc", "ab", "xy")'), 'xyc', 'translate');
    eq(XPath.selectNumber(root, 'round(2.5)', -1), 3, 'round 四舍五入');
    eq(XPath.selectNumber(root, 'floor(2.9)', -1), 2, 'floor');
    eq(XPath.selectNumber(root, 'ceiling(2.1)', -1), 3, 'ceiling');
    eq(XPath.selectString(root, 'true()'), 'true', 'true()');
    eq(XPath.selectString(root, 'boolean(//li)'), 'true', 'boolean()');
    eq(XPath.selectNumber(root, 'number("12")', -1), 12, 'number()');
  }

  /* ── ④ 轴 ── */
  console.log('\n[4] 轴');
  {
    const root = parse('<div><p>1</p><p>2</p><p>3</p><span><p>4</p></span></div>');
    eq(XPath.selectStrings(root, '//p[2]/following-sibling::p'), ['3'], 'following-sibling');
    // preceding-sibling 是反向轴：按规范从近到远返回（不是文档序）
    eq(XPath.selectStrings(root, '//p[3]/preceding-sibling::p'), ['2', '1'], 'preceding-sibling（反向轴）');
    eq(XPath.selectStrings(root, '//p[1]/parent::div').length, 1, 'parent');
    // //p[4] 是「每个父节点下第 4 个 p」→ 本夹具没有第 4 个，故用 //p[1]
    eq(XPath.selectStrings(root, '//p[1]/ancestor::div').length, 1, 'ancestor（节点集去重）');
    eq(XPath.selectStrings(root, '//div/descendant::p').length, 4, 'descendant');
    eq(XPath.selectStrings(root, '//span/descendant-or-self::*').length, 2, 'descendant-or-self');
  }

  /* ── ⑤ 编译缓存与非法路径 ── */
  console.log('\n[5] 缓存与错误处理');
  {
    const root = parse(TWO_LISTS);
    eq(XPath.selectStrings(root, '//li[1]'), ['A', 'D'], '首次');
    eq(XPath.selectStrings(root, '//li[1]'), ['A', 'D'], '命中编译缓存后结果一致');
    eq(XPath.validate('//li[1]'), '', '合法路径 validate 返回空串');
    ok(XPath.validate('//').length > 0, '非法路径 validate 有说明');
    eq(XPath.selectStrings(root, '//').length, 0, '非法路径求值返回空、不抛错');
  }

  /* ── ⑥ legado 常用形态 ── */
  console.log('\n[6] legado 书源常见形态');
  {
    const root = parse('<div class="book"><a href="/b/1">书名</a><span>作者</span></div>');
    eq(XPath.selectStrings(root, '//div[@class="book"]/a/@href'), ['/b/1'], '取链接');
    eq(XPath.selectStrings(root, '//div[@class="book"]/a/text()'), ['书名'], '取书名');
    eq(XPath.selectStrings(root, '//div[contains(@class,"book")]/span/text()'), ['作者'], 'contains 分词');
    eq(XPath.selectString(root, 'string(//div/@class)'), 'book', 'string() 取属性');
  }

  report('XPath 语义');
}

main();
