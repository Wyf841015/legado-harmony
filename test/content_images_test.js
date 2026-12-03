/**
 * 正文内嵌图片测试（ContentImages 提取与标记）
 *
 * 运行：node test/content_images_test.js
 *
 * 钉住的语义：
 *   · `<img>` 按**文档顺序**变成标记行，位置不乱；
 *   · 相对地址按章节 URL 补全（`/x.jpg` → 站点根，`x.jpg` → 同级目录）；
 *   · `data-src` / `data-original` 不会误当 `src`；`blob:` 丢掉；
 *   · 标记段不进朗读/复制（`toPlainText` 丢标记）；
 *   · 没有 `<img>` 的正文原样返回（零改动）。
 */

'use strict';
const __ROOT = require('path').join(__dirname, '..');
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

const { ContentImages } = loadEts(path.join(ETS, 'rule/js/ContentImages.ets'));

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

const M = ContentImages.MARKER;
const base = 'https://site.com/book/123/456.html';

/* ═══ 1. 提取与位置 ═══ */
console.log('\n== 1. 提取与位置 ==');
{
  const html = '第一段\n<img src="https://cdn.com/a.jpg">\n第二段';
  const out = ContentImages.inject(html, base);
  eq('图片变成独立标记行', out.indexOf(`${M}https://cdn.com/a.jpg`) >= 0, true);
  const lines = out.split('\n').filter((l) => l.length > 0);
  eq('段落顺序保持：文字→图→文字',
    [lines[0], ContentImages.isMarker(lines[1]), lines[2]], ['第一段', true, '第二段']);

  eq('没有 img → 原文不动', ContentImages.inject('纯文本\n无图', base), '纯文本\n无图');
  eq('大写 IMG 也认',
    ContentImages.inject('<IMG SRC="https://c.com/b.png">', base).indexOf(`${M}https://c.com/b.png`) >= 0,
    true);

  const two = ContentImages.inject(
    '<img src="https://c.com/1.jpg"><p>中间</p><img src="https://c.com/2.jpg">', base);
  eq('两张图都抽到，且顺序正确',
    ContentImages.urlsOf(two.split('\n')), ['https://c.com/1.jpg', 'https://c.com/2.jpg']);
}

/* ═══ 2. 地址补全 ═══ */
console.log('\n== 2. 地址补全 ==');
{
  eq('绝对地址原样', ContentImages.srcOf('<img src="https://cdn.com/a.jpg">', base),
    'https://cdn.com/a.jpg');
  eq('协议相对补 https', ContentImages.srcOf('<img src="//cdn.com/a.jpg">', base),
    'https://cdn.com/a.jpg');
  eq('斜杠开头 → 站点根', ContentImages.srcOf('<img src="/img/a.jpg">', base),
    'https://site.com/img/a.jpg');
  eq('相对路径 → 同级目录', ContentImages.srcOf('<img src="pics/a.jpg">', base),
    'https://site.com/book/123/pics/a.jpg');
  eq('data: 内联保留', ContentImages.srcOf('<img src="data:image/png;base64,AAAA">', base),
    'data:image/png;base64,AAAA');
  eq('blob: 丢掉', ContentImages.srcOf('<img src="blob:https://a/1">', base), '');
  eq('空 src 丢掉', ContentImages.srcOf('<img src="">', base), '');
}

/* ═══ 3. 属性解析陷阱 ═══ */
console.log('\n== 3. 属性解析 ==');
{
  eq('单引号', ContentImages.srcOf("<img src='https://c.com/s.jpg'>", base), 'https://c.com/s.jpg');
  eq('无引号', ContentImages.srcOf('<img src=https://c.com/n.jpg>', base), 'https://c.com/n.jpg');
  eq('属性顺序颠倒也认',
    ContentImages.srcOf('<img class="x" src="https://c.com/o.jpg" alt="y">', base),
    'https://c.com/o.jpg');
  // 懒加载站点常把真地址放 data-src：这里**不**把它当 src（上游同样只认 src）
  eq('data-src 不会被当成 src',
    ContentImages.srcOf('<img data-src="https://c.com/lazy.jpg">', base), '');
  eq('data-original 同理',
    ContentImages.srcOf('<img data-original="https://c.com/lazy2.jpg">', base), '');
  eq('有 src 时忽略 data-src',
    ContentImages.srcOf('<img data-src="https://c.com/bad.jpg" src="https://c.com/good.jpg">', base),
    'https://c.com/good.jpg');
}

/* ═══ 4. 标记判定与纯文本出口 ═══ */
console.log('\n== 4. 标记判定 / 纯文本 ==');
{
  const paragraphs = ['标题', `${M}https://c.com/a.jpg`, '正文一', `${M}https://c.com/b.jpg`, '正文二'];
  eq('isMarker 认标记段', ContentImages.isMarker(paragraphs[1]), true);
  eq('isMarker 不认普通段', ContentImages.isMarker('正文一'), false);
  eq('urlOf 取地址', ContentImages.urlOf(paragraphs[1]), 'https://c.com/a.jpg');
  eq('urlOf 对非标记段给空串', ContentImages.urlOf('正文一'), '');
  eq('urlsOf 列出全部图',
    ContentImages.urlsOf(paragraphs), ['https://c.com/a.jpg', 'https://c.com/b.jpg']);
  eq('stripMarkers 丢标记段',
    ContentImages.stripMarkers(paragraphs), ['标题', '正文一', '正文二']);
  eq('toPlainText 不含私有字符（TTS 不会念出来）',
    ContentImages.toPlainText(paragraphs), '标题\n正文一\n正文二');
  eq('重复图去重',
    ContentImages.urlsOf([`${M}https://c.com/a.jpg`, `${M}https://c.com/a.jpg`]),
    ['https://c.com/a.jpg']);
}

console.log('\n' + '═'.repeat(56));
console.log(`断言：${pass} 通过 / ${fail} 失败`);
if (fail === 0) {
  console.log('✓ 全部通过');
}
process.exit(fail === 0 ? 0 : 1);
