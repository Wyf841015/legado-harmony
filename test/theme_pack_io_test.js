/**
 * 主题包导出/导入测试
 * 运行：node test/theme_pack_io_test.js
 */
'use strict';
const ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const ts = require(ROOT + '/.compiler/node_modules/ohos-typescript');
const ETS = ROOT + '/entry/src/main/ets';
const cache = new Map();
function transpile(f) {
  return ts.transpileModule(fs.readFileSync(f, 'utf8'), {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
  }).outputText;
}
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const req = (spec) => {
    if (!spec.startsWith('.')) return {};
    let target = path.resolve(path.dirname(file), spec);
    if (!target.endsWith('.ets')) target += '.ets';
    if (!fs.existsSync(target)) return {};
    return loadEts(target);
  };
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, req);
  return mod.exports;
}
let pass = 0, fail = 0;
function ok(c, label, extra) {
  if (c) { pass++; console.log('  ✓ ' + label); }
  else { fail++; console.log('  ✗ ' + label + (extra === undefined ? '' : ' -> ' + JSON.stringify(extra))); }
}
function eq(a, b, label) { ok(a === b, label, { actual: a, expected: b }); }

const P = loadEts(path.join(ETS, 'theme/ThemePackIO.ets'));
const R = loadEts(path.join(ETS, 'theme/CustomThemeRegistry.ets'));

console.log('== 1. 导出 → 解析往返 ==');
const entries = [
  new R.CustomThemeEntry('CUSTOM#3F51B5', '靛蓝', 0x3F51B5, 1000),
  new R.CustomThemeEntry('CUSTOM#009688', '墨绿', 0x009688, 2000),
];
const exported = P.exportThemePack(entries, 123456);
const root = JSON.parse(exported);
eq(root.format, P.THEME_PACK_FORMAT, 'format 正确');
eq(root.version, 1, 'version=1');
eq(root.exportedAt, 123456, 'exportedAt');
eq(root.themes.length, 2, '导出 2 套');
eq(root.themes[0].seed, '#3F51B5', 'seed 为 #RRGGBB');
const parsed = P.parseThemePack(exported);
ok(parsed.ok, '解析成功');
eq(parsed.entries.length, 2, '解析出 2 套');
eq(parsed.entries[0].name, '靛蓝', '名称保留');
eq(parsed.entries[0].seed, 0x3F51B5, '种子色还原');
eq(parsed.entries[0].id, 'CUSTOM#3F51B5', 'id 还原');

console.log('== 2. 兼容上游/简写格式 ==');
const upstream = P.parseThemePack(JSON.stringify([
  { themeName: '上游主题', primaryColor: '#009688' },
  { name: '简写', seed: '0x3F51B5' },
]));
ok(upstream.ok, '数组/主题字段兼容');
eq(upstream.entries.length, 2, '解析 2 条');
eq(upstream.entries[0].name, '上游主题', 'themeName 名称');
const single = P.parseThemePack(JSON.stringify({ name: '单对象', seed: '#abc' }));
ok(single.ok, '单对象兼容');
eq(single.entries[0].seed, 0xAABBCC, '#abc 展开为 6 位');

console.log('== 3. 颜色格式解析 ==');
eq(P.themeSeedFromValue('#FF3F51B5'), 0x3F51B5, '8 位 ARGB 取后 6 位');
eq(P.themeSeedFromValue('0x3F51B5'), 0x3F51B5, '0x 前缀');
eq(P.themeSeedFromValue('CUSTOM#3F51B5'), 0x3F51B5, 'CUSTOM# 前缀');
eq(P.themeSeedFromValue('3F51B5'), 0x3F51B5, '裸 6 位');
eq(P.themeSeedFromValue('#zzzzzz'), -1, '非法 hex 返回 -1');
eq(P.themeSeedFromValue(0x3F51B5), 0x3F51B5, '数字种子');
eq(P.themeSeedFromValue(''), -1, '空串 -1');

console.log('== 4. 去重与坏数据 ==');
const dup = P.parseThemePack(JSON.stringify({
  themes: [
    { name: '第一', seed: '#3F51B5' },
    { name: '重复', seed: '#3F51B5' },
    { name: '缺色' },
    { name: '第二', seed: '#009688' },
  ],
}));
ok(dup.ok, '仍有有效条目');
eq(dup.entries.length, 2, '同种子去重');
eq(dup.skipped, 2, '重复 + 坏条目计入跳过');
eq(dup.entries[0].name, '第一', '保留先出现的名称');
eq(P.parseThemePack('').ok, false, '空内容失败');
eq(P.parseThemePack('{bad').ok, false, '非法 JSON 失败');
eq(P.parseThemePack('{"themes":[]}').ok, false, '空主题列表失败');

console.log(`\n通过 ${pass}，失败 ${fail}`);
process.exit(fail > 0 ? 1 : 0);
