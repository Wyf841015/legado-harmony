/**
 * 阅读体检优化（页面接线 + 阅读页配合）—— 源码级回归断言
 *
 * 运行：node test/reading_checkup_page_test.js
 */
'use strict';

const fs = require('node:fs');
const path = require('node:path');
const ETS = path.resolve(__dirname, '..', 'entry/src/main/ets');

function read(rel) {
  return fs.readFileSync(path.join(ETS, rel), 'utf8');
}

const page = read('pages/ReadingCheckupPage.ets');
const reader = read('pages/ReaderPage.ets');
const core = read('core/ReadingCheckup.ets');

let pass = 0;
let fail = 0;
function ok(cond, name, detail) {
  if (cond) {
    pass++;
    console.log(`  ✓ ${name}`);
  } else {
    fail++;
    console.log(`  ✗ ${name}${detail === undefined ? '' : ' → ' + detail}`);
  }
}

console.log('【1】体检页读取扩展偏好并传入完整 CheckupSettings');
ok(page.includes("const PREF_TEXT_WEIGHT_B: string = 'reader.textWeight.b';"), '定义字重键');
ok(page.includes("const PREF_TEXT_ALIGN_B: string = 'reader.textAlign.b';"), '定义对齐键');
ok(page.includes("const PREF_ONE_HAND_B: string = 'reader.oneHand.b';"), '定义单手键');
ok(page.includes('AppPrefs.getNumber(ctx, PREF_TEXT_WEIGHT_B, 0)'), '读字重');
ok(page.includes('AppPrefs.getNumber(ctx, PREF_TEXT_ALIGN_B, 0)'), '读对齐');
ok(page.includes('AppPrefs.getNumber(ctx, PREF_ONE_HAND_B, 0)'), '读单手模式');
ok(page.includes('KEY_REST_REMINDER_ENABLED + \'.b\''), '读休息提醒开关');
ok(page.includes('KEY_REST_REMINDER_MINUTES'), '读休息提醒时长');
ok(page.includes('PREF_EYE_ON') && page.includes('PREF_EYE_AUTO_NIGHT') && page.includes('PREF_EYE_SCHEDULE'),
  '读护眼三开关');
ok(page.includes('AppStorage.get<boolean>(CHECKUP_AUTO_TURN_ON_KEY)'), '读自动翻页镜像开关');
ok(page.includes('AppStorage.get<number>(CHECKUP_AUTO_TURN_SECONDS_KEY)'), '读自动翻页镜像间隔');
const cs = page.slice(page.indexOf('private checkupSettings()'), page.indexOf('private checkupSettings()') + 700);
ok(cs.includes('this.textWeight, this.textAlignMode, this.oneHand'), 'CheckupSettings 传字重/对齐/单手');
ok(cs.includes('this.restReminderEnabled, this.restReminderMinutes'), 'CheckupSettings 传休息提醒');
ok(cs.includes('this.eyeOn, this.eyeAutoNight, this.eyeSchedule'), 'CheckupSettings 传护眼');
ok(cs.includes('this.autoTurnOn, this.autoTurnSeconds'), 'CheckupSettings 传自动翻页');

console.log('\n【2】体检按正文限宽口径计算');
const refresh = page.slice(page.indexOf('private refresh('), page.indexOf('private refresh(') + 600);
ok(refresh.includes('const maxWidth: number = readerMaxWidthFor(this.winWidth);'), 'refresh 取正文限宽');
ok(refresh.includes('this.vm.backgroundImageUri.length > 0, maxWidth)'), 'evaluateCheckup 传 maxWidthVp');
const charsFn = page.slice(page.indexOf('private prescriptionChars('), page.indexOf('private prescriptionChars(') + 400);
ok(charsFn.includes('estimateCharsPerLine(s, this.winWidth, readerMaxWidthFor(this.winWidth))'),
  '处方每行字数也按限宽估算');
ok(page.includes('this.ordered = this.orderItems(this.report.items);'), '报告按建议→提示→通过排序');

console.log('\n【3】应用 / 撤销 / 单项修复覆盖扩展偏好');
const extra = page.slice(page.indexOf('private applyExtraField('), page.indexOf('private applyExtraField(') + 2600);
for (const [field, key] of [
  ['textWeight', 'PREF_TEXT_WEIGHT_B'],
  ['textAlign', 'PREF_TEXT_ALIGN_B'],
  ['oneHand', 'PREF_ONE_HAND_B'],
  ['restReminderEnabled', 'KEY_REST_REMINDER_ENABLED'],
  ['restReminderMinutes', 'KEY_REST_REMINDER_MINUTES'],
  ['eyeOn', 'PREF_EYE_ON'],
  ['eyeAutoNight', 'PREF_EYE_AUTO_NIGHT'],
  ['eyeSchedule', 'PREF_EYE_SCHEDULE'],
]) {
  ok(extra.includes(`field === '${field}'`) && extra.includes(key), `${field} 写回 ${key}`);
}
ok(extra.includes('SettingsBridge.notify(PREF_TEXT_WEIGHT_B'), '字重变化广播');
ok(extra.includes('SettingsBridge.notify(KEY_READER_ONE_HAND + \'.b\''), '单手模式变化广播');
ok(extra.includes('SettingsBridge.notify(KEY_REST_REMINDER_MINUTES'), '休息提醒时长变化广播');
const applyP = page.slice(page.indexOf('private applyPrescription('), page.indexOf('private applyPrescription(') + 700);
ok(applyP.includes('this.applyPrescriptionExtras(p);'), '应用处方同时应用扩展偏好');
ok(applyP.includes('this.rememberUndo();'), '应用处方前记录撤销快照');
const fixFn = page.slice(page.indexOf('private applyFixNoToast('), page.indexOf('private applyFixNoToast(') + 800);
ok(fixFn.includes('this.applyExtraField(field, issue.fixValue)'), '单项修复按 fixField 回落到扩展偏好');
const allFn = page.slice(page.indexOf('private applyAllSuggestions('), page.indexOf('private applyAllSuggestions(') + 1400);
ok(allFn.includes("!it.passed && it.fixField.length > 0"), '全部采用只收未通过且带 fixField 的项');
ok(allFn.includes("fixes[i].id !== 'line_length'"), '先修其它项');
ok(allFn.includes("fixes[i].id === 'line_length'"), '每行字数放最后修，避免被覆盖');
ok(allFn.includes('this.rememberUndo();'), '全部采用只记一次撤销快照');
const undoFn = page.slice(page.indexOf('private undo('), page.indexOf('private undo(') + 1400);
ok(undoFn.includes("this.applyExtraField('oneHand', snap.oneHand ? 1 : 0)"), '撤销恢复单手模式');
ok(undoFn.includes("this.applyExtraField('eyeOn', snap.eyeOn ? 1 : 0)"), '撤销恢复护眼');
const snapCls = page.slice(page.indexOf('class CheckupUndoSnapshot'), page.indexOf('class CheckupUndoSnapshot') + 700);
ok(snapCls.includes('layout: AppSettings;') && snapCls.includes('textWeight: number'), '撤销快照含版式与扩展偏好');

console.log('\n【4】体检页 UI 与处方码文案');
ok(page.includes("Button('全部采用建议')"), '提供「全部采用建议」按钮');
ok(page.includes('this.applyAllSuggestions()'), '按钮调用 applyAllSuggestions');
ok(page.includes('有 ${this.fixableCount()} 项可一键调整'), '展示可一键调整项数');
ok(page.includes('${item.fixField}|${item.fixValue}'), 'ForEach key 含 fixField/fixValue（修复值变化能刷新）');
ok(page.includes('通过 ${this.report.passedCount} 项，建议调整 ${this.report.warnCount} 项，提示 ${this.report.infoCount} 项'),
  '底部统计加入提示项');
ok(page.includes("Button('去开启')"), '提示级但可一键开启的项给出入口');
ok(page.includes("placeholder: '粘贴 LD1- / LD2- 处方码'"), '输入框文案兼容 LD1/LD2');
ok(page.includes('先粘贴 LD1- 或 LD2- 开头的处方码'), '空输入提示兼容 LD1/LD2');
ok(page.includes('处方码无效（需 LD1- / LD2- 开头且内容完整）'), '无效提示兼容 LD1/LD2');
const importFn = page.slice(page.indexOf('private importPrescriptionCode('), page.indexOf('private importPrescriptionCode(') + 1500);
ok(importFn.includes('if (p.version < 2)'), '导入 LD1- 时补齐当前阅读偏好（不改用户开关）');
ok(importFn.includes('this.applyPrescription(p);'), '导入成功后应用处方');
ok(page.includes("Button('应用当前处方')"), '保留应用当前处方');
ok(page.includes("Button('复制处方码')"), '保留复制处方码');
ok(page.includes('this.extrasSummary(this.prescription)'), '处方摘要展示扩展偏好');
ok((page.match(/\.height\(HMOS_TOUCH_TARGET_MIN\)/g) || []).length >= 6, '按钮触控高度不低于最小触控区');

console.log('\n【5】阅读页配合');
const maxW = reader.slice(reader.indexOf('private readerMaxWidth()'), reader.indexOf('private readerMaxWidth()') + 400);
ok(maxW.includes('return readerMaxWidthFor(this.winWidth);'), '阅读页正文限宽复用核心层口径');
ok(reader.includes("from '../core/ReadingCheckup'"), '阅读页从核心层引入');
ok(reader.includes('private syncAutoTurnMirror(): void'), '自动翻页镜像方法存在');
ok(reader.includes('AppStorage.setOrCreate<boolean>(CHECKUP_AUTO_TURN_ON_KEY, this.autoTurnOn)'), '镜像开关');
ok(reader.includes('AppStorage.setOrCreate<number>(CHECKUP_AUTO_TURN_SECONDS_KEY, this.autoTurnSeconds)'), '镜像间隔');
const toggleAuto = reader.slice(reader.indexOf('private toggleAutoTurn('), reader.indexOf('private toggleAutoTurn(') + 500);
ok(toggleAuto.includes('this.syncAutoTurnMirror();'), '切换自动翻页时镜像');
const setAuto = reader.slice(reader.indexOf('private setAutoTurnSeconds('), reader.indexOf('private setAutoTurnSeconds(') + 400);
ok(setAuto.includes('this.syncAutoTurnMirror();'), '改自动翻页间隔时镜像');
const tick = reader.slice(reader.indexOf('private onAutoTurnTick('), reader.indexOf('private onAutoTurnTick(') + 1000);
ok(tick.includes('this.syncAutoTurnMirror();'), '自动翻页到全书末尾停止时镜像');
ok(reader.includes("this.loadEyeSettings().catch((): void => {});"), '体检返回后重读护眼设置');
ok(core.includes("CHECKUP_AUTO_TURN_ON_KEY: string = 'readerAutoTurnOn'"), '核心层导出镜像键');

console.log(`\n通过 ${pass}，失败 ${fail}`);
process.exit(fail === 0 ? 0 : 1);
