/**
 * 深度解析对比：对「已验证可用」的书源，走完整链路
 *
 *   搜索页 → 详情页(ruleBookInfo) → 目录(ruleToc) → 正文(ruleContent)
 *
 * 只有四段都真取到内容，才算这个源「端到端可用」。这比只验搜索页有说服力得多：
 * 详情页要处理 init(@put)、封面相对地址、简介正则清理；
 * 目录要处理元素列表 + 分页；正文要处理 @html / ## 替换 / <js> 清洗。
 *
 * 用法：node test/rule_live_deep_parse.js /tmp/srccorpus/live_sources.json [最多几个源]
 */
'use strict';
const fs = require('fs');
const U = require('./rule_test_util');
const { loadEts } = U;

const { AnalyzeRule } = loadEts('rule/engine/AnalyzeRule.ets');
const { AnalyzeUrl } = loadEts('rule/engine/AnalyzeUrl.ets');
const { SyncJsEvaluator } = loadEts('rule/js/JsEvaluatorAdapter.ets');

const UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
  + '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

function decodeBody(buf, charset) {
  try {
    return new TextDecoder((charset || 'utf-8').toLowerCase()).decode(buf);
  } catch (e) {
    return new TextDecoder('utf-8').decode(buf);
  }
}

async function get(url, opts) {
  const o = opts || {};
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 15000);
  try {
    const res = await fetch(url, {
      method: o.method || 'GET',
      redirect: 'follow',
      signal: ctrl.signal,
      headers: Object.assign({ 'User-Agent': UA }, o.headers || {}),
      body: o.body || undefined,
    });
    const buf = Buffer.from(await res.arrayBuffer());
    return { ok: res.ok, status: res.status, len: buf.length,
      text: decodeBody(buf, o.charset), finalUrl: res.url };
  } catch (e) {
    return { ok: false, status: 0, len: 0, text: '', err: String(e && e.message).slice(0, 60) };
  } finally {
    clearTimeout(timer);
  }
}

function abs(base, rel) {
  try {
    return new URL(rel, base).toString();
  } catch (e) {
    return rel;
  }
}

function short(s, n) {
  const t = String(s === undefined || s === null ? '' : s).replace(/\s+/g, ' ').trim();
  return t.length > n ? t.slice(0, n) + '…' : t;
}

async function deepParse(entry, corpusByName) {
  const src = corpusByName.get(entry.name);
  const out = { name: entry.name, stages: {} };
  if (!src) {
    out.stages.search = { ok: false, detail: '语料里找不到该源' };
    return out;
  }
  const ev = new SyncJsEvaluator(false);

  /* ① 搜索页 → 第一本书的 bookUrl */
  const searchRow = (entry.rows || [])[0] || {};
  let bookUrl = String(searchRow.bookUrl || '');
  if (bookUrl.length === 0) {
    out.stages.search = { ok: false, detail: '搜索结果里 bookUrl 为空' };
    return out;
  }
  bookUrl = abs(entry.request.url, bookUrl);
  out.stages.search = { ok: true, detail: short(searchRow.name, 40) };

  /* ② 详情页 */
  const bookPage = await get(bookUrl);
  if (!bookPage.ok || bookPage.len < 300) {
    out.stages.info = { ok: false, detail: `详情页 ${bookPage.status}/${bookPage.len}B` };
    return out;
  }
  const bi = src.ruleBookInfo || {};
  const infoRule = new AnalyzeRule(ev);
  infoRule.setContent(bookPage.text, bookPage.finalUrl || bookUrl);
  // init 里通常是 @put 块，跑一遍把变量写进去
  if (typeof bi.init === 'string' && bi.init.trim().length > 0) {
    try {
      infoRule.getString(bi.init);
    } catch (e) {
      // init 失败不致命，继续试字段
    }
  }
  const info = {};
  for (const f of ['name', 'author', 'kind', 'intro', 'lastChapter', 'coverUrl', 'tocUrl']) {
    if (typeof bi[f] !== 'string' || bi[f].length === 0) {
      continue;
    }
    try {
      const v = infoRule.getString(bi[f]);
      if (v && String(v).trim().length > 0) {
        info[f] = short(v, 60);
      }
    } catch (e) {
      info[f] = '✗ ' + short(e.message, 30);
    }
  }
  out.stages.info = { ok: Object.keys(info).length > 0, fields: info };

  /* ③ 目录 */
  let tocUrl = info.tocUrl ? abs(bookPage.finalUrl || bookUrl, String(info.tocUrl).replace(/…$/, '')) : bookUrl;
  if (!/^[a-z]+:\/\//i.test(tocUrl)) {
    tocUrl = bookUrl;
  }
  const tocPage = tocUrl === (bookPage.finalUrl || bookUrl)
    ? bookPage : await get(tocUrl);
  if (!tocPage.ok || tocPage.len < 200) {
    out.stages.toc = { ok: false, detail: `目录页 ${tocPage.status}/${tocPage.len}B` };
    return out;
  }
  const rt = src.ruleToc || {};
  const tocRule = new AnalyzeRule(ev);
  tocRule.setContent(tocPage.text, tocPage.finalUrl || tocUrl);
  if (typeof rt.init === 'string' && rt.init.trim().length > 0) {
    try {
      tocRule.getString(rt.init);
    } catch (e) {
      // 同上
    }
  }
  let chapters = [];
  try {
    const list = tocRule.getElements(rt.chapterList);
    const inner = new AnalyzeRule(ev);
    for (const el of list.slice(0, 3)) {
      inner.setContent(el, tocPage.finalUrl || tocUrl);
      chapters.push({
        name: short(inner.getString(rt.chapterName), 30),
        url: abs(tocPage.finalUrl || tocUrl, inner.getString(rt.chapterUrl)),
      });
    }
    out.stages.toc = { ok: chapters.length > 0, count: list.length, chapters };
  } catch (e) {
    out.stages.toc = { ok: false, detail: 'chapterList: ' + short(e.message, 40) };
    return out;
  }
  // 真实阅读器的做法：跳过「名字为空 / 没有地址」的条目（目录里常有分组标题、
  // 最新章节重复链接之类），取第一个可读的章节。
  const firstReadable = chapters.find((c) => c && c.url && String(c.name).trim().length > 0)
    || chapters.find((c) => c && c.url);
  if (!firstReadable) {
    out.stages.content = { ok: false, detail: '目录里没有可读章节' };
    return out;
  }

  /* ④ 正文 */
  const chPage = await get(firstReadable.url);
  if (!chPage.ok || chPage.len < 200) {
    out.stages.content = { ok: false, detail: `正文页 ${chPage.status}/${chPage.len}B` };
    return out;
  }
  const rc = src.ruleContent || {};
  const cRule = new AnalyzeRule(ev);
  cRule.setContent(chPage.text, chPage.finalUrl || firstReadable.url);
  if (typeof rc.init === 'string' && rc.init.trim().length > 0) {
    try {
      cRule.getString(rc.init);
    } catch (e) {
      // 同上
    }
  }
  try {
    const text = cRule.getString(rc.content);
    const clean = String(text || '').replace(/<[^>]+>/g, '').replace(/\s+/g, ' ').trim();
    out.stages.content = {
      ok: clean.length > 80,
      chars: clean.length,
      preview: short(clean, 80),
    };
  } catch (e) {
    out.stages.content = { ok: false, detail: 'content: ' + short(e.message, 40) };
  }
  return out;
}

async function main() {
  const liveFile = process.argv[2] || '/tmp/srccorpus/live_sources.json';
  const limit = Number(process.argv[3] || 8);
  const live = JSON.parse(fs.readFileSync(liveFile, 'utf8'));
  // 语料按书名索引（live_sources.json 里只存了 name）
  const corpus = JSON.parse(fs.readFileSync('/tmp/srccorpus/aoao_b778fe6b.json', 'utf8'));
  const byName = new Map();
  for (const s of corpus) {
    if (!byName.has(s.bookSourceName)) {
      byName.set(s.bookSourceName, s);
    }
  }
  const picked = live.slice(0, limit);
  console.log(`可用源 ${live.length} 个，深度验证前 ${picked.length} 个\n`);
  const summary = { full: 0, info: 0, toc: 0, content: 0, total: picked.length };
  for (const entry of picked) {
    const r = await deepParse(entry, byName);
    const s = r.stages;
    const flags = ['search', 'info', 'toc', 'content']
      .map((k) => (s[k] && s[k].ok ? '✓' : '✗')).join('');
    console.log(`${flags}  ${r.name}`);
    if (s.info && s.info.fields) {
      console.log('      详情: ' + JSON.stringify(s.info.fields).slice(0, 150));
    }
    if (s.toc && s.toc.chapters && s.toc.chapters.length > 0) {
      console.log(`      目录: ${s.toc.count} 章，首章「${s.toc.chapters[0].name}」`);
    } else if (s.toc && s.toc.detail) {
      console.log('      目录✗ ' + s.toc.detail);
    }
    if (s.content && s.content.ok) {
      console.log(`      正文: ${s.content.chars} 字「${s.content.preview}」`);
      summary.content++;
    } else if (s.content && s.content.detail) {
      console.log('      正文✗ ' + s.content.detail);
    }
    if (s.info && s.info.ok) {
      summary.info++;
    }
    if (s.toc && s.toc.ok) {
      summary.toc++;
    }
    if (s.search && s.search.ok && s.info && s.info.ok && s.toc && s.toc.ok
      && s.content && s.content.ok) {
      summary.full++;
    }
    console.log('');
  }
  console.log('═'.repeat(66));
  console.log(`四段全通 ${summary.full} / 搜索 ${summary.total} ｜ 详情 ${summary.info} ｜ 目录 ${summary.toc} ｜ 正文 ${summary.content}`);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
