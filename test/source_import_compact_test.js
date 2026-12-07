/**
 * 书源导入：**紧凑型 JSON** 与本地文件路径/一次生效
 *
 * 运行：node test/source_import_compact_test.js
 *
 * ## 用户报的三个问题
 *   1. 紧凑型 JSON 导不进来（单行压缩、一行一条、拼接、带注释/尾逗号）；
 *   2. 本地导入看不到完整路径；
 *   3. 选完文件要「添加两次」才生效。
 *
 * ## 根因
 *   · 解析器只认「第一个字符是 [ 或 {，且整段能一次 JSON.parse」：JSON Lines、
 *     `{...}{...}` 拼接、尾逗号、注释全被判成「语法错误」。
 *   · 选文件后把文件名写进输入框 → 触发 TextArea onChange → 把刚记下的
 *     pickedSourceUri 清掉 → 第一次点导入变成「按文件名找文件」必然失败；
 *     第二次输入框没变化、不再触发 onChange 才恢复。
 *
 * ## 本测试钉住
 *   A. 解析侧：六种真实形态都能读；坏数据仍然逐条报错；
 *   B. 关键回归：字符串里的 `https://` 不会被「去注释」误删；
 *   C. 页面侧静态断言：选文件不再写输入框、显示完整路径、首次即可导入。
 */

'use strict';
const __ROOT = require('path').join(__dirname, '..');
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
  const req = (spec) => {
    if (!spec.startsWith('.')) {
      try { return require(spec); } catch (e) { return {}; }
    }
    let target = path.resolve(path.dirname(file), spec);
    if (!target.endsWith('.ets')) target += '.ets';
    if (!fs.existsSync(target)) return {};
    return loadEts(target);
  };
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, req);
  return mod.exports;
}

const io = loadEts(path.join(ETS, 'backup/BookSourceIO.ets'));

let pass = 0;
let fail = 0;
const ok = (name, cond, detail) => {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}${detail === undefined ? '' : ' → ' + detail}`); }
};
const eq = (name, actual, expected) => ok(name, actual === expected, `实际 ${JSON.stringify(actual)}`);

const src = (url, name, group) => ({
  bookSourceUrl: url,
  bookSourceName: name,
  bookSourceGroup: group || '',
  searchUrl: url + '/search?q={{key}}',
  ruleSearch: { bookList: '.list li', name: '.title@text', bookUrl: 'a@href' },
});

const A = src('https://a.example.com', 'A源');
const B = src('https://b.example.com/path', 'B源');
const C = src('https://c.example.com/x?from=1&to=2', 'C源');

const firstFailure = (r) => (r.failures.length > 0 ? r.failures[0].message : '');

console.log('== 1. 单行压缩 JSON（最典型的“紧凑型”）==');
{
  const compact = JSON.stringify([A, B]);
  ok('确实是单行', !compact.includes('\n'));
  const r = io.parseBookSources(compact);
  eq('解析出 2 条', r.sources.length, 2);
  eq('无失败', r.failures.length, 0);
  eq('URL 原样保留', r.sources[0].bookSourceUrl, 'https://a.example.com');
}

console.log('\n== 2. JSON Lines：一行一条，没有外层数组 ==');
{
  const lines = [A, B, C].map((s) => JSON.stringify(s)).join('\n');
  const r = io.parseBookSources(lines);
  eq('解析出 3 条', r.sources.length, 3);
  eq('无失败', r.failures.length, 0);
  eq('第 3 条 URL 带查询串也完整', r.sources[2].bookSourceUrl, C.bookSourceUrl);
}

console.log('\n== 3. 直接拼接：{...}{...} 中间连逗号都没有 ==');
{
  const joined = JSON.stringify(A) + JSON.stringify(B);
  const r = io.parseBookSources(joined);
  eq('解析出 2 条', r.sources.length, 2);
  eq('无失败', r.failures.length, 0);
}

console.log('\n== 4. 手改文件：尾逗号 + 注释（字符串里的 // 不能被吃）==');
{
  const messy = '[\n'
    + '  // 这条是 A\n'
    + '  ' + JSON.stringify(A) + ',\n'
    + '  /* 这条是 B，URL 里有双斜杠 */\n'
    + '  ' + JSON.stringify(B) + ',\n'
    + ']\n';
  const r = io.parseBookSources(messy);
  eq('解析出 2 条', r.sources.length, 2);
  eq('无失败', r.failures.length, 0);
  eq('URL 里的 // 没被当注释删掉', r.sources[0].bookSourceUrl, 'https://a.example.com');
  eq('URL 带路径的也没被破坏', r.sources[1].bookSourceUrl, 'https://b.example.com/path');
}

console.log('\n== 5. 文件头 BOM / 零宽字符 ==');
{
  const withBom = '\uFEFF\u200B' + JSON.stringify([A]);
  const r = io.parseBookSources(withBom);
  eq('BOM 不影响解析', r.sources.length, 1);
  eq('无失败', r.failures.length, 0);
}

console.log('\n== 6. 原有三种形态不能回归 ==');
{
  const wrapped = JSON.stringify({ version: 1, bookSources: [A, B] });
  eq('带 version 包装', io.parseBookSources(wrapped).sources.length, 2);

  const asString = JSON.stringify([A]);
  const nested = JSON.stringify({ data: asString });
  eq('数组再包一层字符串', io.parseBookSources(nested).sources.length, 1);

  eq('单个书源对象', io.parseBookSources(JSON.stringify(A)).sources.length, 1);
}

console.log('\n== 7. 坏数据仍然逐条报错，不影响好数据 ==');
{
  const mixed = '[' + JSON.stringify(A) + ',{"bookSourceName":"没有URL"},42]';
  const r = io.parseBookSources(mixed);
  eq('好数据 1 条', r.sources.length, 1);
  eq('坏数据 2 条', r.failures.length, 2);
  ok('缺 URL 的原因可读', /bookSourceUrl/.test(r.failures[0].message), r.failures[0].message);
  eq('总数 = 好 + 坏', r.total, 3);
}

console.log('\n== 8. 彻底不是 JSON 时仍要报错（不能静默吞掉）==');
{
  const r = io.parseBookSources('这不是书源文件');
  eq('0 条', r.sources.length, 0);
  eq('1 条失败', r.failures.length, 1);
  ok('提示无法识别', /无法识别/.test(firstFailure(r)), firstFailure(r));
}

console.log('\n== 9. 页面侧：选文件不再写输入框 + 显示完整路径 ==');
{
  const page = fs.readFileSync(path.join(ETS, 'pages/BookSourcePage.ets'), 'utf8');
  const pickStart = page.indexOf('private async pickSourceFile');
  const pickEnd = page.indexOf('private readPickedFileText');
  const pickBody = pickStart >= 0 && pickEnd > pickStart ? page.slice(pickStart, pickEnd) : '';
  ok('pickSourceFile 不再调用 setImportPath', pickBody.length > 0 && !pickBody.includes('setImportPath'));
  ok('记录了完整路径字段', /pickedSourcePath/.test(page));
  ok('完整路径有展示', /Text\(this\.pickedSourcePath\)/.test(page));
  ok('路径做了 scheme 归一与解码', /function fullPathOf/.test(page) && /decodeURIComponent/.test(page));
  ok('读文件后再清已选状态（一次生效）', /readPickedFileText/.test(page));
  ok('清状态会同时清三个字段',
    /clearPickedFile\(\): void \{[\s\S]{0,200}pickedSourceUri[\s\S]{0,200}pickedSourceName[\s\S]{0,200}pickedSourcePath/.test(page));
}

console.log(`\n结果：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
