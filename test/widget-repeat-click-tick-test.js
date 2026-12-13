/** 卡片重复点击：时间戳令牌强制触发消费（第二次点击失效修复） */
'use strict';
const fs = require('fs'), path = require('path');
const ROOT = path.join(__dirname, '..');
const read = (p) => fs.readFileSync(path.join(ROOT, p), 'utf8');
const e = read('entry/src/main/ets/entryability/EntryAbility.ets');
const b = read('entry/src/main/ets/pages/BookshelfPage.ets');
let pass = 0, fail = 0;
function ok(n, c) { if (c) { pass++; console.log(`  ✓ ${n}`); } else { fail++; console.log(`  ✗ ${n}`); } }
console.log('\n== 卡片重复点击（时间戳令牌）==');
ok('stashBookUrl 写 widgetNavTs', e.includes("AppStorage.setOrCreate<number>('widgetNavTs', Date.now())"));
ok('写令牌在 bookUrl 之后', e.indexOf("setOrCreate<string>('pendingOpenBookUrl'") < e.indexOf("setOrCreate<number>('widgetNavTs'"));
ok('BookshelfPage 监听令牌', /@StorageLink\('widgetNavTs'\) @Watch\('onWidgetNavTsChanged'\)/.test(b));
ok('Watch 回调消费', /onWidgetNavTsChanged\(\): void \{\s*this\.consumePendingBookUrl\(\);/.test(b));
console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
