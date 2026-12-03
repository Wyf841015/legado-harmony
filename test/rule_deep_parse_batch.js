/**
 * 全量深度解析（批量版）：对可用源清单里的**每一个**源，走
 *   搜索 → 详情页 → 目录 → 正文
 * 并把「断在哪一段、为什么断」逐条记下来，产出明细表。
 *
 * 与 rule_live_deep_parse.js 的区别：
 *   · 并发（默认 10）+ 每 20 个源增量落盘 → 跑挂了也不丢结果
 *   · 失败原因分类（站点侧 / 规则不匹配 / 引擎侧）
 *   · 结果写 JSON，供后续用 Python 聚合出明细表
 *
 * 用法：node test/rule_deep_parse_batch.js <live_sources.json> [并发] [输出json]
 */
'use strict';
const fs = require('fs');
const U = require('./rule_test_util');
const { loadEts } = U;

const { AnalyzeRule } = loadEts('rule/engine/AnalyzeRule.ets');
const { SyncJsEvaluator } = loadEts('rule/js/JsEvaluatorAdapter.ets');

const UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
  + '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

const liveFile = process.argv[2] || '/tmp/srccorpus/live_sources.json';
const CONCURRENCY = Number(process.argv[3] || 10);
const OUT = process.argv[4] || '/tmp/srccorpus/deep_parse_all.json';
const CORPUS = '/tmp/srccorpus/aoao_b778fe6b.json';

const started = Date.now();

function decodeBody(buf, charset) {
  try {
    return new TextDecoder((charset || 'utf-8').toLowerCase()).decode(buf);
  } catch (e) {
    return new TextDecoder('utf-8').decode(buf);
  }
}

async function get(url, timeoutMs) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), timeoutMs || 14000);
  try {
    const res = await fetch(url, {
      method: 'GET',
      redirect: 'follow',
      signal: ctrl.signal,
      headers: { 'User-Agent': UA, 'Accept': '*/*' },
    });
    const buf = Buffer.from(await res.arrayBuffer());
    return { ok: res.ok, status: res.status, len: buf.length,
      text: decodeBody(buf), finalUrl: res.url };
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

function clean(s) {
  return String(s === undefined || s === null ? '' : s).replace(/<[^>]+>/g, '').replace(/\s+/g, ' ').trim();
}

/** 单个源：详情 → 目录 → 正文 */
async function deepOne(entry, src) {
  const ev = new SyncJsEvaluator(false);
  const out = { name: entry.name, host: '', stages: {}, failAt: null, reason: '', fields: {} };

  const bookUrl = String(((entry.rows || [])[0] || {}).bookUrl || '');
  if (bookUrl.length === 0) {
    out.failAt = 'search';
    out.reason = '搜索结果无 bookUrl';
    return out;
  }
  const absBook = abs(entry.request.url, bookUrl);
  out.bookUrl = absBook;
  try {
    out.host = new URL(absBook).host;
  } catch (e) {
    out.host = '';
  }

  /* ① 详情页 */
  const page = await get(absBook);
  if (!page.ok || page.len < 300) {
    out.failAt = 'info';
    out.reason = `详情页不可用 ${page.status}/${page.len}B${page.err ? ' ' + page.err : ''}`;
    out.stages.info = { ok: false, http: page.status, len: page.len };
    return out;
  }
  const bi = src.ruleBookInfo || {};
  const rule = new AnalyzeRule(ev);
  rule.setContent(page.text, page.finalUrl || absBook);
  if (typeof bi.init === 'string' && bi.init.trim().length > 0) {
    try {
      rule.getString(bi.init);
    } catch (e) {
      // init 失败不致命
    }
  }
  const info = {};
  for (const f of ['name', 'author', 'kind', 'intro', 'lastChapter', 'coverUrl', 'tocUrl']) {
    if (typeof bi[f] !== 'string' || bi[f].length === 0) {
      continue;
    }
    try {
      const v = clean(rule.getString(bi[f]));
      if (v.length > 0) {
        info[f] = v.length > 70 ? v.slice(0, 70) + '…' : v;
      }
    } catch (e) {
      info[f] = '✗';
    }
  }
  out.fields = info;
  const infoRuleCount = ['name', 'author', 'kind', 'intro', 'lastChapter', 'coverUrl', 'tocUrl']
    .filter((f) => typeof bi[f] === 'string' && bi[f].length > 0).length;
  out.stages.info = { ok: true, got: Object.keys(info), ruleCount: infoRuleCount };
  if (infoRuleCount === 0) {
    // 书源根本没写详情规则 → 不是失败，阅读器会直接用搜索页的数据
    out.stages.info.skipped = true;
    out.stages.info.note = '无详情规则（跳过）';
  } else if (Object.keys(info).length === 0) {
    out.failAt = 'info';
    out.reason = '详情页可读但字段全空（规则与站点不匹配）';
    return out;
  }

  /* ② 目录 */
  let tocUrl = bookUrl === '' ? absBook : absBook;
  if (info.tocUrl && /^https?:\/\//i.test(String(info.tocUrl).replace(/…$/, ''))) {
    tocUrl = String(info.tocUrl).replace(/…$/, '');
  }
  const tocPage = tocUrl === (page.finalUrl || absBook) ? page : await get(tocUrl);
  if (!tocPage.ok || tocPage.len < 200) {
    out.failAt = 'toc';
    out.reason = `目录页不可用 ${tocPage.status}/${tocPage.len}B`;
    out.stages.toc = { ok: false, http: tocPage.status, len: tocPage.len };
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
  let list = [];
  try {
    list = tocRule.getElements(rt.chapterList) || [];
  } catch (e) {
    out.failAt = 'toc';
    out.reason = 'chapterList 求值抛错：' + String(e.message).slice(0, 50);
    out.stages.toc = { ok: false, thrown: true };
    return out;
  }
  const chapters = [];
  const inner = new AnalyzeRule(ev);
  for (const el of list.slice(0, 5)) {
    inner.setContent(el, tocPage.finalUrl || tocUrl);
    let nm = '';
    let uu = '';
    try {
      nm = clean(inner.getString(rt.chapterName));
      uu = String(inner.getString(rt.chapterUrl) || '').trim();
    } catch (e) {
      // 单条失败忽略
    }
    chapters.push({ name: nm, url: uu.length > 0 ? abs(tocPage.finalUrl || tocUrl, uu) : '' });
  }
  out.stages.toc = { ok: list.length > 0, count: list.length, sample: chapters.slice(0, 2) };
  if (list.length === 0) {
    out.failAt = 'toc';
    out.reason = 'chapterList 命中 0 个元素（规则与站点不匹配）';
    return out;
  }
  const readable = chapters.find((c) => c.url && c.name.length > 0) || chapters.find((c) => c.url);
  if (!readable) {
    out.failAt = 'toc';
    out.reason = '目录有元素但取不到章节地址';
    return out;
  }
  if (chapters.every((c) => c.name.length === 0)) {
    out.stages.toc.namesEmpty = true;
  }

  /* ③ 正文 */
  const chPage = await get(readable.url);
  if (!chPage.ok || chPage.len < 200) {
    out.failAt = 'content';
    out.reason = `正文页不可用 ${chPage.status}/${chPage.len}B`;
    out.stages.content = { ok: false, http: chPage.status, len: chPage.len };
    return out;
  }
  const rc = src.ruleContent || {};
  const cRule = new AnalyzeRule(ev);
  cRule.setContent(chPage.text, chPage.finalUrl || readable.url);
  if (typeof rc.init === 'string' && rc.init.trim().length > 0) {
    try {
      cRule.getString(rc.init);
    } catch (e) {
      // 同上
    }
  }
  let text = '';
  try {
    text = clean(cRule.getString(rc.content));
  } catch (e) {
    out.failAt = 'content';
    out.reason = 'content 求值抛错：' + String(e.message).slice(0, 50);
    out.stages.content = { ok: false, thrown: true };
    return out;
  }
  out.stages.content = { ok: text.length > 80, chars: text.length,
    preview: text.length > 60 ? text.slice(0, 60) + '…' : text };
  if (text.length <= 80) {
    out.failAt = 'content';
    out.reason = `正文过短（${text.length} 字）`;
  }
  return out;
}

async function pool(items, worker, concurrency, onProgress) {
  const out = new Array(items.length);
  let idx = 0;
  let done = 0;
  await Promise.all(Array.from({ length: concurrency }, async () => {
    while (true) {
      const i = idx++;
      if (i >= items.length) {
        return;
      }
      try {
        out[i] = await worker(items[i], i);
      } catch (e) {
        out[i] = { name: items[i].name, failAt: 'exception',
          reason: String(e && e.message).slice(0, 70) };
      }
      done++;
      if (onProgress) {
        onProgress(done, items.length, out);
      }
    }
  }));
  return out;
}

async function main() {
  const live = JSON.parse(fs.readFileSync(liveFile, 'utf8'));
  const corpus = JSON.parse(fs.readFileSync(CORPUS, 'utf8'));
  const byName = new Map();
  for (const s of corpus) {
    if (!byName.has(s.bookSourceName)) {
      byName.set(s.bookSourceName, s);
    }
  }
  const items = [];
  const missing = [];
  for (const e of live) {
    const src = byName.get(e.name);
    if (!src) {
      missing.push(e.name);
      continue;
    }
    items.push({ entry: e, src });
  }
  console.log(`可用源 ${live.length} 个，语料匹配到 ${items.length} 个，缺 ${missing.length} 个`);
  console.log(`并发 ${CONCURRENCY}，输出 ${OUT}\n`);

  const results = await pool(items, (it) => deepOne(it.entry, it.src), CONCURRENCY,
    (done, total, acc) => {
      if (done % 20 === 0 || done === total) {
        const el = Math.round((Date.now() - started) / 1000);
        const finished = acc.filter((x) => x && x.failAt === null).length;
        console.log(`  … ${done}/${total}  四段全通 ${finished}  (${el}s)`);
        try {
          fs.writeFileSync(OUT, JSON.stringify(acc.filter((x) => x !== undefined), null, 1), 'utf8');
        } catch (e) {
          // 落盘失败不影响继续
        }
      }
    });

  const ok = results.filter((r) => r && r.failAt === null).length;
  const byStage = {};
  for (const r of results) {
    const k = (r && r.failAt) || 'ok';
    byStage[k] = (byStage[k] || 0) + 1;
  }
  fs.writeFileSync(OUT, JSON.stringify(results, null, 1), 'utf8');
  console.log('\n' + '═'.repeat(70));
  console.log(`全量 ${results.length} 个源：四段全通 ${ok}（${(ok / results.length * 100).toFixed(1)}%）`);
  console.log('按断点分类：' + JSON.stringify(byStage));
  console.log(`耗时 ${Math.round((Date.now() - started) / 1000)}s → ${OUT}`);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
