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
const { toggleKey, selectAllKeys, clearKeys, moveKey, rankOf } = RB;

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

U.finish();
