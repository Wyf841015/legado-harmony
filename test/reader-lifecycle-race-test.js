/**
 * P1-3 / P1-4 回归：阅读页异步回调的判活接线。
 *
 * ReaderPage 是 @Component struct，Node 里实例化不了；用静态断言锁住
 * 「字段声明 → 离页置位 → await 后判活 → 过期快照 release」四段链路。
 * 每段都必须是真代码片段，不靠方法名猜测。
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

console.log('\n== 1. 判活字段 ==');
ok('pageDestroyed 字段声明', src.includes('private pageDestroyed: boolean = false'));
ok('captureGen 字段声明', src.includes('private captureGen: number = 0'));
ok('aboutToAppear 重置标志', src.includes('this.pageDestroyed = false'));

console.log('\n== 2. 离页置位（必须在清理之前）==');
{
  const i = src.indexOf('aboutToDisappear(): void {');
  const body = src.slice(i, i + 500);
  const dead = body.indexOf('this.pageDestroyed = true');
  const unreg = body.indexOf('this.unregisterVolumeKeys()');
  ok('aboutToDisappear 置 pageDestroyed=true', dead > -1);
  ok('置位在 unregister 之前', dead > -1 && unreg > -1 && dead < unreg);
  ok('离页递增 captureGen', body.includes('this.captureGen = this.captureGen + 1'));
}

console.log('\n== 3. P1-4 音量键注册判活 ==');
{
  const i = src.indexOf('private async loadVolumeKeySetting()');
  const body = src.slice(i, i + 900);
  const awaited = body.indexOf('await AppPrefs.getNumber');
  const guarded = body.indexOf('if (this.pageDestroyed)');
  const registered = body.indexOf('this.registerVolumeKeys()');
  ok('读取偏好是 await', awaited > -1);
  ok('await 之后有判活', guarded > awaited);
  ok('判活在注册之前', guarded > -1 && registered > -1 && guarded < registered);
  ok('销毁后直接 return', body.slice(guarded, guarded + 90).includes('return'));
}

console.log('\n== 4. P1-3 快照代次与释放 ==');
{
  const i = src.indexOf('private capturePageSnapshot()');
  const body = src.slice(i, i + 1000);
  ok('抓图前递增代次', body.includes('this.captureGen = gen'));
  ok('回调闭包携带 gen', body.includes('gen !== this.captureGen'));
  ok('判活包含 pageDestroyed', body.includes('this.pageDestroyed'));
  ok('过期帧 release', body.includes('pm.release()'));
  ok('release 后才 return', body.indexOf('pm.release()') < body.indexOf('return;'));
  ok('未过期才写 curlSnapshot', body.indexOf('this.curlSnapshot = pm') > body.indexOf('return;'));
}

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
