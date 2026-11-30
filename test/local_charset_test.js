/**
 * 本地书编码切换纯逻辑单测（core/LocalCharset.ets）。
 *
 * 最容易翻车的两点：
 *   ① 候选表里放一个会被归一化吃掉的名字（如 GB18030 → Codec 归一成 GBK），
 *      「换编码」按钮的某一档就永远进不去 —— 看着 6 档实际 5 档
 *   ② 乱码粗判太敏感：正常中文正文里出现几个私用区字符就提示"仍有乱码"，
 *      用户会一直点下去。这里用比例阈值（bad*20 > sample）钉住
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
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, (spec) => {
    if (!spec.startsWith('.')) return {};
    let p = path.resolve(path.dirname(file), spec);
    if (!p.endsWith('.ets')) p += '.ets';
    if (!fs.existsSync(p)) return {};
    return loadEts(p);
  });
  return mod.exports;
}

// Codec 依赖 @kit.ArkTS / cryptoFramework，测试里给个等价的最小实现（只用到归一化）
const CODEC_STUB = {
  exports: {
    Codec: {
      normalizeCharsetName(name) {
        const raw = String(name || '').trim().toLowerCase();
        if (raw.length === 0) return 'UTF-8';
        const key = raw.replace(/[\s_.:'"\-]/g, '');
        if (key === 'utf8' || key === 'unicode11utf8') return 'UTF-8';
        if (key === 'utf16' || key === 'utf16le') return 'UTF-16LE';
        if (key === 'utf16be') return 'UTF-16BE';
        if (['gbk', 'cp936', 'ms936', 'windows936', 'xgbk', 'gb2312', 'gb231280',
          'gb18030', 'gbk18030'].includes(key)) return 'GBK';
        if (['big5', 'cp950', 'xxbig5'].includes(key)) return 'BIG5';
        return 'UTF-8';
      },
    },
  },
};

cache.set(path.join(ETS, 'utils/Codec.ets'), CODEC_STUB);
const L = loadEts(path.join(ETS, 'core/LocalCharset.ets'));

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + x : ''}`); }
};

console.log('\n== 1. 候选表自洽 ==');
{
  ok('候选表 5 档', L.CHARSET_CANDIDATES.length === 5, L.CHARSET_CANDIDATES.length);
  ok('文案表与候选表等长', L.CHARSET_LABELS.length === L.CHARSET_CANDIDATES.length);
  ok('没有 GB18030（会被归一成 GBK，导致该档永远进不去）',
    !L.CHARSET_CANDIDATES.includes('GB18030'));
  ok('每档归一回自己（循环不会卡死）',
    L.CHARSET_CANDIDATES.every((c) => L.canonicalCharset(c) === c),
    L.CHARSET_CANDIDATES.filter((c) => L.canonicalCharset(c) !== c).join(','));
  ok('optionCount 与表一致', L.charsetOptionCount() === 5);
}

console.log('\n== 2. 别名归一 ==');
{
  ok('utf8 → UTF-8', L.canonicalCharset('utf8') === 'UTF-8');
  ok('GB2312 → GBK', L.canonicalCharset('GB2312') === 'GBK');
  ok('gb_2312-80 → GBK', L.canonicalCharset('gb_2312-80') === 'GBK');
  ok('gb18030 → GBK（超集用 GBK 解）', L.canonicalCharset('gb18030') === 'GBK');
  ok('cp936 → GBK', L.canonicalCharset('cp936') === 'GBK');
  ok('big5 → BIG5', L.canonicalCharset('big5') === 'BIG5');
  ok('utf-16 → UTF-16LE', L.canonicalCharset('utf-16') === 'UTF-16LE');
  ok('空串 → UTF-8', L.canonicalCharset('') === 'UTF-8');
  ok('不认识 → UTF-8（不会让 UI 出现选不到的当前值）',
    L.canonicalCharset('foobar-9000') === 'UTF-8');
  ok('大小写不敏感', L.canonicalCharset('UtF-8') === 'UTF-8');
}

console.log('\n== 3. 下标与文案 ==');
{
  ok('UTF-8 下标 0', L.charsetIndex('utf8') === 0);
  ok('GBK 下标 1', L.charsetIndex('gbk') === 1);
  ok('文案带中文说明', L.charsetLabel('gbk').indexOf('GBK') === 0, L.charsetLabel('gbk'));
  ok('未知编码文案 = UTF-8', L.charsetLabel('zzz') === 'UTF-8');
}

console.log('\n== 4. 循环切换走完所有档 ==');
{
  let cur = 'UTF-8';
  const seen = [cur];
  for (let i = 0; i < L.CHARSET_CANDIDATES.length - 1; i++) {
    cur = L.nextCharset(cur);
    seen.push(cur);
  }
  ok('5 次内走遍 5 档且各不相同', new Set(seen).size === 5, seen.join(','));
  ok('再切一次回到起点', L.nextCharset(cur) === 'UTF-8', L.nextCharset(cur));
  ok('从 GBK 切到 BIG5', L.nextCharset('gbk') === 'BIG5', L.nextCharset('gbk'));
  ok('未知编码当作 UTF-8 再切 → GBK', L.nextCharset('weird') === 'GBK');
}

console.log('\n== 5. 只对本地书提供 ==');
{
  ok('本地书显示入口', L.shouldOfferCharset(true) === true);
  ok('网络书不显示（有响应头可判）', L.shouldOfferCharset(false) === false);
}

console.log('\n== 6. 乱码粗判 ==');
{
  ok('正常中文不算乱码', L.looksGarbled('这是一段正常的中文正文，没有任何编码问题。') === false);
  ok('空文本不算乱码', L.looksGarbled('') === false);
  ok('替换字符堆满 → 乱码', L.looksGarbled('\uFFFD'.repeat(500)) === true);
  ok('私用区堆满 → 乱码', L.looksGarbled('\uE000'.repeat(500)) === true);
  ok('控制字符堆满 → 乱码', L.looksGarbled('\u0001'.repeat(500)) === true);
  ok('换行/制表不算控制字符',
    L.looksGarbled('第一行\n第二行\r\n\t缩进'.repeat(50)) === false);
  ok('少量私用区不误报（阈值 5%）',
    L.looksGarbled('正常正文'.repeat(200) + '\uE001') === false);
}

console.log('\n== 7. 切换提示文案 ==');
{
  ok('正常提示', L.charsetSwitchTip('gbk', false) === '已切到 GBK（国标/GB18030）',
    L.charsetSwitchTip('gbk', false));
  ok('仍乱码时告诉用户继续换', L.charsetSwitchTip('big5', true).indexOf('继续换') > 0,
    L.charsetSwitchTip('big5', true));
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
