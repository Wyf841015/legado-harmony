/**
 * WavEncoder 断言测试 —— 系统朗读引擎的 PCM→WAV 封装
 *
 * 运行：
 *   node test/wav_encoder_test.js
 *
 * 为什么值得单独测：
 *   鸿蒙系统 TTS 通过 onData 回调吐**裸 PCM**，播放链路（AVPlayer）靠容器头识别格式，
 *   没有头就整段播不出来。WAV 头的字节偏移一旦写错（RIFF 长度少 8、blockAlign 用错），
 *   表现是「有文件但没声音」，真机上极难定位 —— 这里用逐字节断言把它钉死。
 *
 * 覆盖：
 *   [1] 空 PCM → 0 字节（上层据此判失败，不能生成只有头的空音频）
 *   [2] 44 字节头 + 数据长度正确
 *   [3] RIFF/fmt/data 标识、PCM 格式号、声道、采样率、位深、byteRate、blockAlign
 *   [4] 数据区内容与输入逐字节一致（不在头部之外偷改数据）
 *   [5] concatChunks 顺序与总长
 *   [6] 立体声参数（声道/对齐）也能算对
 */
'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

const cache = new Map();
function transpile(file) {
  const src = fs.readFileSync(file, 'utf8');
  return ts.transpileModule(src, {
    compilerOptions: {
      target: ts.ScriptTarget.ES2020,
      module: ts.ModuleKind.CommonJS,
      experimentalDecorators: true,
    },
  }).outputText;
}

function loadEts(file) {
  const key = path.resolve(file);
  if (cache.has(key)) {
    return cache.get(key).exports;
  }
  const mod = { exports: {} };
  cache.set(key, mod);
  const fn = new Function('exports', 'module', 'require', transpile(key));
  const req = (spec) => {
    if (spec.startsWith('@')) {
      return new Proxy({}, { get: () => () => ({}) });
    }
    if (!spec.startsWith('.')) {
      // 系统库/native 模块（@kit.*、libentry.so）在 Node 里加载不到：
      // 给空对象，让被测模块能加载（用到具体 API 时由它自己的 try/catch 兜住）
      try {
        return require(spec);
      } catch (e) {
        return {};
      }
    }
    const abs = path.resolve(path.dirname(key), spec);
    const target = abs.endsWith('.ets') ? abs : abs + '.ets';
    return loadEts(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

const W = loadEts(path.join(ETS, 'readaloud', 'WavEncoder.ets'));

let pass = 0;
let fail = 0;
function ok(name, cond, actual) {
  if (cond) {
    pass++;
    console.log('  ✓ ' + name);
  } else {
    fail++;
    console.log('  ✗ ' + name + '  实际: ' + JSON.stringify(actual));
  }
}
function eq(name, actual, expected) {
  ok(name + ' = ' + JSON.stringify(expected), actual === expected, actual);
}

function ascii(bytes, from, len) {
  let s = '';
  for (let i = 0; i < len; i++) {
    s += String.fromCharCode(bytes[from + i]);
  }
  return s;
}
function u32(bytes, off) {
  return (bytes[off]) | (bytes[off + 1] << 8) | (bytes[off + 2] << 16) | (bytes[off + 3] << 24);
}
function u16(bytes, off) {
  return (bytes[off]) | (bytes[off + 1] << 8);
}

console.log('\n== 1. 空输入 ==');
{
  const out = W.wavFromPcm(new Uint8Array(0));
  eq('空 PCM 返回 0 字节', out.byteLength, 0);
  const out2 = W.wavFromPcm(new Uint8Array(0), 16000, 2, 16);
  eq('空 PCM（立体声）也返回 0 字节', out2.byteLength, 0);
}

console.log('\n== 2. 头长度与数据区 ==');
{
  const pcm = new Uint8Array(1000);
  for (let i = 0; i < pcm.length; i++) {
    pcm[i] = i & 0xff;
  }
  const buf = W.wavFromPcm(pcm);
  const bytes = new Uint8Array(buf);
  eq('总长 = 44 + 数据长', bytes.length, 1044);
  eq('RIFF 标识', ascii(bytes, 0, 4), 'RIFF');
  eq('RIFF 长度 = 36 + 数据长', u32(bytes, 4), 1036);
  eq('WAVE 标识', ascii(bytes, 8, 4), 'WAVE');
  eq('fmt 标识', ascii(bytes, 12, 4), 'fmt ');
  eq('fmt 块长 = 16', u32(bytes, 16), 16);
  eq('格式号 = 1(PCM)', u16(bytes, 20), 1);
  eq('声道 = 1', u16(bytes, 22), 1);
  eq('采样率 = 24000', u32(bytes, 24), 24000);
  eq('byteRate = 24000*2', u32(bytes, 28), 48000);
  eq('blockAlign = 2', u16(bytes, 32), 2);
  eq('位深 = 16', u16(bytes, 34), 16);
  eq('data 标识', ascii(bytes, 36, 4), 'data');
  eq('data 长度', u32(bytes, 40), 1000);

  let same = true;
  for (let i = 0; i < pcm.length; i++) {
    if (bytes[44 + i] !== pcm[i]) {
      same = false;
      break;
    }
  }
  ok('数据区与输入逐字节一致', same, same);
}

console.log('\n== 3. 自定义采样参数（立体声 16k） ==');
{
  const pcm = new Uint8Array(640);
  const bytes = new Uint8Array(W.wavFromPcm(pcm, 16000, 2, 16));
  eq('声道 = 2', u16(bytes, 22), 2);
  eq('采样率 = 16000', u32(bytes, 24), 16000);
  eq('blockAlign = 4', u16(bytes, 32), 4);
  eq('byteRate = 16000*4', u32(bytes, 28), 64000);
  eq('data 长度', u32(bytes, 40), 640);
}

console.log('\n== 4. 分片拼接 ==');
{
  const a = new Uint8Array([1, 2, 3]);
  const b = new Uint8Array([4, 5]);
  const c = new Uint8Array([6]);
  const out = W.concatChunks([a, b, c]);
  eq('总长', out.length, 6);
  eq('顺序正确', Array.from(out).join(','), '1,2,3,4,5,6');
  eq('空数组 → 0 字节', W.concatChunks([]).length, 0);
}

console.log('\n== 5. 系统音色状态与序号工具 ==');
{
  const SYS = loadEts(path.join(ETS, 'readaloud', 'SystemTtsEngine.ets'));
  const Voice = SYS.SystemVoiceInfo;
  const Engine = SYS.SystemTtsEngine;

  // 真机返回的是 INSTALLED / GA，不是文档写的 '0'/'1'，这里把两种口径都钉住
  ok("status=INSTALLED 视为已下载", new Voice(13, 'zh-CN', 'Female', '聆小珊', '', 'INSTALLED').isReady() === true, 'INSTALLED');
  ok("status=GA 视为未下载", new Voice(21, 'zh-CN', 'Male', '凌飞哲', '', 'GA').isReady() === false, 'GA');
  ok("status='1'（文档口径）视为已下载", new Voice(13, 'zh-CN', '', '', '', '1').isReady() === true, "'1'");
  ok("status='' 视为未知（未下载）", new Voice(13, 'zh-CN', '', '', '', '').isReady() === false, "''");

  eq('personOf 空串取默认', Engine.personOf('', 13), 13);
  eq('personOf 数字串', Engine.personOf('21', 13), 21);
  eq('personOf 带前缀', Engine.personOf('person:8', 13), 8);
  eq('personOf 无数字取默认', Engine.personOf('abc', 13), 13);

  const a = new Uint8Array([1]);
  const b = new Uint8Array([2]);
  const c = new Uint8Array([3]);
  const ordered = Engine.orderBySequence([c, a, b], [2, 0, 1]);
  eq('按序号重排', Array.from(W.concatChunks(ordered)).join(','), '1,2,3');
  const degenerate = Engine.orderBySequence([c, a], [2]);
  eq('序号缺失时退化为原顺序', Array.from(W.concatChunks(degenerate)).join(','), '3,1');
}

console.log(`\n通过 ${pass} / 失败 ${fail}`);
process.exit(fail === 0 ? 0 : 1);
