/**
 * 阅读体检核心逻辑测试
 * 运行：node test/reading_checkup_test.js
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

const C = loadEts(path.join(ETS, 'core/ReadingCheckup.ets'));

function settings(over) {
  return Object.assign({
    fontSize: 22, lineSpacing: 1.9, paragraphSpacing: -1,
    letterSpacing: 0, pagePadding: 20, backgroundImageUri: '',
  }, over || {});
}
const lightPalette = { background: 0xFFF8F5EF, text: 0xFF2B2A28, isDark: false };
const darkPalette = { background: 0xFF121212, text: 0xFFE6E1E5, isDark: true };

console.log('== 1. 每行字数估算 ==');
eq(C.estimateCharsPerLine(settings(), 360), 14, '360vp - 40 边距 / 22fp = 14');
eq(C.estimateCharsPerLine(settings({ fontSize: 16, pagePadding: 12 }), 360), 21, '16fp + 12 边距 = 21');
eq(C.estimateCharsPerLine(settings({ letterSpacing: 2 }), 360), 13, '字间距参与估算');

console.log('== 2. 对比度 ==');
const ratio = C.contrastRatio(0xFF2B2A28, 0xFFF8F5EF);
ok(ratio > 10 && ratio < 15, '暖纸色对比度约 12~14:1', ratio);
eq(C.contrastRatio(0xFF000000, 0xFFFFFFFF), 21, '纯黑纯白 = 21:1');
ok(C.contrastRatio(0xFF777777, 0xFFFFFFFF) < 4.5, '中灰白底不足 4.5');
ok(C.contrastRatio(0xFFE6E1E5, 0xFF121212) > 10, '深色主题对比足够');

console.log('== 3. 体检清单 ==');
const good = C.evaluateCheckup(settings({ fontSize: 16, pagePadding: 12 }), 360, lightPalette);
eq(good.warnCount, 0, '16fp+12 边距全部通过');
eq(good.charsPerLine, 21, '报告每行 21 字');
ok(good.contrast > 4.5, '报告对比度 >4.5', good.contrast);

const bad = C.evaluateCheckup(settings({
  fontSize: 40, lineSpacing: 1.0, paragraphSpacing: 32,
  letterSpacing: 3, pagePadding: 8,
}), 360, lightPalette);
eq(bad.warnCount, 5, '偏紧/偏大组合产生 5 项建议');
const badLine = bad.items.find((i) => i.id === 'line_length');
ok(badLine && !badLine.passed, '每行字数判不通过');
eq(badLine.fixField, 'fontSize', '字数过少时减字号');
eq(badLine.fixValue, 21, '字号按达标值建议 21（不是只减 2）');
const badFixed = C.evaluateCheckup(settings({ fontSize: 21, letterSpacing: 3, pagePadding: 8 }), 360, lightPalette);
const badFixedLine = badFixed.items.find((i) => i.id === 'line_length');
ok(badFixedLine && badFixedLine.passed, '采用建议 21 后每行字数通过');

// 默认设置（22fp / 20vp）在常见 360/384/412vp 屏应直接通过，避免体检默认就报错
for (const width of [360, 384, 412]) {
  const d = C.evaluateCheckup(settings(), width, lightPalette);
  const dl = d.items.find((i) => i.id === 'line_length');
  ok(dl && dl.passed, `默认设置 ${width}vp 每行字数通过`, dl && dl.note);
}
// 极窄屏边距无法再修时，一键建议应直接给可回落到的字号
const narrow = C.evaluateCheckup(settings({ fontSize: 22, pagePadding: 20 }), 320, lightPalette);
const narrowLine = narrow.items.find((i) => i.id === 'line_length');
ok(narrowLine && !narrowLine.passed, '320vp 默认设置每行字数偏少');
eq(narrowLine.fixField, 'fontSize', '边距到下限仍不够时改字号');
eq(narrowLine.fixValue, 20, '按 320vp 算出字号 20 达标');
const narrowFixed = C.evaluateCheckup(settings({ fontSize: 20, pagePadding: 20 }), 320, lightPalette);
const narrowFixedLine = narrowFixed.items.find((i) => i.id === 'line_length');
ok(narrowFixedLine && narrowFixedLine.passed, '320vp 采用字号建议后通过');
const badSpacing = bad.items.find((i) => i.id === 'line_spacing');
eq(badSpacing.fixValue, 1.9, '行距建议 1.9');
const badLetter = bad.items.find((i) => i.id === 'letter_spacing');
eq(badLetter.fixField, 'letterSpacing', '字间距可一键修');
eq(badLetter.fixValue, 0, '字间距建议 0');
const badPad = bad.items.find((i) => i.id === 'page_padding');
eq(badPad.fixField, 'pagePadding', '边距可一键修');
eq(badPad.fixValue, 16, '边距建议 16');

console.log('== 4. 对比度与背景图 ==');
const poorPalette = { background: 0xFFFFFFFF, text: 0xFFCCCCCC, isDark: false };
const poor = C.evaluateCheckup(settings({ fontSize: 16, pagePadding: 12 }), 360, poorPalette);
const contrastItem = poor.items.find((i) => i.id === 'contrast');
ok(contrastItem && !contrastItem.passed, '低对比度判不通过');
eq(contrastItem.fixField, '', '对比度需用户选主题，不自动改色');
const bgImg = C.evaluateCheckup(settings({ fontSize: 16, pagePadding: 12 }), 360, lightPalette, true);
const bgItem = bgImg.items.find((i) => i.id === 'contrast');
eq(bgItem.severity, 'info', '背景图只给提示');

console.log('== 5. 三档处方 ==');
const pCompact = C.buildPrescriptionFromChoice(settings(), 'compact');
eq(pCompact.fontSize, 20, '紧凑字号 -2');
eq(pCompact.lineSpacing, 1.7, '紧凑行距 -0.2');
eq(pCompact.paragraphSpacing, -1, '紧凑段距保持跟随行高');
eq(pCompact.pagePadding, 16, '紧凑边距 -4');
const pLoose = C.buildPrescriptionFromChoice(settings(), 'loose');
eq(pLoose.fontSize, 24, '宽松字号 +2');
eq(pLoose.lineSpacing, 2.1, '宽松行距 +0.2');
eq(pLoose.paragraphSpacing, 12, '宽松段距由 -1 变 12');
eq(pLoose.pagePadding, 24, '宽松边距 +4');
const pStd = C.buildPrescriptionFromChoice(settings(), 'standard');
eq(pStd.fontSize, 22, '标准保持当前字号');
eq(pStd.preset, 'standard', 'preset 标准');
const pEdge = C.buildPrescriptionFromChoice(settings({ fontSize: 12, lineSpacing: 1.0, pagePadding: 8 }), 'compact');
eq(pEdge.fontSize, 12, '紧凑下限钳制 12');
eq(pEdge.lineSpacing, 1.0, '紧凑行距下限 1.0');
eq(pEdge.pagePadding, 8, '紧凑边距下限 8');

console.log('== 6. 处方码编解码 ==');
const code = C.encodePrescription(pLoose);
ok(code.startsWith('LD1-'), '处方前缀 LD1-');
ok(code.indexOf('+') < 0 && code.indexOf('/') < 0, 'URL-safe Base64');
const decoded = C.decodePrescription(code);
ok(decoded !== null, '解码成功');
eq(decoded.fontSize, 24, '字号还原');
eq(decoded.lineSpacing, 2.1, '行距还原');
eq(decoded.paragraphSpacing, 12, '段距还原');
eq(decoded.pagePadding, 24, '边距还原');
eq(decoded.preset, 'loose', 'preset 还原');
eq(C.decodePrescription(''), null, '空串拒绝');
eq(C.decodePrescription('XX-bad'), null, '错误前缀拒绝');
eq(C.decodePrescription('LD1-@@@'), null, '非法字符拒绝');
const badJson = 'LD1-' + Buffer.from('{"v":1,"fontSize":"x"}').toString('base64url');
eq(C.decodePrescription(badJson), null, '字段类型错误拒绝');
const outRange = 'LD1-' + Buffer.from(JSON.stringify({
  v: 1, fontSize: 99, lineSpacing: 1.9, paragraphSpacing: -1,
  pagePadding: 20, letterSpacing: 0, preset: 'standard',
})).toString('base64url');
eq(C.decodePrescription(outRange), null, '越界字号拒绝');
eq(C.decodePrescription('  ' + code + '  ').fontSize, 24, '首尾空白可容忍');

console.log(`\n通过 ${pass}，失败 ${fail}`);
process.exit(fail > 0 ? 1 : 0);
