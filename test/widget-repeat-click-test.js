/**
 * 服务卡片二次点击回归：
 * 根因是 onNewIntent 里先写 pendingOpenBookUrl（触发 BookshelfPage 的 @Watch
 * 同步消费），后写 widgetContinueRead。第二次点击时标记还是上次消费后的 false，
 * 于是走了普通深链分支（落书籍详情）而非直达阅读，表现为"再点进不去"。
 * 冷启动正常是因为 onCreate 时 BookshelfPage 尚未创建、没有 Watch 监听。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const ROOT = path.join(__dirname, '..');
const ability = fs.readFileSync(path.join(ROOT, 'entry/src/main/ets/entryability/EntryAbility.ets'), 'utf8');
const shelf = fs.readFileSync(path.join(ROOT, 'entry/src/main/ets/pages/BookshelfPage.ets'), 'utf8');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}`); }
}

console.log('\n== 1. 写入顺序：标记必须先于 URL ==');
const m = ability.match(/private stashBookUrl[\s\S]*?\n  }/);
const body = m === null ? '' : m[0];
const iMark = body.indexOf("setOrCreate<boolean>('widgetContinueRead'");
const iUrl = body.indexOf("setOrCreate<string>('pendingOpenBookUrl'");
ok('stashBookUrl 存在', body.length > 0);
ok('先写 widgetContinueRead', iMark >= 0);
ok('后写 pendingOpenBookUrl', iUrl >= 0);
ok('顺序正确（标记在 URL 之前）', iMark >= 0 && iUrl >= 0 && iMark < iUrl,
  `mark=${iMark} url=${iUrl}`);

console.log('\n== 2. 消费端依赖 ==');
ok('pendingBookUrl 有 @Watch', /@StorageLink\('pendingOpenBookUrl'\)\s*@Watch/.test(shelf));
ok('消费时检查 widgetContinueRead', shelf.includes("AppStorage.get<boolean>('widgetContinueRead') === true"));
ok('消费成功后清标记', shelf.includes("setOrCreate<boolean>('widgetContinueRead', false)"));
ok('消费成功后清 URL', shelf.includes('this.pendingBookUrl = '));

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
