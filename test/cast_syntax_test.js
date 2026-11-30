/**
 * 多角色识别符号单测（core/CastSyntax.ets）。
 *
 * 这些规则一旦算错，表现是「朗读时角色标记解析不出来 / 名字被吞掉」——
 * 而且很难在真机上一眼看出来，所以按纯函数全覆盖。
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

function transpile(file) {
  return ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: {
      target: ts.ScriptTarget.ES2020,
      module: ts.ModuleKind.CommonJS,
    },
  }).outputText;
}

const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) {
    return cache.get(file).exports;
  }
  const mod = { exports: {} };
  cache.set(file, mod);
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, (spec) => {
    if (!spec.startsWith('.')) {
      return {};
    }
    let p = path.resolve(path.dirname(file), spec);
    if (!p.endsWith('.ets')) {
      p += '.ets';
    }
    return loadEts(p);
  });
  return mod.exports;
}

const C = loadEts(path.join(ETS, 'core/CastSyntax.ets'));
const { CastSyntaxConfig, CastSyntaxError } = C;

let pass = 0;
let fail = 0;
const ok = (n, c, x) => {
  if (c) {
    pass++;
    console.log(`  ✓ ${n}`);
  } else {
    fail++;
    console.log(`  ✗ ${n}${x !== undefined ? ' → ' + x : ''}`);
  }
};

console.log('\n== 1. 默认配置 ==');
{
  const d = new CastSyntaxConfig();
  ok('默认符号', d.markStart === '<<' && d.markEnd === '>>'
    && d.poolStart === '（' && d.poolEnd === '）',
    JSON.stringify(d.values()));
  ok('默认配置合法', C.validateCastSyntax(d) === CastSyntaxError.NONE);
  ok('isDefault 判定', C.isDefaultCastSyntax(d) === true);
  const other = new CastSyntaxConfig('[[', ']]', '（', '）');
  ok('改过就不是默认', C.isDefaultCastSyntax(other) === false);
  ok('clone 改字段不污染原对象', (() => {
    const c = d.clone();
    c.markStart = '[[';
    return d.markStart === '<<' && c.markStart === '[[';
  })());
}

console.log('\n== 2. 整组校验 ==');
{
  const empty = new CastSyntaxConfig('', '>>', '（', '）');
  ok('空符号 → EMPTY', C.validateCastSyntax(empty) === CastSyntaxError.EMPTY);
  const blank = new CastSyntaxConfig('<<', '  ', '（', '）');
  ok('纯空格 → EMPTY', C.validateCastSyntax(blank) === CastSyntaxError.EMPTY);
  const long = new CastSyntaxConfig('<<<<<', '>>', '（', '）');
  ok('超长 → TOO_LONG', C.validateCastSyntax(long) === CastSyntaxError.TOO_LONG);
  const four = new CastSyntaxConfig('<<<<', '>>', '（', '）');
  ok('恰好 4 字符合法', C.validateCastSyntax(four) === CastSyntaxError.NONE);
  const clash = new CastSyntaxConfig('<<', '>>', '<<', '）');
  ok('池起始与包裹符撞车 → DUPLICATED', C.validateCastSyntax(clash) === CastSyntaxError.DUPLICATED);
  const clashEnd = new CastSyntaxConfig('<<', '>>', '（', '>>');
  ok('池结束与包裹符撞车 → DUPLICATED',
    C.validateCastSyntax(clashEnd) === CastSyntaxError.DUPLICATED);
  const same = new CastSyntaxConfig('<<', '<<', '（', '）');
  ok('自身重复 → DUPLICATED', C.validateCastSyntax(same) === CastSyntaxError.DUPLICATED);
  ok('错误文案非空', C.castSyntaxErrorText(CastSyntaxError.EMPTY).length > 0
    && C.castSyntaxErrorText(CastSyntaxError.DUPLICATED).length > 0);
}

console.log('\n== 3. 名字合法性 ==');
{
  const d = new CastSyntaxConfig();
  ok('正常名字', C.isValidCastName(d, '张三') === true);
  ok('空名字', C.isValidCastName(d, '   ') === false);
  ok('超长名字', C.isValidCastName(d, '一'.repeat(25)) === false);
  ok('24 字刚好', C.isValidCastName(d, '一'.repeat(24)) === true);
  ok('含包裹符 → 非法', C.isValidCastName(d, '张<三') === false);
  ok('含池符号 → 非法', C.isValidCastName(d, '张（三') === false);
  ok('含逗号 → 非法', C.isValidCastName(d, '张三,李四') === false);
  ok('含中点正常（音译名要能用）', C.isValidCastName(d, '弗朗茨·罗库斯') === true);
}

console.log('\n== 4. 标记生成 ==');
{
  const d = new CastSyntaxConfig();
  ok('带池', C.markerTextOf(d, '张三', '男青年') === '<<张三（男青年）>>',
    C.markerTextOf(d, '张三', '男青年'));
  ok('不带池', C.markerTextOf(d, '张三', '') === '<<张三>>', C.markerTextOf(d, '张三', ''));
  ok('池空串只出角色标记', C.markerTextOf(d, '张三', '   ') === '<<张三>>');
  ok('非法名字 → 空串', C.markerTextOf(d, '张<三', '') === '');
  ok('名字超长被截断为 24 字',
    C.markerTextOf(d, '一'.repeat(30), '').length === '<<'.length + 24 + '>>'.length);
  const custom = new CastSyntaxConfig('[[', ']]', '【', '】');
  ok('自定义符号生效', C.markerTextOf(custom, '李四', '少女') === '[[李四【少女】]]',
    C.markerTextOf(custom, '李四', '少女'));
}

console.log('\n== 5. 标记解析 ==');
{
  const d = new CastSyntaxConfig();
  const withPool = C.parseMarkerOf(d, '<<张三（男青年）>>');
  ok('解析带池', withPool !== null && withPool.name === '张三' && withPool.pool === '男青年',
    JSON.stringify(withPool));
  const noPool = C.parseMarkerOf(d, '<<张三>>');
  ok('解析无池', noPool !== null && noPool.name === '张三' && noPool.pool === '', JSON.stringify(noPool));
  ok('前后空白容忍', (C.parseMarkerOf(d, '  <<张三>>  ') || {}).name === '张三');
  ok('缺尾符号 → null', C.parseMarkerOf(d, '<<张三') === null);
  ok('缺头符号 → null', C.parseMarkerOf(d, '张三>>') === null);
  ok('空标记 → null', C.parseMarkerOf(d, '<<>>') === null);
  ok('普通正文 → null', C.parseMarkerOf(d, '他说道') === null);
  ok('池缺右括号 → null', C.parseMarkerOf(d, '<<张三（男青年>>') === null);
  ok('生成 → 解析往返一致', (() => {
    const text = C.markerTextOf(d, '王五', '老者');
    const back = C.parseMarkerOf(d, text);
    return back !== null && back.name === '王五' && back.pool === '老者';
  })());
}

console.log('\n== 6. 预览 ==');
{
  const d = new CastSyntaxConfig();
  const text = C.previewTextOf(d);
  ok('预览含示例标记', text.indexOf('<<张三（男青年）>>') >= 0, text);
  ok('预览是整句', text.indexOf('说道') > 0);
}

console.log('\n== 7. 编解码 ==');
{
  const d = new CastSyntaxConfig('[[', ']]', '【', '】');
  const text = C.encodeCastSyntax(d);
  const back = C.decodeCastSyntax(text);
  ok('往返一致', back.markStart === '[[' && back.poolStart === '【', JSON.stringify(back.values()));
  ok('空串 → 默认', C.decodeCastSyntax('').markStart === '<<');
  ok('坏 JSON → 默认', C.decodeCastSyntax('nope{').markStart === '<<');
  ok('缺字段 → 该项默认',
    C.decodeCastSyntax('{"markStart":"[["}').markEnd === '>>',
    C.decodeCastSyntax('{"markStart":"[["}').markEnd);
  ok('超长字段 → 该项默认', C.decodeCastSyntax('{"markStart":"[[[[[["}').markStart === '<<');
  // 解出来互相冲突 → 整体回落默认（不能把坏配置灌进朗读链路）
  const conflicting = C.decodeCastSyntax('{"markStart":"<<","markEnd":">>","poolStart":"<<","poolEnd":"）"}');
  ok('冲突配置整体回落默认', conflicting.markStart === '<<' && conflicting.poolStart === '（',
    JSON.stringify(conflicting.values()));
}

console.log('\n== 8. 朗读侧去标记 ==');
{
  const d = new CastSyntaxConfig();
  // 单标记 + 正文
  const plan1 = C.speakPlanOf(d, '<<张三（男青年）>>说道：「来了。」');
  ok('标记被剥掉', plan1.text === '说道：「来了。」', plan1.text);
  ok('取到角色', plan1.role === '张三', plan1.role);
  ok('取到声音池', plan1.pool === '男青年', plan1.pool);

  // 无标记：原文不动
  const plan2 = C.speakPlanOf(d, '他说道：「来了。」');
  ok('无标记原文不动', plan2.text === '他说道：「来了。」' && plan2.role === '');
  ok('无标记不产生角色', plan2.pool === '');

  // 多个标记：全剥掉，角色取第一个
  const plan3 = C.speakPlanOf(d, '<<张三>>说<<李四>>答');
  ok('多标记全剥掉', plan3.text === '说答', plan3.text);
  ok('角色取第一个', plan3.role === '张三', plan3.role);

  // 半个标记（缺收尾）：不能吞正文
  const plan4 = C.speakPlanOf(d, '<<张三说了一半');
  ok('半截标记保留原文', plan4.text === '<<张三说了一半', plan4.text);

  // 标记里名字非法：保留原文（宁可不删）
  const plan5 = C.speakPlanOf(d, '<<张三,李四>>说话');
  ok('非法名字标记保留原文', plan5.text === '<<张三,李四>>说话', plan5.text);

  // 只有一个角色标记无池
  const plan6 = C.speakPlanOf(d, '<<王五>>');
  ok('只剥标记文本为空', plan6.text === '' && plan6.role === '王五');

  // 自定义符号
  const custom = new CastSyntaxConfig('[[', ']]', '【', '】');
  const plan7 = C.speakPlanOf(custom, '[[李四【少女】]]笑了');
  ok('自定义符号也能剥', plan7.text === '笑了' && plan7.role === '李四' && plan7.pool === '少女',
    JSON.stringify([plan7.text, plan7.role, plan7.pool]));

  // speakTextOf 只是 text 的快捷方式
  ok('speakTextOf 一致', C.speakTextOf(d, '<<张三>>走了') === '走了');
  // 空串安全
  ok('空串安全', C.speakPlanOf(d, '').text === '' && C.speakTextOf(d, '') === '');
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
