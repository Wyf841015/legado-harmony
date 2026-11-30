/**
 * @js 解释器 · 端到端求值单测（lexer → parser → interp 全链）。
 *
 * 断言的都是**书源里真会写的写法**，重点是那些「写错不报错、只是算错」的语义：
 *   ① `1 + '2'` 是 '12'，但 `1 - '2'` 是 -1（只有加法看类型）
 *   ② `null == undefined` 为真，`null == 0` 为假
 *   ③ `[]` 是 truthy（空数组不代表假）
 *   ④ 数组的 push/sort/reverse 原地改，之后继续用它
 *   ⑤ 字符串 replace 只换第一个，replaceAll 全换
 *   ⑥ 内置 java.md5Encode / base64Decode 要能同步拿到值
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8').replace(/^\s*@\w+(\([^)]*\))?\s*$/gm, '');
  return ts.transpileModule(src, {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
  }).outputText;
}

// utils/Codec 依赖 @kit.ArkTS / cryptoFramework，测试里给最小等价实现
const codecStub = {
  exports: {
    Codec: {
      md5(text) {
        const crypto = require('crypto');
        return crypto.createHash('md5').update(text, 'utf8').digest('hex');
      },
      md5_16(text) {
        const crypto = require('crypto');
        const full = crypto.createHash('md5').update(text, 'utf8').digest('hex');
        return full.substring(8, 24);
      },
      base64Encode(text) {
        return Buffer.from(text, 'utf8').toString('base64');
      },
      base64Decode(text) {
        try {
          return Buffer.from(text, 'base64').toString('utf8');
        } catch (e) {
          return '';
        }
      },
      encodeUriComponent(text) {
        return encodeURIComponent(text);
      },
      utf8Bytes(text) {
        return new Uint8Array(Buffer.from(text, 'utf8'));
      },
    },
  },
};

const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, (spec) => {
    if (!spec.startsWith('.')) return {};
    let p = path.resolve(path.dirname(file), spec);
    if (!p.endsWith('.ets')) p += '.ets';
    if (!fs.existsSync(p)) return {};
    return loadEts(p);
  });
  return mod.exports;
}

cache.set(path.join(ETS, 'utils/Codec.ets'), codecStub);
const I = loadEts(path.join(ETS, 'rule/js/interp/JsInterp.ets'));

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + x : ''}`); }
};
/** 跑脚本（可带绑定） */
const run = (src, bindings) => I.evalJsSync(src, new Map(Object.entries(bindings || {})));
/** 跑并期望值 */
const eq = (name, src, expected, bindings) => {
  let actual;
  try {
    actual = run(src, bindings);
  } catch (e) {
    ok(name, false, `抛错 ${e.message}`);
    return;
  }
  ok(name, actual === expected, JSON.stringify(actual));
};

console.log('\n== 1. 字面量与运算 ==');
{
  eq('算术优先级', '1 + 2 * 3', '7');
  eq('括号', '(1 + 2) * 3', '9');
  eq('减法链', '10 - 3 - 2', '5');
  eq('幂运算右结合', '2 ** 3', '8');
  eq('取模', '7 % 3', '1');
  eq('除法', '7 / 2', '3.5');
  eq('整除显示', '6 / 2', '3');
  eq('负号', '-5 + 2', '-3');
  eq('位运算', '5 & 3', '1');
  eq('位移', '1 << 3', '8');
}

console.log('\n== 2. 类型转换（最容易算错的地方）==');
{
  eq('字符串 + 数字 = 拼接', "1 + '2'", '12');
  eq('数字 + 字符串 = 拼接', "'2' + 1", '21');
  eq('字符串 - 数字 = 数值', "1 - '2'", '-1');
  eq('字符串 * 数字', "'3' * 2", '6');
  eq('true + 1', 'true + 1', '2');
  eq('null + 1', 'null + 1', '1');
  eq('空串 + 数字', "'' + 5", '5');
  eq('数组 + 字符串', "[1,2] + 'x'", '1,2x');
  eq('单元素数组 * 2', '[5] * 2', '10');
  eq("一元 + 作用于非数字 = NaN", "+'abc'", 'NaN');
  eq('Number(空串) = 0', "Number('')", '0');
  eq('Number(空格串) = 0', "Number('  ')", '0');
  eq('Number(12abc) = NaN', "Number('12abc')", 'NaN');
  eq('parseInt 遇非数字停', "parseInt('12abc')", '12');
  eq('parseInt 十六进制', "parseInt('0xff')", '255');
  eq('parseFloat', "parseFloat('3.14xyz')", '3.14');
}

console.log('\n== 3. 比较与相等 ==');
{
  eq('=== 不做转换', "'1' === 1", 'false');
  eq('== 做转换', "'1' == 1", 'true');
  eq('null == undefined', 'null == undefined', 'true');
  eq('null == 0（必须为假）', 'null == 0', 'false');
  eq('null === undefined', 'null === undefined', 'false');
  eq('字符串比较', "'a' < 'b'", 'true');
  eq('数字比较', '2 >= 2', 'true');
  eq('NaN 比较恒假', 'NaN > 0', 'false');
}

console.log('\n== 4. 逻辑与三元 ==');
{
  eq('&& 短路返回左值', "0 && 'x'", '0');
  eq('&& 通过返回右值', "'a' && 'b'", 'b');
  eq('|| 短路返回左值', "'a' || 'b'", 'a');
  eq('|| 落到右值', "'' || 'b'", 'b');
  eq('?? 左值为 null', 'null ?? 5', '5');
  eq('?? 左值为 0（不替换）', '0 ?? 5', '0');
  eq('三元真分支', "1 ? 'y' : 'n'", 'y');
  eq('三元假分支', "0 ? 'y' : 'n'", 'n');
  eq('空数组是 truthy', "[] ? 'y' : 'n'", 'y');
  eq('空对象是 truthy', "({}) ? 'y' : 'n'", 'y');
  eq('非 0 数字 truthy', "0.1 ? 'y' : 'n'", 'y');
}

console.log('\n== 5. 变量与语句 ==');
{
  eq('var 声明', 'var a = 1; a + 1', '2');
  eq('let 声明', 'let b = 2; b * 3', '6');
  eq('const 声明', 'const c = 5; c', '5');
  eq('多变量声明', 'var a = 1, b = 2; a + b', '3');
  eq('重新赋值', 'var a = 1; a = 9; a', '9');
  eq('复合赋值 +', "var s = 'a'; s += 'b'; s", 'ab');
  eq('复合赋值 *=', 'var n = 2; n *= 3; n', '6');
  eq('自增', 'var i = 1; i++; i', '2');
  eq('前缀自增返回值', 'var i = 1; ++i', '2');
  eq('后缀自增返回值', 'var i = 1; i++', '1');
  eq('if 分支', "if (1 > 0) { 'yes' } else { 'no' }", 'yes');
  eq('if else 分支', "if (0) { 'yes' } else { 'no' }", 'no');
  eq('for 累加', 'var s = 0; for (var i = 0; i < 5; i++) { s += i; } s', '10');
  eq('while', 'var n = 0; while (n < 3) { n++; } n', '3');
  eq('break', 'var s = 0; for (var i = 0; i < 10; i++) { if (i === 3) { break; } s += i; } s', '3');
  eq('continue', 'var s = 0; for (var i = 0; i < 5; i++) { if (i === 2) { continue; } s += i; } s', '8');
  eq('for-of 遍历数组', 'var s = ""; for (var x of [1,2,3]) { s += x; } s', '123');
  eq('try/catch 捕获', "var r = ''; try { throw 'boom'; } catch (e) { r = e; } r", 'boom');
}

console.log('\n== 6. 字符串方法 ==');
{
  eq('replace 只换第一个', "var s='a-b-c'; s.replace('-', '+')", 'a+b-c');
  eq('replaceAll 全换', "var s='a-b-c'; s.replaceAll('-', '+')", 'a+b+c');
  eq('replace 正则全局', "var s='a1b2'; s.replace(/\\d/g, '#')", 'a#b#');
  eq('replace $1 捕获组', "var s='id=42'; s.replace(/id=(\\d+)/, '$1')", '42');
  eq('replace 回调', "var s='a1b'; s.replace(/\\d/g, (m) => '<' + m + '>')", 'a<1>b');
  eq('split', "var s='a,b,c'; s.split(',').length", '3');
  eq('split 空串', "var s='abc'; s.split('').join('-')", 'a-b-c');
  eq('trim', "'  x  '.trim()", 'x');
  eq('substring', "'abcdef'.substring(1, 3)", 'bc');
  eq('slice 负下标', "'abcdef'.slice(-2)", 'ef');
  eq('indexOf', "'hello'.indexOf('l')", '2');
  eq('includes', "'hello'.includes('ell')", 'true');
  eq('startsWith', "'hello'.startsWith('he')", 'true');
  eq('toUpperCase', "'ab'.toUpperCase()", 'AB');
  eq('repeat', "'ab'.repeat(3)", 'ababab');
  eq('padStart', "'5'.padStart(3, '0')", '005');
  eq('charAt', "'abc'.charAt(1)", 'b');
  eq('length 属性', "'abc'.length", '3');
  eq('下标取字符', "'abc'[1]", 'b');
  eq('match 取分组', "var m = 'k=9'.match(/k=(\\d+)/); m[1]", '9');
  eq('match 无匹配为 null', "'abc'.match(/\\d/) === null", 'true');
  eq('search', "'abc9'.search(/\\d/)", '3');
  eq('字符串拼接链', "'a' + '-' + 'b'", 'a-b');
}

console.log('\n== 7. 数组方法 ==');
{
  eq('join', "[1,2,3].join('-')", '1-2-3');
  eq('length', '[1,2,3].length', '3');
  eq('map', '[1,2,3].map(x => x * 2).join(",")', '2,4,6');
  eq('filter', '[1,2,3,4].filter(x => x % 2 === 0).join(",")', '2,4');
  eq('reduce', '[1,2,3].reduce((a, b) => a + b, 0)', '6');
  eq('reduce 无初值', '[1,2,3].reduce((a, b) => a + b)', '6');
  eq('find', "[1,2,3].find(x => x > 1)", '2');
  eq('findIndex', "[1,2,3].findIndex(x => x > 1)", '1');
  eq('some', '[1,2].some(x => x > 1)', 'true');
  eq('every', '[1,2].every(x => x > 0)', 'true');
  eq('slice', '[1,2,3,4].slice(1, 3).join(",")', '2,3');
  eq('concat', '[1].concat([2,3]).length', '3');
  eq('indexOf', "[1,2,3].indexOf(2)", '1');
  eq('includes', '[1,2].includes(2)', 'true');
  eq('push 原地并返回长度', 'var a = [1]; a.push(2); a.length', '2');
  eq('push 之后元素在', 'var a = [1]; a.push(2); a[1]', '2');
  eq('pop', 'var a = [1,2]; a.pop(); a.length', '1');
  eq('sort 原地', 'var a = [3,1,2]; a.sort(); a.join("")', '123');
  eq('sort 比较函数', 'var a = [10,9,1]; a.sort((x,y) => x-y); a[0]', '1');
  eq('reverse 原地', 'var a = [1,2]; a.reverse(); a[0]', '2');
  eq('嵌套回调', '[[1,2],[3]].map(g => g.map(x => x * 2).join("")).join("|")', '24|6');
  eq('flat', '[[1],[2,[3]]].flat(2).join("")', '123');
}

console.log('\n== 8. 对象与 JSON ==');
{
  eq('对象字面量取值', "var o = {a: 1}; o.a", '1');
  eq('对象下标取值', "var o = {a: 1}; o['a']", '1');
  eq('对象嵌套', "var o = {a: {b: 2}}; o.a.b", '2');
  eq('JSON.parse 取字段', "var j = JSON.parse('{\"d\":{\"x\":7}}'); j.d.x", '7');
  eq('JSON.parse 数组', "JSON.parse('[1,2,3]').length", '3');
  eq('JSON.stringify 对象', "JSON.stringify({a:1})", '{"a":1}');
  eq('JSON.stringify 数组', "JSON.stringify([1,'a'])", '[1,"a"]');
  eq('JSON 往返', "JSON.parse(JSON.stringify({k: 'v'})).k", 'v');
  eq('Object.keys', "Object.keys({a:1,b:2}).join(',')", 'a,b');
  eq('Array.isArray', 'Array.isArray([])', 'true');
}

console.log('\n== 9. 绑定变量（书源上下文）==');
{
  eq('result 绑定', 'result', 'abc', { result: 'abc' });
  eq('result 方法调用', 'result.trim()', 'x', { result: '  x  ' });
  eq('baseUrl 拼接', "baseUrl + '/api'", 'https://a.com/api', { baseUrl: 'https://a.com' });
  eq('key 参与拼接', "'/search?q=' + key", '/search?q=小说', { key: '小说' });
  eq('page 是数字（可运算）', 'page + 1', '3', { page: '2' });
  eq('title 绑定', 'title', '第一章', { title: '第一章' });
  eq('多变量组合',
    "result.replace(/\\s+/g, '').length", '4', { result: 'a b\nc d' });
}

console.log('\n== 10. 模板串与函数 ==');
{
  eq('模板串', '`a${1 + 1}b`', 'a2b');
  eq('模板串多段', '`${1}${2}${3}`', '123');
  eq('模板串带变量', '`v=${x}`', 'v=9', { x: '9' });
  eq('函数声明与调用', 'function f(a) { return a * 2; } f(3)', '6');
  eq('函数默认返回 undefined', 'function f() {} f()', '');
  eq('箭头函数块体', 'var f = (a) => { return a + 1; }; f(1)', '2');
  eq('IIFE', "(function(){ var a = 1; return a + 1; })()", '2');
  eq('闭包', 'function make(n) { return (x) => x + n; } make(10)(5)', '15');
  eq('递归', 'function fib(n) { return n < 2 ? n : fib(n-1) + fib(n-2); } fib(7)', '13');
}

console.log('\n== 11. java 内置桥 ==');
{
  eq('java.md5Encode', "java.md5Encode('abc')", '900150983cd24fb0d6963f7d28e17f72');
  eq('java.md5Encode16', "java.md5Encode16('abc')", '3cd24fb0d6963f7d');
  eq('java.base64Encode', "java.base64Encode('legado')", 'bGVnYWRv');
  eq('java.base64Decode', "java.base64Decode('bGVnYWRv')", 'legado');
  eq('encodeURIComponent 内置', "encodeURIComponent('中')", '%E4%B8%AD');
  eq('decodeURIComponent 内置', "decodeURIComponent('%E4%B8%AD')", '中');
  eq('Math.floor', 'Math.floor(3.7)', '3');
  eq('Math.max', 'Math.max(1, 9, 3)', '9');
  eq('Math.min', 'Math.min(1, 9, 3)', '1');
  eq('Math.abs', 'Math.abs(-2)', '2');
}

console.log('\n== 12. 真实书源片段 ==');
{
  eq('去空白', "result.replace(/\\s+/g, '')", 'abc', { result: ' a b c ' });
  eq('去 nbsp', "result.replace(/&nbsp;/g, ' ').trim()", 'x y', { result: '&nbsp;x&nbsp;y&nbsp;' });
  eq('取 id', "result.match(/chapter\\/(\\d+)/)[1]", '889', { result: '/book/chapter/889.html' });
  eq('JSON 取列表',
    "JSON.parse(result).data.list.map(v => v.id).join(',')", '1,2',
    { result: '{"data":{"list":[{"id":1},{"id":2}]}}' });
  eq('拼搜索地址',
    "baseUrl + '/search?key=' + encodeURIComponent(key) + '&page=' + page", 
    'https://a.com/search?key=%E4%B8%AD&page=2',
    { baseUrl: 'https://a.com', key: '中', page: '2' });
  eq('多行取最后一行',
    "(function(){ var a = result.split('\\n'); return a[a.length-1]; })()", 'third',
    { result: 'first\nsecond\nthird' });
  eq('含下一页判断',
    "result.indexOf('下一页') > -1 ? 'y' : 'n'", 'y', { result: '有下一页' });
  eq('base64 解码后取标题',
    "java.base64Decode(result)", '<h1>x</h1>', { result: 'PGgxPng8L2gxPg==' });
}

console.log('\n== 13. 错误与防护 ==');
{
  let err = null;
  try {
    run('var a = ;');
  } catch (e) {
    err = e;
  }
  ok('语法错误抛错', err !== null);
  ok('语法错误可读', err && String(err.message).indexOf('语法') >= 0 || (err && err.name === 'JsSyntaxError'),
    err && err.name);

  let err2 = null;
  try {
    run('while (true) {}');
  } catch (e) {
    err2 = e;
  }
  ok('死循环被上限拦住', err2 !== null);
  ok('死循环错误说明原因', err2 && String(err2.message).indexOf('循环') >= 0, err2 && err2.message);

  let err3 = null;
  try {
    run('result.noSuchMethod()', { result: 'x' });
  } catch (e) {
    err3 = e;
  }
  ok('未知方法抛错（不静默给空）', err3 !== null);
  ok('未知方法错误含方法名', err3 && String(err3.message).indexOf('noSuchMethod') >= 0,
    err3 && err3.message);

  let err4 = null;
  try {
    run('function f(n) { return f(n+1); } f(0)');
  } catch (e) {
    err4 = e;
  }
  ok('递归深度被拦住', err4 !== null);
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
