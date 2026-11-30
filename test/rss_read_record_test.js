/**
 * RSS 阅读记录单测：时间格式化 + 列映射口径
 * （data/dao/RssReadRecordDao.ets 的 formatReadTime，以及 row → 实体字段映射约定）。
 *
 * formatReadTime 是纯函数，边界最容易错：
 *   · 今天 → 时分
 *   · 今年但不是今天 → 月日
 *   · 往年 → 年月日
 *   · 0 / 负数（≡ Kotlin null）→ 空串，不能显示 1970 年
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

function transpile(file) {
  return ts.transpileModule(fs.readFileSync(file, 'utf8'), {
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

const D = loadEts(path.join(ETS, 'data/dao/RssReadRecordDao.ets'));
const R = loadEts(path.join(ETS, 'core/RssReadRecord.ets'));

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + x : ''}`); }
};

// 用本地时间构造，避免测试依赖机器时区（formatReadTime 用的是本地 getHours 等）
const at = (y, m, d, h, min) => new Date(y, m - 1, d, h, min, 0, 0).getTime();
const NOW = at(2026, 11, 28, 15, 30);

console.log('\n== 1. 今天 → 时分 ==');
{
  ok('今天上午', D.formatReadTime(at(2026, 11, 28, 9, 5), NOW) === '09:05',
    D.formatReadTime(at(2026, 11, 28, 9, 5), NOW));
  ok('今天下午', D.formatReadTime(at(2026, 11, 28, 14, 59), NOW) === '14:59');
  ok('午夜 00:00', D.formatReadTime(at(2026, 11, 28, 0, 0), NOW) === '00:00');
}

console.log('\n== 2. 今年非今天 → 月日 ==');
{
  ok('本月早些', D.formatReadTime(at(2026, 11, 3, 8, 0), NOW) === '11月3日',
    D.formatReadTime(at(2026, 11, 3, 8, 0), NOW));
  ok('年初', D.formatReadTime(at(2026, 1, 1, 0, 0), NOW) === '1月1日');
  ok('跨天但同年', D.formatReadTime(at(2026, 11, 27, 23, 59), NOW) === '11月27日');
}

console.log('\n== 3. 往年 → 年月日 ==');
{
  ok('去年同一天', D.formatReadTime(at(2025, 11, 28, 15, 30), NOW) === '2025年11月28日',
    D.formatReadTime(at(2025, 11, 28, 15, 30), NOW));
  ok('很久以前', D.formatReadTime(at(2019, 6, 7, 12, 0), NOW) === '2019年6月7日');
}

console.log('\n== 4. 空值（≡ Kotlin null）==');
{
  ok('0 → 空串', D.formatReadTime(0, NOW) === '');
  ok('负数 → 空串', D.formatReadTime(-1, NOW) === '');
}

console.log('\n== 5. 记录实体口径 ==');
{
  const r = new R.RssReadRecord();
  ok('默认 read = true（本表恒已读）', r.read === true);
  ok('默认 durPos = 0', r.durPos === 0);
  ok('默认 type = RSS_TYPE_WEB(0)', r.type === 0, r.type);

  // 主键判等
  const a = new R.RssReadRecord();
  a.record = 'https://x/1';
  const b = new R.RssReadRecord();
  b.record = 'https://x/1';
  b.title = '不同标题';
  ok('同主键判等（忽略其他字段）', a.equals(b) === true);
  const c = new R.RssReadRecord();
  c.record = 'https://x/2';
  ok('不同主键不等', a.equals(c) === false);
  ok('同主键同哈希', a.hashCode() === b.hashCode());
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
