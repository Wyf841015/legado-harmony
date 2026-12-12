/**
 * P2-1 / P2-3 回归：定时器离页清理 + 设置调用 await 顺序。
 * ReaderPage 是 @Component，用静态断言锁住链路；行为验证靠编译 + 真机。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const src = fs.readFileSync(
  path.join(__dirname, '..', 'entry/src/main/ets/pages/ReaderPage.ets'), 'utf8');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}`); }
}

console.log('\n== 1. 一次性定时器统一清理 ==');
ok('defer 方法存在', src.includes('private defer(ms: number, cb: () => void): void'));
ok('clearDeferred 方法存在', src.includes('private clearDeferred(): void'));
ok('defer 回调判活', src.includes('if (this.pageDestroyed) {\n        return;\n      }\n      cb();'));
ok('4 处 scrollTo 改走 defer', (src.match(/this\.defer\((16|40|60),/g) || []).length === 4);
{
  const i = src.indexOf('aboutToDisappear(): void {');
  const body = src.slice(i, i + 600);
  ok('离页清 pendingTimeouts', body.includes('this.clearDeferred()'));
  ok('离页清 repaginateTimer', body.includes('clearTimeout(this.repaginateTimer)'));
  ok('清理后置 -1', body.includes('this.repaginateTimer = -1'));
}

console.log('\n== 2. 设置调用 await + catch ==');
const methods = [
  'stepFontSize', 'setChineseConvert', 'setThemeMode', 'setFontFamily',
  'setLineSpacing', 'setParagraphSpacing', 'setReplaceRuleEnabled', 'setReSegmentEnabled'
];
for (const m of methods) {
  ok(`${m} 有 await`, src.includes(`await this.vm.${m}(`));
}
ok('8 处均有 catch 日志', (src.match(/\[Reader\] set[A-Za-z]+ failed/g) || []).length >= 8);
ok('changeXxx 改为 async', (src.match(/private async change[A-Za-z]+\(/g) || []).length >= 4);

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
