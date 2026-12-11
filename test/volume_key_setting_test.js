/**
 * 音量键翻页接线单测（静态断言）。
 *
 * 起因：设置页把 SWITCH 一律存到 `${key}.b`（SettingsListShell.setBool），
 * 而阅读页初版读的是不带 .b 的 key —— 开关看起来拨上了，实际永远读到默认值 0，
 * 功能完全不生效。这类「写入键/读取键差个后缀」的 bug 编译期查不出来，
 * 静态断言至少能防止以后改 key 时再漏。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const ROOT = path.join(__dirname, '..');
const ETS = path.join(ROOT, 'entry/src/main/ets');
const read = (p) => fs.readFileSync(path.join(ETS, p), 'utf8');

const defs = read('settings/SettingsPageDefs.ets');
const shell = read('ui/SettingsListShell.ets');
const reader = read('pages/ReaderPage.ets');

let pass = 0, fail = 0;
function ok(name, cond, extra) {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}${extra !== undefined ? ' → ' + extra : ''}`); }
}

console.log('\n== 1. 开关定义 ==');
ok('设置页定义了 volumeKeyPage', defs.includes("sw('setting.other.volumeKeyPage'"));

console.log('\n== 2. 写入口径（SettingsListShell）==');
ok('SWITCH 写 ${key}.b', shell.includes('AppPrefs.setNumber(ctx, `${key}.b`'));
ok('SWITCH 读 ${key}.b', shell.includes('AppPrefs.getNumber(ctx, `${it.key}.b`'));

console.log('\n== 3. 阅读页读取口径必须带 .b ==');
ok('读取带 .b 后缀', reader.includes("AppPrefs.getNumber(ctx, 'setting.other.volumeKeyPage.b'"));
ok('没有读无后缀的旧 key', !reader.includes("AppPrefs.getNumber(ctx, 'setting.other.volumeKeyPage'"));

console.log('\n== 4. 事件接线（inputConsumer，不用组件 onKeyEvent）==');
ok('用 inputConsumer.on 注册 keyPressed', reader.includes("inputConsumer.on('keyPressed'"));
ok('注册了音量上下键', reader.includes('KeyCode.KEYCODE_VOLUME_UP') && reader.includes('KeyCode.KEYCODE_VOLUME_DOWN'));
ok('离开页面注销', reader.includes("inputConsumer.off('keyPressed'"));
ok('没有再挂根容器 onKeyEvent', !reader.includes('.onKeyEvent('));
ok('有节流', reader.includes('volumeKeyAt < 250'));
ok('翻页调了既有函数', reader.includes('this.turnPageBackward()') && reader.includes('this.turnPageForward()'));

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
