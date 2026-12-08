/**
 * `java.*` 文件族测试（JsFileApi + 解释器分发）
 *
 * 运行：node test/js_file_api_test.js
 *
 * Node 里没有 `@kit.CoreFileKit`，所以这里用 node:fs 实现一个**同步 fs 垫片**
 * 注入给 `fileIo`——这样测的是真文件读写，不是"降级为空"那种空断言。
 *
 * 覆盖：
 *   · readTxtFile / readFile(base64) / getFile(JSON 快照) / deleteFile / getTxtInFolder
 *   · 不存在的路径一律安全（不抛，返回空/false）
 *   · 解释器分发：java.readTxtFile(...) 等真的能取到值；RAR / importScript 明确报错
 *   · ZIP 族在没有 libentry.so 时安全降级（C++ 那层由宿主机 harness 单独验证）
 */

'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fsNode = require('fs');
const path = require('path');
const os = require('os');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

/* ── 用 node:fs 实现 @kit.CoreFileKit 的 fileIo 同步面 ── */
const OpenMode = { READ_ONLY: 0, WRITE_ONLY: 1, READ_WRITE: 2, CREATE: 64, TRUNC: 512 };
const fileIoShim = {
  OpenMode,
  accessSync(p) { fsNode.accessSync(p); },
  statSync(p) {
    const st = fsNode.statSync(p);
    return {
      size: st.size,
      isDirectory() { return st.isDirectory(); },
      isFile() { return st.isFile(); },
    };
  },
  openSync(p, mode) {
    let flags = 'r';
    if (mode & OpenMode.CREATE) flags = (mode & OpenMode.TRUNC) ? 'w' : 'a+';
    else if (mode & OpenMode.READ_WRITE) flags = 'r+';
    else if (mode & OpenMode.WRITE_ONLY) flags = 'w';
    const fd = fsNode.openSync(p, flags);
    return { fd };
  },
  readSync(fd, buffer) {
    return fsNode.readSync(fd, Buffer.from(buffer), 0, buffer.byteLength, null);
  },
  writeSync(fd, buffer) {
    return fsNode.writeSync(fd, Buffer.from(buffer));
  },
  closeSync(file) { fsNode.closeSync(file.fd); },
  unlinkSync(p) { fsNode.unlinkSync(p); },
  rmdirSync(p) { fsNode.rmdirSync(p); },
  mkdirSync(p) { fsNode.mkdirSync(p, { recursive: true }); },
  listFileSync(p) { return fsNode.readdirSync(p); },
};

const CODEC_STUB = {
  exports: {
    Codec: {
      md5(t) { return require('crypto').createHash('md5').update(t, 'utf8').digest('hex'); },
      base64Encode(t) { return Buffer.from(t, 'utf8').toString('base64'); },
      base64Decode(t) { return Buffer.from(t, 'base64').toString('utf8'); },
      base64EncodeBytes(b) { return Buffer.from(b).toString('base64'); },
      base64DecodeBytes(t) { return new Uint8Array(Buffer.from(t, 'base64')); },
      utf8Bytes(t) { return new Uint8Array(Buffer.from(t, 'utf8')); },
      utf8String(b) { return Buffer.from(b).toString('utf8'); },
      decodeBytes(b, charset) { return Buffer.from(b).toString('utf8'); },
      encodeUriComponent(t) { return encodeURIComponent(t); },
      toHex(b) { return Buffer.from(b).toString('hex'); },
    },
  },
};

function transpile(file) {
  const src = fsNode.readFileSync(file, 'utf8').replace(/^\s*@\w+(\([^)]*\))?\s*$/gm, '');
  return ts.transpileModule(src, {
    compilerOptions: {
      target: ts.ScriptTarget.ES2020,
      module: ts.ModuleKind.CommonJS,
      experimentalDecorators: true,
    },
  }).outputText;
}

const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const req = (spec) => {
    if (spec === '@kit.CoreFileKit') return { fileIo: fileIoShim };
    if (!spec.startsWith('.')) return {};
    let target = path.resolve(path.dirname(file), spec);
    if (!target.endsWith('.ets')) target += '.ets';
    if (target === path.join(ETS, 'utils/Codec.ets')) return CODEC_STUB.exports;
    if (!fsNode.existsSync(target)) return {};
    return loadEts(target);
  };
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, req);
  return mod.exports;
}

const { JsFileApi } = loadEts(path.join(ETS, 'rule/js/JsFileApi.ets'));
const { AnalyzeRule } = loadEts(path.join(ETS, 'rule/engine/AnalyzeRule.ets'));
const { SHARED_JS_EVALUATOR } = loadEts(path.join(ETS, 'rule/js/JsEvaluatorAdapter.ets'));

let pass = 0;
let fail = 0;
const eq = (name, actual, expected) => {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a === e) {
    pass++;
    console.log(`  ✓ ${name}`);
  } else {
    fail++;
    console.log(`  ✗ ${name} → 期望 ${e}，实际 ${a}`);
  }
};

const work = fsNode.mkdtempSync(path.join(os.tmpdir(), 'jsfile-')).replace(/\\/g, '/');

/**
 * 临时目录下的路径一律用 POSIX 拼法（沿用 HarmonyOS 侧的口径）。
 *
 * 被测的 `java.*` 文件族只认 `/`：取文件名靠 lastIndexOf('/')、建父目录靠 split('/')。
 * 在 Windows 上用 path.join 拼出 `C:\...\a.txt`，这几处逻辑全部失真，
 * 结果是 8 条断言在 Windows 上假失败（Linux/真机都是绿的）。
 * Node 的 fs 在 Windows 上同样接受 `C:/a/b`，所以统一正斜杠不影响真读写。
 */
const pj = (...parts) => path.posix.join(work, ...parts);

const txtPath = pj('a.txt');
fsNode.writeFileSync(txtPath, '第一行\n第二行\n');
const binPath = pj('b.bin');
fsNode.writeFileSync(binPath, Buffer.from([0, 1, 2, 250, 255]));

const analyzerOf = () => {
  const rule = new AnalyzeRule(SHARED_JS_EVALUATOR);
  rule.setContent('<html></html>', 'https://a.com');
  return rule;
};

/* ═══ 1. 读文件 ═══ */
console.log('\n== 1. 读文件 ==');
{
  eq('readTxtFile 读文本', JsFileApi.readText(txtPath, ''), '第一行\n第二行\n');
  eq('readBase64 往返一致',
    Buffer.from(JsFileApi.readBase64(binPath), 'base64').toString('hex'), '000102faff');
  eq('不存在的文件 → 空串', JsFileApi.readText(pj('nope.txt'), ''), '');
  eq('读目录 → 空串（不当文件读）', JsFileApi.readText(work, ''), '');

  const stat = JSON.parse(JsFileApi.statJson(txtPath));
  eq('getFile: 存在', stat.exists, true);
  eq('getFile: 是文件不是目录', [stat.isFile, stat.isDirectory], [true, false]);
  eq('getFile: 长度', stat.length, Buffer.byteLength('第一行\n第二行\n'));
  eq('getFile: 名字', stat.name, 'a.txt');

  const missing = JSON.parse(JsFileApi.statJson(pj('nope')));
  eq('getFile: 不存在时 exists=false', missing.exists, false);
}

/* ═══ 2. 写 / 删 / 目录 ═══ */
console.log('\n== 2. 写 / 删 / 目录 ==');
{
  const writePath = pj('sub/dir/w.txt');
  eq('writeBytes 自动建父目录并写入',
    JsFileApi.writeBytes(writePath, new Uint8Array(Buffer.from('written', 'utf8'))), true);
  eq('写入内容可读回', JsFileApi.readText(writePath, ''), 'written');
  eq('writeBase64 写入', JsFileApi.writeBase64(pj('b64.bin'), 'AAEC'), true);

  eq('listNames 列目录', JsFileApi.listNames(work).sort(), ['a.txt', 'b.bin', 'b64.bin', 'sub']);

  // getTxtInFolder：按名排序拼接目录下所有 .txt
  const folder = pj('chapters');
  JsFileApi.ensureDir(folder);
  JsFileApi.writeBytes(pj('chapters', '2.txt'), new Uint8Array(Buffer.from('第二章', 'utf8')));
  JsFileApi.writeBytes(pj('chapters', '1.txt'), new Uint8Array(Buffer.from('第一章', 'utf8')));
  JsFileApi.writeBytes(pj('chapters', 'skip.md'), new Uint8Array(Buffer.from('不看', 'utf8')));
  eq('getTxtInFolder 只拼 .txt 且按名排序',
    JsFileApi.txtInFolder(folder), '第一章\n第二章');

  eq('deleteFile 删文件', JsFileApi.delete(txtPath), true);
  eq('删完后不存在', JsFileApi.exists(txtPath), false);
  eq('删不存在的目标也返回 true（幂等）', JsFileApi.delete(txtPath), true);
  // 与 java.io.File.delete() 一致：非空目录返回 false，先清空再删才成功
  eq('deleteFile 非空目录 → false', JsFileApi.delete(pj('chapters')), false);
  // 目录里还有 1.txt / 2.txt / skip.md，全部删掉才变成空目录
  for (const n of ['1.txt', '2.txt', 'skip.md']) {
    JsFileApi.delete(pj('chapters', n));
  }
  eq('deleteFile 空目录 → true', JsFileApi.delete(pj('chapters')), true);
}

/* ═══ 3. 解释器分发 ═══ */
console.log('\n== 3. java.* 分发 ==');
{
  const rule = analyzerOf();
  const p = pj('js.txt');
  fsNode.writeFileSync(p, '来自 js 的文本');

  eq('java.readTxtFile(path)', rule.evalJS(`java.readTxtFile("${p}")`), '来自 js 的文本');
  eq('java.readTxtFile 支持第二参（charset）',
    rule.evalJS(`java.readTxtFile("${p}", "utf-8")`), '来自 js 的文本');
  eq('java.getFile(...).name 可读',
    JSON.parse(rule.evalJS(`java.getFile("${p}")`)).name, 'js.txt');
  eq('java.getFile(...).length 可读',
    JSON.parse(rule.evalJS(`java.getFile("${p}")`)).length, Buffer.byteLength('来自 js 的文本'));
  eq('java.deleteFile 返回布尔', rule.evalJS(`java.deleteFile("${p}")`), 'true');
  eq('删后 java.getFile exists=false',
    JSON.parse(rule.evalJS(`java.getFile("${p}")`)).exists, false);

  // 明确报错的两种（不静默返回空）
  const rarErr = rule.evalJS('java.unrarFile("/x.rar")');
  eq('java.unrarFile 明确报错（空串 + 警告）', rarErr, '');
  const impErr = rule.evalJS('java.importScript("/x.js")');
  eq('java.importScript 明确报错（空串 + 警告）', impErr, '');

  // ZIP 族：Node 里没有 libentry.so / 文件不存在 → 安全降级
  eq('java.unzipFile 非 zip 文件 → 空串（明确报错后归空）',
    rule.evalJS('java.unzipFile("/nope.zip")'), '');
  eq('java.getZipStringContent 无 native 时给空串',
    rule.evalJS('java.getZipStringContent("/nope.zip", "a.txt")'), '');
  eq('java.zipFileList 无 native 时给空数组', rule.evalJS('java.zipFileList("/nope.zip")'), '[]');
  // 上游语义：getZip*Content 的第一个参数可以是十六进制串（zip 内嵌在规则里）
  eq('getZipStringContent 支持十六进制入参（无 native → 空串不崩）',
    rule.evalJS('java.getZipStringContent("504b0304aabb", "a.txt")'), '');
  // 空数组转字符串就是 ''（JS 语义 String([]) === ''），不是 '[]'
  eq('getZipByteArrayContent 十六进制入参无 native → 空数组（字符串化为空）',
    rule.evalJS('java.getZipByteArrayContent("504b0304", "a.jpg")'), '');
  // unArchiveFile / un7zFile 走同一分派：非 zip → 明确报错（空串 + 警告）
  eq('java.unArchiveFile 非 zip → 空串', rule.evalJS('java.unArchiveFile("/nope.zip")'), '');
  eq('java.un7zFile 非 zip → 空串', rule.evalJS('java.un7zFile("/nope.7z")'), '');
  // 阅读设置类：无 prefs 存储时给 {} / 空串，不抛
  eq('java.getReadBookConfig 无 prefs → {}', rule.evalJS('java.getReadBookConfig()'), '{}');
  eq('java.getReadBookConfigMap 同上', rule.evalJS('java.getReadBookConfigMap()'), '{}');
  eq('java.getThemeMode 无 prefs → 空串', rule.evalJS('java.getThemeMode()'), '');
  eq('java.getThemeConfig 无 prefs → {}', rule.evalJS('java.getThemeConfig()'), '{}');
}

/* ═══ 4. 下载族：没有 HttpProvider 时不崩 ═══ */
console.log('\n== 4. downloadFile / cacheFile 降级 ==');
{
  const rule = analyzerOf();
  eq('java.downloadFile 无 http provider → 空串',
    rule.evalJS('java.downloadFile("https://a.com/x.txt")'), '');
  eq('java.cacheFile 无 http provider → 空串',
    rule.evalJS('java.cacheFile("https://a.com/x.txt")'), '');
}

console.log('\n' + '═'.repeat(56));
console.log(`断言：${pass} 通过 / ${fail} 失败`);
if (fail === 0) {
  console.log('✓ 全部通过');
}
try {
  fsNode.rmSync(work, { recursive: true, force: true });
} catch (e) {
  // 清理失败不影响结果
}
process.exit(fail === 0 ? 0 : 1);
