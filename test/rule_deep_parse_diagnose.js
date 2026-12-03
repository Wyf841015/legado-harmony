/**
 * 「规则不匹配」到底是谁的问题？—— 去真实页面验证选择器目标还在不在。
 *
 * 判据很直接：
 *   · 规则里最有辨识度的那个 token（class/id/标签名）在页面 HTML 里**找不到**
 *     → 站点改版了，书源已过期（站点侧，不是我们的问题）
 *   · token 在页面里**找得到**，但我们一个元素都没取到
 *     → 要么规则写法我们不支持（引擎缺口），要么选择器组合确实不命中（规则写错）
 *     这一类才值得继续挖。
 *
 * 用法：node test/rule_deep_parse_diagnose.js [deep_parse_all.json] [并发]
 * 输出：/tmp/srccorpus/deep_parse_diagnosis.json
 */
'use strict';
const fs = require('fs');
const U = require('./rule_test_util');
const { loadEts } = U;
const { AnalyzeRule } = loadEts('rule/engine/AnalyzeRule.ets');
const { SyncJsEvaluator } = loadEts('rule/js/JsEvaluatorAdapter.ets');

const UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
  + '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';
const IN = process.argv[2] || '/tmp/srccorpus/deep_parse_all.json';
const CONCURRENCY = Number(process.argv[3] || 10);
const OUT = '/tmp/srccorpus/deep_parse_diagnosis.json';

async function get(url) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 14000);
  try {
    const res = await fetch(url, {
      redirect: 'follow', signal: ctrl.signal,
      headers: { 'User-Agent': UA, 'Accept': '*/*' },
    });
    const buf = Buffer.from(await res.arrayBuffer());
    let text;
    try {
      text = new TextDecoder('utf-8').decode(buf);
      if (/charset=["']?(gbk|gb2312|gb18030)/i.test(text.slice(0, 800))) {
        text = new TextDecoder('gbk').decode(buf);
      }
    } catch (e) {
      text = new TextDecoder('utf-8').decode(buf);
    }
    return { ok: res.ok, status: res.status, len: buf.length, text, finalUrl: res.url };
  } catch (e) {
    return { ok: false, status: 0, len: 0, text: '', err: String(e && e.message).slice(0, 50) };
  } finally {
    clearTimeout(timer);
  }
}

/** 从规则里抠出最有辨识度的 token：`class.hide@tag.a` → hide；`id.content` → content */
function tokenOf(rule) {
  const seg = String(rule || '').split('@')[0].split('##')[0].trim();
  if (seg.length === 0) {
    return '';
  }
  let m = /^(?:class|id)\.([A-Za-z_][\w-]*)/.exec(seg);
  if (m !== null) {
    return m[1];
  }
  m = /^tag\.([A-Za-z_][\w-]*)/.exec(seg);
  if (m !== null) {
    return m[1];
  }
  m = /[.#]([A-Za-z_][\w-]*)/.exec(seg);
  if (m !== null) {
    return m[1];
  }
  m = /^([A-Za-z_][\w-]*)/.exec(seg);
  if (m !== null) {
    return m[1];
  }
  return '';
}

function pageUrlFor(r) {
  const s = r.stages || {};
  if (r.failAt === 'toc') {
    if (s.toc && s.toc.url) {
      return s.toc.url;
    }
  }
  if (r.failAt === 'content' && s.toc && s.toc.sample && s.toc.sample.length > 0) {
    const c = s.toc.sample.find((x) => x.url);
    if (c) {
      return c.url;
    }
  }
  return r.bookUrl || '';
}

function ruleFor(r, src) {
  if (r.failAt === 'info') {
    const bi = src.ruleBookInfo || {};
    for (const f of ['name', 'author', 'intro', 'tocUrl', 'lastChapter']) {
      if (typeof bi[f] === 'string' && bi[f].length > 0) {
        return { field: f, rule: bi[f] };
      }
    }
    return { field: '', rule: '' };
  }
  if (r.failAt === 'toc') {
    return { field: 'chapterList', rule: String((src.ruleToc || {}).chapterList || '') };
  }
  if (r.failAt === 'content') {
    return { field: 'content', rule: String((src.ruleContent || {}).content || '') };
  }
  return { field: '', rule: '' };
}

async function diagnose(r, src) {
  const { field, rule } = ruleFor(r, src);
  const url = pageUrlFor(r);
  const token = tokenOf(rule);
  const out = { name: r.name, failAt: r.failAt, field, rule: String(rule).slice(0, 80), token, url };
  if (!url) {
    out.verdict = 'no-url';
    return out;
  }
  const page = await get(url);
  if (!page.ok || page.len < 200) {
    out.verdict = 'page-unavailable';
    out.detail = `${page.status}/${page.len}B`;
    return out;
  }
  out.pageLen = page.len;
  if (token.length === 0) {
    out.verdict = 'no-token';
    return out;
  }
  // 结构化判据：泛词（`at` / `div` / `text` / `match`）在页面里到处都是，
  // 光看 substring 会把「站点改版」误判成「引擎问题」。按 token 的来源形态查：
  //   class.X → class="…X…"；id.X → id="X"；tag.X → <X；.x / #x 同理。
  const escaped = token.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const ruleSrc = String(rule || '');
  let pattern;
  if (/^class\./.test(ruleSrc) || /(^|[^\w-])\./.test(ruleSrc.split('@')[0])) {
    pattern = new RegExp('class\\s*=\\s*["\'][^"\']*(^|[\\s"\'])' + escaped + '([\\s"\']|$)', 'i');
  } else if (/^id\./.test(ruleSrc) || /#/.test(ruleSrc.split('@')[0])) {
    pattern = new RegExp('id\\s*=\\s*["\']' + escaped + '["\']', 'i');
  } else if (/^tag\./.test(ruleSrc)) {
    pattern = new RegExp('<' + escaped + '[\\s>/]', 'i');
  } else {
    pattern = new RegExp(escaped, 'i');
  }
  const present = pattern.test(page.text);
  out.tokenPresent = present;
  out.tokenPattern = String(pattern).slice(0, 80);
  if (!present) {
    out.verdict = 'site-changed';
    return out;
  }
  // token 在页面里 → 用我们的引擎在这个真实页面上再跑一次，看是不是能取到
  const ev = new SyncJsEvaluator(false);
  const analyzer = new AnalyzeRule(ev);
  analyzer.setContent(page.text, page.finalUrl || url);
  try {
    if (r.failAt === 'toc') {
      const els = analyzer.getElements(rule);
      out.engineElements = els.length;
      out.verdict = els.length > 0 ? 'engine-ok-now' : 'engine-zero';
    } else {
      const v = analyzer.getString(rule);
      out.engineValue = String(v || '').slice(0, 60);
      out.verdict = out.engineValue.length > 0 ? 'engine-ok-now' : 'engine-empty';
    }
  } catch (e) {
    out.verdict = 'engine-throw';
    out.detail = String(e.message).slice(0, 60);
  }
  return out;
}

async function main() {
  const results = JSON.parse(fs.readFileSync(IN, 'utf8'));
  const corpus = JSON.parse(fs.readFileSync('/tmp/srccorpus/aoao_b778fe6b.json', 'utf8'));
  const byName = new Map();
  for (const s of corpus) {
    if (!byName.has(s.bookSourceName)) {
      byName.set(s.bookSourceName, s);
    }
  }
  // 只看「可能是规则/引擎问题」的那批：详情字段全空、目录 0 章、正文过短、目录其它
  const targets = results.filter((r) => {
    const reason = r.reason || '';
    return r.failAt !== null && r.failAt !== 'search'
      && (reason.indexOf('字段全空') >= 0 || reason.indexOf('0 个元素') >= 0
        || reason.indexOf('过短') >= 0 || reason.indexOf('取不到章节地址') >= 0);
  });
  console.log(`待诊断 ${targets.length} 个源（并发 ${CONCURRENCY}）`);
  const out = new Array(targets.length);
  let idx = 0;
  let done = 0;
  await Promise.all(Array.from({ length: CONCURRENCY }, async () => {
    while (true) {
      const i = idx++;
      if (i >= targets.length) {
        return;
      }
      const r = targets[i];
      const src = byName.get(r.name) || {};
      try {
        out[i] = await diagnose(r, src);
      } catch (e) {
        out[i] = { name: r.name, verdict: 'exception', detail: String(e.message).slice(0, 50) };
      }
      done++;
      if (done % 20 === 0 || done === targets.length) {
        console.log(`  … ${done}/${targets.length}`);
      }
    }
  }));
  fs.writeFileSync(OUT, JSON.stringify(out, null, 1), 'utf8');
  const tally = {};
  for (const x of out) {
    const k = (x && x.verdict) || 'unknown';
    tally[k] = (tally[k] || 0) + 1;
  }
  console.log('\n判定分布：' + JSON.stringify(tally));
  console.log('明细：' + OUT);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
