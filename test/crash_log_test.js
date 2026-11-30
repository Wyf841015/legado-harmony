/**
 * 崩溃记录纯逻辑单测（core/CrashLog.ets）。
 *
 * 这块与「删文件」类功能同级敏感：文件名解析错 → 列表里看不到崩溃（等于功能不存在）；
 * 保留策略写错 → 删掉用户正要看的记录。所以钉住：
 *   ① 文件名解析要认我们自己的格式，**不认**用户手动丢进来的任意文件（避免误删）
 *   ② 排序是「新的在前」，trim 删的是尾部（最老的）
 *   ③ 摘要取第一行，且不能把多行堆栈挤进来
 *   ④ 超长堆栈要截断但保留头尾（原因 + 最深处）
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8').replace(/^\s*@\w+(\([^)]*\))?\s*$/gm, '');
  return ts.transpileModule(src, {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
  }).outputText;
}

const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const req = (spec) => {
    if (!spec.startsWith('.')) return {};
    let target = path.resolve(path.dirname(file), spec);
    if (!target.endsWith('.ets')) target += '.ets';
    if (!fs.existsSync(target)) return {};
    return loadEts(target);
  };
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, req);
  return mod.exports;
}

const C = loadEts(path.join(ETS, 'core/CrashLog.ets'));

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + JSON.stringify(x) : ''}`); }
};

console.log('\n== 1. 记录文本拼装 ==');
{
  const ctx = new C.CrashContext('1.2.3', 'HBN-AL00', 'HarmonyOS 7', 'ReaderPage');
  const t = C.buildCrashText('TypeError: x is not a function', 'at foo (a.ets:10)', ctx,
    new Date(2026, 10, 28, 13, 45, 2).getTime());
  ok('第一行是原因', t.split('\n')[0] === 'TypeError: x is not a function', t.split('\n')[0]);
  ok('含版本', t.indexOf('版本：1.2.3') > 0);
  ok('含设备', t.indexOf('设备：HBN-AL00') > 0);
  ok('含系统', t.indexOf('系统：HarmonyOS 7') > 0);
  ok('含场景', t.indexOf('场景：ReaderPage') > 0);
  ok('含堆栈', t.indexOf('at foo (a.ets:10)') > 0);
  ok('含时间', t.indexOf('2026-11-28 13:45:02') > 0);

  // 缺省字段不产生空行噪音
  const minimal = C.buildCrashText('boom', '', new C.CrashContext(), 0);
  ok('空上下文不写版本行', minimal.indexOf('版本：') < 0, minimal);
  ok('无堆栈时写明', minimal.indexOf('（无堆栈信息）') > 0, minimal);
  ok('原因为空用兜底', C.buildCrashText('', '', new C.CrashContext(), 0).indexOf('未知错误') === 0);
}

console.log('\n== 2. 超长堆栈截断保留头尾 ==');
{
  const longStack = 'STACK_HEAD' + 'x'.repeat(200000) + 'STACK_TAIL';
  const t = C.buildCrashText('boom', longStack, new C.CrashContext(), 0);
  ok('总长度被限制', t.length <= C.CRASH_MAX_CHARS + 200, t.length);
  ok('保留开头', t.indexOf('STACK_HEAD') > 0);
  ok('保留结尾（最深处）', t.indexOf('STACK_TAIL') > 0);
  ok('中间有省略标记', t.indexOf('中间省略') > 0);
}

console.log('\n== 3. 摘要 ==');
{
  ok('取第一行', C.reasonOf('boom\n第二行\n第三行') === 'boom');
  ok('单行全文', C.reasonOf('only line') === 'only line');
  ok('空文本', C.reasonOf('') === '');
  ok('第一行含 \\r 也清掉', C.reasonOf('a\r\nb') === 'a');

  // 自己生成再自己取，要能对上
  const t = C.buildCrashText('RangeError: nope', 'stack', new C.CrashContext(), 0);
  ok('自产自解一致', C.reasonOf(t) === 'RangeError: nope', C.reasonOf(t));
}

console.log('\n== 4. 文件名生成与解析 ==');
{
  const ms = new Date(2026, 0, 5, 8, 7, 6).getTime();
  ok('文件名格式', C.crashFileBase(ms) === '2026-01-05-08-07-06', C.crashFileBase(ms));
  ok('带扩展名生成', C.uniqueCrashFileName(ms, []) === '2026-01-05-08-07-06.log',
    C.uniqueCrashFileName(ms, []));
  ok('重名加 -2', C.uniqueCrashFileName(ms, ['2026-01-05-08-07-06.log'])
    === '2026-01-05-08-07-06-2.log');
  ok('重名加 -3', C.uniqueCrashFileName(ms,
    ['2026-01-05-08-07-06.log', '2026-01-05-08-07-06-2.log']) === '2026-01-05-08-07-06-3.log');

  ok('解析回时间', C.parseCrashFileName('2026-01-05-08-07-06.log') === ms,
    C.parseCrashFileName('2026-01-05-08-07-06.log'));
  ok('带 -2 后缀也能解析', C.parseCrashFileName('2026-01-05-08-07-06-2.log') === ms);
  ok('非法名返回 0', C.parseCrashFileName('random.txt') === 0);
  ok('缺扩展名返回 0', C.parseCrashFileName('2026-01-05-08-07-06') === 0);
  ok('月份越界返回 0', C.parseCrashFileName('2026-13-05-08-07-06.log') === 0);
  ok('空名返回 0', C.parseCrashFileName('') === 0);
}

console.log('\n== 5. 列表构建：只认自己的文件 ==');
{
  const files = [
    '2026-01-01-10-00-00.log',
    '2026-01-02-10-00-00.log',
    'notes.txt',                    // 不是崩溃日志
    'user_manual_backup.json',       // 不是
    '2026-01-03-10-00-00.log',
  ];
  const records = C.buildRecordList(files, () => 100);
  ok('只收 .log 且符合命名的', records.length === 3, records.length);
  ok('新的在前', records[0].fileName === '2026-01-03-10-00-00.log', records[0].fileName);
  ok('最老的在尾', records[2].fileName === '2026-01-01-10-00-00.log');
  ok('大小填好', records[0].bytes === 100);

  // 用户手动丢进来的 .log（命名不符）也不收 —— 避免"清理"时误删
  const weird = C.buildRecordList(['important.log', '2026-01-01-10-00-00.log'], () => 1);
  ok('命名不符的 .log 不收', weird.length === 1, weird.length);
}

console.log('\n== 6. 保留策略（删最老的）==');
{
  const files = [];
  for (let i = 1; i <= 30; i++) {
    files.push(`2026-01-${String(i).padStart(2, '0')}-10-00-00.log`);
  }
  const records = C.buildRecordList(files, () => 10);
  const trim = C.filesToTrim(records, 20);
  ok('30 条超上限 20 → 删 10', trim.length === 10, trim.length);
  ok('删的是最老的（1 号）', trim.indexOf('2026-01-01-10-00-00.log') >= 0, trim[0]);
  ok('最新的不删', trim.indexOf('2026-01-30-10-00-00.log') < 0);
  ok('未超上限不删', C.filesToTrim(C.buildRecordList(files.slice(0, 5), () => 1), 20).length === 0);
  ok('maxFiles 传 0 用默认', C.filesToTrim(records, 0).length === 10);
}

console.log('\n== 7. 显示文案 ==');
{
  const r = new C.CrashRecord('2026-01-05-08-07-06.log');
  r.timeMs = new Date(2026, 0, 5, 8, 7, 6).getTime();
  ok('时间显示', r.timeText() === '2026-01-05 08:07:06', r.timeText());
  ok('摘要为空有兜底', r.displayReason() === '（无摘要）');
  r.reason = 'boom';
  ok('有摘要用摘要', r.displayReason() === 'boom');

  const bad = new C.CrashRecord('weird.log');
  ok('时间解析失败退回文件名', bad.timeText() === 'weird.log', bad.timeText());
}

console.log('\n== 8. 剪贴板文本 ==');
{
  const r = new C.CrashRecord('2026-01-05-08-07-06.log');
  r.timeMs = new Date(2026, 0, 5, 8, 7, 6).getTime();
  const text = C.clipboardText(r, '内容行1\n内容行2');
  ok('带来源标注', text.indexOf('【崩溃报告】') === 0, text.substring(0, 20));
  ok('含时间', text.indexOf('2026-01-05 08:07:06') > 0);
  ok('含原始内容', text.indexOf('内容行2') > 0);
}

console.log('\n== 9. 字节格式化 ==');
{
  ok('B', C.formatSize(500) === '500 B', C.formatSize(500));
  ok('KB', C.formatSize(2048) === '2 KB', C.formatSize(2048));
  ok('MB', C.formatSize(3 * 1024 * 1024) === '3 MB', C.formatSize(3 * 1024 * 1024));
  ok('负数按 0', C.formatSize(-1) === '0 B', C.formatSize(-1));
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
