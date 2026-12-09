/**
 * 发现页：过滤「无发现功能」的书源。
 *
 * 背景：书源导入后常见「enabledExplore 开关开着、但 exploreUrl 是空的」，
 * 这种源列在发现页里点进去是空列表，纯属假入口。
 * 现在打开发现页就直接不列它们。
 *
 * 三道关都必须过：启用 → 开了发现开关 → 真有 exploreUrl。
 * 而且**可见行和分组计数必须是同一个口径**，否则会出现
 * 「分组写着 5 个源，点进去只有 3 个」。
 *
 * 静态断言（纯 node，不需要 Database / ArkUI 运行时）。
 */
'use strict';
const fs = require('fs');
const path = require('path');

const __ROOT = path.resolve(__dirname, '..');
const dao = fs.readFileSync(
  path.join(__ROOT, 'entry/src/main/ets/data/dao/BookSourceDao.ets'), 'utf8');
const vm = fs.readFileSync(
  path.join(__ROOT, 'entry/src/main/ets/viewmodel/ExploreViewModel.ets'), 'utf8');

let pass = 0, fail = 0;
function ok(name, cond) {
  if (cond) {
    pass++;
    console.log(`  ✓ ${name}`);
  } else {
    fail++;
    console.log(`  ✗ ${name}`);
  }
}

console.log('== 1. DAO：SQL 层就滤掉无 exploreUrl 的源 ==');
ok('explorePartRows 保留启用+发现开关过滤',
  /where enabled = 1 and enabledExplore = 1/.test(dao));
ok('explorePartRows 增加 exploreUrl 非空过滤',
  /exploreUrl is not null and trim\(exploreUrl\) <> ''/.test(dao));
ok('exploreUrl 过滤与 enabled 过滤在同一个 where 里',
  /where enabled = 1 and enabledExplore = 1'[\s\S]{0,200}?trim\(exploreUrl\)/.test(dao));

console.log('\n== 2. 内存兜底：旧快照也不会漏进来 ==');
ok('有统一的 isDiscoverable 判断',
  /private isDiscoverable\(s: ExploreSourcePartRow\): boolean \{[\s\S]{0,120}?s\.enabled && s\.exploreUrl\.trim\(\)\.length > 0/.test(vm));

console.log('\n== 3. 可见行走统一判断 ==');
ok('rebuildVisible 用 isDiscoverable 过滤',
  /rebuildVisible[\s\S]{0,600}?if \(!this\.isDiscoverable\(s\)\) \{\s*continue;/.test(vm));
ok('rebuildVisible 不再只看 enabled',
  !/rebuildVisible[\s\S]{0,600}?if \(!s\.enabled\) \{\s*continue;/.test(vm));

console.log('\n== 4. 分组计数与可见行同口径（防「写着5个点进去3个」）==');
ok('rebuildGroupOptions 用 isDiscoverable 过滤',
  /rebuildGroupOptions[\s\S]{0,700}?if \(!this\.isDiscoverable\(this\.sources\[i\]\)\) \{\s*continue;/.test(vm));
ok('「全部」计数用过滤后的 visibleCount，不再用 sources.length',
  /EXPLORE_GROUP_ALL, '全部', visibleCount\)/.test(vm) &&
  !/EXPLORE_GROUP_ALL, '全部', this\.sources\.length\)/.test(vm));

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
