/**
 * A3 回归：朗读跟读悬浮窗。
 * 子窗口真机行为静态测不了，这里锁住「事件链路 + 三坑规避 + 联动」。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const ROOT = path.join(__dirname, '..');
const read = (p) => fs.readFileSync(path.join(ROOT, p), 'utf8');

const pages = JSON.parse(read('entry/src/main/resources/base/profile/main_pages.json')).src;
const ctrl = read('entry/src/main/ets/readaloud/ReadAloudController.ets');
const page = read('entry/src/main/ets/pages/AloudOriginalPage.ets');
const win = read('entry/src/main/ets/playback/AloudOriginalWindow.ets');
const bar = read('entry/src/main/ets/ui/AloudFloatOverlay.ets');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}`); }
}

console.log('\n== 1. 句子事件链路 ==');
ok('事件 ID 常量导出', ctrl.includes('export const ALOUD_SENTENCE_EVENT'));
ok('控制器发事件', ctrl.includes('emitter.emit(filter, payload)'));
ok('事件带文本', ctrl.includes('{ text: this.speakText(unit.segment.text) }'));
ok('页面订阅', page.includes('emitter.on(this.filter, this.onSentence)'));
ok('页面取消订阅', page.includes('emitter.off(ALOUD_SENTENCE_EVENT'));
ok('页面注册进 main_pages', pages.includes('pages/AloudOriginalPage'));

console.log('\n== 2. 子窗口三坑规避 ==');
ok('不设透明背景', !win.includes('setWindowBackgroundColor'));
ok('隐藏用 moveWindowTo', win.includes('moveWindowTo(OFFSCREEN_X, OFFSCREEN_Y)'));
ok('隐藏不 destroy', !win.slice(win.indexOf('static async hide()')).includes('destroyWindow'));
ok('先 show 再 resize', win.indexOf('showWindow()') < win.indexOf('fresh.resize('));
ok('下移避开状态栏(y=120)', win.includes(', 120)'));
ok('加高到 200vp', win.includes(', 200)'));
ok('不抢焦点', win.includes('setWindowFocusable(false)'));
ok('失败清理半成品', win.includes('fresh.destroyWindow()'));

console.log('\n== 3. 与播控胶囊联动 ==');
ok('胶囊 show 时拉起跟读窗', bar.includes('AloudOriginalWindow.show()'));
ok('联动挂在真正的 Overlay 上', bar.includes('static show(): void') && bar.includes('static hide(): void'));
ok('胶囊 hide 时收起跟读窗', bar.includes('AloudOriginalWindow.hide()'));
ok('跟读窗不依赖 ViewModel', !page.includes('MarkingViewModel') && !page.includes('ReadBookViewModel'));

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
