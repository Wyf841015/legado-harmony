/**
 * @js 解释器 · 词法单测。
 *
 * 词法错误是最难在生产里定位的一类（表现是"规则不生效"而不是报错），
 * 所以这里把容易切错的写法逐个钉住：
 *   ① 正则 vs 除号（`a / b` 与 `x.replace(/a/g,'')` 必须区分）
 *   ② 多字符运算符优先（`>=` 不能被切成 `>` `=`）
 *   ③ 模板串里的 `${}` 嵌套与转义
 *   ④ 字符串里的 \" \\ \u \x 转义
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

const L = loadEts(path.join(ETS, 'rule/js/interp/JsLexer.ets'));
const TT = L.JsTokenType;

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + x : ''}`); }
};
const tok = (src) => L.tokenizeJs(src).filter((t) => t.type !== TT.EOF);
const texts = (src) => tok(src).map((t) => t.text);

console.log('\n== 1. 基本切分 ==');
{
  ok('数字', tok('42')[0].num === 42);
  ok('小数', tok('3.14')[0].num === 3.14);
  ok('指数', tok('1e3')[0].num === 1000, tok('1e3')[0].num);
  ok('负指数', tok('1.5e-2')[0].num === 0.015, tok('1.5e-2')[0].num);
  ok('十六进制', tok('0xff')[0].num === 255);
  ok('二进制', tok('0b1010')[0].num === 10);
  ok('八进制', tok('0o17')[0].num === 15);
  ok('标识符', tok('result')[0].type === TT.IDENT);
  ok('关键字 true', tok('true')[0].type === TT.KEYWORD);
  ok('变量名里的 $', tok('$x')[0].type === TT.IDENT);
  ok('中文标识符可作属性（_ 开头）', tok('_中文')[0].type === TT.IDENT);
}

console.log('\n== 2. 字符串与转义 ==');
{
  ok('单引号', tok("'a b'")[0].text === 'a b');
  ok('双引号', tok('"x"')[0].text === 'x');
  ok('\\n 转义', tok("'a\\nb'")[0].text === 'a\nb');
  ok('\\t 转义', tok("'a\\tb'")[0].text === 'a\tb');
  ok('\\u 转义', tok("'\\u4e2d'")[0].text === '中', tok("'\\u4e2d'")[0].text);
  ok('\\x 转义', tok("'\\x41'")[0].text === 'A');
  ok('引号转义', tok("'it\\'s'")[0].text === "it's", tok("'it\\'s'")[0].text);
  ok('反斜杠转义', tok("'a\\\\b'")[0].text === 'a\\b', tok("'a\\\\b'")[0].text);
  ok('引号内空格保留', tok("'  x  '")[0].text === '  x  ');
}

console.log('\n== 3. 运算符优先级切分 ==');
{
  ok('=== 不被切碎', texts('a===b').join('|') === 'a|===|b', texts('a===b').join('|'));
  ok('!== 不被切碎', texts('a!==b').join('|') === 'a|!==|b');
  ok('>= 不被切碎', texts('a>=b').join('|') === 'a|>=|b');
  ok('=> 箭头', texts('x=>x').join('|') === 'x|=>|x');
  ok('?? 空值合并', texts('a??b').join('|') === 'a|??|b');
  ok('?. 可选链', texts('a?.b').join('|') === 'a|?.|b');
  ok('++ / --', texts('a++').join('|') === 'a|++', texts('a++').join('|'));
  ok('三元 ? :', texts('a?b:c').join('|') === 'a|?|b|:|c');
  ok('...展开', texts('[...a]').join('|') === '[|...|a|]');
}

console.log('\n== 4. 正则 vs 除号 ==');
{
  const t1 = tok("x.replace(/a/g,'')");
  const re = t1.find((t) => t.type === TT.REGEX);
  ok('replace 后的 /a/g 是正则', re !== undefined && re.text === 'a', re && re.text);
  ok('正则 flags 保留', re !== undefined && re.parts[0] === 'g', re && re.parts[0]);

  const t2 = tok('a / b');
  ok('a / b 里没有正则', t2.every((t) => t.type !== TT.REGEX), t2.map((t) => t.text).join('|'));

  const t3 = tok('(1+2)/3');
  ok(') 后的 / 是除号', t3.every((t) => t.type !== TT.REGEX), t3.map((t) => t.text).join('|'));

  const t4 = tok('return /x/');
  ok('return 后的 / 是正则', t4.some((t) => t.type === TT.REGEX));

  const t5 = tok('x.match(/\\d+/)[1]');
  const re2 = t5.find((t) => t.type === TT.REGEX);
  ok('带转义与字符类的正则', re2 !== undefined && re2.text === '\\d+', re2 && re2.text);

  const t6 = tok('/[/]/');
  ok('字符类里的斜杠不算结束', t6.some((t) => t.type === TT.REGEX && t.text === '[/]'),
    t6.map((t) => t.text).join('|'));
}

console.log('\n== 5. 模板串 ==');
{
  const t = tok('`a${x}b`')[0];
  ok('模板串类型', t.type === TT.TEMPLATE);
  ok('分段：文本,代码,文本', t.parts.length === 3, t.parts.length);
  ok('第一段文本 a', t.parts[0] === 'a', t.parts[0]);
  ok('中间是代码 x', t.parts[1] === 'x', t.parts[1]);
  ok('末段文本 b', t.parts[2] === 'b', t.parts[2]);

  const t2 = tok('`${a.b(c)}`')[0];
  ok('代码里带括号', t2.parts[1] === 'a.b(c)', t2.parts[1]);

  const t3 = tok('`无插值`')[0];
  ok('无插值只有一段', t3.parts.length === 1 && t3.parts[0] === '无插值');

  const t4 = tok('`a${x?1:2}b`')[0];
  ok('代码里的三元没被切断', t4.parts[1] === 'x?1:2', t4.parts[1]);

  const t5 = tok('`a\\`b`')[0];
  ok('反引号转义', t5.parts[0] === 'a`b', t5.parts[0]);
}

console.log('\n== 6. 注释与空白 ==');
{
  ok('行注释被跳过', tok('a // x\n b').length === 2, tok('a // x\n b').length);
  ok('块注释被跳过', tok('a /* x */ b').length === 2);
  ok('多行块注释', tok('a /* x\ny */ b').length === 2);
  ok('换行不产生 token', tok('a\n\n\nb').length === 2);
}

console.log('\n== 7. 错误定位 ==');
{
  let err = null;
  try {
    L.tokenizeJs("'未闭合");
  } catch (e) {
    err = e;
  }
  ok('字符串未闭合抛错', err !== null);
  ok('错误消息可读', err && String(err.message).indexOf('未闭合') >= 0, err && err.message);
  ok('describe 带行列号', err && /第 \d+ 行第 \d+ 列/.test(err.describe()), err && err.describe());

  let err2 = null;
  try {
    L.tokenizeJs('a @ b');
  } catch (e) {
    err2 = e;
  }
  ok('非法字符抛错', err2 !== null);
  ok('非法字符消息含该字符', err2 && String(err2.message).indexOf('@') > 0);

  let err3 = null;
  try {
    L.tokenizeJs('`a${x');
  } catch (e) {
    err3 = e;
  }
  ok('模板串未闭合抛错', err3 !== null);
}

console.log('\n== 8. 真实书源 @js 片段 ==');
{
  // 这些是从实际书源规则里摘的典型写法，必须都能切
  const samples = [
    "result.replace(/\\s+/g,'').replace(/&nbsp;/g,' ')",
    "JSON.parse(result).data.list.map(v=>v.id).join(',')",
    "baseUrl + '/api/search?key=' + encodeURIComponent(key) + '&page=' + page",
    "result.match(/chapter\\/(\\d+)/)[1]",
    "java.base64Decode(result)",
    "(function(){var a=result.split('\\n');return a[a.length-1]})()",
    "`https://x.com/${key}/${page}`",
    "result.indexOf('下一页')>-1?'y':'n'",
    "parseInt(result)*2+1"
  ];
  let allOk = true;
  for (const s of samples) {
    try {
      L.tokenizeJs(s);
    } catch (e) {
      allOk = false;
      console.log(`      切分失败: ${s} → ${e.message}`);
    }
  }
  ok('9 个真实片段全部可切分', allOk);
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
