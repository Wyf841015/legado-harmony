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
ok(code.startsWith('LD2-'), '处方前缀 LD2-（v2）');
ok(code.indexOf('+') < 0 && code.indexOf('/') < 0, 'URL-safe Base64');
const decoded = C.decodePrescription(code);
ok(decoded !== null, '解码成功');
eq(decoded.version, 2, '解码版本 2');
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
const outRangeDecoded = C.decodePrescription(outRange);
ok(outRangeDecoded !== null, '越界字号不再整条拒绝');
eq(outRangeDecoded.fontSize, 40, '越界字号夹取到上限 40');
eq(outRangeDecoded.version, 1, '旧码版本标记 1');
eq(C.decodePrescription('  ' + code + '  ').fontSize, 24, '首尾空白可容忍');

console.log('== 7. 旧版 LD1- 兼容 ==');
const ld1 = 'LD1-' + Buffer.from(JSON.stringify({
  v: 1, fontSize: 20, lineSpacing: 1.7, paragraphSpacing: -1,
  pagePadding: 16, letterSpacing: 0, preset: 'compact',
})).toString('base64url');
const ld1Decoded = C.decodePrescription(ld1);
ok(ld1Decoded !== null, 'LD1- 仍可解码');
eq(ld1Decoded.fontSize, 20, 'LD1 字号还原');
eq(ld1Decoded.preset, 'compact', 'LD1 preset 还原');
eq(ld1Decoded.textWeight, 0, 'LD1 缺省字重 0');
eq(ld1Decoded.textAlign, 0, 'LD1 缺省对齐 0');
eq(ld1Decoded.oneHand, false, 'LD1 缺省单手 false');
eq(ld1Decoded.restReminderEnabled, true, 'LD1 缺省休息提醒开');
eq(ld1Decoded.restReminderMinutes, 40, 'LD1 缺省休息提醒 40 分钟');
eq(ld1Decoded.eyeOn, false, 'LD1 缺省护眼 false');
// 前缀与版本必须配对：LD1- 只能 v:1，LD2- 只能 v:2
const v2UnderLd1 = 'LD1-' + Buffer.from(JSON.stringify({
  v: 2, fontSize: 22, lineSpacing: 1.9, paragraphSpacing: -1,
  pagePadding: 20, letterSpacing: 0, preset: 'standard',
})).toString('base64url');
eq(C.decodePrescription(v2UnderLd1), null, 'LD1- 前缀配 v:2 拒绝');
const v1UnderLd2 = 'LD2-' + Buffer.from(JSON.stringify({
  v: 1, fontSize: 22, lineSpacing: 1.9, paragraphSpacing: -1,
  pagePadding: 20, letterSpacing: 0, preset: 'standard',
})).toString('base64url');
eq(C.decodePrescription(v1UnderLd2), null, 'LD2- 前缀配 v:1 拒绝');

console.log('== 8. LD2- 扩展字段往返与夹取 ==');
const richBase = settings({
  fontSize: 22, lineSpacing: 1.9, paragraphSpacing: -1, letterSpacing: 0, pagePadding: 20,
  textWeight: 2, textAlign: 1, oneHand: true, restReminderEnabled: false,
  restReminderMinutes: 90, eyeOn: true, eyeAutoNight: true, eyeSchedule: true,
});
const pRich = C.buildPrescriptionFromChoice(richBase, 'standard');
eq(pRich.textWeight, 2, '处方带入字重');
eq(pRich.textAlign, 1, '处方带入对齐');
eq(pRich.oneHand, true, '处方带入单手模式');
eq(pRich.restReminderEnabled, false, '处方带入休息提醒开关');
eq(pRich.restReminderMinutes, 90, '处方带入休息提醒时长');
eq(pRich.eyeOn, true, '处方带入护眼开关');
eq(pRich.eyeAutoNight, true, '处方带入护眼跟随深色');
eq(pRich.eyeSchedule, true, '处方带入护眼时段');
const richCode = C.encodePrescription(pRich);
ok(richCode.startsWith('LD2-'), 'v2 处方码前缀 LD2-');
const richBack = C.decodePrescription(richCode);
ok(richBack !== null, 'LD2- 往返可解码');
eq(richBack.textWeight, 2, '字重往返');
eq(richBack.textAlign, 1, '对齐往返');
eq(richBack.oneHand, true, '单手模式往返');
eq(richBack.restReminderEnabled, false, '休息提醒开关往返');
eq(richBack.restReminderMinutes, 90, '休息提醒时长往返');
eq(richBack.eyeOn, true, '护眼开关往返');
eq(richBack.eyeAutoNight, true, '护眼跟随深色往返');
eq(richBack.eyeSchedule, true, '护眼时段往返');
// 三档处方不改变阅读偏好
const compactRich = C.buildPrescriptionFromChoice(richBase, 'compact');
eq(compactRich.textWeight, 2, '紧凑档不改字重');
eq(compactRich.oneHand, true, '紧凑档不改单手模式');
eq(compactRich.restReminderMinutes, 90, '紧凑档不改休息提醒时长');
// 夹取边界
const clampCode = 'LD2-' + Buffer.from(JSON.stringify({
  v: 2, fontSize: 5, lineSpacing: 99, paragraphSpacing: -50,
  pagePadding: 999, letterSpacing: -99, preset: 'standard',
  textWeight: 9, textAlign: 7, restReminderMinutes: 999,
})).toString('base64url');
const clamped = C.decodePrescription(clampCode);
ok(clamped !== null, '越界 LD2- 夹取后可解码');
eq(clamped.fontSize, 12, '字号夹取下限 12');
eq(clamped.lineSpacing, 3.0, '行距夹取上限 3.0');
eq(clamped.paragraphSpacing, -1, '段距夹取下限 -1');
eq(clamped.pagePadding, 64, '边距夹取上限 64');
eq(clamped.letterSpacing, -2, '字间距夹取下限 -2');
eq(clamped.textWeight, 2, '字重夹取上限 2');
eq(clamped.textAlign, 0, '非法对齐回落 0');
eq(clamped.restReminderMinutes, 180, '休息提醒夹取上限 180');
const lowCode = 'LD2-' + Buffer.from(JSON.stringify({
  v: 2, fontSize: 22, lineSpacing: 1.9, paragraphSpacing: -1,
  pagePadding: 20, letterSpacing: 0, preset: 'standard',
  restReminderMinutes: 1, restReminderEnabled: 'x', oneHand: 1,
})).toString('base64url');
const lowDecoded = C.decodePrescription(lowCode);
eq(lowDecoded.restReminderMinutes, 10, '休息提醒夹取下限 10');
eq(lowDecoded.restReminderEnabled, true, '类型不对的布尔回落默认值');
eq(lowDecoded.oneHand, false, '非布尔单手回落 false');

console.log('== 9. 正文限宽分档（与阅读页同口径） ==');
eq(C.readerMaxWidthFor(360), Number.MAX_SAFE_INTEGER, '手机不限宽');
eq(C.readerMaxWidthFor(600), 720, '600vp 档限宽 720');
eq(C.readerMaxWidthFor(720), 720, '720vp 档限宽 720');
eq(C.readerMaxWidthFor(840), 780, '840vp 档限宽 780');
eq(C.readerMaxWidthFor(1200), 780, '1200vp 档限宽 780');
eq(C.readerMaxWidthFor(1440), 900, '1440vp 档限宽 900');
eq(C.readerMaxWidthFor(2000), 900, '超宽屏限宽 900');
const tablet = settings({ fontSize: 28, pagePadding: 32 });
eq(C.estimateCharsPerLine(tablet, 1600), 54, '不限宽 1600vp 每行 54 字');
eq(C.estimateCharsPerLine(tablet, 1600, 900), 29, '限宽 900 后每行 29 字');
const tabletNoLimit = C.evaluateCheckup(tablet, 1600, lightPalette);
const tabletLimit = C.evaluateCheckup(tablet, 1600, lightPalette, false, 900);
eq(tabletNoLimit.warnCount, 1, '不限宽时平板每行字数误报偏多');
eq(tabletLimit.warnCount, 0, '按限宽口径平板每行字数通过');
eq(tabletLimit.charsPerLine, 29, '报告每行字数按限宽计算');
const tinyLimit = C.evaluateCheckup(settings({ fontSize: 22, pagePadding: 20 }), 900, lightPalette, false, 720);
eq(tinyLimit.charsPerLine, 30, '限宽 720 后每行 30 字');

console.log('== 10. 新增体检项：单手 / 字重 / 对齐 ==');
const baseGood = settings({ fontSize: 16, pagePadding: 12 });
const oneHandOff = C.evaluateCheckup(baseGood, 360, lightPalette);
const oneHandItem = oneHandOff.items.find((i) => i.id === 'one_hand');
ok(oneHandItem && oneHandItem.passed, '单手未开启不算失败');
eq(oneHandItem.severity, 'info', '单手未开启为提示');
eq(oneHandItem.fixField, 'oneHand', '单手提示可一键开启');
eq(oneHandItem.fixValue, 1, '单手建议值 1');
const oneHandOn = C.evaluateCheckup(settings({ fontSize: 16, pagePadding: 12, oneHand: true }), 360, lightPalette);
const oneHandOnItem = oneHandOn.items.find((i) => i.id === 'one_hand');
eq(oneHandOnItem.severity, 'ok', '单手开启后为通过');
const darkBold = C.evaluateCheckup(settings({ fontSize: 16, pagePadding: 12, textWeight: 2 }), 360, darkPalette);
const darkBoldItem = darkBold.items.find((i) => i.id === 'text_weight');
ok(darkBoldItem && !darkBoldItem.passed, '深色底加粗判不通过');
eq(darkBoldItem.fixField, 'textWeight', '字重可一键修');
eq(darkBoldItem.fixValue, 1, '深色底加粗建议中等 1');
const lightBold = C.evaluateCheckup(settings({ fontSize: 16, pagePadding: 12, textWeight: 2 }), 360, lightPalette);
const lightBoldItem = lightBold.items.find((i) => i.id === 'text_weight');
ok(lightBoldItem && lightBoldItem.passed, '浅色底加粗通过');
const darkMedium = C.evaluateCheckup(settings({ fontSize: 16, pagePadding: 12, textWeight: 1 }), 360, darkPalette);
const darkMediumItem = darkMedium.items.find((i) => i.id === 'text_weight');
ok(darkMediumItem && darkMediumItem.passed, '深色底中等通过');
// 每行 21 字时两端对齐通过
const alignWide = C.evaluateCheckup(settings({ fontSize: 16, pagePadding: 12, textAlign: 1 }), 360, lightPalette);
const alignWideItem = alignWide.items.find((i) => i.id === 'text_align');
ok(alignWideItem && alignWideItem.passed, '每行字数充足时两端对齐通过');
// 每行 12 字时两端对齐不通过
const alignNarrow = C.evaluateCheckup(settings({ fontSize: 22, pagePadding: 40, textAlign: 1 }), 360, lightPalette);
const alignNarrowItem = alignNarrow.items.find((i) => i.id === 'text_align');
ok(alignNarrowItem && !alignNarrowItem.passed, '每行字数偏少时两端对齐判不通过');
eq(alignNarrowItem.fixField, 'textAlign', '对齐可一键修');
eq(alignNarrowItem.fixValue, 0, '两端对齐建议改回 0');
const alignNarrowLeft = C.evaluateCheckup(settings({ fontSize: 22, pagePadding: 40, textAlign: 0 }), 360, lightPalette);
const alignNarrowLeftItem = alignNarrowLeft.items.find((i) => i.id === 'text_align');
ok(alignNarrowLeftItem && alignNarrowLeftItem.passed, '左对齐在窄行下通过');

console.log('== 11. 新增体检项：休息提醒 / 护眼 / 自动翻页 ==');
const restOff = C.evaluateCheckup(settings({ fontSize: 16, pagePadding: 12, restReminderEnabled: false }), 360, lightPalette);
const restOffItem = restOff.items.find((i) => i.id === 'rest_reminder');
ok(restOffItem && restOffItem.passed, '休息提醒关闭不算失败');
eq(restOffItem.severity, 'info', '休息提醒关闭为提示');
eq(restOffItem.fixField, 'restReminderEnabled', '休息提醒可一键开启');
eq(restOffItem.fixValue, 1, '休息提醒开启建议值 1');
const restLong = C.evaluateCheckup(settings({ fontSize: 16, pagePadding: 12, restReminderMinutes: 90 }), 360, lightPalette);
const restLongItem = restLong.items.find((i) => i.id === 'rest_reminder');
ok(restLongItem && !restLongItem.passed, '休息提醒超过 60 分钟判不通过');
eq(restLongItem.fixField, 'restReminderMinutes', '休息提醒时长可一键修');
eq(restLongItem.fixValue, 40, '休息提醒时长建议 40');
const restOk = C.evaluateCheckup(settings({ fontSize: 16, pagePadding: 12, restReminderMinutes: 20 }), 360, lightPalette);
const restOkItem = restOk.items.find((i) => i.id === 'rest_reminder');
eq(restOkItem.severity, 'ok', '休息提醒 20 分钟通过');
const eyeNone = C.evaluateCheckup(baseGood, 360, lightPalette);
const eyeNoneItem = eyeNone.items.find((i) => i.id === 'eye_care');
eq(eyeNoneItem.severity, 'info', '未开护眼为提示');
eq(eyeNoneItem.fixField, '', '护眼需用户自己选，不自动改');
const eyeOnItem = C.evaluateCheckup(settings({ fontSize: 16, pagePadding: 12, eyeOn: true }), 360, lightPalette)
  .items.find((i) => i.id === 'eye_care');
eq(eyeOnItem.severity, 'ok', '护眼开启后通过');
const eyeAutoItem = C.evaluateCheckup(settings({ fontSize: 16, pagePadding: 12, eyeAutoNight: true }), 360, lightPalette)
  .items.find((i) => i.id === 'eye_care');
eq(eyeAutoItem.severity, 'ok', '护眼跟随深色算已配置');
const eyeScheduleItem = C.evaluateCheckup(settings({ fontSize: 16, pagePadding: 12, eyeSchedule: true }), 360, lightPalette)
  .items.find((i) => i.id === 'eye_care');
eq(eyeScheduleItem.severity, 'ok', '护眼时段算已配置');
const eyeContrast = C.evaluateCheckup(settings({ fontSize: 16, pagePadding: 12, eyeOn: true }), 360, lightPalette)
  .items.find((i) => i.id === 'contrast');
ok(eyeContrast.detail.indexOf('护眼') >= 0, '开启护眼后对比度说明带护眼提示', eyeContrast.detail);
const autoShort = C.evaluateCheckup(settings({ fontSize: 16, pagePadding: 12, autoTurnOn: true, autoTurnSeconds: 3 }), 360, lightPalette);
const autoShortItem = autoShort.items.find((i) => i.id === 'auto_turn');
eq(autoShortItem.severity, 'info', '自动翻页间隔过短为提示');
eq(autoShortItem.fixField, '', '自动翻页间隔需用户自己调，不自动改');
const autoOk = C.evaluateCheckup(settings({ fontSize: 16, pagePadding: 12, autoTurnOn: true, autoTurnSeconds: 10 }), 360, lightPalette);
const autoOkItem = autoOk.items.find((i) => i.id === 'auto_turn');
eq(autoOkItem.severity, 'ok', '自动翻页 10 秒通过');
const autoOff = C.evaluateCheckup(baseGood, 360, lightPalette).items.find((i) => i.id === 'auto_turn');
eq(autoOff.severity, 'ok', '未开自动翻页通过');

console.log('== 12. 报告计数 ==');
eq(good.items.length, 12, '体检共 12 项');
eq(good.passedCount, 10, '默认舒适设置通过 10 项');
eq(good.infoCount, 2, '默认舒适设置提示 2 项（单手/护眼）');
eq(good.warnCount, 0, '默认舒适设置建议调整 0 项');
eq(bad.passedCount, 5, '偏紧/偏大组合通过 5 项（字重/对齐/休息提醒/自动翻页/对比度）');
eq(bad.warnCount, 5, '偏紧/偏大组合建议调整 5 项');
eq(bad.infoCount, 2, '偏紧/偏大组合提示 2 项（单手/护眼）');
ok(C.CHECKUP_AUTO_TURN_ON_KEY === 'readerAutoTurnOn', '自动翻页镜像键 开');
ok(C.CHECKUP_AUTO_TURN_SECONDS_KEY === 'readerAutoTurnSeconds', '自动翻页镜像键 间隔');

console.log(`\n通过 ${pass}，失败 ${fail}`);
process.exit(fail > 0 ? 1 : 0);
