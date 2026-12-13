/**
 * OPDS 书源文件类型适配验证
 *
 * 关键回归：application/epub+zip 含 'zip' 但绝不能判成 cbz。
 * 用 Node 复刻 OpdsParser 的 mimeToExt/urlToExt/resolveExt 逻辑并逐一断言；
 * 再做 ArkTS 源码级接线检查（函数存在、多格式收集、UI 选择条）。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const R = path.join(__dirname, '..');
const rd = (p) => fs.readFileSync(path.join(R, p), 'utf8');

const SUPPORTED_EXTS = ['epub','pdf','cbz','txt','mobi','azw','azw3','prc','fb2','md','umd'];
function mimeToExt(mime) {
  const m = String(mime).toLowerCase().split(';')[0].trim();
  if (m.indexOf('epub') >= 0) return 'epub';
  if (m.indexOf('pdf') >= 0) return 'pdf';
  if (m.indexOf('comic') >= 0 || m.indexOf('cbz') >= 0 || m.indexOf('x-cbr') >= 0 || m === 'application/zip') return 'cbz';
  if (m.indexOf('mobi') >= 0 || m.indexOf('amazon') >= 0 || m.indexOf('azw') >= 0) return 'mobi';
  if (m.indexOf('fb2') >= 0 || m.indexOf('fictionbook') >= 0) return 'fb2';
  if (m.indexOf('umd') >= 0) return 'umd';
  if (m === 'text/plain' || m.indexOf('text/markdown') >= 0) return m.indexOf('markdown') >= 0 ? 'md' : 'txt';
  return '';
}
function urlToExt(url) {
  const u = String(url).split('?')[0].split('#')[0];
  const dot = u.lastIndexOf('.');
  if (dot < 0 || dot >= u.length - 1) return '';
  const ext = u.slice(dot + 1).toLowerCase();
  if (ext === 'zip') return 'cbz';
  if (ext === 'markdown') return 'md';
  return SUPPORTED_EXTS.indexOf(ext) >= 0 ? ext : '';
}
function resolveExt(url, mime) { return urlToExt(url) || mimeToExt(mime); }

let p = 0, f = 0;
const ok = (n, c) => { console.log((c ? '  ✓ ' : '  ✗ ') + n); c ? p++ : f++; };

console.log('\n== MIME → 扩展名 ==');
ok('application/epub+zip → epub（不再是 cbz）', mimeToExt('application/epub+zip') === 'epub');
ok('application/pdf → pdf', mimeToExt('application/pdf') === 'pdf');
ok('application/zip → cbz', mimeToExt('application/zip') === 'cbz');
ok('vnd.comicbook+zip → cbz', mimeToExt('application/vnd.comicbook+zip') === 'cbz');
ok('application/x-cbr → cbz', mimeToExt('application/x-cbr') === 'cbz');
ok('x-mobipocket-ebook → mobi', mimeToExt('application/x-mobipocket-ebook') === 'mobi');
ok('vnd.amazon.ebook → mobi', mimeToExt('application/vnd.amazon.ebook') === 'mobi');
ok('application/fb2+xml → fb2', mimeToExt('application/fb2+xml') === 'fb2');
ok('text/plain → txt', mimeToExt('text/plain') === 'txt');
ok('text/markdown → md', mimeToExt('text/markdown') === 'md');
ok('带参数 MIME（;charset）正确', mimeToExt('text/plain; charset=utf-8') === 'txt');
ok('未知 MIME → 空（不支持）', mimeToExt('application/octet-stream') === '');

console.log('\n== URL → 扩展名 ==');
ok('xxx.epub → epub', urlToExt('https://x/a/2792.epub') === 'epub');
ok('0001.cbz → cbz', urlToExt('https://x/l/0001.cbz') === 'cbz');
ok('file.zip → cbz', urlToExt('https://x/a/b.zip') === 'cbz');
ok('带 query 的 URL', urlToExt('https://x/a.epub?token=abc') === 'epub');
ok('无后缀 URL → 空', urlToExt('https://x/get/2792') === '');

console.log('\n== 综合（URL 优先，MIME 兜底）==');
ok('无后缀 URL + epub MIME → epub', resolveExt('https://x/get/2792', 'application/epub+zip') === 'epub');
ok('无后缀 URL + comic MIME → cbz', resolveExt('https://x/get/0001', 'application/x-cbr') === 'cbz');
ok('URL 后缀优先于 MIME', resolveExt('https://x/a.epub', 'application/zip') === 'epub');
ok('两者都无 → 空', resolveExt('https://x/get/1', '') === '');

console.log('\n== ArkTS 源码接线 ==');
const parser = rd('entry/src/main/ets/net/OpdsParser.ets');
const mgr = rd('entry/src/main/ets/net/OpdsDownloadManager.ets');
const page = rd('entry/src/main/ets/pages/OpdsPage.ets');
ok('mimeToExt/urlToExt/resolveExt 存在',
  parser.includes('export function mimeToExt') && parser.includes('export function urlToExt')
  && parser.includes('export function resolveExt'));
ok('epub 优先于 zip 的注释与逻辑', parser.includes("m.indexOf('epub') >= 0) return 'epub'"));
ok('downloads[] 多格式收集', parser.includes('downloads: OpdsDownloadLink[]') && parser.includes('item.downloads.push(link)'));
ok('只收录支持的格式', parser.includes('if (ext.length > 0 && href.length > 0)'));
ok('OpdsTask 带 ext 字段', mgr.includes('ext: string') && mgr.includes('t.ext = this.ext'));
ok('下载用解析层 ext（不再旧 MIME 猜）', mgr.includes("resolveExt(task.url, task.format)") && !mgr.includes("mime.indexOf('comic')"));
ok('多格式 UI 选择条', page.includes('pendingFormatItem') && page.includes('enqueueDownload(item, link)'));
ok('不支持格式提示', page.includes('没有本地支持的下载格式'));
ok('TaleBook cover/thumbnail 封面识别', parser.includes("rel.indexOf('/cover') >= 0") && parser.includes("rel.indexOf('/thumbnail') >= 0"));
ok('单格式直接下载', page.includes('if (item.downloads.length === 1)'));

console.log(`\n合计 ${p + f}: ${p} 通过 / ${f} 失败\n`);
process.exit(f > 0 ? 1 : 0);
