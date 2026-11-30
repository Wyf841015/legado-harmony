/**
 * 规则页多选/重排纯逻辑测试（P2-10）
 * 运行：node test/rule_batch_test.js
 * 真源码转译，无 SDK 依赖。
 */
'use strict';
const path = require('path');
const U = require('./ai_test_util');
const { eq, ok, loadEts, ETS } = U;

const RB = loadEts(path.join(ETS, 'viewmodel/RuleBatch.ets'));
const { toggleKey, selectAllKeys, clearKeys, moveKey, rankOf, invertKeys, moveToEdgeKeys,
  splitGroupList, renameGroupInList, removeGroupFromList } = RB;

console.log('载入模块：RuleBatch ' + (typeof toggleKey === 'function' ? 'OK' : 'FAIL'));

console.log('\n[1] 勾选');
{
  const a = ['a', 'b'];
  const b = toggleKey(a, 'c');
  eq(a.length, 2, '不修改入参');
  eq(b.length, 3, '新增一项');
  ok(b.indexOf('c') >= 0, '包含新项');
  const c = toggleKey(b, 'c');
  eq(c.length, 2, '再次点击取消');
  eq(selectAllKeys(a).join(','), 'a,b', '全选复制');
  ok(selectAllKeys(a) !== a, '全选返回新数组');
  eq(clearKeys().length, 0, '清空');
}

console.log('\n[2] 重排');
{
  const keys = ['a', 'b', 'c', 'd'];
  const moved = moveKey(keys, 3, 0);
  eq(moved.join(','), 'd,a,b,c', '末项移到首位');
  eq(keys.join(','), 'a,b,c,d', '不修改入参');
  eq(moveKey(keys, 1, 1).join(','), 'a,b,c,d', '同位置不变');
  eq(moveKey(keys, -1, 2).join(','), 'a,b,c,d', '非法起点不变');
  eq(moveKey(keys, 0, 99).join(','), 'a,b,c,d', '非法终点不变');
  eq(rankOf(moved, 'c'), 3, '序号可查');
  eq(rankOf(moved, 'x'), -1, '未知项 -1');
}

// ── 反选 ──
{
  const all = ['a', 'b', 'c', 'd'];
  eq(invertKeys(all, []).join(','), 'a,b,c,d', '反选：全不选→全选');
  eq(invertKeys(all, ['a', 'b', 'c', 'd']).join(','), '', '反选：全选→全不选');
  eq(invertKeys(all, ['b', 'd']).join(','), 'a,c', '反选：反转中间项');
  eq(invertKeys(all, ['x']).join(','), 'a,b,c,d', '反选：选中不存在的项不影响');
  // 只按可见范围算：不可见的 'z' 不该被勾上
  eq(invertKeys(['a', 'b'], ['z']).join(','), 'a,b', '反选：只反转可见范围');
  eq(all.join(','), 'a,b,c,d', '反选：不改入参');
}

// ── 批量置顶 / 置底 ──
{
  const all = ['a', 'b', 'c', 'd'];
  eq(moveToEdgeKeys(all, ['c', 'd'], true).join(','), 'c,d,a,b', '置顶：选中项提到最前');
  eq(moveToEdgeKeys(all, ['c', 'd'], false).join(','), 'a,b,c,d', '置底：本来就最后，顺序不变');
  eq(moveToEdgeKeys(all, ['a', 'b'], false).join(','), 'c,d,a,b', '置底：选中项压到最后');
  eq(moveToEdgeKeys(all, ['a', 'c'], true).join(','), 'a,c,b,d', '置顶：选中项相对顺序保持');
  eq(moveToEdgeKeys(all, ['b', 'd'], false).join(','), 'a,c,b,d', '置底：未选中项相对顺序保持');
  eq(moveToEdgeKeys(all, [], true).join(','), 'a,b,c,d', '未选中时不变');
  eq(all.join(','), 'a,b,c,d', '置顶/置底：不改入参');
}

// ── 分组串切分（分组 Tab 聚合 / 筛选都靠它） ──
{
  eq(splitGroupList('').join('|'), '', '空串 → 空数组');
  eq(splitGroupList('通用').join('|'), '通用', '单分组');
  eq(splitGroupList('通用,净化').join('|'), '通用|净化', '英文逗号');
  eq(splitGroupList('通用，净化').join('|'), '通用|净化', '中文逗号');
  eq(splitGroupList('通用;净化').join('|'), '通用|净化', '英文分号');
  eq(splitGroupList('通用；净化').join('|'), '通用|净化', '中文分号');
  eq(splitGroupList(' 通用 , 净化 ').join('|'), '通用|净化', '去首尾空白');
  eq(splitGroupList('通用,,净化').join('|'), '通用|净化', '跳过空项');
  eq(splitGroupList('通用,').join('|'), '通用', '尾部逗号不产生空项');
  eq(splitGroupList(',,,').join('|'), '', '全是分隔符 → 空数组');
  // 与核心实体同口径：值里含分隔符等价字符不被当普通字符
  eq(splitGroupList('未分组').join('|'), '未分组', '未分组是一个普通分组名');
}

// ── 分组重命名 / 删除（只认完全相等的那一段） ──
{
  eq(renameGroupInList('通用', '通用', '常用'), '常用', '重命名单分组');
  eq(renameGroupInList('通用,净化', '通用', '常用'), '常用,净化', '重命名多分组里的一段');
  eq(renameGroupInList('净化,通用', '通用', '常用'), '净化,常用', '重命名末尾那段');
  eq(renameGroupInList('通用', '通用净化', 'X'), '通用', '不误伤包含关系');
  eq(renameGroupInList('通用净化', '通用', 'X'), '通用净化', '不误伤反向包含');
  eq(renameGroupInList('净化', '通用', 'X'), '净化', '没命中原样返回');
  eq(renameGroupInList(' 通用 , 净化 ', '通用', '常用'), '常用,净化', '命中时重建（顺带规范化）');
  eq(renameGroupInList(' 通用 , 净化 ', '不存在', 'X'), ' 通用 , 净化 ', '没命中不改格式');
  eq(renameGroupInList('', '通用', 'X'), '', '空串安全');

  eq(removeGroupFromList('通用', '通用'), '', '删唯一分组→空串');
  eq(removeGroupFromList('通用,净化', '通用'), '净化', '删前段');
  eq(removeGroupFromList('净化,通用', '通用'), '净化', '删后段');
  eq(removeGroupFromList('通用,净化,通识', '净化'), '通用,通识', '删中段');
  eq(removeGroupFromList('通用净化', '通用'), '通用净化', '不误伤包含关系');
  eq(removeGroupFromList('净化', '通用'), '净化', '没命中原样返回');
  eq(removeGroupFromList(' 通用 , 净化 ', '不存在'), ' 通用 , 净化 ', '没命中不改格式');
  eq(removeGroupFromList('', '通用'), '', '空串安全');
}

U.finish();
