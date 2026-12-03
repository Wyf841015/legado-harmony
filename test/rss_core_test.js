/**
 * RSS 订阅核心逻辑断言测试 —— 用 ohos-typescript 把 .ets 转成 CommonJS 后真的跑一遍
 *
 * 运行：
 *   node test/rss_core_test.js
 *
 * 覆盖（对应任务验收项）：
 *   [1] 日期四类格式：RFC822 / RFC3339+ISO8601 / 中文相对时间 / 纯数字时间戳，
 *       以及非法输入、闰年、时区换算（无时区标记按 UTC）
 *   [2] 三种列表形态：原生 RSS / Atom XML、规则抓 HTML、JSON API（JsonPath）
 *   [3] 正文提取：块级一行 / br 换行 / pre 保换行 / script 丢弃 / 图片绝对化与懒加载属性
 *   [4] 新文章去重：link 主键、批内重复、空 link、#fragment 归一、用户状态不被覆盖
 *   [5] 订阅管理：分组筛选、未读数、标记已读、收藏优先排序
 *   [6] 并发限流峰值（Semaphore）
 *   [7] 单源失败隔离（抛异常 / 非 2xx / 空正文 / 超时，都不拖垮整轮）
 *   [8] 增量刷新时间边界（等于水位不算新、未知时间一律收、水位只前进不倒退）
 *
 * 说明：系统 API（@kit.* / @ohos.*）在 Node 里不可用，加载器给它们装了"一碰就抛"的桩。
 * 这些桩**不会**被触发：调度器的网络请求全部走注入的假 RssFetcher。
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

/* ═══════════ 1. 迷你模块加载器（.ets → CommonJS） ═══════════ */

const cache = new Map();

/** 系统 API 桩：任何属性访问 / 调用 / new 都抛，防止测试悄悄依赖真机能力 */
function makeSystemStub(name) {
  const fn = function () {
    throw new Error('Node 断言环境不支持系统 API: ' + name);
  };
  return new Proxy(fn, {
    get(target, prop) {
      if (prop === 'then' || prop === '__esModule') {
        return undefined;
      }
      if (prop === Symbol.toPrimitive) {
        return () => name;
      }
      return makeSystemStub(name + '.' + String(prop));
    },
    apply() {
      throw new Error('Node 断言环境不支持系统 API: ' + name);
    },
    construct() {
      throw new Error('Node 断言环境不支持系统 API: ' + name);
    },
  });
}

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
  if (cache.has(file)) {
    return cache.get(file).exports;
  }
  const mod = { exports: {} };
  cache.set(file, mod);
  const code = transpile(file);
  const fn = new Function('exports', 'module', 'require', code);
  const req = (spec) => {
    if (spec.startsWith('@')) {
      return makeSystemStub(spec);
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
    const abs = path.resolve(path.dirname(file), spec);
    const target = abs.endsWith('.ets') ? abs : abs + '.ets';
    if (!fs.existsSync(target)) {
      throw new Error('找不到模块: ' + spec + ' (from ' + file + ')');
    }
    return loadEts(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

const RssParserMod = loadEts(path.join(ETS, 'rss', 'RssParser.ets'));
const ExtractorMod = loadEts(path.join(ETS, 'rss', 'RssContentExtractor.ets'));
const SubscriberMod = loadEts(path.join(ETS, 'rss', 'RssSubscriber.ets'));
const SchedulerMod = loadEts(path.join(ETS, 'rss', 'RssRefreshScheduler.ets'));
const CoreArticle = loadEts(path.join(ETS, 'core', 'RssArticle.ets'));
const CoreSource = loadEts(path.join(ETS, 'core', 'RssSource.ets'));

const {
  RssDateParser, RssDateKind, RssFeedKind, RssFeedItem, RssParseInput, RssParseResult,
  RssFetchResult, RssParser,
} = RssParserMod;
const { RssContentExtractor, RssContentInput } = ExtractorMod;
const { RssSubscriber, RssSortOrder, RssMergeResult } = SubscriberMod;
const { RssRefreshScheduler, RssRefreshOptions, RssSourceOutcome, RssRefreshSummary } = SchedulerMod;
const { RssArticle } = CoreArticle;
const { RssSource } = CoreSource;

/* ═══════════ 2. 断言 mini 框架 ═══════════ */

let pass = 0;
let fail = 0;
const failures = [];

function ok(cond, name) {
  if (cond) {
    pass++;
  } else {
    fail++;
    failures.push(name);
    console.log('  ✗ ' + name);
  }
}

function eq(actual, expected, name) {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a === e) {
    pass++;
  } else {
    fail++;
    failures.push(name);
    console.log(`  ✗ ${name}\n      实际: ${a}\n      期望: ${e}`);
  }
}

function section(title) {
  console.log('\n── ' + title + ' ──');
}

/* ═══════════ 3. 测试夹具 ═══════════ */

/** 固定"现在"：2025-06-10T12:00:00Z（相对时间断言必须固定基准才可复现） */
const NOW = Date.UTC(2025, 5, 10, 12, 0, 0, 0);

function iso(ms) {
  return RssDateParser.normalize(ms);
}

function makeSource(over) {
  const s = new RssSource();
  s.sourceUrl = 'https://feed.example.com/rss';
  s.sourceName = '示例源';
  Object.assign(s, over || {});
  return s;
}

function makeArticle(over) {
  const a = new RssArticle();
  Object.assign(a, over || {});
  return a;
}

/** 拼一份 RSS 2.0（items: [{title, link, pubDate, desc, img, author}]） */
function buildRss(items) {
  const body = items
    .map((it) => {
      const pub = it.pubDate === undefined ? '' : `<pubDate>${it.pubDate}</pubDate>`;
      const desc = it.desc === undefined ? '' : `<description>${it.desc}</description>`;
      const thumb = it.img === undefined ? '' : `<media:thumbnail url="${it.img}"/>`;
      const author = it.author === undefined ? '' : `<dc:creator>${it.author}</dc:creator>`;
      return `<item><title>${it.title}</title><link>${it.link}</link>${pub}${desc}${thumb}${author}</item>`;
    })
    .join('\n');
  return `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:media="http://search.yahoo.com/mrss/" xmlns:dc="http://purl.org/dc/elements/1.1/">
<channel><title>示例</title>
${body}
</channel></rss>`;
}

/* ═══════════ 4. [1] 日期四类格式 ═══════════ */

section('[1] 日期解析：四类格式 + 边界');

// RFC822（RSS 头号格式）
eq(RssDateParser.kindOf('Tue, 03 Jun 2025 11:05:30 +0800'), RssDateKind.RFC822,
  'RFC822 带星期 + 数字时区 → 判为 RFC822');
eq(iso(RssDateParser.parseToMillis('Tue, 03 Jun 2025 11:05:30 +0800')),
  '2025-06-03T03:05:30Z', 'RFC822 +0800 换算成 UTC');
eq(iso(RssDateParser.parseToMillis('Tue, 03 Jun 2025 11:05:30 GMT')),
  '2025-06-03T11:05:30Z', 'RFC822 GMT 不偏移');
eq(iso(RssDateParser.parseToMillis('03 Jun 2025 11:05 +0000')),
  '2025-06-03T11:05:00Z', 'RFC822 无星期、无秒');
eq(iso(RssDateParser.parseToMillis('03 Jun 25 11:05:30 GMT')),
  '2025-06-03T11:05:30Z', 'RFC822 两位年份 → 2025');
eq(RssDateParser.parseToMillis('03 Jun 50 11:05:30 GMT'), 0,
  '两位年份 50 → 1950，但早于 1970 归"时间未知"(0)');
eq(iso(RssDateParser.parseToMillis('03 Jun 49 11:05:30 GMT')),
  '2049-06-03T11:05:30Z', '两位年份 49 → 2049');
eq(iso(RssDateParser.parseToMillis('Jun 3, 2025 11:05:30 PST')),
  '2025-06-03T19:05:30Z', 'RFC822 月份在前 + PST(-8)');
eq(iso(RssDateParser.parseToMillis('Tue, 03 Jun 2025 11:05:30 -0500')),
  '2025-06-03T16:05:30Z', 'RFC822 负时区');

// RFC3339 / ISO8601
eq(RssDateParser.kindOf('2025-06-03T11:05:30+08:00'), RssDateKind.ISO8601,
  'RFC3339 → 判为 ISO8601');
eq(iso(RssDateParser.parseToMillis('2025-06-03T11:05:30Z')), '2025-06-03T11:05:30Z',
  'ISO8601 带 Z');
eq(iso(RssDateParser.parseToMillis('2025-06-03T19:05:30+08:00')), '2025-06-03T11:05:30Z',
  'ISO8601 +08:00 换算成 UTC');
eq(iso(RssDateParser.parseToMillis('2025-06-03 11:05:30')), '2025-06-03T11:05:30Z',
  'ISO8601 空格分隔、无时区 → 按 UTC');
eq(iso(RssDateParser.parseToMillis('2025-06-03T11:05:30.500Z')), '2025-06-03T11:05:30Z',
  'ISO8601 带毫秒');
eq(iso(RssDateParser.parseToMillis('2025-06-03')), '2025-06-03T00:00:00Z',
  'ISO8601 只有日期');
eq(iso(RssDateParser.parseToMillis('2025-06-03T11:05')), '2025-06-03T11:05:00Z',
  'ISO8601 只有时分');

// 中文相对时间（基准固定 NOW）
eq(RssDateParser.kindOf('3小时前'), RssDateKind.RELATIVE_CN, '「3小时前」判为相对时间');
eq(iso(RssDateParser.parseToMillis('3小时前', NOW)), '2025-06-10T09:00:00Z',
  '3小时前 → 09:00Z');
eq(iso(RssDateParser.parseToMillis('刚刚', NOW)), '2025-06-10T12:00:00Z', '刚刚 = 基准时刻');
eq(iso(RssDateParser.parseToMillis('5分钟前', NOW)), '2025-06-10T11:55:00Z', '5分钟前');
eq(iso(RssDateParser.parseToMillis('2天前', NOW)), '2025-06-08T12:00:00Z', '2天前');
eq(iso(RssDateParser.parseToMillis('1周前', NOW)), '2025-06-03T12:00:00Z', '1周前');
eq(iso(RssDateParser.parseToMillis('3个月前', NOW)), '2025-03-12T12:00:00Z', '3个月前（30 天/月）');
eq(iso(RssDateParser.parseToMillis('昨天 12:30', NOW)), '2025-06-09T12:30:00Z',
  '昨天 12:30 → 前一日同时刻');
eq(iso(RssDateParser.parseToMillis('前天', NOW)), '2025-06-08T00:00:00Z', '前天无时刻 → 当日 0 点');
eq(iso(RssDateParser.parseToMillis('半小时前', NOW)), '2025-06-10T11:30:00Z', '半小时前');

// 纯数字时间戳（JSON API）
eq(RssDateParser.kindOf('1749000000'), RssDateKind.EPOCH, '10 位数字 → 秒级时间戳');
eq(RssDateParser.parseToMillis('1749000000'), 1749000000000, '秒级 → 毫秒');
eq(RssDateParser.parseToMillis('1749000000123'), 1749000000123, '13 位 → 毫秒原样');
eq(RssDateParser.parseToMillis('1749000000123456'), 1749000000123, '16 位 → 微秒折毫秒');

// 非法与边界
eq(RssDateParser.parseToMillis('yesterday'), 0, '认不出的格式返回 0');
eq(RssDateParser.parseToMillis(''), 0, '空串返回 0');
eq(RssDateParser.parseToMillis('2025-02-31'), 0, '2 月 31 日判非法');
eq(iso(RssDateParser.parseToMillis('2024-02-29')), '2024-02-29T00:00:00Z', '闰年 2 月 29 日合法');
eq(RssDateParser.parseToMillis('2023-02-29'), 0, '非闰年 2 月 29 日非法');
eq(RssDateParser.kindOf(''), RssDateKind.UNKNOWN, '空串形态 = UNKNOWN');
eq(RssDateParser.normalize(0), '', 'normalize(0) 返回空串');
eq(RssDateParser.isNewerThan('2025-06-10T12:00:01Z', NOW), true, 'isNewerThan：晚 1 秒为真');
eq(RssDateParser.isNewerThan('2025-06-10T12:00:00Z', NOW), false, 'isNewerThan：同一时刻为假');
eq(RssDateParser.isNewerThan('无法解析', NOW), true, 'isNewerThan：时间未知一律算新');

/* ═══════════ 5. [2] 三种列表形态 ═══════════ */

section('[2] 列表解析：原生 RSS / Atom / 规则 HTML / JSON API');

// ── (a) 原生 RSS 2.0 ──
const rssBody = `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/" xmlns:media="http://search.yahoo.com/mrss/" xmlns:dc="http://purl.org/dc/elements/1.1/">
<channel>
<title>技术周刊</title>
<item>
  <title>第一条：ArkTS 泛型</title>
  <link>/posts/1</link>
  <pubDate>Tue, 03 Jun 2025 11:05:30 +0800</pubDate>
  <description>&lt;p&gt;摘要一&lt;/p&gt;&lt;img src="/img/a.png"/&gt;</description>
  <content:encoded><![CDATA[<p>正文一</p><pre>code
  block</pre>]]></content:encoded>
  <media:thumbnail url="https://cdn.example.com/t1.jpg"/>
  <dc:creator>张三</dc:creator>
  <guid>https://example.com/?p=1</guid>
</item>
<item>
  <title>第二条</title>
  <link>https://example.com/posts/2</link>
  <pubDate>3小时前</pubDate>
  <enclosure url="https://cdn.example.com/e2.jpg" type="image/jpeg"/>
  <dc:creator>李四</dc:creator>
</item>
</channel></rss>`;

const rssSource = makeSource({ sourceUrl: 'https://example.com/' });
const rssInput = new RssParseInput('技术', 'https://example.com/rss', rssBody);
rssInput.nowMs = NOW;
const rssResult = RssParser.parse(rssSource, rssInput);

eq(rssResult.kind, RssFeedKind.XML, '形态判定 = XML（原生 RSS）');
eq(rssResult.items.length, 2, 'RSS：解析出 2 条');
eq(rssResult.items[0].title, '第一条：ArkTS 泛型', 'RSS：标题');
eq(rssResult.items[0].link, 'https://example.com/posts/1', 'RSS：相对 link 补成绝对');
eq(rssResult.items[0].pubDate, 'Tue, 03 Jun 2025 11:05:30 +0800', 'RSS：pubDate 保留原文');
eq(iso(rssResult.items[0].pubMillis), '2025-06-03T03:05:30Z', 'RSS：pubMillis 解析成 UTC');
eq(rssResult.items[0].author, '张三', 'RSS：dc:creator → author');
eq(rssResult.items[0].image, 'https://cdn.example.com/t1.jpg', 'RSS：media:thumbnail → 封面');
eq(rssResult.items[0].description, '<p>摘要一</p><img src="/img/a.png"/>',
  'RSS：description 实体解一次（CDATA/转义都不重复解）');
eq(rssResult.items[0].content.indexOf('<pre>code\n  block</pre>') > 0, true,
  'RSS：content:encoded 里的 pre 换行没被折叠');
eq(iso(rssResult.items[1].pubMillis), '2025-06-10T09:00:00Z', 'RSS：相对时间 pubDate 也能解析');
eq(rssResult.items[1].image, 'https://cdn.example.com/e2.jpg', 'RSS：enclosure(image/*) → 封面');
eq(rssResult.nextUrl, '', 'RSS 2.0 无标准翻页 → nextUrl 为空');

// ── Atom ──
const atomBody = `<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
<title>Atom 博客</title>
<link href="https://blog.example.com/page/2" rel="next"/>
<entry>
  <title>Atom 一条</title>
  <link rel="alternate" href="/posts/a1"/>
  <id>tag:blog.example.com,2025:a1</id>
  <published>2025-06-03T19:05:30+08:00</published>
  <updated>2025-06-04T00:00:00Z</updated>
  <author><name>王五</name></author>
  <summary type="html">&lt;p&gt;摘要 A&lt;/p&gt;</summary>
  <content type="html"><![CDATA[<p>正文 A</p><img src="/i/a.png"/>]]></content>
</entry>
</feed>`;
const atomSource = makeSource({ sourceUrl: 'https://blog.example.com/' });
const atomResult = RssParser.parse(atomSource,
  new RssParseInput('博客', 'https://blog.example.com/feed', atomBody));
eq(atomResult.items.length, 1, 'Atom：解析出 1 条');
eq(atomResult.items[0].link, 'https://blog.example.com/posts/a1', 'Atom：link rel=alternate + 补全');
eq(iso(atomResult.items[0].pubMillis), '2025-06-03T11:05:30Z', 'Atom：published 优先');
eq(atomResult.items[0].author, '王五', 'Atom：author/name');
eq(atomResult.items[0].image, 'https://blog.example.com/i/a.png', 'Atom：正文首图 → 封面');
eq(atomResult.nextUrl, 'https://blog.example.com/page/2', 'Atom：link rel=next');

// ── (b) 规则抓 HTML ──
const htmlBody = `<html><body><div class="list">
<article class="post"><h2><a href="/a1">规则一</a></h2><time>2025-06-03T11:05:30Z</time><span class="author">甲</span><img src="/c1.jpg"><p class="desc">D1</p></article>
<article class="post"><h2><a href="https://other.example.com/a2">规则二</a></h2><time>2天前</time><span class="author">乙</span><img src="/c2.jpg"><p class="desc">D2</p></article>
</div><a class="next" href="/page/2">下一页</a></body></html>`;
const htmlSource = makeSource({
  sourceUrl: 'https://site.example.com/',
  ruleArticles: '.post',
  ruleTitle: '@css:h2 a@text',
  ruleLink: '@css:h2 a@href',
  rulePubDate: 'time@text',
  ruleImage: 'img@src',
  ruleDescription: 'p.desc@text',
  ruleNextPage: '.next@href',
});
const htmlInput = new RssParseInput('分类', 'https://site.example.com/list', htmlBody);
htmlInput.nowMs = NOW;
htmlInput.authorRule = '@css:span.author@text';
const htmlResult = RssParser.parse(htmlSource, htmlInput);
eq(htmlResult.kind, RssFeedKind.HTML, '形态判定 = HTML');
eq(htmlResult.items.length, 2, '规则 HTML：2 条');
eq(htmlResult.items[0].title, '规则一', '规则 HTML：标题');
eq(htmlResult.items[0].link, 'https://site.example.com/a1', '规则 HTML：链接按 sourceUrl 补全');
eq(htmlResult.items[1].link, 'https://other.example.com/a2', '规则 HTML：绝对链接原样保留');
eq(htmlResult.items[0].image, 'https://site.example.com/c1.jpg', '规则 HTML：封面补全');
eq(htmlResult.items[0].description, 'D1', '规则 HTML：摘要');
eq(htmlResult.items[0].author, '甲', '规则 HTML：authorRule 扩展位生效');
eq(htmlResult.nextUrl, 'https://site.example.com/page/2', '规则 HTML：下一页补全');
eq(iso(htmlResult.items[1].pubMillis), '2025-06-08T12:00:00Z', '规则 HTML：相对时间也解析');

// 反转规则（ruleArticles 前缀 '-'）
const revSource = makeSource(Object.assign({}, htmlSource, { ruleArticles: '-.post' }));
const revResult = RssParser.parse(revSource, htmlInput);
eq(revResult.reversed, true, '规则以 - 开头 → reversed 标记');
eq(revResult.items.map((i) => i.title), ['规则二', '规则一'], '规则反转后顺序颠倒');

// PAGE 翻页口径
const pageSource = makeSource(Object.assign({}, htmlSource, { ruleNextPage: 'page' }));
eq(RssParser.parse(pageSource, htmlInput).nextUrl, 'https://site.example.com/list',
  'ruleNextPage=PAGE → 返回列表页自身');

// ── (c) JSON API ──
const jsonBody = JSON.stringify({
  code: 0,
  data: {
    items: [
      { title: 'J1', url: '/j/1', published_at: '2025-06-03T11:05:30Z', summary: 'S1', author: { name: 'A' }, cover: 'https://img.example.com/j1.png' },
      { title: 'J2', url: 'https://api.example.com/j/2', published_at: 1749000000, summary: 'S2', author: { name: 'B' } },
    ],
  },
});
const jsonSource = makeSource({
  sourceUrl: 'https://api.example.com/',
  ruleArticles: '$.data.items[*]',
  ruleTitle: '$.title',
  ruleLink: '$.url',
  rulePubDate: '$.published_at',
  ruleDescription: '$.summary',
  ruleImage: '$.cover',
});
const jsonInput = new RssParseInput('API', 'https://api.example.com/list', jsonBody);
jsonInput.authorRule = '$.author.name';
const jsonResult = RssParser.parse(jsonSource, jsonInput);
eq(jsonResult.kind, RssFeedKind.JSON, '形态判定 = JSON');
eq(jsonResult.items.length, 2, 'JSON API：2 条');
eq(jsonResult.items[0].title, 'J1', 'JSON：标题');
eq(jsonResult.items[0].link, 'https://api.example.com/j/1', 'JSON：相对 url 补全');
eq(jsonResult.items[0].author, 'A', 'JSON：JsonPath 取嵌套作者');
eq(jsonResult.items[0].image, 'https://img.example.com/j1.png', 'JSON：封面');
eq(iso(jsonResult.items[1].pubMillis), '2025-06-04T01:20:00Z', 'JSON：秒级时间戳也能解析');
eq(jsonResult.kind === RssFeedKind.JSON && jsonSource.ruleArticles.indexOf('$.') === 0, true,
  'JSON 走的是 ruleArticles 上的 JsonPath');

// 脏条目：只有 link 保留、标题与链接都空才丢
const dirtyBody = `<?xml version="1.0"?><rss version="2.0"><channel>
<item><link>https://example.com/only-link</link></item>
<item><title>只有标题</title></item>
<item></item>
</channel></rss>`;
const dirtyResult = RssParser.parse(makeSource({ sourceUrl: 'https://example.com/' }),
  new RssParseInput('x', 'https://example.com/rss', dirtyBody));
eq(dirtyResult.items.length, 2, '脏条目：只有 link / 只有标题都保留，全空的丢弃');
eq(dirtyResult.items[0].link, 'https://example.com/only-link', '脏条目：只有 link 时链接保留');
eq(dirtyResult.items[1].title, '只有标题', '脏条目：只有标题时标题保留');
eq(dirtyResult.warnings.length, 1, '脏条目：丢弃的条目留下 1 条 warning');

// ── 形态判定与兜底 ──
eq(RssParser.detectKind(rssBody), RssFeedKind.XML, 'detectKind：<?xml → XML');
eq(RssParser.detectKind('<rss version="2.0"></rss>'), RssFeedKind.XML, 'detectKind：<rss → XML');
eq(RssParser.detectKind(htmlBody), RssFeedKind.HTML, 'detectKind：<html → HTML');
eq(RssParser.detectKind(jsonBody), RssFeedKind.JSON, 'detectKind：{ → JSON');
eq(RssParser.detectKind('   '), RssFeedKind.UNKNOWN, 'detectKind：空白 → UNKNOWN');
eq(RssParser.detectKind('\uFEFF' + rssBody), RssFeedKind.XML, 'detectKind：去掉 BOM 后仍是 XML');
const emptyRuleSource = makeSource({ ruleArticles: '' });
const htmlNoRule = RssParser.parse(emptyRuleSource,
  new RssParseInput('x', 'https://site.example.com/list', htmlBody));
eq(htmlNoRule.items.length, 0, '无规则 + HTML → 0 条');
eq(htmlNoRule.firstWarning().indexOf('列表规则为空') === 0, true, '无规则 + HTML → warning 说明原因');
const emptyBody = RssParser.parse(emptyRuleSource, new RssParseInput('x', '', '   '));
eq(emptyBody.items.length, 0, '空正文 → 0 条');
eq(emptyBody.firstWarning(), '响应正文为空，无法解析列表', '空正文 → warning');

// ── 条目 → 实体 ──
const articles = RssParser.itemsToArticles(rssResult.items, 'https://example.com/', '技术');
eq(articles.length, 2, 'itemsToArticles：2 条实体');
eq(articles[0].origin, 'https://example.com/', '实体：origin 写入');
eq(articles[0].sort, '技术', '实体：sort 写入');
eq(articles[0].order, 0, '实体：order = 列表序');
eq(articles[0].getVariable('author'), '张三', '实体：author 落到 variable（实体没有 author 列）');
eq(articles[0].read, false, '实体：默认未读');
const noTitleItem = new RssFeedItem();
noTitleItem.link = 'https://example.com/x';
eq(RssParser.itemToArticle(noTitleItem, 'o', 's', 0).title, 'https://example.com/x',
  '标题为空时用链接兜底');

/* ═══════════ 6. [3] 正文提取 ═══════════ */

section('[3] 正文提取：纯文本 + 图片清单');

const articleBody = `<html><body><div class="article">
<h1>标题不取</h1>
<p>第一段 &amp; 实体</p>
<p>第二段<br>换行后</p>
<pre>line1
  line2</pre>
<script>var evil = 1;</script>
<style>.x{color:red}</style>
<img src="/img/1.png">
<img data-src="/img/lazy.png">
<img src="data:image/png;base64,AAAA">
<img src="/img/1.png">
</div></body></html>`;

const contentResult = RssContentExtractor.extract(
  new RssContentInput(articleBody, '.article', 'https://site.example.com/posts/1'));
eq(contentResult.ok, true, '正文提取成功');
eq(contentResult.text, '标题不取\n第一段 & 实体\n第二段\n换行后\nline1\n  line2',
  '正文：块级一行 / br 换行 / pre 保行 / script+style 丢弃 / 实体解码');
eq(contentResult.images, [
  'https://site.example.com/img/1.png',
  'https://site.example.com/img/lazy.png',
], '正文：图片绝对化 + 懒加载 data-src + 去重 + 跳过 data:');
eq(contentResult.firstImage(), 'https://site.example.com/img/1.png', '正文：首图');
eq(contentResult.charCount(), contentResult.text.length, '正文：charCount');
eq(contentResult.html.indexOf('<p>第一段') > 0, true, '正文：html 保留规则原始片段');

// 规则为空 → 整页兜底 + warning
const fallback = RssContentExtractor.extract(
  new RssContentInput(articleBody, '', 'https://site.example.com/posts/1'));
eq(fallback.ok, true, '无正文规则时按整页兜底');
eq(fallback.warnings.length > 0 && fallback.warnings[0].indexOf('正文规则为空') === 0, true,
  '无正文规则 → 有 warning 提醒补规则');

// 规则匹配不到
const missed = RssContentExtractor.extract(
  new RssContentInput(articleBody, '.不存在', 'https://site.example.com/'));
eq(missed.ok, false, '规则匹配不到 → ok=false');
eq(missed.text, '', '规则匹配不到 → 空文本');

// 纯文本片段
const plain = RssContentExtractor.convert('第一行\n\n  第二行  \n第三行', '');
eq(plain.text, '第一行\n第二行\n第三行', '纯文本：折叠空行与行首尾空白');

// 空正文
const none = RssContentExtractor.extract(new RssContentInput('', '.a', ''));
eq(none.ok, false, '空正文 → ok=false');
eq(none.warnings[0], '文章页正文为空，无法提取', '空正文 → warning');

// summarize
eq(RssContentExtractor.summarize('短文本', 120), '短文本', 'summarize：短文本原样');
eq(RssContentExtractor.summarize('a'.repeat(200), 20), 'a'.repeat(20) + '…',
  'summarize：超长截断加省略号');

/* ═══════════ 7. [4] 新文章去重 ═══════════ */

section('[4] 新文章去重（link 主键）');

const sub = new RssSubscriber();
eq(sub.subscribe(makeSource({ sourceUrl: 'https://f1.example.com/rss', sourceName: 'F1' })), true,
  '订阅：首次订阅返回 true');
eq(sub.subscribe(makeSource({ sourceUrl: 'https://f1.example.com/rss', sourceName: 'F1' })), false,
  '订阅：重复订阅返回 false（幂等）');
eq(sub.isSubscribed('https://f1.example.com/rss'), true, '订阅：isSubscribed');
eq(sub.subscriptionCount(), 1, '订阅：计数');

const batch1 = [
  makeArticle({ link: 'https://a.example.com/1', title: 'A1' }),
  makeArticle({ link: 'https://a.example.com/2', title: 'A2' }),
  makeArticle({ link: 'https://a.example.com/1', title: 'A1 重复' }),
  makeArticle({ link: '   ', title: '空链接' }),
];
const m1 = sub.mergeArticles('https://f1.example.com/rss', batch1);
eq(m1.added.length, 2, '去重：首次入库 2 条');
eq(m1.duplicatesInBatch, 1, '去重：批内重复 link 只算 1 条重复');
eq(m1.invalid, 1, '去重：空 link 判无效');
eq(sub.articleCount('https://f1.example.com/rss'), 2, '去重：源内文章数 2');

const m2 = sub.mergeArticles('https://f1.example.com/rss', [
  makeArticle({ link: 'https://a.example.com/1', title: 'A1' }),
  makeArticle({ link: 'https://a.example.com/2', title: 'A2 改名' }),
  makeArticle({ link: 'https://a.example.com/3', title: 'A3' }),
]);
eq(m2.added.length, 1, '去重：第二轮只新增 1 条');
eq(m2.added[0].link, 'https://a.example.com/3', '去重：新增的是新 link');
eq(m2.updated.length, 1, '去重：标题变了算更新');
eq(m2.unchanged, 1, '去重：完全一样算未变');
eq(sub.articleCount('https://f1.example.com/rss'), 3, '去重：源内文章数 3');
eq(sub.getArticles('https://f1.example.com/rss')[1].title, 'A2 改名', '去重：更新写回本地那份');

// #fragment 归一
const m3 = sub.mergeArticles('https://f1.example.com/rss', [
  makeArticle({ link: 'https://a.example.com/3#comments', title: 'A3' }),
]);
eq(m3.added.length, 0, '去重：#fragment 不算新文章');
eq(m3.unchanged, 1, '去重：#fragment 归一后命中同一篇');

// query 不剥（?p=1 与 ?p=2 是不同文章）
const m4 = sub.mergeArticles('https://f1.example.com/rss', [
  makeArticle({ link: 'https://a.example.com/p?p=1', title: 'P1' }),
  makeArticle({ link: 'https://a.example.com/p?p=2', title: 'P2' }),
]);
eq(m4.added.length, 2, '去重：query 不同的两条都算新文章');

// 用户状态不被覆盖
sub.markRead('https://f1.example.com/rss', 'https://a.example.com/1', true);
const before = sub.getArticles('https://f1.example.com/rss').find(
  (a) => a.link === 'https://a.example.com/1');
before.durPos = 42;
sub.mergeArticles('https://f1.example.com/rss', [
  makeArticle({ link: 'https://a.example.com/1', title: 'A1 又改名', read: false }),
]);
const after = sub.getArticles('https://f1.example.com/rss').find(
  (a) => a.link === 'https://a.example.com/1');
eq(after.read, true, '去重：刷新不把已读改回未读');
eq(after.durPos, 42, '去重：刷新不覆盖阅读进度');
eq(after.title, 'A1 又改名', '去重：刷新仍会更新标题');

// variable 补齐式合并
const withAuthor = makeArticle({ link: 'https://a.example.com/2', title: 'A2' });
withAuthor.putVariable('author', '作者乙');
sub.mergeArticles('https://f1.example.com/rss', [withAuthor]);
const a2 = sub.getArticles('https://f1.example.com/rss').find(
  (a) => a.link === 'https://a.example.com/2');
eq(a2.getVariable('author'), '作者乙', '去重：variable 缺失键被补齐');
eq(sub.mergeArticles('https://f1.example.com/rss', []).touchedCount(), 0,
  '去重：空入参不动任何东西');
eq(sub.mergeArticles('', [makeArticle({ link: 'x' })]).invalid, 1,
  '去重：origin 为空时的入参一律判无效');
eq(RssSubscriber.normalizeLink('  https://a/1#x  '), 'https://a/1', 'normalizeLink：trim + 去 fragment');
eq(RssSubscriber.normalizeLink('   '), '', 'normalizeLink：空白 → 空串');
eq(RssSubscriber.keyOf('o', 'https://a/1#x') === RssSubscriber.keyOf('o', 'https://a/1'), true,
  'keyOf：同一篇的两种写法同键');

// 跨源同名 link 各存一份（主键是 origin + link，不是 link）
const cross = new RssSubscriber();
cross.mergeArticles('https://s1.example.com/rss',
  [makeArticle({ link: 'https://same.example.com/9', title: '同链接' })]);
const crossSecond = cross.mergeArticles('https://s2.example.com/rss',
  [makeArticle({ link: 'https://same.example.com/9', title: '同链接' })]);
eq(crossSecond.added.length, 1, '去重：同一 link 在另一个源里算新文章');
eq(cross.articleCount(), 2, '去重：两源各存一份');
eq(crossSecond.added[0].origin, 'https://s2.example.com/rss',
  '去重：origin 被强制对齐到入参源（不信入参自带的 origin）');

/* ═══════════ 8. [5] 订阅管理：分组 / 未读 / 排序 ═══════════ */

section('[5] 订阅管理：分组筛选、未读数、标记已读、排序');

const mgr = new RssSubscriber();
mgr.subscribe(makeSource({ sourceUrl: 'https://s1.example.com/rss', sourceName: 'S1', sourceGroup: '技术,前端' }));
mgr.subscribe(makeSource({ sourceUrl: 'https://s2.example.com/rss', sourceName: 'S2', sourceGroup: '技术' }));
mgr.subscribe(makeSource({ sourceUrl: 'https://s3.example.com/rss', sourceName: 'S3', sourceGroup: '' }));
mgr.subscribe(makeSource({ sourceUrl: 'https://s4.example.com/rss', sourceName: 'S4', sourceGroup: '生活', enabled: false }));

eq(mgr.subscriptionCount(), 4, '分组：4 个订阅');
eq(mgr.getSources().length, 4, '分组：getSources 返回全部');
eq(mgr.getEnabledSources().length, 3, '分组：禁用源不进刷新列表');
eq(mgr.getGroups(), ['技术', '前端', '生活'], '分组：去重且首见顺序');
eq(mgr.getSourcesByGroup('技术').map((s) => s.sourceName), ['S1', 'S2'],
  '分组：按组筛选（多组源也命中）');
eq(mgr.getSourcesByGroup('').map((s) => s.sourceName), ['S3'], '分组：空组 = 未分组');

mgr.mergeArticles('https://s1.example.com/rss', [
  makeArticle({ link: 'https://s1.example.com/1', title: 'S1-1', pubDate: '2025-06-03T11:05:30Z' }),
  makeArticle({ link: 'https://s1.example.com/2', title: 'S1-2', pubDate: '2025-06-05T11:05:30Z' }),
  makeArticle({ link: 'https://s1.example.com/3', title: 'S1-3', pubDate: '无法解析' }),
]);
mgr.mergeArticles('https://s2.example.com/rss', [
  makeArticle({ link: 'https://s2.example.com/1', title: 'S2-1', pubDate: '2025-06-04T11:05:30Z' }),
]);

eq(mgr.unreadCount(), 4, '未读：全部 4 条未读');
eq(mgr.unreadCount('https://s1.example.com/rss'), 3, '未读：单源 3 条');
eq(mgr.unreadCountBySource().get('https://s1.example.com/rss'), 3, '未读：按源统计');
eq(mgr.markRead('https://s1.example.com/rss', 'https://s1.example.com/1', true), true,
  '已读：标记成功');
eq(mgr.unreadCount(), 3, '已读：未读数降 1');
eq(mgr.markRead('https://s1.example.com/rss', 'https://s1.example.com/1', true), false,
  '已读：重复标记返回 false（无改动）');
eq(mgr.markRead('https://s1.example.com/rss', 'https://nope.example.com/9', true), false,
  '已读：文章不存在返回 false');
eq(mgr.markAllRead(), 3, '已读：全标已读改动 3 条');
eq(mgr.unreadCount(), 0, '已读：全标已读后未读为 0');
eq(mgr.markAllRead(), 0, '已读：已是全读再标 → 0 改动');

const sorted1 = mgr.sortArticles('https://s1.example.com/rss', RssSortOrder.PUB_TIME_DESC, NOW);
eq(sorted1.map((a) => a.title), ['S1-2', 'S1-1', 'S1-3'],
  '排序：时间倒序，时间未知垫底');
const sorted2 = mgr.sortArticles('https://s1.example.com/rss', RssSortOrder.PUB_TIME_ASC, NOW);
eq(sorted2.map((a) => a.title), ['S1-1', 'S1-2', 'S1-3'],
  '排序：时间正序，时间未知仍垫底');
mgr.setStar('https://s1.example.com/rss', 'https://s1.example.com/3', true);
const sorted3 = mgr.sortArticles('https://s1.example.com/rss', RssSortOrder.STAR_FIRST, NOW);
eq(sorted3[0].title, 'S1-3', '排序：收藏优先');
eq(mgr.isStarred('https://s1.example.com/rss', 'https://s1.example.com/3'), true, '收藏：isStarred');
eq(mgr.starredCount(), 1, '收藏：计数');
mgr.markRead('https://s1.example.com/rss', 'https://s1.example.com/3', false);
const sorted4 = mgr.sortArticles('https://s1.example.com/rss', RssSortOrder.UNREAD_FIRST, NOW);
eq(sorted4[0].title, 'S1-3', '排序：未读优先');
const orderList = mgr.getArticles('https://s1.example.com/rss').slice().reverse();
for (let i = 0; i < orderList.length; i++) {
  orderList[i].order = i;
}
mgr.removeArticles('https://s1.example.com/rss');
mgr.mergeArticles('https://s1.example.com/rss', orderList);
const sorted5 = mgr.sortArticles('https://s1.example.com/rss', RssSortOrder.LIST_ORDER, NOW);
eq(sorted5.map((a) => a.order), [0, 1, 2], '排序：LIST_ORDER 按 order 升序');

eq(mgr.unsubscribe('https://s1.example.com/rss'), 3, '退订：返回清掉的文章数');
eq(mgr.isSubscribed('https://s1.example.com/rss'), false, '退订：订阅关系消失');
eq(mgr.articleCount('https://s1.example.com/rss'), 0, '退订：文章一并清掉');
eq(mgr.unsubscribe('https://nope.example.com/'), 0, '退订：没订阅过的返回 0');

/* ═══════════ 9. [6]/[7] 调度：并发限流 + 失败隔离 ═══════════ */

section('[6][7] 刷新调度：并发峰值、单源失败隔离');

function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

/** 假取数器：可配延迟 / 抛错 / 固定返回；记录调用与并发峰值 */
class FakeFetcher {
  constructor(handler) {
    this.handler = handler;
    this.calls = 0;
    this.active = 0;
    this.peak = 0;
  }

  async fetch(url, source) {
    this.calls++;
    this.active++;
    if (this.active > this.peak) {
      this.peak = this.active;
    }
    try {
      return await this.handler(url, source);
    } finally {
      this.active--;
    }
  }
}

function okResponse(body) {
  return RssFetchResult.success(body, 'https://feed.example.com/rss', 200);
}

async function concurrencyCase() {
  const fetcher = new FakeFetcher(async (url) => {
    await sleep(15);
    return okResponse(buildRss([{ title: 'T', link: 'https://x.example.com/1' }]));
  });
  const sub = new RssSubscriber();
  const sched = new RssRefreshScheduler(fetcher, sub, 2);
  const sources = [];
  for (let i = 0; i < 6; i++) {
    const s = makeSource({ sourceUrl: `https://f${i}.example.com/rss`, sourceName: `F${i}` });
    sources.push(s);
    sub.subscribe(s);
  }
  const opts = new RssRefreshOptions();
  opts.concurrency = 2;
  const summary = await sched.refreshAll(sources, opts, null);
  eq(summary.total, 6, '并发：6 个源全部参与');
  eq(summary.succeeded, 6, '并发：6 个源全部成功');
  eq(summary.failed, 0, '并发：无失败');
  eq(sched.getPeakConcurrency(), 2, '并发：峰值恰好等于信号量上限 2');
  eq(fetcher.peak, 2, '并发：取数器侧观察到的峰值也是 2');
  eq(sched.getActiveCount(), 0, '并发：结束后在跑数归零');
  eq(sched.getConcurrency(), 2, '并发：并发配置生效');

  // 并发上限收敛
  const sched2 = new RssRefreshScheduler(fetcher, sub, 0);
  eq(sched2.getConcurrency(), 1, '并发：0 收敛为 1');
  sched2.setConcurrency(999);
  eq(sched2.getConcurrency(), 16, '并发：超过上限收敛为 16');

  // 并发 1 = 串行
  const serialFetcher = new FakeFetcher(async () => {
    await sleep(5);
    return okResponse(buildRss([{ title: 'T', link: 'https://x.example.com/1' }]));
  });
  const serialSched = new RssRefreshScheduler(serialFetcher, new RssSubscriber(), 1);
  await serialSched.refreshAll(sources, null, null);
  eq(serialSched.getPeakConcurrency(), 1, '并发：并发 1 时峰值 1（串行）');
}

async function failureIsolationCase() {
  const goodBody = buildRss([{ title: '好源文章', link: 'https://good.example.com/1' }]);
  let throwOnce = false;
  const fetcher = new FakeFetcher(async (url, source) => {
    if (source.sourceName === '抛异常') {
      throwOnce = true;
      throw new Error('模拟网络炸了');
    }
    if (source.sourceName === '非2xx') {
      return RssFetchResult.failure('HTTP 503', 503);
    }
    if (source.sourceName === '空正文') {
      return okResponse('');
    }
    if (source.sourceName === '坏HTML') {
      return okResponse('<html><body><div class="list"></div></body></html>');
    }
    return okResponse(goodBody);
  });
  const sub = new RssSubscriber();
  const sched = new RssRefreshScheduler(fetcher, sub, 4);
  const sources = [
    makeSource({ sourceUrl: 'https://good.example.com/rss', sourceName: '好源' }),
    makeSource({ sourceUrl: 'https://boom.example.com/rss', sourceName: '抛异常' }),
    makeSource({ sourceUrl: 'https://e503.example.com/rss', sourceName: '非2xx' }),
    makeSource({ sourceUrl: 'https://empty.example.com/rss', sourceName: '空正文' }),
    makeSource({ sourceUrl: 'https://bad.example.com/rss', sourceName: '坏HTML', ruleArticles: '.item' }),
  ];
  for (const s of sources) {
    sub.subscribe(s);
  }
  const seen = [];
  const listener = {
    onRefreshStart(n) { seen.push('start:' + n); },
    onSourceStart(s) { seen.push('src-start:' + s.sourceName); },
    onSourceEnd(o) { seen.push('src-end:' + o.sourceName + ':' + (o.ok ? 'ok' : 'fail')); },
    onRefreshEnd(s) { seen.push('end:' + s.succeeded + '/' + s.failed); },
  };
  const summary = await sched.refreshAll(sources, null, listener);
  eq(throwOnce, true, '隔离：抛异常的源确实被调用过');
  eq(summary.total, 5, '隔离：5 个源参与');
  eq(summary.succeeded, 1, '隔离：只有好源成功');
  eq(summary.failed, 4, '隔离：4 个失败（异常 / 503 / 空正文 / 规则不匹配）');
  eq(summary.errorOf('https://boom.example.com/rss').indexOf('模拟网络炸了') > 0, true,
    '隔离：抛异常的源错误信息可读');
  eq(summary.errorOf('https://e503.example.com/rss'), 'HTTP 503', '隔离：非 2xx 记录状态码');
  eq(summary.errorOf('https://empty.example.com/rss').indexOf('列表解析失败') === 0, true,
    '隔离：200 但空正文 → 记解析失败（源坏了要看得见）');
  eq(summary.errorOf('https://bad.example.com/rss').indexOf('列表规则未匹配到条目') > 0, true,
    '隔离：规则匹配不到 → 记解析失败');
  eq(summary.errorOf('https://good.example.com/rss'), '', '隔离：成功源无错误');
  eq(summary.outcomes.length, 5, '隔离：每源都有 outcome');
  eq(summary.outcomes[0].sourceName, '好源', '隔离：outcome 顺序与入参一致');
  eq(summary.failedOutcomes().length, 4, '隔离：failedOutcomes 筛出 4 个');
  eq(summary.allOk(), false, '隔离：allOk = false');
  eq(summary.newArticles.length, 1, '隔离：成功源的文章仍被收集');
  eq(sub.articleCount('https://good.example.com/rss'), 1, '隔离：成功源文章进了订阅模型');
  eq(sched.getActiveCount(), 0, '隔离：结束后在跑数归零');
  eq(seen[0], 'start:5', '进度：onRefreshStart 收到 total');
  eq(seen[seen.length - 1], 'end:1/4', '进度：onRefreshEnd 收到成功/失败数');
  eq(seen.filter((s) => s.startsWith('src-start:')).length, 5, '进度：每源都有 onSourceStart');
  eq(seen.filter((s) => s.startsWith('src-end:')).length, 5, '进度：每源都有 onSourceEnd');

  // 失败之后调度器照常可用（信号量没漏）
  const again = await sched.refreshAll([sources[0]], null, null);
  eq(again.succeeded, 1, '隔离：失败一轮后仍能继续刷新');
  eq(again.added, 0, '隔离：第二次刷新同内容不重复入库');

  // 超时隔离
  const slowFetcher = new FakeFetcher(async (url, source) => {
    if (source.sourceName === '慢源') {
      await sleep(500);
    }
    return okResponse(goodBody);
  });
  const slowSched = new RssRefreshScheduler(slowFetcher, sub, 2);
  const opts = new RssRefreshOptions();
  opts.timeoutMs = 60;
  const slowSources = [
    makeSource({ sourceUrl: 'https://slow.example.com/rss', sourceName: '慢源' }),
    makeSource({ sourceUrl: 'https://fast.example.com/rss', sourceName: '快源' }),
  ];
  const slowSummary = await slowSched.refreshAll(slowSources, opts, null);
  eq(slowSummary.failed, 1, '超时：慢源记失败');
  eq(slowSummary.errorOf('https://slow.example.com/rss').indexOf('超时') > 0, true,
    '超时：错误信息说明超时');
  eq(slowSummary.succeeded, 1, '超时：快源不受影响');
  eq(slowSched.getActiveCount(), 0, '超时：在跑数仍归零（信号量已归还）');
}

/* ═══════════ 10. [8] 增量刷新时间边界 ═══════════ */

section('[8] 增量刷新：时间边界');

const T = Date.UTC(2025, 5, 5, 0, 0, 0, 0); // 水位基准时刻

function rssWithTimes(list) {
  // list: [{title, link, pubDate?}]
  return buildRss(list.map((x) => ({ title: x.title, link: x.link, pubDate: x.pubDate })));
}

async function incrementalCase() {
  const body = rssWithTimes([
    { title: '旧-1h', link: 'https://inc.example.com/a', pubDate: '2025-06-04T23:00:00Z' },
    { title: '边界=水位', link: 'https://inc.example.com/b', pubDate: '2025-06-05T00:00:00Z' },
    { title: '新+1h', link: 'https://inc.example.com/c', pubDate: '2025-06-05T01:00:00Z' },
    { title: '无时间', link: 'https://inc.example.com/d' },
  ]);
  const fetcher = new FakeFetcher(async () => okResponse(body));
  const sub = new RssSubscriber();
  const sched = new RssRefreshScheduler(fetcher, sub, 2);
  const source = makeSource({ sourceUrl: 'https://inc.example.com/rss', sourceName: '增量源' });
  sub.subscribe(source);
  sched.setLastRefreshTime(source.sourceUrl, T);
  eq(sched.getLastRefreshTime(source.sourceUrl), T, '增量：水位可注入');

  const opts = new RssRefreshOptions();
  const summary = await sched.refreshAll([source], opts, null);
  const outcome = summary.outcomes[0];
  eq(outcome.parsed, 4, '增量：解析出 4 条');
  eq(outcome.filtered, 2, '增量：旧 1 篇 + 等于水位 1 篇被过滤');
  eq(outcome.added, 2, '增量：只新增 2 篇（严格新于水位 + 时间未知）');
  eq(sub.articleCount(source.sourceUrl), 2, '增量：源内落 2 篇');
  eq(outcome.watermark, Date.UTC(2025, 5, 5, 1, 0, 0, 0), '增量：水位推进到最新一篇');
  eq(sched.getLastRefreshTime(source.sourceUrl), Date.UTC(2025, 5, 5, 1, 0, 0, 0),
    '增量：水位写回调度器');

  // 第二轮：全部都在水位之内（除了时间未知那篇）
  const second = await sched.refreshAll([source], opts, null);
  const o2 = second.outcomes[0];
  eq(o2.filtered, 3, '增量：第二轮过滤 3 篇（含原边界）');
  eq(o2.added, 0, '增量：第二轮无新增');
  eq(second.added, 0, '增量：summary 新增数为 0');

  // 关掉增量 → 全量过一遍，靠去重收口
  const fullOpts = new RssRefreshOptions();
  fullOpts.incremental = false;
  const third = await sched.refreshAll([source], fullOpts, null);
  eq(third.outcomes[0].filtered, 0, '增量：incremental=false 不过滤');
  eq(third.outcomes[0].added, 2, '增量：全量拉把前两轮漏掉的 2 篇补进来');
  eq(third.outcomes[0].updated + third.outcomes[0].added <= 4, true,
    '增量：全量拉的总处理量不超过条目数（去重收口）');

  // 水位不倒退
  sched.setLastRefreshTime(source.sourceUrl, T);
  await sched.refreshAll([source], fullOpts, null);
  eq(sched.getLastRefreshTime(source.sourceUrl) >= Date.UTC(2025, 5, 5, 1, 0, 0, 0), true,
    '增量：水位只前进不倒退');

  // 空列表：成功且水位不变
  const emptyFetcher = new FakeFetcher(async () => okResponse(
    '<?xml version="1.0"?><rss version="2.0"><channel></channel></rss>'));
  const emptySched = new RssRefreshScheduler(emptyFetcher, new RssSubscriber(), 1);
  emptySched.setLastRefreshTime('https://e.example.com/rss', T);
  const emptySummary = await emptySched.refreshAll(
    [makeSource({ sourceUrl: 'https://e.example.com/rss', sourceName: '空源' })], opts, null);
  eq(emptySummary.succeeded, 1, '增量：源没更新不算失败');
  eq(emptySummary.outcomes[0].added, 0, '增量：空列表新增 0');
  eq(emptySched.getLastRefreshTime('https://e.example.com/rss'), T, '增量：空列表不动水位');

  // maxItemsPerSource 截断
  const truncSched = new RssRefreshScheduler(new FakeFetcher(async () => okResponse(body)),
    new RssSubscriber(), 1);
  const truncOpts = new RssRefreshOptions();
  truncOpts.maxItemsPerSource = 1;
  truncOpts.incremental = false;
  const trunc = await truncSched.refreshAll(
    [makeSource({ sourceUrl: 'https://inc.example.com/rss', sourceName: '截断' })], truncOpts, null);
  eq(trunc.outcomes[0].added, 1, '增量：maxItemsPerSource 截断生效');

  // 单源刷新入口
  const singleSched = new RssRefreshScheduler(new FakeFetcher(async () => okResponse(body)),
    new RssSubscriber(), 1);
  const single = await singleSched.refreshSource(
    makeSource({ sourceUrl: 'https://inc.example.com/rss', sourceName: '单源' }), null, null);
  eq(single.ok, true, '增量：refreshSource 单源入口可用');
  eq(single.added, 4, '增量：无水位时 4 条全收');
}

/* ═══════════ 11. 入口 ═══════════ */

async function main() {
  await concurrencyCase();
  await failureIsolationCase();
  await incrementalCase();

  console.log(`\n═════ ${pass} 通过 / ${fail} 失败 ═════`);
  if (fail > 0) {
    console.log('失败项:');
    for (const f of failures) {
      console.log('  · ' + f);
    }
    process.exit(1);
  }
}

main().catch((e) => {
  console.error('测试运行崩溃:', e);
  process.exit(1);
});
