const __ROOT = require("path").join(__dirname, "..");
/**
 * java.put / java.get 跨实例共享与降级语义。
 *
 * 背景：书源常在 searchUrl 的 @js 段写 java.put('key', key)，
 * 再到 bookList 的 <js> 段写 java.get('key') 做过滤。这两段由不同实例执行
 * （AnalyzeUrl / AnalyzeRule），变量表本来不通。
 *
 * 曾经的 bug：host 为 null 时 java.get 直接抛错，把整段 bookList JS 打挂，
 * 列表变 0 条（长佩文学这类源在真机上是这么挂的）。
 * 上游语义是 get 取不到给空串，所以 indexOf('')=0 恒真，条目全部通过。
 *
 * 跑法：node test/java_vars_test.js
 */
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = path.resolve(__dirname, '../entry/src/main/ets');
let pass = 0;
let fail = 0;

function ok(name, cond, detail) {
  if (cond) {
    pass += 1;
    console.log(`  ✓ ${name}`);
  } else {
    fail += 1;
    console.log(`  ✗ ${name}${detail === undefined ? '' : ' — ' + detail}`);
  }
}

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8').replace(/^\s*@\w+(\([^)]*\))?\s*$/gm, '');
  return ts.transpileModule(src, {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
  }).outputText;
}

const cache = new Map();
function load(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const fn = new Function('exports', 'module', 'require', transpile(file));
  const req = (spec) => {
    if (spec.startsWith('@kit.')) return {};
    const target = path.resolve(path.dirname(file), spec).replace(/\.ets$/, '') + '.ets';
    if (!fs.existsSync(target)) return {};
    return load(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

// Codec 打桩（Node 侧直接用 crypto）
const crypto = require('crypto');
cache.set(path.join(ETS, 'utils/Codec.ets'), {
  exports: {
    Codec: {
      md5: (t) => crypto.createHash('md5').update(t, 'utf8').digest('hex'),
      md5_16: (t) => crypto.createHash('md5').update(t, 'utf8').digest('hex').substring(8, 24),
      md5Upper: (t) => crypto.createHash('md5').update(t, 'utf8').digest('hex').toUpperCase(),
      sha1: (t) => crypto.createHash('sha1').update(t, 'utf8').digest('hex'),
      sha256: (t) => crypto.createHash('sha256').update(t, 'utf8').digest('hex'),
      base64Encode: (t) => Buffer.from(t, 'utf8').toString('base64'),
      base64Decode: (t) => Buffer.from(t, 'base64').toString('utf8'),
      base64EncodeBytes: (b) => Buffer.from(b).toString('base64'),
      base64DecodeBytes: (t) => new Uint8Array(Buffer.from(t, 'base64')),
      utf8Bytes: (t) => new Uint8Array(Buffer.from(t, 'utf8')),
      utf8String: (b) => Buffer.from(b).toString('utf8'),
      toHex: (b) => Buffer.from(b).toString('hex'),
      toHexUpper: (b) => Buffer.from(b).toString('hex').toUpperCase(),
      fromHex: (t) => new Uint8Array(Buffer.from(t, 'hex'))
    }
  }
});

const J = load(path.join(ETS, 'rule/js/interp/JsInterp.ets'));
const { AnalyzeRule } = load(path.join(ETS, 'rule/engine/AnalyzeRule.ets'));
const { SyncJsEvaluator } = load(path.join(ETS, 'rule/js/JsEvaluatorAdapter.ets'));
const { SourceVariableStore } = load(path.join(ETS, 'rule/engine/SourceVariableStore.ets'));

console.log('java.put / java.get 语义');

// ── 1) 无 host 时不抛错 ──
let putOut = null;
let putErr = null;
try {
  putOut = J.evalJsSync("java.put('k', 'v'); 'ok'", new Map());
} catch (e) {
  putErr = e.message;
}
ok('无 host 时 java.put 不抛错', putErr === null, putErr);
ok('无 host 时 java.put 返回后续语句值', putOut === 'ok', String(putOut));

let getOut = null;
let getErr = null;
try {
  getOut = J.evalJsSync("java.get('key')", new Map());
} catch (e) {
  getErr = e.message;
}
ok('无 host 时 java.get 不抛错', getErr === null, getErr);
ok('无 host 时 java.get 返回空串（上游 ?: ""）', getOut === '', JSON.stringify(getOut));

// ── 2) sharedVars 让两段互通 ──
const store = new Map();
J.evalJsSync("java.put('key', '斗破')", new Map(), null, null, store);
ok('java.put 写入共享表', store.get('key') === '斗破', String(store.get('key')));
const readBack = J.evalJsSync("java.get('key')", new Map(), null, null, store);
ok('java.get 从共享表读到值', readBack === '斗破', readBack);

// ── 3) 无值时过滤条件恒真（上游行为），有值时真过滤 ──
const payload = JSON.stringify({
  code: 200,
  msg: '操作成功',
  data: {
    list: [
      { novel_id: 2329326, novel_name: '斗破苍穹', novel_author: '天蚕土豆' },
      { novel_id: 2, novel_name: '别的书', novel_author: '某人' }
    ]
  }
});
// 长佩文学1 的真实 bookList 规则
const bookListRule = '<js>\nlist=JSON.parse(result).data.list;\nJson=[]\nfor(i in list){\n' +
  "if(list[i].novel_name.indexOf(java.get('key'))>-1){\nJson.push(list[i])\n}\n}\nJson</js>";
const SOURCE_KEY = 'https://kuaiapi.jiaston.com';

SourceVariableStore.reset(SOURCE_KEY);
const r1 = new AnalyzeRule(new SyncJsEvaluator(false));
r1.setContent(payload, 'https://webapi.gongzicp.com/search/novels?k=x');
r1.setSourceVarKey(SOURCE_KEY);
const noKey = r1.getElements(bookListRule);
ok('无 put 时条目全通过（indexOf("")=0 恒真）', noKey.length === 2, `${noKey.length} 条`);

SourceVariableStore.of(SOURCE_KEY).set('key', '斗破');
const r2 = new AnalyzeRule(new SyncJsEvaluator(false));
r2.setContent(payload, 'https://webapi.gongzicp.com/search/novels?k=x');
r2.setSourceVarKey(SOURCE_KEY);
const withKey = r2.getElements(bookListRule);
ok('有 put 时过滤生效（只剩斗破苍穹）', withKey.length === 1, `${withKey.length} 条`);

// ── 4) hostPut 同时写本实例与共享表 ──
const r3 = new AnalyzeRule(new SyncJsEvaluator(false));
r3.setContent('x', 'https://a.com');
r3.setSourceVarKey('https://src-key-test.com');
SourceVariableStore.reset('https://src-key-test.com');
r3.evalJS("java.put('shared', 'yes')", null);
ok('hostPut 写入共享表',
  SourceVariableStore.of('https://src-key-test.com').get('shared') === 'yes',
  String(SourceVariableStore.of('https://src-key-test.com').get('shared')));

// ── 5) 不同书源不串味 ──
SourceVariableStore.of('https://srcA.com').set('key', 'A');
SourceVariableStore.of('https://srcB.com').set('key', 'B');
ok('共享表按书源隔离',
  SourceVariableStore.of('https://srcA.com').get('key') === 'A' &&
  SourceVariableStore.of('https://srcB.com').get('key') === 'B');

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
