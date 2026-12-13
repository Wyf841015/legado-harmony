/**
 * 服务卡片：全书型联动 + 点击直达 验证。
 */
'use strict';
const fs = require('fs'), path = require('path');
const ROOT = path.join(__dirname, '..');
const read = (p) => fs.readFileSync(path.join(ROOT, p), 'utf8');
const w = read('entry/src/main/ets/utils/WidgetSnapshot.ets');
const r = read('entry/src/main/ets/pages/ReaderPage.ets');
const m = read('entry/src/main/ets/pages/MangaReaderPage.ets');
const a = read('entry/src/main/ets/pages/AudioPlayPage.ets');
const v = read('entry/src/main/ets/pages/VideoPlayPage.ets');
const e = read('entry/src/main/ets/entryability/EntryAbility.ets');
let pass = 0, fail = 0;
function ok(n, c) { if (c) { pass++; console.log(`  ✓ ${n}`); } else { fail++; console.log(`  ✗ ${n}`); } }

console.log('\n== 全书型卡片联动 ==');
ok('公共入口 syncFromReader', /static syncFromReader\(ctx: common\.Context/.test(w));
ok('空 bookUrl 不写空快照', w.includes('bookUrl.length === 0'));
ok('文字书联动', r.includes('WidgetSnapshot.syncFromReader('));
ok('漫画联动', m.includes('WidgetSnapshot.syncFromReader(') && m.includes('第 '));
ok('音频联动', a.includes('WidgetSnapshot.syncFromReader(') && a.includes('有声书'));
ok('视频联动', v.includes('WidgetSnapshot.syncFromReader(') && v.includes('视频'));

console.log('\n== 点击直达（want.parameters.params 解析）==');
ok('解析 packed params', e.includes("want.parameters?.params as string | undefined"));
ok('JSON.parse(params)', e.includes('JSON.parse(packed)'));
ok('取 bookUrl', e.includes("obj['bookUrl']"));
ok('取 target', e.includes("obj['target']"));
ok('兼容普通深链直传', e.includes('want.parameters?.bookUrl as string | undefined'));
ok('卡片传 continue_read', read('entry/src/main/ets/widget/pages/ContinueReadCard.ets').includes("target: 'continue_read'"));

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
