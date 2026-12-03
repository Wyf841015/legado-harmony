/**
 * 书源解析能力探针 · 第二轮（2026-12-03 续）
 *
 * 第一轮覆盖的是「四种取值引擎的表达式写法」。这一轮换维度，专打第一轮没碰的：
 *   ① AnalyzeUrl —— 每个书源必走，URL 规则里的变量/模板/选项后缀
 *   ② nextTocUrl —— 目录分页，`{{page}}` / @js 返回数组
 *   ③ JS 作用域变量 —— 规则里能直接引用的外部变量
 *   ④ CSS 伪类族（逐个试，看谁抛「不支持」）
 *   ⑤ XPath 函数族
 *   ⑥ JSONPath 函数族 / 过滤器运算符
 *   ⑦ JS 内置对象族
 *
 * 只打印实测值，不做断言 —— 结论人工判断，再决定哪些升格成测试。
 *
 * 运行：node test/rule_capability_probe2.js
 */
'use strict';
const U = require('./rule_test_util');
const { loadEts } = U;

const { AnalyzeRule } = loadEts('rule/engine/AnalyzeRule.ets');
const { AnalyzeUrl } = loadEts('rule/engine/AnalyzeUrl.ets');
const { SyncJsEvaluator } = loadEts('rule/js/JsEvaluatorAdapter.ets');
const { CssSelector } = loadEts('rule/html/CssSelector.ets');
const { HtmlParser } = loadEts('rule/html/HtmlParser.ets');
const { XPath } = loadEts('rule/xpath/XPath.ets');
const { JsonPath } = loadEts('rule/jsonpath/JsonPath.ets');

const evaluator = new SyncJsEvaluator(false);

const HTML = '<html><body>'
  + '<ul id="u"><li class="a">甲</li><li class="a b">乙</li><li class="c">丙</li></ul>'
  + '<div id="d1"><span>s1</span><span class="x">s2</span></div>'
  + '<p>段一</p><p>段二</p>'
  + '<div class="data">脚本数据</div>'
  + '</body></html>';

let pass = 0;
let fail = 0;
const missing = [];

function show(label, fn) {
  let out;
  try {
    out = fn();
    if (out === undefined) {
      out = 'undefined';
    }
  } catch (e) {
    out = '✗ ' + (e && e.message ? e.message.slice(0, 68) : String(e));
  }
  const bad = typeof out === 'string' && out.indexOf('✗') === 0;
  if (bad) {
    fail++;
    missing.push(label + '  →  ' + out);
  } else {
    pass++;
  }
  console.log('  ' + (bad ? '✗' : '·') + ' ' + label.padEnd(50) + ' ' + out);
}

const root = () => HtmlParser.parse(HTML);

/* ═══════════ ① AnalyzeUrl ═══════════ */
console.log('\n[1] AnalyzeUrl（URL 规则）');

function urlRule(ruleStr, extra) {
  const params = Object.assign({
    baseUrl: 'https://site.com',
    key: '关键词',
    page: 2,
    jsEvaluator: evaluator,
  }, extra || {});
  const u = new AnalyzeUrl(ruleStr, params);
  u.parse();
  return u.getRequestUrl();
}

show('变量 {{key}}', () => urlRule('https://site.com/s?q={{key}}'));
show('变量 {{page}}', () => urlRule('https://site.com/list/{{page}}.html'));
show('变量 {{java.encodeURI(key)}}', () => urlRule('https://x.com/s?q={{java.encodeURI(key)}}'));
show('相对路径 /s?q=1', () => urlRule('/s?q=1'));
show('相对路径 s?q=1（测试：relKey?）', () => urlRule('s?q=1'));
show('协议相对 //cdn.com/a', () => urlRule('//cdn.com/a'));
show('URL 里带 <js>', () => urlRule('https://x.com/<js>"s?q="+key</js>'));
show('URL 里带 @js:', () => urlRule('https://x.com/@js:"s?q="+key'));
show('关键词自动编码', () => urlRule('https://x.com/s?q={{key}}', { key: '中文 词&x=1' }));
show('选项后缀 ,{method:POST}', () => {
  const u = new AnalyzeUrl('https://x.com/api,{"method":"POST","body":"a=1"}',
    { baseUrl: 'https://x.com', key: 'k', page: 1, jsEvaluator: evaluator });
  u.parse();
  return u.getRequestUrl() + ' | method=' + u.method + ' | body=' + u.body;
});
show('选项里 header/webView', () => {
  const u = new AnalyzeUrl('https://x.com/a,{"headers":{"UA":"x"},"webView":true}',
    { baseUrl: 'https://x.com', key: 'k', page: 1, jsEvaluator: evaluator });
  u.parse();
  return 'useWebView=' + u.useWebView + ' headers=' + JSON.stringify(u.headers);
});
show('URL 编码已是编码串不二次编码', () => urlRule('https://x.com/s?q=%E4%B8%AD%E6%96%87'));
show('splitOption 拆选项', () => JSON.stringify(AnalyzeUrl.splitOption('https://a.com/1,{"method":"POST"}')));

/* ═══════════ ② JS 作用域变量 ═══════════ */
console.log('\n[2] JS 规则里可直接引用的变量');

function jsExpr(code) {
  const b = new Map();
  b.set('result', '正文');
  b.set('baseUrl', 'https://site.com');
  b.set('title', '书名');
  b.set('src', 'https://site.com');
  b.set('key', '关键词');
  b.set('page', '2');
  b.set('book', '{"name":"书A","author":"作者A"}');
  b.set('chapter', '{"title":"第一章","index":0}');
  b.set('source', '{"bookSourceName":"源A"}');
  b.set('cookie', 'k=v');
  b.set('cache', '{"get":1}');
  return String(evaluator.evalJs(code, b));
}

show('result', () => jsExpr('String(result)'));
show('baseUrl', () => jsExpr('String(baseUrl)'));
show('title', () => jsExpr('String(title)'));
show('src', () => jsExpr('String(src)'));
show('key', () => jsExpr('String(key)'));
show('page', () => jsExpr('String(page)'));
show('book（对象取属性）', () => jsExpr('String(book.name)'));
show('chapter（对象取属性）', () => jsExpr('String(chapter.title)'));
show('source（对象取属性）', () => jsExpr('String(source.bookSourceName)'));
show('cookie', () => jsExpr('String(cookie)'));
show('cache', () => jsExpr('typeof cache'));

/* ═══════════ ③ CSS 伪类族 ═══════════ */
console.log('\n[3] CSS 伪类 / 选择器族（★ = jsoup 1.16 有；末尾 5 个是 jsoup 也没有的对照组）');

function css(sel) {
  const r = CssSelector.select(root(), sel);
  return r.length + ' 个' + (r.length > 0 && r.length <= 3
    ? ' [' + r.map((e) => e.text()).join(',') + ']' : '');
}

[
  'li:first-child', 'li:last-child', 'li:nth-child(2)', 'li:nth-child(2n)',
  'li:nth-child(odd)', 'li:nth-last-child(1)', 'li:first-of-type', 'li:last-of-type',
  'li:nth-of-type(2)', 'li:nth-last-of-type(1)', 'li:only-child', 'li:only-of-type',
  'li:eq(1)', 'li:gt(0)', 'li:lt(2)', 'div:has(span)', 'div:has(> span.x)',
  'li:not(.a)', 'li:is(.a, .c)', 'li:matches(^[甲乙]$)', 'li:matchesOwn(^甲$)',
  'li:contains(甲)', 'li:containsOwn(乙)', 'div:containsData(脚本数据)',
  'p:containsWholeText(段一)', 'p:matchesWholeText(^段一$)',
  'ul > li', 'li + li', 'li ~ li', '#u li.c', '[class^=a]', '[class$=b]',
  '[class*=b]', '[class~=b]', '[class|=a]', 'li:empty', ':root', 'li:parent',
  'li:header', 'li:text', 'input:checked', 'a:link',
].forEach((sel) => show(sel, () => css(sel)));

/* ═══════════ ④ XPath 函数族 ═══════════ */
console.log('\n[4] XPath 函数 / 轴');

function xp(expr) {
  // XPath 结果可能是标量（count/string-length/…）。selectStrings 只认节点串，
  // 标量一律给空数组 —— 必须用 evaluate() 的 kind 才能看出标量对不对。
  const v = XPath.evaluate(root(), expr);
  const K = { 0: 'nodes', 1: 'str', 2: 'num', 3: 'bool' };
  const kind = K[v.kind] || String(v.kind);
  if (kind === 'nodes') {
    const list = XPath.selectStrings(root(), expr);
    return list.length + ' 个' + (list.length > 0 && list.length <= 3 ? ' [' + list.join(',') + ']' : '');
  }
  if (kind === 'num') {
    return 'num ' + v.num;
  }
  if (kind === 'str') {
    return 'str "' + v.text + '"';
  }
  return 'bool ' + v.flag;
}

[
  'count(//li)', 'string-length(//p[1])', 'normalize-space(//p[1])',
  'contains(//li[1], "甲")', 'starts-with(//li[1], "甲")',
  'concat(//li[1], "-", //li[2])', 'substring(//p[1], 2)',
  'substring-before(//p[1], "一")', 'substring-after(//p[1], "段")',
  'translate(//li[1], "甲", "X")', 'sum(//li/@data-n)', 'number(//li/@data-n)',
  'floor(1.7)', 'ceiling(1.2)', 'round(1.5)', 'boolean(//li)', 'not(//nonexist)',
  'name(//li[1])', 'local-name(//li[1])', 'last()', 'position()',
  '//li[position()=2]', '//li[last()]', '//li[1]/following-sibling::li',
  '//li[3]/preceding-sibling::li[1]', '//li/ancestor::ul', '//li/self::li',
  '//@class', '//text()', '//li/@*', '//li[contains(@class,"b")]',
  '//*[local-name()="li"]', '(//li)[2]', '//li[not(@class="c")]',
].forEach((e) => show(e, () => xp(e)));

/* ═══════════ ⑤ JSONPath 函数族 ═══════════ */
console.log('\n[5] JSONPath 函数 / 运算符');

const J = {
  store: {
    book: [
      { title: 'A', price: 10, tags: ['x', 'y'], isbn: '111' },
      { title: 'B', price: 20, tags: [], isbn: '222' },
      { title: 'C', price: 30, isbn: '333' },
    ],
    nums: [1, 2, 3, 4, 5],
  },
  code: 0,
};

function jp(p) {
  const r = JsonPath.select(J, p);
  return JSON.stringify(r).slice(0, 72);
}

[
  '$.store.book.length()', '$.store.book[*].price.max()', '$.store.book[*].price.min()',
  '$.store.book[*].price.avg()', '$.store.nums.sum()', '$.store.book[0].keys()',
  '$.store.book.first()', '$.store.book.last()', '$.store.book[*].tags.length()',
  '$.store.book[*].tags.flatten?', '$.store.nums[(@.length-1)]',
  '$.store.book[?(@.price>15)]', '$.store.book[?(@.tags)]',
  '$.store.book[?(@.title=="A" && @.price==10)]',
  '$.store.book[?(@.price>=20 || @.price<15)]',
  '$.store.book[?(@.title=~/^[AB]$/)]',
  '$.store.book[?(@.isbn in ["111","333"])]',
  '$.store.book[?(@.isbn nin ["111"])]',
  '$.store.book[?(@.tags subsetof ["x","y","z"])]',
  '$.store.book[?(@.tags anyof ["x","z"])]',
  '$.store.book[?(@.tags noneof ["z"])]',
  '$.store.book[?(@.tags size 0)]', '$.store.book[?(@.tags empty false)]',
  '$.store.nums[0:3]', '$.store.nums[::2]', '$.store.nums[-2:]',
  '$..title', '$..*', '$.store.book[*]["title","price"]',
  '$.store.book[*].title.index(1)', '$.store.book.min()',
].forEach((p) => show(p, () => jp(p)));

/* ═══════════ ⑥ JS 内置对象族 ═══════════ */
console.log('\n[6] JS 内置对象 / 语法族');

function jsCode(code) {
  return String(evaluator.evalJs(code, new Map([['result', 'a,b,c']])));
}

[
  'JSON.stringify({a:1})', 'JSON.parse(\'{"a":1}\').a+" "',
  'Object.assign({},{a:1}).a+" "', 'Object.entries({a:1})[0][0]+" "',
  'Object.fromEntries([["a",1]]).a+" "', 'Object.keys({a:1,b:2}).length+" "',
  'Array.from("abc").join("-")+" "', 'Array.of(1,2).length+" "',
  '[1,[2,3]].flat().join("-")+" "', '[1,2].flatMap(x=>[x,x]).length+" "',
  '[1,2,3].at(-1)+" "', 'result.split(",").at(-1)',
  '"5".padStart(3,"0")', '"abc".at(-1)',
  'new Date(0).getTime()+" "', 'new Date(1700000000000).getFullYear()+" "',
  'Math.max(...[3,9,2])+" "', 'Math.round(1.5)+" "',
  '(()=>{try{throw new Error("x")}catch(e){return "caught:"+e.message}finally{}})()',
  '(()=>{let s="";for(const k in {a:1})s+=k;return s})()',
  '(()=>{let s="";for(const v of [1,2])s+=v;return s})()',
  '(()=>{const o={get x(){return 42}};return o.x+" "})()',
  '(()=>{class A{constructor(){this.n=1}};class B extends A{m(){return this.n+1}};return new B().m()+" "})()',
  'typeof undefined', 'typeof null', '"a" in {a:1}', '[] instanceof Array',
  '(()=>{let x={a:1};delete x.a;return JSON.stringify(x)})()',
  'String.raw`a\\nb`',
  '`${1+1}${"x"}`',
  '[...new Set([1,1,2])].length+" "',
  'Object.is(NaN,NaN)', 'Number("1.5")+" "',
  'decodeURIComponent(encodeURIComponent("中文"))',
  '(()=>{ let i=0; outer: for(;i<3;i++){ for(;;){ break outer } } return i+"" })()',
  '/(?<y>\\d{4})/.exec("2026").groups.y',
  'JSON.stringify(Object.defineProperty({}, "x", {value:1, enumerable:true}))',
].forEach((c) => show(c.length > 46 ? c.slice(0, 46) + '…' : c, () => jsCode(c)));

/* ═══════════ 汇总 ═══════════ */
console.log('\n' + '═'.repeat(70));
console.log(`探针(二)：${pass} 可跑 / ${fail} 报错`);
if (missing.length > 0) {
  console.log('\n报错清单：');
  missing.forEach((m, i) => console.log('  ' + (i + 1) + '. ' + m));
}
console.log('═'.repeat(70));
