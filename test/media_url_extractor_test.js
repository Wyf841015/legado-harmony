/**
 * 媒体地址抽取单测（net/MediaUrlExtractor.ets）。
 *
 * 用真实站点会遇到的 HTML 片段做夹具：video 标签、source 标签、脚本变量、
 * 裸链接、协议相对、HTML 转义、JSON 转义、m3u8 多码率主列表。
 * 断言的都是「抽错就等于播放器黑屏」的地方。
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
      experimentalDecorators: true,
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

const { extractMediaCandidates, looksLikeMediaUrl, pickVariantPlaylist } =
  loadEts(path.join(ETS, 'net/MediaUrlExtractor.ets'));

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

const PAGE = 'https://v.example.com/play/123.html';
const urlsOf = (list) => list.map((c) => c.url);

console.log('\n== 1. video / source 标签 ==');
{
  const html = '<div><video id="v" src="https://cdn.example.com/a.mp4" controls></video></div>';
  const list = extractMediaCandidates(html, PAGE);
  ok('抽到 video src', urlsOf(list)[0] === 'https://cdn.example.com/a.mp4', JSON.stringify(urlsOf(list)));
  ok('来源标注为 video 标签', list[0].from === 'video 标签', list[0] && list[0].from);

  const html2 = '<video><source src="https://cdn.example.com/b.m3u8" type="application/x-mpegURL"></video>';
  ok('抽到 source src', urlsOf(extractMediaCandidates(html2, PAGE))[0] === 'https://cdn.example.com/b.m3u8');

  const html3 = "<video src='/media/c.m3u8'></video>";
  ok('根相对地址补全', urlsOf(extractMediaCandidates(html3, PAGE))[0] === 'https://v.example.com/media/c.m3u8',
    JSON.stringify(urlsOf(extractMediaCandidates(html3, PAGE))));
}

console.log('\n== 2. 脚本变量 ==');
{
  const html = '<script>var player={url:"https:\\/\\/cdn.example.com\\/d.m3u8",poster:"x.jpg"};</script>';
  const list = extractMediaCandidates(html, PAGE);
  ok('JSON 转义 \\/ 还原', urlsOf(list).indexOf('https://cdn.example.com/d.m3u8') >= 0, JSON.stringify(urlsOf(list)));

  const html2 = "<script>var cfg = {'file': 'https://cdn.example.com/e.mp4'};</script>";
  ok('单引号 + file 键', urlsOf(extractMediaCandidates(html2, PAGE)).indexOf('https://cdn.example.com/e.mp4') >= 0);

  const html3 = '<script>playUrl = "//cdn.example.com/f.m3u8";</script>';
  ok('协议相对补 https', urlsOf(extractMediaCandidates(html3, PAGE)).indexOf('https://cdn.example.com/f.m3u8') >= 0,
    JSON.stringify(urlsOf(extractMediaCandidates(html3, PAGE))));
}

console.log('\n== 3. HTML 转义与裸链接 ==');
{
  const html = '<a href="https://cdn.example.com/g.mp4?token=1&amp;exp=2">下载</a>';
  const list = extractMediaCandidates(html, PAGE);
  ok('&amp; 还原成 &', urlsOf(list).indexOf('https://cdn.example.com/g.mp4?token=1&exp=2') >= 0,
    JSON.stringify(urlsOf(list)));
}

console.log('\n== 4. 去重与排序 ==');
{
  const html = '<video src="https://cdn.example.com/h.mp4"></video>'
    + '<script>var u="https://cdn.example.com/h.mp4";</script>'
    + '<a href="https://cdn.example.com/i.m3u8">line2</a>';
  const list = extractMediaCandidates(html, PAGE);
  const urls = urlsOf(list);
  ok('同一地址只留一条', urls.filter((u) => u === 'https://cdn.example.com/h.mp4').length === 1, JSON.stringify(urls));
  ok('video 标签优先于裸链接', urls[0] === 'https://cdn.example.com/h.mp4', JSON.stringify(urls));
  ok('候选数正确', urls.length === 2, JSON.stringify(urls));
}

console.log('\n== 5. 空/无媒体页面 ==');
{
  ok('空 HTML → 空数组', extractMediaCandidates('', PAGE).length === 0);
  ok('无媒体页面 → 空数组',
    extractMediaCandidates('<html><body><p>404 not found</p></body></html>', PAGE).length === 0);
  ok('非媒体链接不误报',
    extractMediaCandidates('<a href="https://x.com/a.html">x</a>', PAGE).length === 0);
}

console.log('\n== 6. looksLikeMediaUrl ==');
{
  ok('.m3u8', looksLikeMediaUrl('https://a/b.m3u8?x=1') === true);
  ok('.MP4 大写', looksLikeMediaUrl('https://a/b.MP4') === true);
  ok('.html 不是媒体', looksLikeMediaUrl('https://a/b.html') === false);
  // 回归：播放页 URL 的 query 里带 .mp3 不算媒体直链（旧版 indexOf 会误判，
  // 导致跳过「抓页面 → 正文规则解析」链路，有声书播不起来）
  ok('query 里的 .mp3 不是媒体直链', looksLikeMediaUrl('https://a/play?id=x.mp3') === false);
  ok('fragment 里的 .m4a 不是媒体直链', looksLikeMediaUrl('https://a/play#x.m4a') === false);
  ok('路径末段 .mp3 是媒体直链', looksLikeMediaUrl('https://a/audio.mp3?token=1') === true);
}

console.log('\n== 6b. 裸音频链接抽取（回归）==');
{
  // <a href=...mp3> 这类有声书链接，旧版裸链接正则只列视频扩展名 → 抽不到
  const html = '<a href="https://cdn.example.com/ep1.mp3">第1集</a>'
    + '<a href="https://cdn.example.com/ep2.m4a">第2集</a>';
  const urls = urlsOf(extractMediaCandidates(html, PAGE));
  ok('裸 mp3 抽到', urls.includes('https://cdn.example.com/ep1.mp3'), JSON.stringify(urls));
  ok('裸 m4a 抽到', urls.includes('https://cdn.example.com/ep2.m4a'), JSON.stringify(urls));
}

console.log('\n== 7. m3u8 主列表挑子播放列表 ==');
{
  const master = '#EXTM3U\n'
    + '#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360\nlow/index.m3u8\n'
    + '#EXT-X-STREAM-INF:BANDWIDTH=2400000,RESOLUTION=1280x720\nhigh/index.m3u8\n';
  const picked = pickVariantPlaylist(master, 'https://cdn.example.com/master.m3u8');
  ok('挑到子播放列表', picked === 'https://cdn.example.com/high/index.m3u8', picked);
  ok('媒体列表（无 STREAM-INF）返回空串',
    pickVariantPlaylist('#EXTM3U\n#EXTINF:10,\nseg1.ts\n', 'https://a/x.m3u8') === '');
  ok('空文本返回空串', pickVariantPlaylist('', 'https://a/x.m3u8') === '');
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
