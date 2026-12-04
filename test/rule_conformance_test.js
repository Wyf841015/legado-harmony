/**
 * 书源解析能力对照回归（由 test/rule_conformance_probe.js 升格而来）。
 *
 * 与探针的区别：探针只打印、这个**断言**。跑法一样，但它会在 CI/本地失败退出，
 * 而且「确实还没实现」的能力登记在 EXPECTED_UNSUPPORTED 里 —— 显式登记，
 * 不静默放过：哪天实现了，测试会要求把该条从清单里删掉。
 *
 * 参考侧基线（legado-ref 依赖的成熟引擎）：
 *   CSS=Jsoup  ·  XPath=javax.xml.xpath + jsoup-xpath  ·  JSONPath=jayway  ·  @js=Rhino
 *
 * 运行：node test/rule_conformance_test.js
 */
'use strict';
const U = require('./rule_test_util');
const { loadEts, ok, eq, report, FIXTURE_JSON, htmlRoot } = U;

const { HtmlParser } = loadEts('rule/html/HtmlParser.ets');
const { CssSelector } = loadEts('rule/html/CssSelector.ets');
const { XPath } = loadEts('rule/xpath/XPath.ets');
const { JsonPath } = loadEts('rule/jsonpath/JsonPath.ets');
const { evalJsSync } = loadEts('rule/js/interp/JsInterp.ets');

/** 确实还没实现的能力：显式登记（实现了就把条目删掉） */
const EXPECTED_UNSUPPORTED = [
  'XPath $变量引用（jsoup-xpath 支持，我们未实现；书源里极少出现）',
];

const root = htmlRoot();
const css = (sel) => CssSelector.select(root, sel);
const xp = (p) => XPath.selectStrings(root, p);
const xpStr = (p) => XPath.selectString(root, p);
const xpNum = (p) => XPath.selectNumber(root, p, 0);
const jp = (p) => JsonPath.select(FIXTURE_JSON, p);
const js = (code, result) => evalJsSync(code, new Map([['result', result === undefined ? '' : result]]));
/** 额外绑定（book/chapter/source 是对象绑定，需各自传 JSON 文本） */
const jsB = (code, extra) => evalJsSync(code, new Map(Object.entries(extra)));

function main() {
  /* ═════════ CSS（jsoup 选择器）═════════ */
  console.log('\n[C] CSS 选择器');
  eq(css('.item').length, 4, 'C .class');
  eq(css('li.item').length, 4, 'C 标签+class');
  eq(css('#main').length, 1, 'C #id');
  eq(css('div.wrap ul.list li.item').length, 4, 'C 后代');
  eq(css('ul.list > li').length, 4, 'C 子代');
  eq(css('li.first + li').length, 1, 'C 相邻兄弟');
  eq(css('li.first ~ li').length, 3, 'C 一般兄弟');
  eq(css('div.desc, table').length, 2, 'C 逗号分组');

  eq(css('li[data-k]').length, 4, 'C [attr]');
  eq(css('li[data-k=b]').length, 1, 'C [attr=v]');
  eq(css('li[data-k!=a]').length, 3, 'C [attr!=v]');
  eq(css('li[data-k^=a]').length, 1, 'C [attr^=v]');
  eq(css('li[data-k$=d]').length, 1, 'C [attr$=v]');
  eq(css('a[href*=book]').length, 2, 'C [attr*=v]');
  // jsoup 的 ~= 是**纯正则**：`it\w+` 必须命中 class="item"
  eq(css('li[class~=it\\w+]').length, 4, 'C [attr~=regex] 正则语义');
  eq(css('li[class~=^item$]').length, 2, 'C [attr~=regex] 锚定');

  eq(css('li:eq(0)').length, 1, 'C :eq(n)');
  eq(css('li:lt(2)').length, 2, 'C :lt(n)');
  eq(css('li:gt(1)').length, 2, 'C :gt(n)');
  eq(css('li:first-child').length, 1, 'C :first-child');
  eq(css('li:last-child').length, 1, 'C :last-child');
  eq(css('li:nth-child(2n+1)').length, 2, 'C :nth-child(2n+1)');
  eq(css('li:contains(二)').length, 1, 'C :contains');
  eq(css('li:containsOwn(二)').length, 1, 'C :containsOwn');
  eq(css('li:not(.first)').length, 3, 'C :not');
  eq(css('div:has(b)').length, 2, 'C :has');
  eq(css('li:empty').length, 1, 'C :empty');
  // 本轮补齐的三个 jsoup 伪类
  eq(css('li:matches(.*[一二].*)').length, 2, 'C :matches(regex)');
  eq(css('li:matchesOwn(^二$)').length, 1, 'C :matchesOwn 只看直接文本(「副」在 <b> 里不算)');
  eq(css('li:matchesOwn(二)').length, 1, 'C :matchesOwn 命中直接文本');
  eq(css('script:containsData(脚本数据)').length, 1, 'C :containsData');

  /* ═════════ XPath 1.0 ═════════ */
  console.log('\n[X] XPath');
  eq(xp('//li').length, 4, 'X //li');
  eq(xp('//a/@href').length, 2, 'X //a/@href');
  // //li[1] = descendant-or-self::node()/child::li[1] → 每个父节点下第一个 li；本夹具只有 ul 有 li → 1 个
  eq(xp('//li[1]').length, 1, 'X //li[1] 每父节点独立编号');
  eq(xp('//li[last()]').length, 1, 'X //li[last()] 同样按父节点算');
  eq(xp('//li[position()<3]').length, 2, 'X //li[position()<3]');
  eq(xp("//div[contains(@class,'desc')]").length, 1, 'X contains(@class)');
  eq(xp("//a[starts-with(@href,'https')]").length, 2, 'X starts-with(@href)');
  eq(xp("//li[text()='三']").length, 1, 'X text() 谓词');
  eq(xp("//li[@data-k='a' or @data-k='d']").length, 2, 'X or 谓词');
  eq(xp('//ul/li/@data-k').length, 4, 'X 嵌套路径属性');
  eq(xp('//li[@data-k="b"]/following-sibling::li').length, 2, 'X following-sibling 轴');
  eq(xp('//li/ancestor::ul').length, 1, 'X ancestor 轴（节点集去重）');
  eq(xpStr('(//li)[1]'), '一', 'X 括号位次 (//li)[1]');
  eq(xpStr('//li[2]/text()'), '二', 'X //li[2]/text()');

  eq(xpNum('count(//li)'), 4, 'X count()');
  eq(xpStr('normalize-space(//p)'), '多余 空白', 'X normalize-space()');
  eq(xpStr("concat('a','b')"), 'ab', 'X concat()');
  eq(xpStr("substring-after(//a[1]/@href,'.com')"), '/book/12', 'X substring-after()');
  eq(xpNum('string-length(//p)'), 5, 'X string-length()（text() 已折叠空白）');
  eq(xpStr("translate('abc','abc','xyz')"), 'xyz', 'X translate()');
  // 注意：XPath 的 @class="first" 是**整串相等**，class="item first" 不匹配 → not() 全通过
  eq(xp('//li[@class="item first"]').length, 1, 'X @class 属性是整串相等');
  eq(xp('//li[not(@class="first")]').length, 4, 'X not()（无人 class 恰为 first）');
  eq(xp('//li[contains(@class,"first")]').length, 1, 'X contains(@class) 才是分词包含');
  eq(xpStr('name(//li[1])'), 'li', 'X name()');
  eq(xpNum('round(1.6)'), 2, 'X round()');
  eq(xp("//li[matches(text(),'[一二]')]").length, 2, 'X matches() 扩展');

  /* ═════════ JSONPath ═════════ */
  console.log('\n[J] JSONPath');
  eq(jp('$.data.list[0].name'), ['书A'], 'J $.a.b');
  eq(jp('$.data.list[*].name'), ['书A', '书B', '书C'], 'J [*]');
  eq(jp('$..name').length, 3, 'J ..name');
  eq(jp('$.data.list[-1].name'), ['书C'], 'J [-1]');
  eq(jp('$.data.list[1:3].name'), ['书B', '书C'], 'J [1:3]');
  eq(jp('$.data.list[?(@.price>10)].name'), ['书A', '书B'], 'J 过滤 >');
  eq(jp("$.data.list[?(@.author=='张三')].name"), ['书A'], 'J 过滤 ==');
  eq(jp('$.data.list[?(@.price>10 && @.price<20)].name'), ['书A'], 'J 过滤 &&');
  eq(jp('$.data.list[?(@.tags)].name'), ['书A', '书C'], 'J 存在性');
  eq(jp('$.data.list.length()'), [3], 'J length()');
  eq(jp('$.data.list[(@.length-1)].name'), ['书C'], 'J 脚本下标 [(@.length-1)]');
  eq(jp('$.data.list[(@.length*1-1)].name'), ['书C'], 'J 脚本下标 任意表达式');

  /* ═════════ @js 解释器 ═════════ */
  console.log('\n[S] @js 解释器');
  eq(js("var s = result + '!'; s;", 'abc'), 'abc!', 'S var + 拼接');
  eq(js("let a = 'x'; const b = 'y'; a + b;"), 'xy', 'S let/const');
  eq(js("var s=''; for(var i=0;i<3;i++){s+=i;} s;"), '012', 'S for 循环');
  eq(js("function f(a){return a+'!';} f('x');"), 'x!', 'S 函数声明');
  eq(js("var f=(a)=>a+'!'; f('x');"), 'x!', 'S 箭头函数');
  eq(js("(function(){return 'ok';})();"), 'ok', 'S IIFE');
  eq(js("try { throw new Error('e'); } catch(e) { 'caught'; }"), 'caught', 'S try/catch');
  eq(js("var s=''; switch(result){case 'a': s='A'; break; default: s='?';} s;", 'a'), 'A', 'S switch');
  eq(js("var o={a:1}; var s=''; for(var k in o){s+=k;} s;"), 'a', 'S for-in');
  eq(js('var n=1; `v${n}`;'), 'v1', 'S 模板字符串');
  eq(js("var [a,b]=['1','2']; a+b;"), '12', 'S 解构');
  eq(js("var a=[1,2]; var b=[...a,3]; b.length;"), '3', 'S 展开运算符');
  eq(js("class A { constructor(){this.x='1';} get(){return this.x;} } new A().get();"), '1', 'S class');
  eq(js("var f=function(a){return a;}; f.call(null,'x');"), 'x', 'S call');

  eq(js("result.replace(/\\s+/g,'');", ' a b '), 'ab', 'S replace 正则');
  eq(js("result.replace(/a/g, function(m){return m.toUpperCase();});", 'aba'), 'AbA', 'S replace 回调');
  eq(js("result.replace(/(\\d+)/,'[$1]');", 'abc123'), 'abc[123]', 'S replace $1 反向引用');
  // 命名捕获组 + 回调（ES2018）：回调最后多一个 groups 对象，原来字符串化会抛
  eq(js("result.replace(/(?<n>\\d+)/, function(m, num){return '['+num+']';});", 'abc123'),
    'abc[123]', 'S 命名组 replace 回调');
  eq(js("result.replace(/(?<n>\\d+)/, function(m, p1, off, str, g){return g.n;});", 'abc123'),
    'abc123', 'S 回调可取 groups 对象');
  eq(js("result.split(',').map(function(s){return s.trim();}).join('|');", ' a , b '), 'a|b', 'S split/map/join');
  eq(js("result.match(/\\d+/g).join(',');", 'a1b22'), '1,22', 'S match');
  eq(js("['a','bb'].filter(function(x){return x.length>1;}).join('');"), 'bb', 'S filter');
  eq(js("[3,1,2].sort(function(a,b){return a-b;}).join(',');"), '1,2,3', 'S sort 比较器');
  eq(js("var o=JSON.parse('{\"a\":1}'); o.a;"), '1', 'S JSON.parse');
  eq(js("Object.keys({a:1,b:2}).join(',');"), 'a,b', 'S Object.keys');
  eq(js("Math.max(1,2)+Math.floor(1.9);"), '3', 'S Math');
  eq(js("parseInt('12px')+parseFloat('1.5');"), '13.5', 'S parseInt/parseFloat');
  eq(js("var re=new RegExp('\\\\d+','g'); re.test('a1');"), 'true', 'S RegExp 构造');
  eq(js("' x '.trim().toUpperCase();"), 'X', 'S trim/toUpperCase');
  eq(js("(255).toString(16);"), 'ff', 'S toString(radix)');
  eq(js("(1.2345).toFixed(2);"), '1.23', 'S toFixed');
  eq(js("var o={a:{b:1}}; o?.a?.b+'';"), '1', 'S 可选链');
  eq(js('null ?? "d";'), 'd', 'S 空值合并');

  eq(js('typeof java.ajax;'), 'function', 'S java.ajax 在');
  eq(js('typeof java.put;'), 'function', 'S java.put 在');
  eq(js('typeof java.timeFormat;'), 'function', 'S java.timeFormat 在');

  /* ═════════ 已知未支持（显式登记） ═════════ */
  console.log('\n[E] 已知未支持项');
  const varResult = xp('//li[@data-k=$k]');
  ok(varResult.length === 0, 'E XPath $变量 仍未支持（登记在 EXPECTED_UNSUPPORTED）',
    '若已支持请删除该登记');
  console.log('   已登记未支持：' + EXPECTED_UNSUPPORTED.join('；'));

  /* ── 第二轮补齐的 JS 能力（含两条原本「静默给错值」的） ── */
  console.log('\n[+] 第二轮补齐：Object/Array 静态方法 + instanceof + delete');
  eq(js('Object.fromEntries([["a",1]]).a', undefined), '1', 'Object.fromEntries');
  eq(js('Array.of(1,2).length', undefined), '2', 'Array.of');
  eq(js('[1,2].flatMap(x=>[x,x]).length', undefined), '4', 'Array.prototype.flatMap 展开一层');
  eq(js('Object.is(NaN,NaN)', undefined), 'true', 'Object.is(NaN,NaN) 为真');
  eq(js('Object.is(0,-0)', undefined), 'false', 'Object.is(0,-0) 为假');
  // 下面两条曾经是「占位实现」：不报错，但结果永远是 false / 永远不删
  eq(js('[] instanceof Array', undefined), 'true', 'instanceof Array');
  eq(js('({}) instanceof Object', undefined), 'true', 'instanceof Object');
  eq(js('"a" instanceof Array', undefined), 'false', 'instanceof 类型不符为假');
  eq(js('(()=>{let x={a:1};delete x.a;return JSON.stringify(x)})()', undefined), '{}',
    'delete 真的删掉对象键');
  eq(js('(()=>{let a=[1,2];delete a[0];return a.length+":"+typeof a[0]})()', undefined),
    '2:undefined', 'delete 数组项留洞（长度不变）');

  /* ── Java/Kotlin 集合风格：书源把 result 当 ArrayList/Map 用的写法 ──
     真实书源里大量出现 `list.size()` / `list.get(i)` / `map.size()`，
     原先只有 `.length`，会直接抛「不支持的方法调用」。 */
  console.log('\n[+] Java 集合风格方法（size / get / isEmpty / toArray）');
  eq(js('[1,2,3].size()', undefined), '3', 'array.size()');
  eq(js('[1,2,3].get(1)', undefined), '2', 'array.get(i)');
  eq(js('[1,2,3].get(9)', undefined), '', 'array.get 越界返回 undefined');
  eq(js('[].isEmpty()', undefined), 'true', 'array.isEmpty() 空');
  eq(js('[1].isEmpty()', undefined), 'false', 'array.isEmpty() 非空');
  eq(js('[1,2].toArray().join("-")', undefined), '1-2', 'array.toArray()');
  eq(js('"ab".toArray().join("_")', undefined), 'a_b', 'string.toArray() 拆字符');
  eq(js('new Set([1,2,3]).size()', undefined), '3', 'Set.size() 可当方法调');
  eq(js('new Set([1,2,3]).size', undefined), '3', 'Set.size 也可当属性读');
  eq(js('({a:1,b:2}).size()', undefined), '2', '普通对象 size() 退化为键数');
  // source/book/chapter 的 getVariable：三个对象都要有（原来只有 source 挂了这个方法）
  const OBJ_BIND = {
    source: '{"bookSourceName":"测试源","bookSourceUrl":"https://x.test"}',
    book: '{"name":"剑来","author":"烽火戏诸侯"}',
    chapter: '{"title":"第1章","index":0}',
  };
  eq(jsB('typeof source.getVariable', OBJ_BIND), 'function', 'source.getVariable 存在');
  eq(jsB('typeof book.getVariable', OBJ_BIND), 'function', 'book.getVariable 存在');
  eq(jsB('typeof chapter.getVariable', OBJ_BIND), 'function', 'chapter.getVariable 存在');
  // 共享变量表里没有时回退到对象自身字段
  eq(jsB('book.getVariable("name")', OBJ_BIND), '剑来', 'book.getVariable 回退到 book.name');
  eq(jsB('chapter.getVariable("title")', OBJ_BIND), '第1章', 'chapter.getVariable 回退到 chapter.title');

  report('书源解析能力对照');
}

main();
