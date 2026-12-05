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
const I = loadEts(path.join(ETS, 'rule/js/interp/JsInterp.ets'));/**
 * 多书站推荐解析器单测：用真实首页 HTML 验证四个源。
 * 复用 js_interp_test.js 的 JsInterp 加载器（前 78 行）。
 */
const P = loadEts(path.join(ETS, 'core/qqrecommend/MultiSourceParser.ets'));
const F = path.join(__dirname, 'fixtures/') + '/';
let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log('  ✓ ' + n); }
  else { fail++; console.log('  ✗ ' + n + (x !== undefined ? ' → ' + x : '')); }
};

const read = (name) => fs.readFileSync(F + 'src_' + name + '.html', 'utf8');

console.log('== QQ 读书 ==');
const qq = P.parseQQ(read('qq'));
ok('解析成功', qq.ok && qq.groups.length >= 2, qq.groups.length);
ok('每类 ≤10 本', qq.groups.every(g => g.books.length <= 10), qq.groups.map(g => g.books.length));
ok('QQ 有热度', qq.groups.some(g => g.books.some(b => b.heat > 0)));
ok('QQ 有封面', qq.groups.some(g => g.books.some(b => b.cover.startsWith('http'))), qq.groups.map(g=>g.books[0]?g.books[0].cover:''));
ok('书名非空', qq.groups.every(g => g.books.every(b => b.title.length > 0 && b.source === 'qq')));

console.log('== 七猫 ==');
const qm = P.parseQimao(read('qimao'));
ok('解析成功', qm.ok && qm.groups.length >= 3, qm.groups.length);
ok('有封面(image_link)', qm.groups.some(g => g.books.some(b => b.cover.startsWith('http'))));
ok('书名非空', qm.groups.every(g => g.books.every(b => b.title.length > 0 && b.source === 'qimao')));

console.log('== 番茄 ==');
const fq = P.parseFanqie(read('fanqie'));
ok('解析成功', fq.ok && fq.groups.length >= 3, fq.groups.length);
ok('有封面', fq.groups.some(g => g.books.some(b => b.cover.startsWith('http'))));
ok('有作者', fq.groups.some(g => g.books.some(b => b.author.length > 0)));

console.log('== 豆瓣 ==');
const db = P.parseDouban(read('douban'));
ok('解析成功', db.ok && db.groups.length === 1, db.groups.length);
ok('书名非空', db.groups[0].books.every(b => b.title.length > 0 && b.source === 'douban'));
ok('有封面', db.groups[0].books.every(b => b.cover.startsWith('http')));
ok('每类 ≤10 本', db.groups[0].books.length <= 10, db.groups[0].books.length);

console.log('== 聚合 ==');
const agg = P.aggregate([qq, qm, fq, db]);
ok('统一分类 3 类', agg.length === 3 && agg.every(g => ['热门推荐','榜单','新书速递'].includes(g.category)), agg.map(g => g.category));
ok('无失效源污染', agg.every(g => g.books.every(b => b.source.length > 0)));
const sources = new Set(agg.flatMap(g => g.books.map(b => b.source)));
ok('覆盖 ≥3 个源', sources.size >= 3, [...sources]);
const hot = agg.find(g => g.category === '热门推荐');
ok('热门类聚合多源', hot !== undefined && new Set(hot.books.map(b => b.source)).size >= 3, hot ? [...new Set(hot.books.map(b=>b.source))] : []);
ok('热门类数量 >10', hot !== undefined && hot.books.length > 10, hot ? hot.books.length : 0);
// 热度降序：有热度的项在前且递减
if (hot) {
  const heats = hot.books.map(b => b.heat).filter(h => h >= 0);
  ok('热度降序', heats.every((h,i) => i===0 || heats[i-1] >= h), heats.slice(0,6));
}

console.log('== 容错 ==');
ok('空 HTML 全失败', [P.parseQQ(''), P.parseQimao(''), P.parseFanqie(''), P.parseDouban('')].every(r => !r.ok));
ok('聚合空结果', P.aggregate([]).length === 0);

console.log(`\n通过 ${pass} / ${pass + fail}`);
process.exit(fail > 0 ? 1 : 0);
