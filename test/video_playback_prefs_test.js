/**
 * 视频进度记忆单测（viewmodel/VideoPlaybackPrefs.ets）。
 *
 * 关注点：编码/解析往返、坏数据不抛、超上限淘汰最旧、时钟格式化。
 * 这些一旦错，表现就是「每次进视频都从头播」或 preferences 无限膨胀。
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

function transpile(file) {
  return ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: {
      target: ts.ScriptTarget.ES2020,
      module: ts.ModuleKind.CommonJS,
      experimentalDecorators: true,
    },
  }).outputText;
}

const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) {
    return cache.get(file).exports;
  }
  const mod = { exports: {} };
  cache.set(file, mod);
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, (spec) => {
    if (!spec.startsWith('.')) {
      return {};
    }
    let p = path.resolve(path.dirname(file), spec);
    if (!p.endsWith('.ets')) {
      p += '.ets';
    }
    return loadEts(p);
  });
  return mod.exports;
}

const V = loadEts(path.join(ETS, 'viewmodel/VideoPlaybackPrefs.ets'));

let pass = 0;
let fail = 0;
const ok = (n, c, x) => {
  if (c) {
    pass++;
    console.log(`  ✓ ${n}`);
  } else {
    fail++;
    console.log(`  ✗ ${n}${x !== undefined ? ' → ' + x : ''}`);
  }
};

console.log('\n== 1. key 生成 ==');
{
  ok('key = 书地址#章节', V.videoPosKeyOf('https://a/b', 3) === 'https://a/b#3', V.videoPosKeyOf('https://a/b', 3));
}

console.log('\n== 2. 编码 / 解码往返 ==');
{
  const m = new Map();
  m.set('https://a/b#1', 120);
  m.set('https://a/b#2', 0);
  const text = V.encodePositions(m);
  const back = V.decodePositions(text);
  ok('两条都能读回', back.size === 2, back.size);
  ok('秒数一致', back.get('https://a/b#1') === 120 && back.get('https://a/b#2') === 0);
  ok('是合法 JSON', (() => {
    try {
      JSON.parse(text);
      return true;
    } catch (e) {
      return false;
    }
  })(), text);
}

console.log('\n== 3. 坏数据不抛 ==');
{
  ok('空串 → 空 Map', V.decodePositions('').size === 0);
  ok('乱码 → 空 Map', V.decodePositions('not json{').size === 0);
  const mixed = '{"ok":10,"str":"x","neg":-5}';
  const d = V.decodePositions(mixed);
  ok('非数字条目被丢弃', d.size === 2 && d.get('ok') === 10 && !d.has('str'), JSON.stringify(Array.from(d.keys())));
  ok('负数被夹到 0', d.get('neg') === 0, d.get('neg'));
}

console.log('\n== 4. 超上限淘汰最旧 ==');
{
  let m = new Map();
  for (let i = 0; i < 5; i++) {
    m = V.putPosition(m, `k${i}`, i * 10, 3);
  }
  ok('只留最后 3 条', m.size === 3, m.size);
  ok('淘汰的是最旧的两条', !m.has('k0') && !m.has('k1'), JSON.stringify(Array.from(m.keys())));
  ok('最新一条在末尾', Array.from(m.keys())[2] === 'k4', JSON.stringify(Array.from(m.keys())));

  // 覆盖同一个 key 会把它移到最新位置，不会重复计数
  let m2 = new Map();
  m2.set('a', 1);
  m2.set('b', 2);
  m2 = V.putPosition(m2, 'a', 9);
  ok('覆盖同 key 不新增条目', m2.size === 2, m2.size);
  ok('覆盖后值更新', m2.get('a') === 9, m2.get('a'));
  ok('覆盖后移到末尾', Array.from(m2.keys())[1] === 'a', JSON.stringify(Array.from(m2.keys())));
  ok('负数写入夹到 0', V.putPosition(new Map(), 'z', -3).get('z') === 0);
}

console.log('\n== 5. encode 与 limit ==');
{
  const m = new Map();
  for (let i = 0; i < 10; i++) {
    m.set(`k${i}`, i);
  }
  const text = V.encodePositions(m, 4);
  const back = V.decodePositions(text);
  ok('按 limit 截断到 4 条', back.size === 4, back.size);
  ok('保留的是最后 4 条', back.has('k9') && back.has('k6') && !back.has('k5'),
    JSON.stringify(Array.from(back.keys())));
}

console.log('\n== 6. formatClock ==');
{
  ok('0 秒', V.formatClock(0) === '00:00', V.formatClock(0));
  ok('65 秒', V.formatClock(65) === '01:05', V.formatClock(65));
  ok('3725 秒', V.formatClock(3725) === '1:02:05', V.formatClock(3725));
  ok('负数夹 0', V.formatClock(-9) === '00:00', V.formatClock(-9));
  ok('小数向下取整', V.formatClock(59.9) === '00:59', V.formatClock(59.9));
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
