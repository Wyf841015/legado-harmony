/**
 * 自定义主题单测（theme/CustomThemeRegistry.ets + ColorSchemes 接入）。
 *
 * 关注点：
 *   · 配色名编解码（CUSTOM#<hex>），非法名不崩；
 *   · 派生出的配色「自洽」：前景与底色亮度相反、亮暗两套确实不同、同种子确定；
 *   · HSL 往返；
 *   · 保存列表的编解码与增删。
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

const C = loadEts(path.join(ETS, 'theme/CustomThemeRegistry.ets'));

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

console.log('\n== 1. 配色名编解码 ==');
{
  ok('seed → 名字', C.schemeNameOfSeed(0x3F51B5) === 'CUSTOM#3F51B5', C.schemeNameOfSeed(0x3F51B5));
  ok('名字 → seed', C.seedOfSchemeName('CUSTOM#3F51B5') === 0x3F51B5, C.seedOfSchemeName('CUSTOM#3F51B5'));
  ok('小写也认', C.seedOfSchemeName('custom#3f51b5') === 0x3F51B5);
  ok('短 hex 补零', C.schemeNameOfSeed(0x00FF00) === 'CUSTOM#00FF00', C.schemeNameOfSeed(0x00FF00));
  ok('超范围夹紧', C.schemeNameOfSeed(0x1FFFFFF) === 'CUSTOM#FFFFFF', C.schemeNameOfSeed(0x1FFFFFF));
  ok('非自定义名 → -1', C.seedOfSchemeName('GR') === -1);
  ok('长度不对 → -1', C.seedOfSchemeName('CUSTOM#ABC') === -1);
  ok('isCustomSchemeName', C.isCustomSchemeName('CUSTOM#000000') === true
    && C.isCustomSchemeName('August') === false);
  ok('往返一致', C.seedOfSchemeName(C.schemeNameOfSeed(0x123456)) === 0x123456);
}

console.log('\n== 2. 颜色工具 ==');
{
  ok('rgbOf', JSON.stringify(C.rgbOf(0x112233)) === JSON.stringify([0x11, 0x22, 0x33]));
  ok('rgbOf 带 alpha 取低 24 位',
    JSON.stringify(C.rgbOf(0xFF1A1C1B)) === JSON.stringify([0x1A, 0x1C, 0x1B]),
    JSON.stringify(C.rgbOf(0xFF1A1C1B)));
  ok('带 alpha 的深色亮度仍低', C.luminanceOf(0xFF1A1C1B) < 0.1,
    C.luminanceOf(0xFF1A1C1B).toFixed(3));
  ok('colorOf 往返', C.colorOf(0x11, 0x22, 0x33) === 0x112233);
  ok('colorOf 夹紧', C.colorOf(300, -5, 128) === C.colorOf(255, 0, 128));
  ok('mixColor 中点偏平均', Math.abs(C.mixColor(0x000000, 0xFFFFFF, 0.5) - 0x7F7F7F) <= 0x010101,
    C.mixColor(0x000000, 0xFFFFFF, 0.5).toString(16));
  ok('白亮度高', C.luminanceOf(0xFFFFFF) > 0.9);
  ok('黑亮度低', C.luminanceOf(0x000000) < 0.05);
  ok('白底黑字', C.foregroundOn(0xFFFFFF) === 0x000000);
  ok('黑底白字', C.foregroundOn(0x000000) === 0xFFFFFF);
  // HSL 往返
  const seed = 0x3F51B5;
  const hsl = C.hslOf(seed);
  const back = C.colorOfHsl(hsl[0], hsl[1], hsl[2]);
  const dr = Math.abs(((back >> 16) & 0xFF) - ((seed >> 16) & 0xFF));
  const dg = Math.abs(((back >> 8) & 0xFF) - ((seed >> 8) & 0xFF));
  const db = Math.abs((back & 0xFF) - (seed & 0xFF));
  ok('HSL 往返误差 ≤1', dr <= 1 && dg <= 1 && db <= 1, `${dr},${dg},${db}`);
  ok('无色相色 s=0', Math.abs(C.hslOf(0x808080)[1]) < 0.01, C.hslOf(0x808080)[1]);
}

console.log('\n== 3. 配色派生自洽 ==');
{
  const seed = 0x3F51B5;
  const light = C.buildCustomScheme(seed, false);
  const dark = C.buildCustomScheme(seed, true);
  ok('亮色 primary 有值', light.primary !== 0 && light.primary <= 0xFFFFFF);
  ok('暗色 primary 与亮色不同', light.primary !== dark.primary);
  ok('亮色表面比暗色亮', C.luminanceOf(light.surface) > C.luminanceOf(dark.surface),
    `${C.luminanceOf(light.surface).toFixed(3)} vs ${C.luminanceOf(dark.surface).toFixed(3)}`);
  ok('亮色 onSurface 与 surface 对比明显',
    Math.abs(C.luminanceOf(light.onSurface) - C.luminanceOf(light.surface)) > 0.5);
  ok('暗色 onSurface 与 surface 对比明显',
    Math.abs(C.luminanceOf(dark.onSurface) - C.luminanceOf(dark.surface)) > 0.5);
  ok('onPrimary 与 primary 对比明显',
    Math.abs(C.luminanceOf(light.onPrimary) - C.luminanceOf(light.primary)) > 0.3);
  ok('primaryContainer ≠ primary', light.primaryContainer !== light.primary);
  ok('secondaryContainer ≠ secondary', light.secondaryContainer !== light.secondary);
  ok('surfaceContainer 系列 5 档单调',
    C.luminanceOf(light.surfaceContainerLowest) <= C.luminanceOf(light.surfaceContainerLow)
    && C.luminanceOf(light.surfaceContainerLow) <= C.luminanceOf(light.surfaceContainerHighest),
    `${C.luminanceOf(light.surfaceContainerLowest).toFixed(3)} → ${C.luminanceOf(light.surfaceContainerHighest).toFixed(3)}`);
  const errR = (light.error >> 16) & 0xFF;
  const errG = (light.error >> 8) & 0xFF;
  const errB = light.error & 0xFF;
  ok('error 是固定红系', errR > errG && errR > errB, light.error.toString(16));
  ok('同种子同深浅 → 完全相等',
    C.buildCustomScheme(seed, false).primary === C.buildCustomScheme(seed, false).primary);
  // 47 个字段全部有值（不能留 0）
  const zeros = Object.keys(light).filter((k) => light[k] === 0);
  ok('无残留零值字段', zeros.length === 0, JSON.stringify(zeros));
}

console.log('\n== 4. 缓存 ==');
{
  C.clearCustomSchemeCache();
  const a = C.customSchemeOfSeed(0x123456, false);
  const b = C.customSchemeOfSeed(0x123456, false);
  ok('同参数返回同一对象（缓存）', a === b);
  C.clearCustomSchemeCache();
  const c = C.customSchemeOfSeed(0x123456, false);
  ok('清缓存后是等价新对象', c !== a && c.primary === a.primary);
  ok('customSchemeOfName 非法名 → null', C.customSchemeOfName('GR', false) === null);
  ok('customSchemeOfName 合法 → 对象', C.customSchemeOfName('CUSTOM#123456', false) !== null);
}

console.log('\n== 5. 保存列表编解码 ==');
{
  const e1 = new C.CustomThemeEntry('CUSTOM#3F51B5', '靛蓝', 0x3F51B5, 1000);
  const e2 = new C.CustomThemeEntry('CUSTOM#009688', '墨绿', 0x009688, 2000);
  const text = C.encodeEntries([e1, e2]);
  const back = C.decodeEntries(text);
  ok('两条往返', back.length === 2, back.length);
  ok('名称保留', back[0].name === '靛蓝' && back[1].seed === 0x009688);
  ok('坏 JSON → 空数组', C.decodeEntries('nope{').length === 0);
  ok('空串 → 空数组', C.decodeEntries('').length === 0);
  ok('缺 name 自动补名', C.decodeEntries('[{"id":"x","seed":255}]')[0].name.indexOf('自定义') === 0,
    C.decodeEntries('[{"id":"x","seed":255}]')[0].name);
  ok('seed 越界条目被丢弃', C.decodeEntries('[{"seed":99999999}]').length === 0);

  const upserted = C.upsertEntry([e1], e1);
  ok('upsert 同 id 不重复', upserted.length === 1, upserted.length);
  const added = C.upsertEntry([e1], e2);
  ok('upsert 新 id 追加', added.length === 2);
  const removed = C.removeEntry([e1, e2], e1.id);
  ok('remove 按 id 删', removed.length === 1 && removed[0].id === e2.id);
  ok('remove 不存在的 id 原样', C.removeEntry([e1], 'nope').length === 1);
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
