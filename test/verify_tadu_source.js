/**
 * 塔读书源端到端验证：搜索 → 详情 → 目录 → 正文，全用**我们自己的引擎**跑真实站点。
 *
 * 覆盖两种正文接口结构：
 *   · PC  www.tadu.com  → /getPartContentByCodeTable/...  返回 {status,data:{content}}
 *   · m   m.tadu.com    → /_book_part/<hash>             返回 {content}
 * 规则里用 `o.data ? o.data.content : o.content` 兼容两边。
 *
 * java.ajax 背后的 SyncHttp 用 curl 打桩成真同步网络（Node 里没有 native 同步 HTTP）。
 *
 * 用法：node test/verify_tadu_source.js [关键词]
 */
'use strict';
const { execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { loadEts, stub } = U;

const UA = 'Mozilla/5.0 (Linux; Android 12) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36';

let ajaxCalls = [];
let STUB_BODY = null;   // 非 null 时不真发请求，直接返回这个 body（夹具用）
stub('utils/SyncHttp.ets', {
  SyncHttp: {
    isTlsAvailable: () => true,
    request(opt) {
      ajaxCalls.push(opt.url);
      if (STUB_BODY !== null) {
        return { ok: true, text: STUB_BODY, code: 200, error: '' };
      }
      try {
        const text = execFileSync('curl',
          ['-sL', '-m', '20', '-A', UA, opt.url],
          { encoding: 'utf8', maxBuffer: 32 * 1024 * 1024 });
        return { ok: true, text: text, code: 200, error: '' };
      } catch (e) {
        return { ok: false, text: '', code: 0, error: String(e.message).slice(0, 80) };
      }
    },
    requestBytes() { return null; },
  },
});

const { AnalyzeRule } = loadEts('rule/engine/AnalyzeRule.ets');
const { AnalyzeUrl } = loadEts('rule/engine/AnalyzeUrl.ets');
const { SyncJsEvaluator } = loadEts('rule/js/JsEvaluatorAdapter.ets');

const SRC = JSON.parse(fs.readFileSync(path.join(__dirname, 'fixtures/tadu_source.json'), 'utf8'));
const KEYWORD = process.argv[2] || '斗破';

let pass = 0;
let fail = 0;
function ok(cond, label, extra) {
  if (cond) {
    pass++;
    console.log(`  ✓ ${label}${extra ? '  ' + extra : ''}`);
  } else {
    fail++;
    console.log(`  ✗ ${label}${extra ? '  ' + extra : ''}`);
  }
}
function short(s, n) {
  const t = String(s === undefined || s === null ? '' : s).replace(/\s+/g, ' ').trim();
  return t.length > n ? t.slice(0, n) + '…' : t;
}
function stripTags(s) {
  return String(s || '').replace(/<[^>]+>/g, '').replace(/&nbsp;/g, ' ').trim();
}

async function main() {
  console.log(`书源：${SRC.bookSourceName}  ${SRC.bookSourceUrl}`);
  console.log(`关键词：${KEYWORD}\n`);

  /* ① 搜索 */
  console.log('[1] 搜索');
  const searchUrl = SRC.searchUrl
    .replace('{{key}}', encodeURIComponent(KEYWORD))
    .replace('{{page}}', '1');
  const abs = new URL(searchUrl, SRC.bookSourceUrl).toString();
  const searchHtml = execFileSync('curl', ['-sL', '-m', '25', '-A', UA, abs],
    { encoding: 'utf8', maxBuffer: 32 * 1024 * 1024 });
  ok(searchHtml.length > 2000, '搜索页取到', `${searchHtml.length}B`);

  const ev = new SyncJsEvaluator(true);
  const sr = new AnalyzeRule(ev);
  sr.setContent(searchHtml, abs);
  const rs = SRC.ruleSearch;
  const books = sr.getElements(rs.bookList);
  ok(books.length > 0, 'bookList 命中', `${books.length} 条`);
  if (books.length === 0) {
    throw new Error('搜索结果为空，后续无法验证');
  }
  const row = sr.getStringList
    ? { name: sr.getString(rs.name), author: sr.getString(rs.author) }
    : {};
  const first = books[0];
  // 取第一本的字段（规则作用在列表首个元素上）
  const nameOf = (i) => {
    const r = new AnalyzeRule(ev);
    r.setContent(searchHtml, abs);
    const els = r.getElements(rs.bookList);
    return els[i];
  };
  const el = nameOf(0);
  const pick = (rule) => {
    const r = new AnalyzeRule(ev);
    r.setContent(el, abs);
    try {
      return r.getString(rule);
    } catch (e) {
      return '✗ ' + short(e.message, 40);
    }
  };
  const bName = pick(rs.name);
  const bAuthor = pick(rs.author);
  const bKind = pick(rs.kind);
  const bIntro = pick(rs.intro);
  const bUrl = pick(rs.bookUrl);
  const bCover = pick(rs.coverUrl);
  console.log(`   书名 ${short(bName, 30)} ｜ 作者 ${short(bAuthor, 20)} ｜ 分类 ${short(bKind, 16)}`);
  console.log(`   简介 ${short(bIntro, 40)}`);
  console.log(`   封面 ${short(bCover, 70)}`);
  ok(bName.length > 0 && bName.indexOf('✗') !== 0, '搜索-书名');
  ok(bAuthor.length > 0 && bAuthor.indexOf('✗') !== 0, '搜索-作者');
  ok(bUrl.indexOf('/book/') >= 0, '搜索-bookUrl', short(bUrl, 40));
  ok(bCover.indexOf('http') === 0, '搜索-封面');

  /* ② 详情 */
  console.log('\n[2] 详情页');
  const bookUrl = new URL(bUrl, abs).toString();
  const bookHtml = execFileSync('curl', ['-sL', '-m', '25', '-A', UA, bookUrl],
    { encoding: 'utf8', maxBuffer: 32 * 1024 * 1024 });
  ok(bookHtml.length > 2000, '详情页取到', `${bookHtml.length}B`);
  const bi = SRC.ruleBookInfo;
  const ir = new AnalyzeRule(ev);
  ir.setContent(bookHtml, bookUrl);
  const info = {};
  for (const f of ['name', 'author', 'kind', 'intro', 'coverUrl']) {
    if (!bi[f]) {
      continue;
    }
    try {
      info[f] = ir.getString(bi[f]);
    } catch (e) {
      info[f] = '✗ ' + short(e.message, 40);
    }
  }
  console.log(`   书名 ${short(info.name, 30)} ｜ 作者 ${short(info.author, 20)} ｜ 分类 ${short(info.kind, 16)}`);
  console.log(`   简介 ${short(info.intro, 60)}`);
  console.log(`   封面 ${short(info.coverUrl, 70)}`);
  ok(info.name && info.name.indexOf('✗') !== 0, '详情-书名');
  ok(info.author && info.author.indexOf('✗') !== 0, '详情-作者');
  ok(info.intro && info.intro.length > 5, '详情-简介');
  ok(info.coverUrl && info.coverUrl.indexOf('http') === 0, '详情-封面');

  /* ③ 目录（走 ruleBookInfo.tocUrl；m 版目录不在详情页里） */
  console.log('\n[3] 目录');
  const rt = SRC.ruleToc;
  let tocUrl = bookUrl;
  if (bi.tocUrl) {
    try {
      const t = ir.getString(bi.tocUrl);
      if (t && t.indexOf('http') === 0) {
        tocUrl = t;
      }
    } catch (e) {
      console.log('   tocUrl 求值失败：' + short(e.message, 50));
    }
  }
  console.log(`   目录地址 ${short(tocUrl, 70)}`);
  ok(tocUrl.indexOf('/book/catalog/') >= 0, 'tocUrl 指向目录页');
  const tocHtml = tocUrl === bookUrl ? bookHtml
    : execFileSync('curl', ['-sL', '-m', '25', '-A', UA, tocUrl],
      { encoding: 'utf8', maxBuffer: 32 * 1024 * 1024 });
  ok(tocHtml.length > 2000, '目录页取到', `${tocHtml.length}B`);
  const tr = new AnalyzeRule(ev);
  tr.setContent(tocHtml, tocUrl);
  const els = tr.getElements(rt.chapterList);
  ok(els.length > 0, 'chapterList 命中', `${els.length} 章`);
  if (els.length === 0) {
    throw new Error('目录为空，后续无法验证');
  }
  // chapterName / chapterUrl 要**对每个章节元素**求值（真实阅读器就是这么做的），
  // 直接对整页 getStringList 会把页面上别的 <p> / <a> 也算进来。
  const inner = new AnalyzeRule(ev);
  const chapters = [];
  for (const el of els) {
    inner.setContent(el, tocUrl);
    let n = '';
    let u = '';
    try {
      n = inner.getString(rt.chapterName);
      u = inner.getString(rt.chapterUrl);
    } catch (e) {
      n = '';
      u = '';
    }
    chapters.push({ name: n, url: u });
  }
  const readable = chapters.filter((c) => c.name.trim().length > 0 && c.url.indexOf('/book/') >= 0);
  ok(readable.length > 0, '可读章节（有名有地址）', `${readable.length}/${chapters.length}`);
  console.log(`   首章 ${short(readable[0].name, 30)} → ${short(readable[0].url, 45)}`);
  console.log(`   末章 ${short(readable[readable.length - 1].name, 30)}`);
  const names = readable.map((c) => c.name);
  const urls = readable.map((c) => c.url);

  /* ④ 正文 */
  console.log('\n[4] 正文');
  const chapterUrl = new URL(urls[0], tocUrl).toString();
  const chHtml = execFileSync('curl', ['-sL', '-m', '25', '-A', UA, chapterUrl],
    { encoding: 'utf8', maxBuffer: 32 * 1024 * 1024 });
  ok(chHtml.length > 2000, '章节页取到', `${chHtml.length}B`);
  ajaxCalls = [];
  const cr = new AnalyzeRule(ev);
  cr.setContent(chHtml, chapterUrl);
  let content = '';
  let err = '';
  try {
    content = cr.getString(SRC.ruleContent.content);
  } catch (e) {
    err = String(e && e.message || e).slice(0, 140);
  }
  if (err) {
    console.log(`   ✗ 抛错 ${err}`);
  }
  ok(ajaxCalls.length === 1, 'java.ajax 发起了二次请求',
    ajaxCalls[0] ? short(ajaxCalls[0], 60) : '(无)');
  const text = stripTags(content);
  console.log(`   原始 ${content.length} 字符 → 去标签 ${text.length} 字`);
  console.log(`   开头 ${short(text, 70)}`);
  ok(text.length > 500, '正文长度够', `${text.length} 字`);
  ok(content.indexOf('"content"') < 0, '正文里没有残留 JSON 壳');

  /* ⑤ 规则对 PC 版接口结构 {status,data:{content}} 的兼容（夹具，不依赖 PC 站点）
        PC 站点详情/章节页实测 10 次只成功 3 次（随机 302 回首页），
        所以这里让 java.ajax 桩返回 PC 结构，只验证兼容分支本身是对的。 */
  console.log('\n[5] 规则对 PC 接口结构 {data:{content}} 的兼容（夹具）');
  {
    const pcJson = JSON.stringify({
      status: 200, msg: '成功', redirectUrl: null,
      data: { content: '<p>PC 结构正文第一段。</p><p>第二段。</p>' },
    });
    const saved = STUB_BODY;
    STUB_BODY = pcJson;
    try {
      const cr2 = new AnalyzeRule(ev);
      cr2.setContent(chHtml, chapterUrl);
      const out2 = cr2.getString(SRC.ruleContent.content);
      const t2 = stripTags(out2);
      console.log(`   桩返回 PC 结构 → 取到 ${t2.length} 字：${short(t2, 40)}`);
      ok(t2.indexOf('PC 结构正文第一段') >= 0, 'data.content 分支生效');
      ok(out2.indexOf('"data"') < 0, '没有把 JSON 壳当正文');
    } finally {
      STUB_BODY = saved;
    }
  }

  console.log(`\n═════ ${pass} 通过 / ${fail} 失败 ═════`);
  process.exit(fail === 0 ? 0 : 1);
}

main().catch((e) => {
  console.error('验证中断：', e.message);
  process.exit(1);
});
