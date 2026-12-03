/**
 * 活体解析：真实站点 + 真实书源规则 + 我们的引擎（端到端）
 *
 * 用法：node test/rule_live_parse.js /tmp/srccorpus/aoao_b778fe6b.json 关键词 [最多几个源]
 *
 * 做什么：
 *   ① 从书源里挑「能直接跑」的（无 cookie / 无 @js 依赖 / searchUrl 是标准 GET 或简单 POST）
 *   ② 用我们的 AnalyzeUrl 构造请求（含 charset / method / body 处理）
 *   ③ curl 取回真实页面 → AnalyzeRule 跑 ruleSearch（bookList + name/author/bookUrl…）
 *   ④ 打印每个源解析出来的前几条记录
 *
 * 目的不是「全站点覆盖」，而是证明**离线审计之外，真页面也能解析出来**。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const U = require('./rule_test_util');
const { loadEts } = U;

const { AnalyzeRule } = loadEts('rule/engine/AnalyzeRule.ets');
const { AnalyzeUrl } = loadEts('rule/engine/AnalyzeUrl.ets');
const { SyncJsEvaluator } = loadEts('rule/js/JsEvaluatorAdapter.ets');

const evaluator = new SyncJsEvaluator(false);

function fetchUrl(url, opts) {
  const args = ['-sS', '-L', '--max-time', '25', '--tlsv1.2', '-A',
    (opts && opts.ua) || 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    + '(KHTML, like Gecko) Chrome/122.0 Safari/537.36'];
  if (opts && opts.method === 'POST') {
    args.push('-X', 'POST');
    if (opts.contentType) {
      args.push('-H', 'Content-Type: ' + opts.contentType);
    }
    args.push('--data-binary', opts.body || '');
  }
  if (opts && opts.referer) {
    args.push('-H', 'Referer: ' + opts.referer);
  }
  args.push(url);
  try {
    const out = execFileSync('curl', args, { maxBuffer: 32 * 1024 * 1024, stdio: ['ignore', 'pipe', 'pipe'] });
    return out.toString('utf8');
  } catch (e) {
    const msg = String(e.message || '');
    if (msg.indexOf('SSL certificate') >= 0 || msg.indexOf('certificate problem') >= 0) {
      // 本机 CA 缺失，不是站点问题：降级重试并标记
      args.splice(1, 0, '-k');
      const out = execFileSync('curl', args, { maxBuffer: 32 * 1024 * 1024, stdio: ['ignore', 'pipe', 'pipe'] });
      fetchUrl.sslBypassed = true;
      return out.toString('utf8');
    }
    throw e;
  }
}

/** 挑能直接跑的源 */
function pickSources(list, limit) {
  const out = [];
  for (const s of list) {
    const srch = s.searchUrl || '';
    if (srch.length === 0 || srch === '-' || srch === '#') {
      continue;
    }
    if (srch.indexOf('@js') >= 0 || srch.indexOf('<js>') >= 0) {
      continue;
    }
    if (s.loginUrl || s.type || s.bookSourceType === 1) {
      continue;  // 需要登录 / 音频源先跳过
    }
    const rs = s.ruleSearch || {};
    if (typeof rs.bookList !== 'string' || rs.bookList.length === 0) {
      continue;
    }
    // 规则里别带 js，纯选择器才好验证
    const fields = ['name', 'author', 'bookUrl'];
    const hasJs = fields.some((f) => typeof rs[f] === 'string'
      && (rs[f].indexOf('@js') >= 0 || rs[f].indexOf('<js>') >= 0));
    if (hasJs) {
      continue;
    }
    out.push(s);
    if (out.length >= limit) {
      break;
    }
  }
  return out;
}

function searchOne(src, keyword) {
  const srch = src.searchUrl;
  // 关键词占位：legado 新写法 {{key}}，老写法 {key} / searchKey
  const ruleUrl = srch
    .replace(/\{\{\s*key\s*\}\}/gi, keyword)
    .replace(/\{key\}/gi, keyword)
    .replace(/searchKey/g, keyword);
  const body0 = (src.ruleSearch && src.ruleSearch.checkKeyWord) || '';

  const u = new AnalyzeUrl(ruleUrl, {
    baseUrl: src.bookSourceUrl || '',
    key: keyword,
    page: 1,
    jsEvaluator: evaluator,
  });
  u.parse();

  const method = u.method;
  const url = method === 'POST' ? u.urlNoQuery : u.getRequestUrl();
  const payload = method === 'POST' ? (u.encodedForm || u.body) : '';
  let html;
  try {
    html = fetchUrl(url, {
      method,
      body: payload,
      contentType: method === 'POST' ? 'application/x-www-form-urlencoded' : '',
      referer: src.bookSourceUrl || '',
    });
  } catch (e) {
    return { name: src.bookSourceName, url, error: 'fetch: ' + String(e.message).slice(0, 80) };
  }
  if (html.length < 200) {
    return { name: src.bookSourceName, url, error: '响应过短 ' + html.length + ' 字节', raw: html.slice(0, 120) };
  }

  const analyzer = new AnalyzeRule(evaluator);
  analyzer.setContent(html, url);
  const rs = src.ruleSearch;
  let elements;
  try {
    elements = analyzer.getElements(rs.bookList);
  } catch (e) {
    return { name: src.bookSourceName, url, error: 'bookList: ' + String(e.message).slice(0, 80) };
  }
  const rows = [];
  const inner = new AnalyzeRule(evaluator);
  for (const el of elements.slice(0, 3)) {
    inner.setContent(el, url);
    const row = {};
    for (const f of ['name', 'author', 'bookUrl', 'kind', 'lastChapter']) {
      if (typeof rs[f] !== 'string' || rs[f].length === 0) {
        continue;
      }
      try {
        row[f] = inner.getString(rs[f]);
      } catch (e) {
        row[f] = '✗ ' + String(e.message).slice(0, 40);
      }
    }
    rows.push(row);
  }
  return { name: src.bookSourceName, url, count: elements.length, rows, htmlLen: html.length };
}

function main() {
  const corpus = process.argv[2];
  const keyword = process.argv[3] || '我的';
  const limit = Number(process.argv[4] || 5);
  const data = JSON.parse(fs.readFileSync(corpus, 'utf8'));
  const list = Array.isArray(data) ? data : data.bookSources;
  const picked = pickSources(list, limit);
  console.log(`语料 ${list.length} 个源，挑出 ${picked.length} 个可直接跑的，关键词「${keyword}」\n`);
  const tally = { ok: 0, siteFail: 0, engineFail: 0 };
  for (const src of picked) {
    const r = searchOne(src, keyword);
    if (r.error) {
      tally.siteFail++;
    } else if (r.count === 0) {
      // 页面拿到了但没有元素：先算「未命中」，可能是站点改版也可能是规则问题，
      // 单独记一类，不混进引擎失败。
      tally.engineFail++;
    } else {
      tally.ok++;
    }
    console.log('══ ' + r.name);
    console.log('   请求: ' + (r.url || '').slice(0, 110));
    if (r.error) {
      console.log('   ✗ ' + r.error + (r.raw ? '  raw=' + JSON.stringify(r.raw) : ''));
      console.log('');
      continue;
    }
    console.log(`   页面 ${r.htmlLen} 字节 → bookList 命中 ${r.count} 个元素`);
    r.rows.forEach((row, i) => {
      console.log(`   [${i + 1}] ` + JSON.stringify(row));
    });
    console.log('');
  }
  console.log('─'.repeat(60));
  console.log(`汇总：解析出记录 ${tally.ok} 个源 / 页面未命中 ${tally.engineFail} 个源 / `
    + `请求或站点失败 ${tally.siteFail} 个源`);
}

main();
