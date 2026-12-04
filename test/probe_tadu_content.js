/**
 * 塔读 m.tadu.com 章节页「解析不到正文」的定位探针。
 *
 * 结论先行（实测）：m.tadu.com 的章节页 HTML 里 `<div id="partContent"></div>` 是**空的**，
 * 正文由页面内联 JS 二次请求 `#bookPartResourceUrl` 指向的接口，再用
 * `JSON.parse(result).content` 填进去。所以：
 *   · 只取 `#partContent` 的规则（语料里 2 个源这么写）必然空
 *   · 必须走 `java.ajax` 二次请求的规则才对
 *
 * 这个探针用**我们自己的引擎**（AnalyzeRule + 同步 JS 解释器）跑真实页面，
 * `java.ajax` 背后的 SyncHttp 用 curl 打桩成真同步网络，验证三类规则各自的结果。
 *
 * 用法：node test/probe_tadu_content.js [章节URL]
 */
'use strict';
const { execFileSync } = require('child_process');
const U = require('./rule_test_util');
const { loadEts, stub, ETS } = U;
const path = require('path');

const UA = 'Mozilla/5.0 (Linux; Android 12) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36';

/* java.ajax 背后的 native 同步 HTTP → 用 curl 打桩成真同步网络 */
let ajaxCalls = [];
stub('utils/SyncHttp.ets', {
  SyncHttp: {
    isTlsAvailable: () => true,
    request(opt) {
      const args = ['-sL', '-m', '20', '-A', UA];
      for (const h of (opt.headers || [])) {
        args.push('-H', h);
      }
      args.push(opt.url);
      ajaxCalls.push(opt.url);
      try {
        const text = execFileSync('curl', args, { encoding: 'utf8', maxBuffer: 32 * 1024 * 1024 });
        return { ok: true, text: text, code: 200, error: '' };
      } catch (e) {
        return { ok: false, text: '', code: 0, error: String(e.message).slice(0, 80) };
      }
    },
    requestBytes() { return null; },
  },
});

const { AnalyzeRule } = loadEts('rule/engine/AnalyzeRule.ets');
const { SyncJsEvaluator } = loadEts('rule/js/JsEvaluatorAdapter.ets');

const URL_ = process.argv[2] || 'https://m.tadu.com/book/1026777/101977818';

function curl(url) {
  return execFileSync('curl', ['-sL', '-m', '25', '-A', UA, url],
    { encoding: 'utf8', maxBuffer: 32 * 1024 * 1024 });
}

function stripTags(s) {
  return String(s || '').replace(/<[^>]+>/g, '').replace(/&nbsp;/g, ' ').trim();
}

const RULES = [
  ['A 语料里最常见的写法（只取容器）', '#partContent@p@text'],
  ['B 语料里的 java.ajax 写法（jsonp 剥壳）',
    "#bookPartResourceUrl@value@js:\nresult = String(java.ajax(result)).replace(/(callback.+?:')|('\\}\\))/g,\"\")"],
  ['C 直接 JSON.parse 取 content',
    '#bookPartResourceUrl@value@js:\nresult = JSON.parse(java.ajax(result)).content'],
  ['D 先 ajax 再用 $jsonpath 取字段',
    '#bookPartResourceUrl@value@js:\nvar raw = java.ajax(result);\nresult = JSON.parse(raw).content'],
];

async function main() {
  console.log('目标：' + URL_);
  const html = curl(URL_);
  console.log(`页面 ${html.length} 字节；partContent 容器：`
    + (/<div id="partContent">\s*<\/div>/.test(html) ? '**空**（靠 JS 填充）' : '有内容'));

  for (const [label, rule] of RULES) {
    ajaxCalls = [];
    const ev = new SyncJsEvaluator(true);   // 抛错模式：能看到真实失败原因
    const r = new AnalyzeRule(ev);
    r.setContent(html, URL_);
    let out = '';
    let err = '';
    try {
      out = r.getString(rule);
    } catch (e) {
      err = String(e && e.message || e).slice(0, 160);
    }
    const text = stripTags(out);
    console.log(`\n── ${label}`);
    console.log(`   规则   : ${rule.replace(/\n/g, '\\n').slice(0, 100)}`);
    console.log(`   ajax   : ${ajaxCalls.length} 次${ajaxCalls.length ? ' → ' + ajaxCalls[0].slice(0, 70) : ''}`);
    if (err) {
      console.log(`   结果   : ✗ 抛错 ${err}`);
    } else {
      console.log(`   原始   : ${out.length} 字符`);
      console.log(`   去标签 : ${text.length} 字`);
      console.log(`   开头   : ${text.slice(0, 60) || '(空)'}`);
    }
  }
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
