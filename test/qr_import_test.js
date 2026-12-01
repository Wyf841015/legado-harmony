/**
 * 扫码导入纯逻辑单测（core/QrImport.ets）。
 *
 * 二维码内容来自外部，格式五花八门。这块判断错的后果是「扫了没反应」或
 * 「导入了错的东西」，所以钉住：
 *   ① legado:// 与老 yuedu:// 两种 scheme 都要认（网上流传的老码大多是 yuedu://）
 *   ② src 参数必须解码（%3A%2F%2F → ://），不解码就拼出坏地址
 *   ③ 本应用没有导入入口的类型必须如实 supported=false，不能假装能导
 *   ④ 非导入二维码（普通文案）要明确说"不是导入二维码"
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

// Codec 依赖 @kit.ArkTS，单测里给一个最小 stub（只需 decodeUriComponent）
const CODEC_STUB = `
exports.Codec = {
  decodeUriComponent: (t) => {
    try { return decodeURIComponent(t); } catch (e) { return t; }
  },
  decodeUri: (t) => { try { return decodeURIComponent(t); } catch (e) { return t; } },
  percentDecode: (t, cs) => { try { return decodeURIComponent(t); } catch (e) { return t; } },
};
`;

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
    if (path.basename(target) === 'Codec.ets') {
      const m = { exports: {} };
      new Function('exports', 'module', CODEC_STUB)(m.exports, m);
      return m.exports;
    }
    return loadEts(target);
  };
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, req);
  return mod.exports;
}

const Q = loadEts(path.join(ETS, 'core/QrImport.ets'));

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + JSON.stringify(x) : ''}`); }
};

const enc = (u) => encodeURIComponent(u);

console.log('\n== 1. legado:// 深链解析 ==');
{
  const url = 'https://example.com/bookSource.json';
  const d = Q.classifyScanText(`legado://import/bookSource?src=${enc(url)}`);
  ok('action=import-url', d.action === Q.ACTION_IMPORT_URL, d.action);
  ok('kind=bookSource', d.intent.kind === Q.KIND_BOOK_SOURCE, d.intent.kind);
  ok('src 已解码', d.intent.srcUrl === url, d.intent.srcUrl);
  ok('fromScheme 标记', d.intent.fromScheme === true);
  ok('支持导入', d.supported === true);
  ok('有提示文案', d.hint.length > 0, d.hint);

  const rss = Q.classifyScanText(`legado://import/rssSource?src=${enc(url)}`);
  ok('rssSource 也支持', rss.intent.kind === Q.KIND_RSS_SOURCE && rss.supported === true, rss.intent.kind);
}

console.log('\n== 2. 老 yuedu:// scheme ==');
{
  const url = 'https://a.com/s.json';
  const d = Q.classifyScanText(`yuedu://import/bookSource?src=${enc(url)}`);
  ok('yuedu:// 也认', d.intent.fromScheme === true && d.intent.kind === Q.KIND_BOOK_SOURCE, d.intent.kind);
  ok('src 解码正确', d.intent.srcUrl === url, d.intent.srcUrl);
  // 上游有三斜杠写法
  const d3 = Q.classifyScanText(`legado:///import/bookSource?src=${enc(url)}`);
  ok('三斜杠兼容', d3.intent.kind === Q.KIND_BOOK_SOURCE, d3.intent.kind);
}

console.log('\n== 3. 已知类型统一走在线导入页 ==');
{
  const cases = [
    ['replaceRule', Q.KIND_REPLACE_RULE, '替换规则'],
    ['dictRule', Q.KIND_DICT_RULE, '字典规则'],
    ['httpTTS', Q.KIND_HTTP_TTS, '在线朗读引擎'],
    ['theme', Q.KIND_THEME, '主题'],
    ['textTocRule', Q.KIND_TEXT_TOC_RULE, '目录规则'],
    ['readConfig', Q.KIND_READ_CONFIG, '阅读排版配置'],
  ];
  for (const [p, kind, label] of cases) {
    const d = Q.classifyScanText(`legado://import/${p}?src=${enc('https://x.com/a.json')}`);
    ok(`${p}: kind 正确`, d.intent.kind === kind, d.intent.kind);
    ok(`${p}: 现在支持`, d.supported === true, d.supported);
    ok(`${p}: action=import-url`, d.action === Q.ACTION_IMPORT_URL, d.action);
    ok(`${p}: 文案含类型名 ${label}`, d.hint.indexOf(label) >= 0, d.hint);
  }

  // addToBookshelf：按 bookUrl 匹配书源 → 打开详情加书架
  const shelf = Q.classifyScanText(`legado://import/addToBookshelf?src=${enc('https://x.com/book/1')}`);
  ok('addToBookshelf: kind 正确', shelf.intent.kind === Q.KIND_ADD_TO_SHELF, shelf.intent.kind);
  ok('addToBookshelf: 现在支持', shelf.supported === true, shelf.supported);
  ok('addToBookshelf: action=import-url', shelf.action === Q.ACTION_IMPORT_URL, shelf.action);
  ok('addToBookshelf: src 已解码', shelf.intent.srcUrl === 'https://x.com/book/1', shelf.intent.srcUrl);
  ok('addToBookshelf: 文案提到书源', shelf.hint.indexOf('书源') >= 0, shelf.hint);
}

console.log('\n== 4. importonline 的 host 分支 ==');
{
  const u = 'https://b.com/x.json';
  const bs = Q.classifyScanText(`legado://import/importonline?src=${enc(u)}&host=booksource`);
  ok('host=booksource → 书源', bs.intent.kind === Q.KIND_BOOK_SOURCE && bs.supported, bs.intent.kind);
  const rss = Q.classifyScanText(`legado://import/importonline?src=${enc(u)}&host=rsssource`);
  ok('host=rsssource → 订阅源', rss.intent.kind === Q.KIND_RSS_SOURCE, rss.intent.kind);
  const rep = Q.classifyScanText(`legado://import/importonline?src=${enc(u)}&host=replace`);
  ok('host=replace → 替换规则', rep.intent.kind === Q.KIND_REPLACE_RULE, rep.intent.kind);
  const bub = Q.classifyScanText(`legado://import/importonline?src=${enc(u)}&host=bubble`);
  ok('host=bubble → 识别为气泡包', bub.intent.kindLabel === '段评气泡包', bub.intent.kindLabel);
  ok('气泡包不支持', bub.supported === false);
  const noHost = Q.classifyScanText(`legado://import/importonline?src=${enc(u)}`);
  ok('无 host → determineType 嗅探', noHost.intent.kind === Q.KIND_DETERMINE, noHost.intent.kind);
  ok('无 host 仍可导入', noHost.supported === true && noHost.action === Q.ACTION_IMPORT_URL);
  const odd = Q.classifyScanText(`legado://import/someNewType?src=${enc(u)}`);
  ok('未知 path 也走嗅探', odd.intent.kind === Q.KIND_DETERMINE && odd.supported === true, odd.intent.kind);
}

console.log('\n== 5. 缺 src 参数 ==');
{
  const d = Q.classifyScanText('legado://import/bookSource');
  ok('没有 src → 无法识别', d.action === Q.ACTION_UNRECOGNIZED, d.action);
  ok('文案提到 src', d.hint.indexOf('src') >= 0, d.hint);
}

console.log('\n== 6. 裸 JSON / 裸网址 ==');
{
  const json = '[{"bookSourceUrl":"https://a.com","bookSourceName":"测试源"}]';
  const dj = Q.classifyScanText(json);
  ok('JSON → import-json', dj.action === Q.ACTION_IMPORT_JSON, dj.action);
  ok('JSON 按书源导入', dj.intent.kind === Q.KIND_BOOK_SOURCE && dj.supported, dj.intent.kind);
  ok('JSON 原文保留', dj.intent.srcUrl === '' && dj.intent.raw === json);

  const single = '{"bookSourceUrl":"https://a.com"}';
  ok('单对象 JSON 也认', Q.classifyScanText(single).action === Q.ACTION_IMPORT_JSON);

  const url = 'https://example.com/sources.json';
  const du = Q.classifyScanText(url);
  ok('裸网址 → import-url', du.action === Q.ACTION_IMPORT_URL, du.action);
  ok('裸网址填进 srcUrl', du.intent.srcUrl === url, du.intent.srcUrl);
  ok('裸网址默认按书源', du.supported === true);
}

console.log('\n== 7. 空 / 无关内容 ==');
{
  ok('空串 → empty', Q.classifyScanText('').action === Q.ACTION_EMPTY);
  ok('全空白 → empty', Q.classifyScanText('   \n ').action === Q.ACTION_EMPTY);
  const d = Q.classifyScanText('随便一段文字');
  ok('普通文字 → 无法识别', d.action === Q.ACTION_UNRECOGNIZED, d.action);
  ok('普通文字不当作支持', d.supported === false);
  ok('文案说明不是导入二维码', d.hint.indexOf('不是导入二维码') >= 0, d.hint);
  // 半截 JSON 不算 JSON（避免把残码当书源导入）
  ok('半截 JSON 不算', Q.classifyScanText('[{"a":1}').action === Q.ACTION_UNRECOGNIZED);
}

console.log('\n== 8. 清洗与工具函数 ==');
{
  ok('去零宽字符', Q.cleanScanText('\u200b hello \ufeff') === 'hello',
    `"${Q.cleanScanText('\u200b hello \ufeff')}"`);
  ok('去首尾空白', Q.cleanScanText('  x  ') === 'x');
  ok('queryParam 取值', Q.queryParam('a=1&b=2', 'b') === '2');
  ok('queryParam 解码', Q.queryParam('src=https%3A%2F%2Fa.com', 'src') === 'https://a.com');
  ok('queryParam 缺失返回空', Q.queryParam('a=1', 'zz') === '');
  ok('looksLikeJson 数组', Q.looksLikeJson('[1,2]') === true);
  ok('looksLikeJson 对象', Q.looksLikeJson('{"a":1}') === true);
  ok('looksLikeJson 普通文字', Q.looksLikeJson('abc') === false);
  ok('looksLikeHttpUrl https', Q.looksLikeHttpUrl('HTTPS://a.com') === true);
  ok('looksLikeHttpUrl 非网址', Q.looksLikeHttpUrl('abc') === false);
  ok('kindLabelOf 未知', Q.kindLabelOf('xx') === '未知类型');
  ok('isKindSupported 认全部已接线的类型',
    [Q.KIND_BOOK_SOURCE, Q.KIND_RSS_SOURCE, Q.KIND_ADD_TO_SHELF,
      Q.KIND_REPLACE_RULE, Q.KIND_TEXT_TOC_RULE, Q.KIND_HTTP_TTS, Q.KIND_DICT_RULE,
      Q.KIND_THEME, Q.KIND_READ_CONFIG, Q.KIND_DETERMINE]
      .every((k) => Q.isKindSupported(k) === true));
  ok('气泡包/未知类型不支持', !Q.isKindSupported(Q.KIND_UNKNOWN));
}

console.log('\n== 9. 前后空格/换行的扫码结果 ==');
{
  const url = 'https://z.com/a.json';
  const d = Q.classifyScanText(`  \nlegado://import/bookSource?src=${enc(url)}\n  `);
  ok('带空白也能解析', d.intent.kind === Q.KIND_BOOK_SOURCE && d.intent.srcUrl === url, d.intent.srcUrl);
}

console.log('\n== 10. 页面接线（源码级断言，防"写了方法没接入口"）==');
{
  const fs2 = require('fs');
  const page = fs2.readFileSync(path.join(ETS, 'pages/BookSourcePage.ets'), 'utf8');
  const rssPage = fs2.readFileSync(path.join(ETS, 'pages/RssSourceManagePage.ets'), 'utf8');
  const scanner = fs2.readFileSync(path.join(ETS, 'service/QrScanner.ets'), 'utf8');

  ok('书源页菜单有「扫码导入」', page.indexOf("'扫码导入'") >= 0);
  ok('书源页调 scanImport', page.indexOf('this.scanImport()') >= 0);
  ok('书源页调用扫码服务', page.indexOf('scanQrCode(') >= 0);
  ok('书源页用 classifyScanText 解析', page.indexOf('classifyScanText(') >= 0);
  ok('书源页把结果写进导入框', page.indexOf('this.vm.importPath =') >= 0);
  ok('书源页打开导入面板', page.indexOf('this.vm.openImportPanel()') >= 0);
  ok('订阅源跳转带 qrImport 参数', page.indexOf('qrImport: decision.intent.srcUrl') >= 0);
  ok('订阅页读 qrImport 参数', rssPage.indexOf('params.qrImport') >= 0);
  ok('订阅页预填 importText', rssPage.indexOf('this.importText = incoming') >= 0);
  ok('扫码服务用 ScanKit', scanner.indexOf('scanBarcode.startScanForResult') >= 0);
  ok('扫码服务只认二维码', scanner.indexOf('ScanType.QR_CODE') >= 0);
  ok('扫码取消不当错误', scanner.indexOf('cancelled') >= 0);
  // 书籍链接分支（addToBookshelf）接线
  ok('书源页有 openBookByUrl 方法', page.indexOf('private openBookByUrl') >= 0);
  ok('书源页按书籍链接分支', page.indexOf('KIND_ADD_TO_SHELF') >= 0);
  ok('书源页用 matchSourceForUrl 匹配', page.indexOf('matchSourceForUrl(') >= 0);
  ok('书源页只从已启用书源里匹配', page.indexOf('s.enabled)') >= 0);
  ok('书源页跳详情页带 origin', page.indexOf('origin: source.bookSourceUrl') >= 0);
  ok('书源页跳详情用剥了后缀的地址', page.indexOf('bookUrl: matched.realBookUrl') >= 0);
  ok('匹配不到时如实提示', page.indexOf('先导入对应网站的书源再试') >= 0);
}

console.log('\n== 11. determineType 嗅探与剩余导入类型 ==');
{
  ok('zip → readConfig', Q.kindOfContentType('application/zip; charset=binary') === Q.KIND_READ_CONFIG);
  ok('octet-stream → readConfig', Q.kindOfContentType('APPLICATION/OCTET-STREAM') === Q.KIND_READ_CONFIG);
  ok('application/json → 继续嗅探', Q.kindOfContentType('application/json') === '');

  // 严格按上游 BaseAssociationViewModel.importJson 的 key 顺序
  const cases = [
    [{ bookSourceUrl: 'u' }, Q.KIND_BOOK_SOURCE],
    [{ sourceUrl: 'u' }, Q.KIND_RSS_SOURCE],
    [{ pattern: 'p' }, Q.KIND_REPLACE_RULE],
    [{ themeName: 't' }, Q.KIND_THEME],
    [{ showRule: 's' }, Q.KIND_DICT_RULE],
    [{ name: 'n', rule: 'r' }, Q.KIND_TEXT_TOC_RULE],
    [{ name: 'n', url: 'u' }, Q.KIND_HTTP_TTS],
    [{ foo: 'x' }, Q.KIND_UNKNOWN],
  ];
  for (const [obj, kind] of cases) {
    ok(`JSON key ${Object.keys(obj).join('+')} → ${kind}`,
      Q.kindOfJsonContent(JSON.stringify([obj])) === kind,
      Q.kindOfJsonContent(JSON.stringify([obj])));
  }
  ok('数组只看 $[0]',
    Q.kindOfJsonContent(JSON.stringify([{ themeName: 't' }, { bookSourceUrl: 'u' }])) === Q.KIND_THEME);
  ok('Content-Type 优先于 JSON',
    Q.determineImportKind('application/zip', '{"bookSourceUrl":"u"}') === Q.KIND_READ_CONFIG);
  ok('非 zip 按 JSON 嗅探',
    Q.determineImportKind('text/plain', '{"themeName":"t"}') === Q.KIND_THEME);

  const fs2 = require('fs');
  const page = fs2.readFileSync(path.join(ETS, 'pages/BookSourcePage.ets'), 'utf8');
  const online = fs2.readFileSync(path.join(ETS, 'pages/OnlineImportPage.ets'), 'utf8');
  ok('书源页把裸 JSON 转给在线导入页',
    page.indexOf('params: { text: outcome.text, kind: decision.intent.kind }') >= 0);
  ok('书源页读 openBookUrl 深链', page.indexOf("record['openBookUrl']") >= 0);
  ok('在线导入页接 addToBookshelf', online.indexOf('openBookUrl: this.srcUrl') >= 0);
  ok('在线导入页做 determineType', online.indexOf('determineImportKind(contentType, text)') >= 0);
  ok('在线导入页读原始字节', online.indexOf('resp.bytes as Uint8Array') >= 0);
  ok('在线导入页解 zip', online.indexOf('zlib.decompressFile(zipPath, destDir, options)') >= 0);
  ok('排版配置名是 readConfig.json',
    online.indexOf("READ_CONFIG_FILE_NAME: string = 'readConfig.json'") >= 0);
  ok('在线导入页做主题预览', online.indexOf('themeConfigsFromJson(text)') >= 0);
  ok('在线导入页保存主题', online.indexOf('saveCustomTheme(ctx, chosen[i].name') >= 0);
}

/* ══════════════════════════════════════════════════════════════
   订阅源网页不能被误判成「一键导入」深链
   ══════════════════════════════════════════════════════════════ */
{
  // 这组守的是真实事故：RssReadPage 的 onLoadIntercept 对每次加载都调
  // parseImportUri，一旦把普通网址判成 fromScheme=true 就会把网页拦掉。
  const httpsUrls = [
    'https://legado.aoaostar.com',
    'https://legado.aoaostar.com/',
    'https://legado.aoaostar.com/sources/xxx.json',
    'http://example.com/a?b=1&c=2',
    'https://a.com/#/legado://import/x',   // 深链出现在 fragment 里也不算
    'https://a.com/?redirect=legado://import/bookSource',
  ];
  for (const u of httpsUrls) {
    const it = Q.parseImportUri(u);
    ok(`普通网址不判为深链: ${u}`, it.fromScheme === false);
  }

  // 真正的深链仍然要识别出来（别把功能改没了）
  const deep = ['legado://import/bookSource?src=https://a.com/s.json',
    'yuedu://import/rssSource?src=https://a.com/r.json'];
  for (const u of deep) {
    ok(`深链仍然识别: ${u}`, Q.parseImportUri(u).fromScheme === true);
  }

  // 空白 / 非法输入不能抛异常（onLoadIntercept 里抛异常会卡住加载）
  for (const bad of ['', '   ', 'about:blank', 'data:text/html,<b>x</b>',
    'javascript:void(0)', 'blob:https://a.com/uuid']) {
    let threw = false;
    try {
      Q.parseImportUri(bad);
    } catch (e) {
      threw = true;
    }
    ok(`不抛异常: ${JSON.stringify(bad)}`, threw === false);
    ok(`不判为深链: ${JSON.stringify(bad)}`, Q.parseImportUri(bad).fromScheme === false);
  }

  /* 静态核对：拦截回调必须自带兜底，否则异常会让网页卡死 */
  const rssRead = fs.readFileSync(path.join(ETS, 'pages/RssReadPage.ets'), 'utf8');
  ok('handleLink 有廉价前缀判断', rssRead.indexOf("lower.startsWith('legado://')") >= 0);
  ok('handleLink 整体包了 try/catch', rssRead.indexOf('[RSS] 网页链接拦截异常，已放行') >= 0);

  /* ── 防回归：绝不能再往 RssReadPage 加 onLoadIntercept ──
     真实事故：5f6dab8 能打开订阅源网页的版本里没有这个钩子；14751ea 加上后
     网页就打不开了（回调异常会让加载卡在空白页，且无任何提示）。
     一键导入改用 onOverrideUrlLoading —— 官方文档明确它「LoadUrl 初始加载时
     不触发」，只拦页内导航，挡不到首页。 */
  ok('RssReadPage 不再使用 onLoadIntercept', rssRead.indexOf('.onLoadIntercept(') < 0);
  ok('改用 onOverrideUrlLoading 拦页内导航', rssRead.indexOf('.onOverrideUrlLoading(') >= 0);
  ok('onOverrideUrlLoading 回调有兜底',
    rssRead.indexOf('onOverrideUrlLoading 异常，放行') >= 0);

  /* 网页模式的 Web 必须仍然具备可加载属性（别在改拦截时把加载配置删了） */
  for (const attr of ['.javaScriptAccess(true)', '.domStorageAccess(true)',
    '.imageAccess(true)', '.mixedMode(MixedMode.Compatible)']) {
    ok(`网页模式保留 ${attr}`, rssRead.indexOf(attr) >= 0);
  }

  /* 加载错误只能记日志，不能写 state —— error 分支排在网页分支前面，
     一旦误触发就会把 Web 卸载，网页变错误页（上一轮就是这么弄坏的） */
  const errIdx = rssRead.indexOf('.onErrorReceive(');
  ok('onErrorReceive 存在（便于抓日志）', errIdx >= 0);
  if (errIdx >= 0) {
    const seg = rssRead.substring(errIdx, errIdx + 900);
    ok('onErrorReceive 不写 this.error', seg.indexOf('this.error =') < 0);
    ok('onErrorReceive 走 console.error', seg.indexOf('console.error') >= 0);
  }
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);