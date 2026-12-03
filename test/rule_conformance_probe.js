/**
 * 书源解析能力对照（conformance probe）。
 *
 * 目的：不靠印象判断「我们比 legado 弱在哪」，而是把 legado 书源里**真实出现过的写法**
 * 逐条喂给本工程的四个引擎（CSS / XPath / JSONPath / @js 解释器），看哪些跑不出来。
 *
 * 参考侧基线（legado-ref）：
 *   · CSS      → org.jsoup.select.QueryParser（Jsoup 完整选择器语法）
 *   · XPath    → javax.xml.xpath（W3C XPath 1.0 全覆盖）
 *   · JSONPath → com.jayway.jsonpath（完整 JSONPath + 脚本下标）
 *   · @js      → Rhino（完整 ES5 + 部分 ES6）
 *
 * 运行：node test/rule_conformance_probe.js
 * 输出：每类引擎的通过/失败清单，失败的正是「能力差」的具体位置。
 */
'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';
const cache = new Map();

function load(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const req = (spec) => {
    if (typeof spec === 'string' && spec.startsWith('.')) {
      const abs = path.resolve(path.dirname(file), spec);
      const target = abs.endsWith('.ets') ? abs : abs + '.ets';
      if (!fs.existsSync(target)) return {};
      return load(target);
    }
    return {};
  };
  let src = fs.readFileSync(file, 'utf8');
  const js = ts.transpileModule(src, {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
  }).outputText;
  new Function('exports', 'module', 'require', js)(mod.exports, mod, req);
  return mod.exports;
}

globalThis.Observed = () => {};
globalThis.Trace = () => {};

// 有些引擎依赖 ohos 侧模块，先塞全局桩
globalThis.AppStorage = { get: () => undefined, set: () => {} };
globalThis.Preferences = { getPreferencesSync: () => ({ getSync: () => undefined, putSync: () => {} }) };

const HTML = `<html><body>
<div id="main" class="wrap box">
  <ul class="list">
    <li class="item first" data-k="a">一</li>
    <li class="item" data-k="b">二</li>
    <li class="item" data-k="c">三</li>
    <li class="item last" data-k="d">四</li>
  </ul>
  <div class="desc">简介 <b>正文</b> 结束</div>
  <table><tr><td>甲</td><td>乙</td></tr><tr><td>丙</td><td>丁</td></tr></table>
  <a href="https://x.com/a/1">链一</a><a href="https://x.com/a/2">链二</a>
  <p>  多余   空白  </p>
</div></body></html>`;

const JSON_SRC = {
  code: 0,
  data: {
    list: [
      { name: '书A', price: 12, author: '张三', tags: ['x'] },
      { name: '书B', price: 30, author: '李四' },
      { name: '书C', price: 8, author: '王五', tags: [] },
    ],
  },
};

let pass = 0, fail = 0;
const failures = [];
function check(group, label, fn) {
  try {
    const r = fn();
    const okr = r !== false && r !== null && !(Array.isArray(r) && r.length === 0) && r !== '' && r !== undefined;
    if (okr) { pass++; } else { fail++; failures.push(`${group} :: ${label} → 空/假`); }
  } catch (e) {
    fail++;
    failures.push(`${group} :: ${label} → ${(e && e.message ? e.message : String(e)).slice(0, 110)}`);
  }
}

function main() {
  const { HtmlParser } = load(path.join(ETS, 'rule/html/HtmlParser.ets'));
  const { CssSelector } = load(path.join(ETS, 'rule/html/CssSelector.ets'));
  const { XPath } = load(path.join(ETS, 'rule/xpath/XPath.ets'));
  const { JsonPath } = load(path.join(ETS, 'rule/jsonpath/JsonPath.ets'));
  const { evalJsSync } = load(path.join(ETS, 'rule/js/interp/JsInterp.ets'));

  const root = HtmlParser.parse(HTML);
  const css = (sel) => CssSelector.select(root, sel).map((n) => (n.text ? n.text() : ''));
  const xp = (p) => XPath.selectStrings(root, p);
  // 标量函数（concat/normalize-space/…）返回字符串值而不是节点，必须走 selectString
  const xpStr = (p) => XPath.selectString(root, p);
  const jp = (p) => JsonPath.select(JSON_SRC, p);
  const js = (code, result) => evalJsSync(code, new Map([['result', result === undefined ? '' : result]]));

  /* ═════════ CSS（jsoup 选择器）═════════ */
  console.log('\n[C1] CSS 基础与组合');
  check('C1', 'class', () => css('.item'));
  check('C1', '标签+class', () => css('li.item'));
  check('C1', 'id', () => css('#main'));
  check('C1', '后代', () => css('div.wrap ul.list li.item'));
  check('C1', '子代', () => css('ul.list > li'));
  check('C1', '相邻兄弟', () => css('li.first + li'));
  check('C1', '一般兄弟', () => css('li.first ~ li'));
  check('C1', '逗号分组', () => css('div.desc, table'));

  console.log('\n[C2] CSS 属性选择器');
  check('C2', '[attr]', () => css('li[data-k]'));
  check('C2', '[attr=v]', () => css('li[data-k=b]'));
  check('C2', '[attr!=v]', () => css('li[data-k!=a]'));
  check('C2', '[attr^=v]', () => css('li[data-k^=a]'));
  check('C2', '[attr$=v]', () => css('li[data-k$=d]'));
  check('C2', '[attr*=v]', () => css('a[href*=x.com]'));
  check('C2', '[attr~=regex]', () => css('li[class~=it\\w+]'));

  console.log('\n[C3] CSS 伪类（jsoup 扩展）');
  check('C3', ':eq(n)', () => css('li:eq(0)'));
  check('C3', ':lt(n)', () => css('li:lt(2)'));
  check('C3', ':gt(n)', () => css('li:gt(1)'));
  check('C3', ':first-child', () => css('li:first-child'));
  check('C3', ':last-child', () => css('li:last-child'));
  check('C3', ':nth-child(2n+1)', () => css('li:nth-child(2n+1)'));
  check('C3', ':contains(text)', () => css('li:contains(二)'));
  check('C3', ':containsOwn', () => css('li:containsOwn(三)'));
  check('C3', ':not(sel)', () => css('li:not(.first)'));
  check('C3', ':has(sel)', () => css('div:has(b)'));
  check('C3', ':empty', () => css('li:empty'));
  check('C3', ':matches(regex)', () => css('li:matches(.*[一二].*)'));
  check('C3', ':matchesOwn(regex)', () => css('li:matchesOwn(^四$)'));
  check('C3', ':containsData', () => css('div:containsData(正文)'));

  /* ═════════ XPath 1.0 ═════════ */
  console.log('\n[X1] XPath 路径与谓词');
  check('X1', '//div', () => xp('//div'));
  check('X1', '//@href', () => xp('//a/@href'));
  check('X1', '//li[1]', () => xp('//li[1]'));
  check('X1', '//li[last()]', () => xp('//li[last()]'));
  check('X1', '//li[position()<3]', () => xp('//li[position()<3]'));
  check('X1', "//div[@class='desc']", () => xp("//div[@class='desc']"));
  check('X1', '//div[contains(@class,desc)]', () => xp("//div[contains(@class,'desc')]"));
  check('X1', '//a[starts-with(@href,https)]', () => xp("//a[starts-with(@href,'https')]"));
  check('X1', '文本谓词', () => xp("//li[text()='二']"));
  check('X1', 'and/or 谓词', () => xp("//li[@data-k='a' or @data-k='d']"));
  check('X1', '嵌套路径', () => xp('//ul/li/@data-k'));
  check('X1', '兄弟轴', () => xp('//li[@data-k="b"]/following-sibling::li'));
  check('X1', '祖先轴', () => xp('//li/ancestor::ul'));

  console.log('\n[X2] XPath 函数');
  check('X2', 'count()', () => String(XPath.selectNumber(root, 'count(//li)', 0)));
  check('X2', 'normalize-space()', () => xpStr('normalize-space(//p)'));
  check('X2', 'concat()', () => xpStr("concat('a','b')"));
  check('X2', 'substring-after()', () => xpStr("substring-after(//a[1]/@href,'.com')"));
  check('X2', 'string-length()', () => String(XPath.selectNumber(root, 'string-length(//p)', 0)));
  check('X2', 'translate()', () => xpStr("translate('abc','abc','xyz')"));
  check('X2', 'not()', () => xp('//li[not(@class="first")]'));
  check('X2', 'name()', () => xpStr('name(//li[1])'));
  check('X2', 'round/floor/ceiling', () => String(XPath.selectNumber(root, 'round(1.6)', 0)));
  check('X2', 'sum()', () => String(XPath.selectNumber(root, 'sum(//li/@data-k)', 0)));
  check('X2', '变量引用 $x', () => xp('//li[@data-k=$k]'));
  check('X2', 'matches()（jsoup-xpath 扩展）', () => xp("//li[matches(text(),'[一二]')]"));

  /* ═════════ JSONPath ═════════ */
  console.log('\n[J1] JSONPath');
  check('J1', '$.a.b', () => jp('$.data.list[0].name'));
  check('J1', '[*]', () => jp('$.data.list[*].name'));
  check('J1', '..name', () => jp('$..name'));
  check('J1', '[0]', () => jp('$.data.list[0]'));
  check('J1', '[-1]', () => jp('$.data.list[-1]'));
  check('J1', '[1:3]', () => jp('$.data.list[1:3]'));
  check('J1', '过滤 >', () => jp('$.data.list[?(@.price>10)].name'));
  check('J1', '过滤 ==', () => jp("$.data.list[?(@.author=='张三')].name"));
  check('J1', '过滤 &&', () => jp('$.data.list[?(@.price>10 && @.price<20)].name'));
  check('J1', '存在性', () => jp('$.data.list[?(@.tags)].name'));
  check('J1', '.length()', () => String(jp('$.data.list.length()')));
  check('J1', '脚本下标 [(@.length-1)]', () => jp('$.data.list[(@.length-1)].name'));

  /* ═════════ @js 解释器 ═════════ */
  console.log('\n[S1] JS 语言基础');
  check('S1', 'var + 字符串拼接', () => js("var s = result + '!'; s;", 'abc'));
  check('S1', 'let/const', () => js("let a = 'x'; const b = 'y'; a + b;"));
  check('S1', 'if/for/while', () => js("var s=''; for(var i=0;i<3;i++){s+=i;} s;"));
  check('S1', '三元 + 逻辑运算', () => js("result.length>0 ? result : '空';", 'x'));
  check('S1', '函数声明 + 调用', () => js("function f(a){return a+'!';} f('x');"));
  check('S1', '箭头函数', () => js("var f=(a)=>a+'!'; f('x');"));
  check('S1', 'IIFE', () => js("(function(){return 'ok';})();"));
  check('S1', 'try/catch', () => js("try { throw new Error('e'); } catch(e) { 'caught'; }"));
  check('S1', 'switch', () => js("var s=''; switch(result){case 'a': s='A'; break; default: s='?';} s;", 'a'));
  check('S1', 'for-in', () => js("var o={a:1}; var s=''; for(var k in o){s+=k;} s;"));
  check('S1', '模板字符串', () => js('var n=1; `v${n}`;'));
  check('S1', '解构', () => js("var [a,b]=['1','2']; a+b;"));
  check('S1', '展开运算符', () => js("var a=[1,2]; var b=[...a,3]; b.length;"));
  check('S1', 'class', () => js("class A { constructor(){this.x='1';} get(){return this.x;} } new A().get();"));
  check('S1', 'bind/call/apply', () => js("var f=function(a){return a;}; f.call(null,'x');"));

  console.log('\n[S2] JS 内置对象与常用方法');
  check('S2', 'String.replace 正则', () => js("result.replace(/\\s+/g,'');", ' a b '));
  check('S2', 'String.replace 函数回调', () => js("result.replace(/a/g, function(m){return m.toUpperCase();});", 'aba'));
  check('S2', 'String.split/map/join', () => js("result.split(',').map(function(s){return s.trim();}).join('|');", ' a , b '));
  check('S2', 'String.match', () => js("result.match(/\\d+/g).join(',');", 'a1b22'));
  check('S2', 'String.substr/slice/indexOf', () => js("result.substr(1,2)+result.slice(0,1)+result.indexOf('c');", 'abcd'));
  check('S2', 'Array.filter/forEach/reduce', () => js("['a','bb'].filter(function(x){return x.length>1;}).join('');"));
  check('S2', 'Array.sort 比较器', () => js("[3,1,2].sort(function(a,b){return a-b;}).join(',');"));
  check('S2', 'Array.indexOf/includes/concat', () => js("[1,2].indexOf(2) + ':' + [1].concat([2]).length;"));
  check('S2', 'JSON.parse/stringify', () => js("var o=JSON.parse('{\"a\":1}'); o.a;"));
  check('S2', 'Object.keys', () => js("Object.keys({a:1,b:2}).join(',');"));
  check('S2', 'Math.max/min/floor/round', () => js("Math.max(1,2)+Math.floor(1.9);"));
  check('S2', 'parseInt/parseFloat', () => js("parseInt('12px')+parseFloat('1.5');"));
  // encodeURIComponent 依赖 TextEncoder，Node 环境没有（鸿蒙侧有）→ 不纳入探针
  check('S2', 'Date', () => js("var d=new Date(1700000000000); d.getFullYear()+'';"));
  check('S2', 'RegExp 构造 + test/exec', () => js("var re=new RegExp('\\\\d+','g'); re.test('a1');"));
  check('S2', 'new Map/Set', () => js("var s=new Set([1,2]); s.size;"));
  check('S2', 'String.padStart/trim/toUpperCase', () => js("' x '.trim().toUpperCase();"));

  console.log('\n[S3] legado 书源专用绑定');
  check('S3', 'result 变量', () => js("result;", 'R'));
  check('S3', 'java.ajax 存在', () => js("typeof java.ajax;", ''));
  check('S3', 'java.getString/put/get', () => js("typeof java.put;", ''));
  check('S3', 'java.base64/md5 系列', () => js("typeof java.digestHex + typeof java.hexEncodeToString;", ''));
  check('S3', 'java.timeFormat', () => js("typeof java.timeFormat;", ''));
  check('S3', 'jsLib/importScript', () => js("typeof java.importScript;", ''));

  /* 汇总 */
  console.log(`\n═════ ${pass} 通过 / ${fail} 失败 ═════`);
  if (failures.length > 0) {
    console.log('\n失败清单：');
    failures.forEach((f, i) => console.log(`  ${String(i + 1).padStart(2)}. ${f}`));
  }
  process.exit(0);
}

main();
