/**
 * 书源存活探测：从一大批书源里筛出「**现在还能用**」的，产出有效源清单。
 *
 * 为什么要它：公共合集（如 legado.aoaostar.com 的 3907 源快照）里大量源已失效
 * （域名迁移、403 反爬、接口改版、Cloudflare 挑战）。直接拿它做「活体解析成功率」
 * 统计毫无意义 —— 分母里混着一堆死站。所以先筛活，再对比。
 *
 * 两级筛选：
 *   ① **host 级**：同一域名的源共享一次探测结果（GET 首页，看状态码 + 长度），
 *      去重后请求数能砍掉一大半。
 *   ② **源级**：host 活着才用真实关键词跑一次搜索，走我们自己的
 *      AnalyzeUrl（method/charset/body/headers 全按书源来）+ AnalyzeRule.getElements(bookList)，
 *      **至少取到 1 条带书名**才算「已验证可用」。
 *
 * 用法：
 *   node test/rule_source_liveness.js <语料.json> [关键词] [并发] [最长分钟]
 * 产物：
 *   /tmp/srccorpus/live_sources.json   —— 已验证可用的源（含解析出的样例记录）
 *   /tmp/srccorpus/liveness_report.json —— 全量分类结果 + 统计
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { loadEts } = U;

const { AnalyzeUrl } = loadEts('rule/engine/AnalyzeUrl.ets');
const { AnalyzeRule } = loadEts('rule/engine/AnalyzeRule.ets');
const { SyncJsEvaluator } = loadEts('rule/js/JsEvaluatorAdapter.ets');

const UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
  + '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

const corpus = process.argv[2];
const KEYWORD = process.argv[3] || '剑来';
const CONCURRENCY = Number(process.argv[4] || 20);
const MAX_MINUTES = Number(process.argv[5] || 25);
const OUT_LIVE = '/tmp/srccorpus/live_sources.json';
const OUT_REPORT = '/tmp/srccorpus/liveness_report.json';

const started = Date.now();
const deadline = started + MAX_MINUTES * 60 * 1000;

/* ───────────────────────── 工具 ───────────────────────── */

function hostOf(url) {
  const m = /^[a-z]+:\/\/([^/?#]+)/i.exec(url || '');
  return m === null ? '' : m[1].toLowerCase();
}

function absUrl(base, rel) {
  try {
    return new URL(rel, base).toString();
  } catch (e) {
    return rel;
  }
}

/** 按 charset 解码响应体（Node 自带 full ICU，支持 gbk/gb2312 解码） */
function decodeBody(buf, charset) {
  const cs = (charset || 'utf-8').trim().toLowerCase();
  try {
    return new TextDecoder(cs).decode(buf);
  } catch (e) {
    return new TextDecoder('utf-8').decode(buf);
  }
}

/** 一次 HTTP 请求；返回 {ok, status, text, len, err} */
async function httpGet(url, opts) {
  const o = opts || {};
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), o.timeoutMs || 12000);
  try {
    const headers = Object.assign({ 'User-Agent': UA, 'Accept': '*/*' }, o.headers || {});
    const init = { method: o.method || 'GET', redirect: 'follow', signal: ctrl.signal, headers };
    if (o.body !== undefined && o.body !== null && o.body !== '') {
      init.body = o.body;
      headers['Content-Type'] = headers['Content-Type']
        || 'application/x-www-form-urlencoded; charset=UTF-8';
    }
    const res = await fetch(url, init);
    const buf = Buffer.from(await res.arrayBuffer());
    return {
      ok: res.ok,
      status: res.status,
      len: buf.length,
      text: decodeBody(buf, o.charset),
      finalUrl: res.url,
    };
  } catch (e) {
    return { ok: false, status: 0, len: 0, text: '', err: String(e && e.message).slice(0, 80) };
  } finally {
    clearTimeout(timer);
  }
}

/** 简单并发池 */
async function pool(items, worker, concurrency) {
  const out = new Array(items.length);
  let idx = 0;
  let done = 0;
  const runners = [];
  for (let w = 0; w < concurrency; w++) {
    runners.push((async () => {
      while (true) {
        const i = idx++;
        if (i >= items.length) {
          return;
        }
        if (Date.now() > deadline) {
          out[i] = { skipped: 'deadline' };
          continue;
        }
        try {
          out[i] = await worker(items[i], i);
        } catch (e) {
          out[i] = { error: String(e && e.message).slice(0, 80) };
        }
        done++;
        if (done % 100 === 0) {
          const el = Math.round((Date.now() - started) / 1000);
          console.log(`  … ${done}/${items.length}  (${el}s)`);
        }
      }
    })());
  }
  await Promise.all(runners);
  return out;
}

/* ───────────────────── ① host 级探测 ───────────────────── */

function baseUrlOf(src) {
  const raw = String(src.bookSourceUrl || '').trim();
  if (raw.length === 0) {
    return '';
  }
  if (/^[a-z]+:\/\//i.test(raw)) {
    return raw;
  }
  return 'http://' + raw;
}

async function probeHost(host) {
  // 先 https 再 http：书源里 http 居多，但很多站已强制 https
  const tries = [`https://${host}/`, `http://${host}/`];
  for (const url of tries) {
    const r = await httpGet(url, { timeoutMs: 9000 });
    if (r.status > 0 && r.status < 500) {
      return { host, alive: r.len > 500, status: r.status, len: r.len, url, finalUrl: r.finalUrl };
    }
    if (r.status >= 500) {
      return { host, alive: false, status: r.status, len: r.len, url, note: 'server error' };
    }
  }
  return { host, alive: false, status: 0, len: 0, note: 'connect failed' };
}

/* ───────────────────── ② 源级搜索验证 ───────────────────── */

function buildSearchRequest(src) {
  const srch = String(src.searchUrl || '').trim();
  if (srch.length === 0 || srch === '-' || srch === '#') {
    return { skip: 'no searchUrl' };
  }
  const evaluator = new SyncJsEvaluator(false);
  const base = baseUrlOf(src);
  let u;
  try {
    u = new AnalyzeUrl(srch, { baseUrl: base, key: KEYWORD, page: 1, jsEvaluator: evaluator });
    u.parse();
  } catch (e) {
    return { skip: 'AnalyzeUrl: ' + String(e && e.message).slice(0, 60) };
  }
  let url = u.method === 'POST' ? u.urlNoQuery : u.getRequestUrl();
  if (!/^[a-z]+:\/\//i.test(url)) {
    url = absUrl(base, url);
  }
  if (!/^[a-z]+:\/\//i.test(url)) {
    return { skip: 'bad url: ' + String(url).slice(0, 40) };
  }
  const headers = {};
  if (u.headers) {
    try {
      u.headers.forEach((v, k) => {
        headers[k] = v;
      });
    } catch (e) {
      // 忽略
    }
  }
  return {
    url,
    method: u.method,
    body: u.method === 'POST' ? (u.encodedForm || u.body) : '',
    charset: u.charset,
    headers,
  };
}

async function verifySource(src, req) {
  const r = await httpGet(req.url, {
    method: req.method,
    body: req.body,
    charset: req.charset,
    headers: req.headers,
    timeoutMs: 14000,
  });
  if (!r.ok || r.len < 300) {
    return { verdict: 'search-failed', detail: `${r.status}/${r.len}B${r.err ? ' ' + r.err : ''}` };
  }
  const evaluator = new SyncJsEvaluator(false);
  const analyzer = new AnalyzeRule(evaluator);
  analyzer.setContent(r.text, r.finalUrl || req.url);
  const rs = src.ruleSearch || {};
  let elements;
  try {
    elements = analyzer.getElements(rs.bookList);
  } catch (e) {
    return { verdict: 'rule-error', detail: 'bookList: ' + String(e.message).slice(0, 60) };
  }
  if (!elements || elements.length === 0) {
    return { verdict: 'no-match', detail: `page ${r.len}B, bookList 0 元素` };
  }
  const inner = new AnalyzeRule(evaluator);
  const rows = [];
  for (const el of elements.slice(0, 3)) {
    inner.setContent(el, r.finalUrl || req.url);
    const row = {};
    for (const f of ['name', 'author', 'bookUrl']) {
      if (typeof rs[f] !== 'string' || rs[f].length === 0) {
        continue;
      }
      try {
        row[f] = inner.getString(rs[f]);
      } catch (e) {
        row[f] = '✗';
      }
    }
    rows.push(row);
  }
  const named = rows.filter((x) => x.name && String(x.name).trim().length > 0);
  if (named.length === 0) {
    return { verdict: 'no-name', detail: `${elements.length} 元素但书名全空`, rows };
  }
  return { verdict: 'ok', count: elements.length, rows, pageLen: r.len };
}

/* ───────────────────────── 主流程 ───────────────────────── */

async function main() {
  const data = JSON.parse(fs.readFileSync(corpus, 'utf8'));
  const list = Array.isArray(data) ? data : data.bookSources;
  console.log(`语料 ${list.length} 个源，关键词「${KEYWORD}」，并发 ${CONCURRENCY}，上限 ${MAX_MINUTES} 分钟`);

  // ① host 去重
  const hostSet = new Set();
  for (const s of list) {
    const h = hostOf(baseUrlOf(s));
    if (h) {
      hostSet.add(h);
    }
  }
  const hosts = Array.from(hostSet);
  console.log(`\n① host 探测：${hosts.length} 个唯一域名`);
  const hostResults = await pool(hosts, probeHost, CONCURRENCY);
  const aliveHosts = new Set();
  const hostMap = new Map();
  hostResults.forEach((r, i) => {
    if (r && r.alive) {
      aliveHosts.add(hosts[i]);
    }
    if (r) {
      hostMap.set(hosts[i], r);
    }
  });
  console.log(`   host 存活 ${aliveHosts.size} / ${hosts.length}`);

  // ② 活着的 host 上的源，逐个验证搜索
  const candidates = [];
  const skipped = [];
  for (const s of list) {
    const h = hostOf(baseUrlOf(s));
    if (!aliveHosts.has(h)) {
      skipped.push({ name: s.bookSourceName, reason: 'host dead' });
      continue;
    }
    const req = buildSearchRequest(s);
    if (req.skip) {
      skipped.push({ name: s.bookSourceName, reason: req.skip });
      continue;
    }
    candidates.push({ src: s, req });
  }
  console.log(`\n② 源级验证：${candidates.length} 个源（host 已活），跳过 ${skipped.length} 个`);
  const results = await pool(candidates, async (c) => verifySource(c.src, c.req), CONCURRENCY);

  // ③ 汇总
  const live = [];
  const byVerdict = {};
  results.forEach((r, i) => {
    const c = candidates[i];
    const v = (r && r.verdict) || 'unknown';
    byVerdict[v] = (byVerdict[v] || 0) + 1;
    if (v === 'ok') {
      live.push({
        name: c.src.bookSourceName,
        url: c.src.bookSourceUrl,
        searchUrl: c.src.searchUrl,
        keyword: KEYWORD,
        request: { url: c.req.url, method: c.req.method, charset: c.req.charset || '' },
        elements: r.count,
        rows: r.rows,
      });
    }
  });

  live.sort((a, b) => b.elements - a.elements);
  fs.writeFileSync(OUT_LIVE, JSON.stringify(live, null, 1), 'utf8');
  fs.writeFileSync(OUT_REPORT, JSON.stringify({
    corpus,
    keyword: KEYWORD,
    total: list.length,
    uniqueHosts: hosts.length,
    aliveHosts: aliveHosts.size,
    candidates: candidates.length,
    skipped: skipped.length,
    byVerdict,
    liveCount: live.length,
    elapsedSec: Math.round((Date.now() - started) / 1000),
    deadHosts: hosts.filter((h) => !aliveHosts.has(h)).slice(0, 300),
  }, null, 1), 'utf8');

  console.log('\n' + '═'.repeat(70));
  console.log(`结果：已验证可用 ${live.length} 个源 / 候选 ${candidates.length} 个`);
  console.log('分类：' + JSON.stringify(byVerdict));
  console.log(`耗时 ${Math.round((Date.now() - started) / 1000)}s`);
  console.log(`清单：${OUT_LIVE}\n报告：${OUT_REPORT}`);
  live.slice(0, 10).forEach((x, i) => {
    console.log(`  ${i + 1}. ${x.name} → ${x.elements} 条  ${JSON.stringify(x.rows[0] || {})}`);
  });
}

main().catch((e) => {
  console.error('探测失败：', e);
  process.exit(1);
});
