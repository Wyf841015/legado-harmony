/**
 * JSONPath 语义测试（对照 com.jayway.jsonpath，即 legado 的 JSON 取值引擎）。
 *
 * 重点：
 *   ① 过滤器语法（比较 / 逻辑 / 正则 / 存在性 / 括号）
 *   ② 脚本下标 —— 快路径 [(@.length-N)] 与新加的通用 [(@.任意表达式)] 必须同结果
 *   ③ 三个公开取值口（read / readString…）的返回形态差异，这是书源最容易踩的地方
 *
 * 运行：node test/jsonpath_semantics_test.js
 */
'use strict';
const U = require('./rule_test_util');
const { loadEts, ok, eq, report } = U;

const { JsonPath } = loadEts('rule/jsonpath/JsonPath.ets');

const J = {
  code: 0,
  data: {
    list: [
      { name: '书A', price: 12, author: '张三', tags: ['x', 'y'] },
      { name: '书B', price: 30, author: '李四' },
      { name: '书C', price: 8, author: '王五', tags: [] },
    ],
    nested: { list: [{ name: '深一' }] },
    total: 3,
    flag: true,
  },
};

function main() {
  /* ── ① 路径与选择 ── */
  console.log('\n[1] 路径与选择');
  eq(JsonPath.select(J, '$.data.list[*].name'), ['书A', '书B', '书C'], '[*]');
  eq(JsonPath.select(J, '$..name'), ['书A', '书B', '书C', '深一'], '..name 递归（含嵌套层）');
  eq(JsonPath.select(J, '$.data.list[0].name'), ['书A'], '[0]');
  eq(JsonPath.select(J, '$.data.list[-1].name'), ['书C'], '[-1] 从末尾');
  eq(JsonPath.select(J, '$.data.list[0,2].name'), ['书A', '书C'], '[0,2] 多选');
  eq(JsonPath.select(J, "$.data.list[0]['name']"), ['书A'], "['name'] 引号键");
  eq(JsonPath.select(J, '$.data.total'), [3], '标量取值');

  /* ── ② 切片 ── */
  console.log('\n[2] 切片');
  eq(JsonPath.select(J, '$.data.list[0:2].name'), ['书A', '书B'], '[0:2]');
  eq(JsonPath.select(J, '$.data.list[1:].name'), ['书B', '书C'], '[1:]');
  eq(JsonPath.select(J, '$.data.list[:2].name'), ['书A', '书B'], '[:2]');
  eq(JsonPath.select(J, '$.data.list[::-1].name'), ['书C', '书B', '书A'], '[::-1] 逆序');

  /* ── ③ 过滤器 ── */
  console.log('\n[3] 过滤器');
  eq(JsonPath.select(J, '$.data.list[?(@.price>10)].name'), ['书A', '书B'], '> 比较');
  eq(JsonPath.select(J, '$.data.list[?(@.price>=30)].name'), ['书B'], '>=');
  eq(JsonPath.select(J, "$.data.list[?(@.author=='李四')].name"), ['书B'], '== 字符串');
  eq(JsonPath.select(J, "$.data.list[?(@.author!='李四')].name"), ['书A', '书C'], '!=');
  eq(JsonPath.select(J, '$.data.list[?(@.price>10 && @.price<20)].name'), ['书A'], '&& 组合');
  eq(JsonPath.select(J, '$.data.list[?(@.price>25 || @.price<10)].name'), ['书B', '书C'], '|| 组合');
  eq(JsonPath.select(J, '$.data.list[?(@.tags)].name'), ['书A', '书C'], '存在性（空数组也算存在）');
  eq(JsonPath.select(J, '$.data.list[?(@.nope)].name'), [], '不存在的键 → 空');
  eq(JsonPath.select(J, '$.data.list[?(@.name =~ /书[AB]/)].name'), ['书A', '书B'], '=~ 正则');

  /* ── ④ 脚本下标：快路径与通用路径同结果 ── */
  console.log('\n[4] 脚本下标');
  eq(JsonPath.select(J, '$.data.list[(@.length-1)].name'), ['书C'], '快路径 length-1');
  eq(JsonPath.select(J, '$.data.list[(@.length-3)].name'), ['书A'], '快路径 length-3');
  eq(JsonPath.select(J, '$.data.list[(@.length*1-1)].name'), ['书C'],
    '通用表达式 length*1-1（快路径不认，走 JS 求值）');
  eq(JsonPath.select(J, '$.data.list[(@.length-2)].name'), ['书B'], '通用/快路径一致性');
  eq(JsonPath.select(J, '$.data.list[(@.length-0)].name'), [], '越界 → 空（不抛错）');
  // 畸形括号：行为是「忽略该段、不抛错」，不保证返回空（既有行为，见文档已知差异）
  ok(Array.isArray(JsonPath.select(J, '$.data.list[(@.badSyntax()]')), '畸形脚本下标不抛错');
  eq(JsonPath.select(J, '$.data.list[(@.nope.nope())].name'), [], '表达式求值失败 → 空');

  /* ── ⑤ 尾部函数 ── */
  console.log('\n[5] 尾部函数');
  eq(JsonPath.select(J, '$.data.list.length()'), [3], 'length()');
  eq(JsonPath.select(J, '$.data.list.min()'), [8], 'min()');
  eq(JsonPath.select(J, '$.data.list[?(@.price)].price.max()'), [30], 'max() 取所有 price');
  // 已知差异：空数组不参与 length() 产出（jayway 会给 0）。书源里罕见，登记备查
  eq(JsonPath.select(J, '$.data.list[*].tags').length, 2, '.tags 逐项（空数组保留）');
  eq(JsonPath.select(J, '$.data.list[*].tags.length()'), [2], 'length() 跳过空数组（已知差异）');

  /* ── ⑥ 取值口形态 ── */
  console.log('\n[6] 公开取值口');
  eq(JsonPath.read(J, '$.data.list[0].name'), '书A', 'read() 返回首个值本身');
  eq(JsonPath.read(J, '$.no.such'), null, 'read() 未命中返回 null');
  eq(JsonPath.readString(J, '$.data.list[*].name'), '书A\n书B\n书C', 'readString 多值用换行连接');
  eq(JsonPath.readString(J, '$.data.list[0].name'), '书A', 'readString 单值');
  eq(JsonPath.readStringList(J, '$.data.list[*].name'), ['书A', '书B', '书C'], 'readStringList');
  eq(JsonPath.readNumber(J, '$.data.total', -1), 3, 'readNumber');
  eq(JsonPath.readBoolean(J, '$.data.flag', false), true, 'readBoolean');
  eq(JsonPath.readBoolean(J, '$.data.nope', false), false, 'readBoolean 未命中取默认');
  ok(JsonPath.exists(J, '$.data.list'), 'exists 命中');
  ok(!JsonPath.exists(J, '$.data.nope'), 'exists 未命中');

  /* ── ⑦ 异常与边界 ── */
  console.log('\n[7] 边界');
  eq(JsonPath.select(J, '$.data.list[99].name'), [], '越界下标 → 空');
  eq(JsonPath.select(J, '$.no.such.path'), [], '不存在的路径 → 空');
  eq(JsonPath.select(J, ''), [], '空路径 → 空');
  eq(JsonPath.select(null, '$.a'), [], 'null 根 → 空');
  eq(JsonPath.select({ a: { b: [1, 2] } }, '$..b[*]'), [1, 2], '递归 + 通配（展开数组）');

  report('JSONPath 语义');
}

main();
