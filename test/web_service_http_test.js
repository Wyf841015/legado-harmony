/**
 * 内置 Web 服务 HTTP 层单测（core/WebServiceHttp.ets）。
 *
 * 重点不是「能不能跑」，而是三件容易翻车的事：
 *   ① 请求解析（畸形请求行、绝对 URL 形式、非法百分号编码不能抛）
 *   ② 路由（/read 的章节号解析、缺参时不误命中）
 *   ③ **转义**（书名/章节名/正文都来自第三方书源，漏转 = 局域网页面里的 XSS）
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

function transpile(file) {
  return ts.transpileModule(fs.readFileSync(file, 'utf8'), {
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
    return loadEts(p);
  });
  return mod.exports;
}

const W = loadEts(path.join(ETS, 'core/WebServiceHttp.ets'));

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + x : ''}`); }
};

console.log('\n== 1. 请求解析 ==');
{
  const r1 = W.parseHttpRequest('GET / HTTP/1.1\r\nHost: 192.168.1.10:1122\r\n\r\n');
  ok('GET 解析成功', r1.ok && r1.method === W.WebHttpMethod.GET);
  ok('根路径', r1.path === '/');
  ok('无 query 时为空串', r1.query === '');

  const r2 = W.parseHttpRequest('GET /read?book=a%20b&c=3 HTTP/1.1\r\n\r\n');
  ok('query 保留原文', r2.query === 'book=a%20b&c=3', r2.query);
  ok('路径不含 query', r2.path === '/read');

  // 绝对形式（有些客户端会发完整 URL）
  const r3 = W.parseHttpRequest('GET http://host:1/toc?book=x HTTP/1.1\r\n\r\n');
  ok('绝对 URL 形式的路径', r3.path === '/toc', r3.path);
  ok('绝对 URL 形式的 query', r3.query === 'book=x');

  // 路径里的百分号编码
  const r4 = W.parseHttpRequest('GET /a%20b HTTP/1.1\r\n\r\n');
  ok('路径解码', r4.path === '/a b', r4.path);

  // 非法百分号编码不能抛
  const r5 = W.parseHttpRequest('GET /%zz HTTP/1.1\r\n\r\n');
  ok('非法编码不抛、原样保留', r5.path === '/%zz', r5.path);

  // 畸形请求行
  const r6 = W.parseHttpRequest('garbage');
  ok('畸形请求行 ok=false', r6.ok === false);
  const r7 = W.parseHttpRequest('');
  ok('空请求 ok=false', r7.ok === false);

  // 非 GET/HEAD
  const r8 = W.parseHttpRequest('POST / HTTP/1.1\r\n\r\n');
  ok('POST 归为 OTHER', r8.method === W.WebHttpMethod.OTHER && r8.methodName === 'POST');

  const r9 = W.parseHttpRequest('HEAD /healthz HTTP/1.1\r\n\r\n');
  ok('HEAD 识别', r9.method === W.WebHttpMethod.HEAD);

  // 只用 \n 的客户端
  const r10 = W.parseHttpRequest('GET /healthz HTTP/1.0\n\n');
  ok('LF 换行也认', r10.ok && r10.path === '/healthz');
}

console.log('\n== 2. query 取值 ==');
{
  ok('取到值', W.queryParam('book=abc&c=3', 'book') === 'abc');
  ok('取到第二项', W.queryParam('book=abc&c=3', 'c') === '3');
  ok('解码值', W.queryParam('book=a%20b', 'book') === 'a b');
  ok('无此参数 → 空串', W.queryParam('book=abc', 'c') === '');
  ok('空 query → 空串', W.queryParam('', 'book') === '');
  ok('只有键没值 → 空串', W.queryParam('book', 'book') === '');
  ok('值里含等号', W.queryParam('book=a=b', 'book') === 'a=b');
  ok('空段跳过', W.queryParam('&&book=x', 'book') === 'x');
}

console.log('\n== 3. 路由 ==');
{
  const route = (line) => W.routeOf(W.parseHttpRequest(line));

  ok('/ → 书架', route('GET / HTTP/1.1\r\n\r\n').route === W.WebRoute.SHELF);
  ok('/healthz → 健康检查', route('GET /healthz HTTP/1.1\r\n\r\n').route === W.WebRoute.HEALTH);
  ok('/style.css → 样式', route('GET /style.css HTTP/1.1\r\n\r\n').route === W.WebRoute.STYLE);
  ok('/toc → 目录', route('GET /toc?book=x HTTP/1.1\r\n\r\n').route === W.WebRoute.TOC);
  const toc = route('GET /toc?book=https%3A%2F%2Fa.com%2Fb HTTP/1.1\r\n\r\n');
  ok('目录书地址解码', toc.bookUrl === 'https://a.com/b', toc.bookUrl);
  const read = route('GET /read?book=x&c=7 HTTP/1.1\r\n\r\n');
  ok('正文路由', read.route === W.WebRoute.CHAPTER);
  ok('章节号解析', read.chapterIndex === 7, read.chapterIndex);
  ok('章节号非数字 → -1', route('GET /read?book=x&c=abc HTTP/1.1\r\n\r\n').chapterIndex === -1);
  ok('缺章节号 → -1', route('GET /read?book=x HTTP/1.1\r\n\r\n').chapterIndex === -1);
  ok('未知路径 → 404', route('GET /nope HTTP/1.1\r\n\r\n').route === W.WebRoute.NOT_FOUND);
  ok('大小写敏感（/TOC 不命中）', route('GET /TOC?book=x HTTP/1.1\r\n\r\n').route === W.WebRoute.NOT_FOUND);
}

console.log('\n== 4. 转义（XSS 防线）==');
{
  ok('尖括号转义', W.escapeHtml('<script>') === '&lt;script&gt;');
  ok('引号转义', W.escapeHtml('a"b\'c') === 'a&quot;b&#39;c');
  ok('和号转义', W.escapeHtml('a&b') === 'a&amp;b');
  ok('普通文本不变', W.escapeHtml('第一章 张三') === '第一章 张三');
  ok('href 参数编码后无裸 &', W.hrefParam('a&b=c').indexOf('&amp;') < 0);
  ok('href 参数可还原', decodeURIComponent(W.hrefParam('a b/c')) === 'a b/c',
    W.hrefParam('a b/c'));
}

console.log('\n== 5. 渲染 ==');
{
  const books = [new W.WebBookItem('https://a.com/b?x=1&y=2', '书名<1>', '作者&A')];
  const shelf = W.renderShelfHtml(books);
  ok('书架含书名', shelf.indexOf('书名&lt;1&gt;') >= 0, shelf.substring(0, 200));
  ok('书架不含裸 <script> 样式注入', shelf.indexOf('<1>') < 0);
  ok('书架链接带编码参数', shelf.indexOf('href="/toc?book=https%3A%2F%2Fa.com%2Fb') >= 0);
  ok('空书架提示', W.renderShelfHtml([]).indexOf('书架是空的') >= 0);

  const toc = W.renderTocHtml('https://a.com/b', '书<名>', [
    new W.WebChapterItem(0, '第一章 & 开始'),
    new W.WebChapterItem(1, ''),
  ]);
  ok('目录含章节', toc.indexOf('第一章 &amp; 开始') >= 0);
  ok('无标题章用序号兜底', toc.indexOf('第 2 章') >= 0, toc.substring(0, 300));
  ok('目录空提示', W.renderTocHtml('x', 'y', []).indexOf('还没有目录') >= 0);

  const chapter = W.renderChapterHtml('https://a.com/b', '书<名>', '第一章',
    ['第一段', '<script>alert(1)</script>', ''], 0, 3);
  ok('正文段落渲染', chapter.indexOf('<p>第一段</p>') >= 0);
  ok('正文脚本被转义', chapter.indexOf('<script>alert(1)</script>') < 0
    && chapter.indexOf('&lt;script&gt;') >= 0);
  ok('首章无上一章链接', chapter.indexOf('上一章') < 0);
  ok('有下一章链接', chapter.indexOf('下一章') >= 0);
  ok('空段落被跳过', chapter.split('<p></p>').length === 1);

  const last = W.renderChapterHtml('u', 'n', '末章', ['x'], 2, 3);
  ok('末章无下一章链接', last.indexOf('下一章') < 0, '');
  ok('末章有上一章链接', last.indexOf('上一章') >= 0);

  const msg = W.renderMessageHtml('找不到页面', '路径 /x 不存在');
  ok('提示页含标题与信息', msg.indexOf('找不到页面') >= 0 && msg.indexOf('路径 /x 不存在') >= 0);
}

console.log('\n== 6. 响应拼装 ==');
{
  const r = new W.WebResponse(200, '中文正文');
  const http = r.toHttpBytes(false);
  ok('状态行', http.startsWith('HTTP/1.1 200 OK\r\n'), http.substring(0, 30));
  // 「中文正文」= 12 字节，不是 4
  ok('Content-Length 按 utf-8 字节', http.indexOf('Content-Length: 12\r\n') >= 0, http);
  ok('连接关闭', http.indexOf('Connection: close') >= 0);
  ok('HEAD 只回头', new W.WebResponse(200, 'abc').toHttpBytes(true).indexOf('abc') < 0);
  ok('404 原因短语', new W.WebResponse(404, '').toHttpBytes(true).indexOf('404 Not Found') >= 0);
  ok('405 原因短语', new W.WebResponse(405, '').toHttpBytes(true).indexOf('405 Method Not Allowed') >= 0);
  ok('utf8Length 计数 ASCII', W.WebResponse.utf8Length('abc') === 3);
  ok('utf8Length 计数中文', W.WebResponse.utf8Length('中文') === 6);
  ok('utf8Length 计数 emoji(代理对)', W.WebResponse.utf8Length('😀') === 4,
    W.WebResponse.utf8Length('😀'));
  ok('空响应体长度 0', W.WebResponse.utf8Length('') === 0);
  ok('CSS 非空', W.WEB_SERVICE_CSS.length > 50);
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
