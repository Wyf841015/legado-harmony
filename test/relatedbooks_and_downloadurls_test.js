/**
 * ruleBookInfo 三项能力对齐测试：canReName / downloadUrls / relatedBooks
 *
 * 运行：node test/relatedbooks_and_downloadurls_test.js
 *
 * ## 这三项各自对齐的上游语义
 *
 * 1. **canReName**（BookInfo.kt:65-83）
 *    书源声明了 `ruleBookInfo.canReName` 才允许用详情页覆盖书名/作者；
 *    没声明时只能填空白 —— 否则每次刷新详情都可能把书架里那本书改名。
 *    注意该字段只当**开关**用，内容本身不解析。
 *
 * 2. **downloadUrls**（BookInfo.kt:168-180）
 *    只对「只提供下载服务」的书（`Book.isWebFile()`）生效：取 `getStringList(isUrl=true)`，
 *    取不到要报「下载链接为空」，且这类书**不拉目录**。
 *
 * 3. **relatedBooks**（RelatedBooks.kt）
 *    配置是 JSON 数组 `[{key?,title,url}]`，每个 url 是**发现页地址**，走发现链路取第 1 页，
 *    用发现规则解析，滤掉当前这本书，结果非空的模块才保留；**单模块失败只跳过该模块**。
 */

'use strict';
const __ROOT = require('path').join(__dirname, '..');
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

const CODEC_STUB = {
  exports: {
    Codec: {
      md5(t) { return require('crypto').createHash('md5').update(t, 'utf8').digest('hex'); },
      base64Encode(t) { return Buffer.from(t, 'utf8').toString('base64'); },
      base64Decode(t) { return Buffer.from(t, 'base64').toString('utf8'); },
      encodeUriComponent(t) { return encodeURIComponent(t); },
      utf8Bytes(t) { return new Uint8Array(Buffer.from(t, 'utf8')); },
      utf8String(b) { return Buffer.from(b).toString('utf8'); },
      toHex(b) { return Buffer.from(b).toString('hex'); },
    },
  },
};

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8').replace(/^\s*@\w+(\([^)]*\))?\s*$/gm, '');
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
    if (!spec.startsWith('.')) return {};
    let target = path.resolve(path.dirname(file), spec);
    if (!target.endsWith('.ets')) target += '.ets';
    if (target === path.join(ETS, 'utils/Codec.ets')) return CODEC_STUB.exports;
    if (!fs.existsSync(target)) return {};
    return loadEts(target);
  };
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, req);
  return mod.exports;
}

const { AnalyzeRule } = loadEts(path.join(ETS, 'rule/engine/AnalyzeRule.ets'));
const { BookSource, createBookInfoRule, createExploreRule } =
  loadEts(path.join(ETS, 'core/BookSource.ets'));
const BIVM = loadEts(path.join(ETS, 'viewmodel/BookInfoViewModel.ets'));
const { BookInfoViewModel } = BIVM;
const { RelatedBooks, RelatedBookDefinition } = loadEts(path.join(ETS, 'viewmodel/RelatedBooks.ets'));
const { SearchResponse } = loadEts(path.join(ETS, 'viewmodel/SearchViewModel.ets'));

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

function analyzerOf(html, baseUrl) {
  const rule = new AnalyzeRule(null);
  rule.setContent(html, baseUrl);
  return rule;
}

function infoRuleOf(fields) {
  const rule = createBookInfoRule();
  Object.assign(rule, fields);
  return rule;
}

/* 顶部这些段落用了 await（parseBookInfo 现在是异步接口），整体包进 async IIFE */
(async () => {
/* ═══ 1. canReName 开关 ═══ */
console.log('\n== 1. canReName ==');
{
  const html = '<div class="n">书名甲</div><div class="a">作者甲</div>';
  const a1 = analyzerOf(html, 'https://a.com/b/1');
  const withoutRule = await BookInfoViewModel.parseBookInfo(a1, infoRuleOf({
    name: '@css:.n@text', author: '@css:.a@text',
  }), 'https://a.com/b/1');
  eq('未声明 canReName → 标记为 false', withoutRule.canReName, false);

  const a2 = analyzerOf(html, 'https://a.com/b/1');
  const withRule = await BookInfoViewModel.parseBookInfo(a2, infoRuleOf({
    name: '@css:.n@text', author: '@css:.a@text', canReName: 'true',
  }), 'https://a.com/b/1');
  eq('声明 canReName → 标记为 true', withRule.canReName, true);
}

/* ═══ 2. shouldApplyIdentity 判定 ═══ */
console.log('\n== 2. 身份字段是否可被覆盖 ==');
eq('未授权 + 已有值 → 不覆盖', BookInfoViewModel.shouldApplyIdentity(false, '旧名', '新名'), false);
eq('未授权 + 空值 → 填上', BookInfoViewModel.shouldApplyIdentity(false, '', '新名'), true);
eq('已授权 + 已有值 → 覆盖', BookInfoViewModel.shouldApplyIdentity(true, '旧名', '新名'), true);
eq('传入为空 → 不动', BookInfoViewModel.shouldApplyIdentity(true, '旧名', ''), false);
eq('未授权 + 目标只有空格 → 视为空', BookInfoViewModel.shouldApplyIdentity(false, '  ', '新名'), true);

/* ═══ 3. downloadUrls ═══ */
console.log('\n== 3. downloadUrls（只对 isWebFile 书）==');
{
  const html = '<a class="dl" href="/dl/1.txt">txt</a>'
    + '<a class="dl" href="https://cdn.com/2.txt">abs</a>'
    + '<a class="dl" href="">empty</a>';
  const rule = infoRuleOf({ downloadUrls: '@css:.dl@href' });

  const web = await BookInfoViewModel.parseBookInfo(analyzerOf(html, 'https://a.com/b/1'), rule,
    'https://a.com/b/1', true);
  eq('web-file 书：相对地址补全 + 空值丢弃', web.downloadUrls,
    ['https://a.com/dl/1.txt', 'https://cdn.com/2.txt']);

  const text2 = await BookInfoViewModel.parseBookInfo(analyzerOf(html, 'https://a.com/b/1'), rule,
    'https://a.com/b/1', false);
  eq('普通文本书：不解析下载地址', text2.downloadUrls, []);
}

/* ═══ 4. relatedBooks 配置解析 ═══ */
console.log('\n== 4. relatedBooks 配置解析 ==');
{
  const ok = RelatedBooks.parseDefinitions(
    '[{"key":"k1","title":"作者其他作品","url":"/author/1"},'
    + '{"title":"同类型","url":"/tag/2"}]');
  eq('正常两项', ok.map((d) => `${d.key}|${d.title}|${d.url}`),
    ['k1|作者其他作品|/author/1', '|同类型|/tag/2']);

  eq('非法 JSON → 空', RelatedBooks.parseDefinitions('[{"url":').length, 0);
  eq('不是数组 → 空', RelatedBooks.parseDefinitions('{"url":"/x"}').length, 0);
  eq('空串 → 空', RelatedBooks.parseDefinitions('   ').length, 0);
  eq('缺 url → 跳过', RelatedBooks.parseDefinitions('[{"title":"x"}]').length, 0);
  eq('缺 key 且缺 title 仍加载（标题为空，与上游一致）',
    RelatedBooks.parseDefinitions('[{"url":"/x"}]').length, 1);
  eq('中间空格不删（只 trim 首尾）',
    RelatedBooks.parseDefinitions('[{"title":"t","url":"  /s?q=a b  "}]')[0].url, '  /s?q=a b  ');
}

/* ═══ 5. relatedBooks 加载 ═══ */
console.log('\n== 5. relatedBooks 加载 ==');
{
  const PAGE_OK = '<div class="bk"><a class="t" href="/book/9">别的书</a>'
    + '<span class="a">作者乙</span></div>'
    + '<div class="bk"><a class="t" href="/book/1">当前这本</a>'
    + '<span class="a">作者丙</span></div>';
  const PAGE_ONLY_CURRENT = '<div class="bk"><a class="t" href="/book/1">当前这本</a></div>';

  const source = new BookSource();
  source.bookSourceUrl = 'https://a.com';
  source.bookSourceName = '测试源';
  source.ruleExplore = createExploreRule();
  source.ruleExplore.bookList = '@css:.bk';
  source.ruleExplore.name = '@css:.t@text';
  source.ruleExplore.bookUrl = '@css:.t@href';
  source.ruleExplore.author = '@css:.a@text';
  source.getBookInfoRule().relatedBooks = JSON.stringify([
    { key: 'other', title: '作者其他作品', url: '/author/1' },
    { key: 'onlySelf', title: '只有自己', url: '/tag/self' },
    { key: 'boom', title: '会失败', url: '/tag/boom' },
    { title: '', url: '/tag/nokey' },
  ]);

  const calls = [];
  const fetcher = {
    async fetch(request) {
      calls.push(request.ruleUrl);
      if (request.ruleUrl.indexOf('boom') >= 0) {
        throw new Error('网络炸了');
      }
      if (request.ruleUrl.indexOf('nokey') >= 0) {
        const resp0 = new SearchResponse();
        resp0.ok = false;
        resp0.error = '500';
        return resp0;
      }
      const resp = new SearchResponse();
      resp.ok = true;
      resp.body = request.ruleUrl.indexOf('self') >= 0 ? PAGE_ONLY_CURRENT : PAGE_OK;
      resp.finalUrl = 'https://a.com' + request.ruleUrl;
      resp.elapsedMs = 12;
      return resp;
    },
  };

  (async () => {
    const modules = await RelatedBooks.load(source, 'https://a.com/book/1', fetcher, null);
    eq('只保留有内容的模块（ok 1 个）', modules.length, 1);
    eq('模块标题取配置 title', modules[0].title, '作者其他作品');
    eq('模块 key 取配置 key', modules[0].key, 'other');
    eq('当前这本书被滤掉', modules[0].books.map((b) => b.name), ['别的书']);
    eq('resolvedUrl 用响应 finalUrl', modules[0].resolvedUrl, 'https://a.com/author/1');
    eq('失败模块不抛、也不连累其他（4 个 url 都发过请求）', calls.length, 4);
    eq('请求地址按配置原样发出', calls, ['/author/1', '/tag/self', '/tag/boom', '/tag/nokey']);

    // 配置为空 → 直接空，不发请求
    const bare = new BookSource();
    bare.bookSourceUrl = 'https://b.com';
    let hit = 0;
    const spy = { async fetch() { hit++; const r = new SearchResponse(); r.ok = true; return r; } };
    const none = await RelatedBooks.load(bare, 'https://b.com/book/1', spy, null);
    eq('没配 relatedBooks → 空且零请求', [none.length, hit], [0, 0]);

    console.log('\n' + '═'.repeat(56));
    console.log(`断言：${pass} 通过 / ${fail} 失败`);
    if (fail === 0) {
      console.log('✓ 全部通过');
    }
    process.exit(fail === 0 ? 0 : 1);
  })().catch((e) => {
    console.error('未捕获异常：', e);
    process.exit(1);
  });
}

})().catch((e) => {
  console.error('未捕获异常：', e);
  process.exit(1);
});
