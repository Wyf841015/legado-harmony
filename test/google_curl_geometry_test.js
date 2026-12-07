/**
 * GoogleCurl 波浪透视几何单测：验证起点/终点/透视压缩/明暗衰减。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const ROOT = path.join(__dirname, '..');
const ts = require(ROOT + '/.compiler/node_modules/ohos-typescript');
const ETS = ROOT + '/entry/src/main/ets';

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
    return fs.existsSync(p) ? loadEts(p) : {};
  });
  return mod.exports;
}

const G = loadEts(path.join(ETS, 'core/GoogleCurlGeometry.ets'));
let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log('  ✓ ' + n); }
  else { fail++; console.log('  ✗ ' + n + (x !== undefined ? ' → ' + x : '')); }
};

const geo = new G.GoogleCurlGeometry(0.08);

console.log('== 构造 ==');
ok('exitTravel 在 (0, 1.05]', geo.exitTravel > 0 && geo.exitTravel <= 1.05, geo.exitTravel);
ok('默认列数 48', G.GOOGLE_CURL_COLUMNS === 48);

console.log('== progress=0：整页平铺 ==');
geo.update(0);
ok('travel=0', geo.currentTravel() === 0);
ok('左边缘 x≈0', Math.abs(geo.project(0).x) < 1e-9, geo.project(0).x);
ok('右边缘 x≈1', Math.abs(geo.project(1).x - 1) < 1e-9, geo.project(1).x);
ok('顶边 y=0', Math.abs(geo.project(0.5).top) < 1e-9);
ok('底边 y=1', Math.abs(geo.project(0.5).bottom - 1) < 1e-9);
ok('亮度满值', geo.project(0.5).brightness === 255, geo.project(0.5).brightness);

console.log('== progress=0.5：波浪透视 ==');
geo.update(0.5);
const mid = [0, 0.25, 0.5, 0.75, 1].map(u => geo.project(u));
ok('travel 随进度推进', geo.currentTravel() > 0 && geo.currentTravel() < geo.exitTravel);
ok('列 x 单调（透视未翻折）', mid.every((c, i) => i === 0 || c.x > mid[i - 1].x),
   mid.map(c => c.x.toFixed(3)).join(','));
const widths = mid.slice(1).map((c, i) => c.x - mid[i].x);
ok('列宽非线性（真透视，不是均匀缩放）', Math.max(...widths) - Math.min(...widths) > 0.02,
   widths.map(w => w.toFixed(3)).join(','));
ok('有列被压暗（亮度 < 255）', mid.some(c => c.brightness < 255),
   mid.map(c => c.brightness).join(','));
ok('可见列保留', mid.some(c => c.visible));

console.log('== progress=1：卷出屏幕 ==');
geo.update(1);
ok('travel=exitTravel', Math.abs(geo.currentTravel() - geo.exitTravel) < 1e-9);
const right = geo.project(1);
ok('右边缘移出屏幕', right.x <= 0 || !right.visible, JSON.stringify(right));

console.log('== 边界 ==');
ok('progress 超界被夹住', (geo.update(9), Math.abs(geo.currentTravel() - geo.exitTravel) < 1e-9));
ok('progress 负数被夹住', (geo.update(-1), geo.currentTravel() === 0));
ok('非法半径被夹住', new G.GoogleCurlGeometry(9).exitTravel > 0);

console.log('\n通过 ' + pass + '/' + (pass + fail));
process.exit(fail > 0 ? 1 : 0);
