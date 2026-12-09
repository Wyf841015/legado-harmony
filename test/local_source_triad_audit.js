/**
 * 本地书源「详情 / 目录 / 正文」三段式全量审计。
 *
 * 背景：真机离线，书源集合在 .workbuddy/tmp/sources.json（4083 个，
 * 从真机导出的精简格式：n=名称 s=搜索规则 bi=详情规则 t=目录规则 c=正文规则
 * js=jsLib e=发现规则）。没有站点 URL、也没有真实页面响应，所以这里做的
 * 是**静态全量体检**：把每个源三条链路的规则逐段喂给本工程真实引擎，
 * 记录字段缺失、编译失败、求值异常，结构化落盘供后续规则分析。
 *
 * 判定口径（三段各自独立，不混成一个成功率）：
 *   详情 bi：name / author / intro / tocUrl 四个字段是否配置且规则可求值
 *   目录 t ：chapterList / chapterName / chapterUrl 是否配置且规则可求值
 *   正文 c ：content 是否配置且规则可求值
 * 额外把 search 的 bookList/bookUrl 也审一遍 —— 详情/目录/正文的入参
 * （bookUrl / tocUrl / chapterUrl）都来自前一段，搜索规则坏了后面全断。
 *
 * 输出：
 *   .workbuddy/tmp/triad_report.json   全量逐源结果 + 汇总
 *   .workbuddy/tmp/triad_failures.csv  仅失败项（按阶段/字段/错误分组）
 *
 * 运行：node test/local_source_triad_audit.js [书源文件]
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { loadEts } = U;

const ROOT = path.join(__dirname, '..');
const TMP = path.join(ROOT, '.workbuddy/tmp');
const INPUT = process.argv[2] || path.join(TMP, 'sources.json');

const { AnalyzeRule } = loadEts('rule/engine/AnalyzeRule.ets');
const { SyncJsEvaluator } = loadEts('rule/js/JsEvaluatorAdapter.ets');
const { JsParser } = loadEts('rule/js/interp/JsParser.ets');
const { CssSelector } = loadEts('rule/html/CssSelector.ets');
const { XPath } = loadEts('rule/xpath/XPath.ets');
const { JsonPath } = loadEts('rule/jsonpath/JsonPath.ets');

// 分段必须用引擎自己的 splitSourceRule（它会先抽走 @put / <js> / @js），
// 自己按 @ 切会产生大量假失败。
const splitter = new AnalyzeRule(new SyncJsEvaluator(false));

// 三段各自的必需字段；缺一个就记一条 MISSING
// need = 真缺就没法跑的字段；optional = 引擎有回退、空着也合规的字段。
//   tocUrl 空 → 回退详情页本身（BookInfoViewModel.resolveTocUrl:1110）
//   author / intro 空 → 允许（不少源只有书名）
//   chapterName 空 → 引擎可用 chapterUrl 兜底，但绝大多数源都配了，仍列 need 便于统计
const TRIAD = [
  { stage: 'search', raw: 's', need: ['bookList', 'name', 'bookUrl'], optional: [] },
  { stage: 'detail', raw: 'bi', need: ['name'], optional: ['author', 'intro', 'tocUrl'] },
  { stage: 'toc', raw: 't', need: ['chapterList', 'chapterName', 'chapterUrl'], optional: [] },
  { stage: 'content', raw: 'c', need: ['content'], optional: [] },
];
// 这些字段的值不是选择器：脚本片段 / 正则替换 / 配置 JSON，编译审计要跳过
const NON_SELECTOR = new Set([
  'checkKeyWord', 'init', 'preUpdateJs', 'formatJs', 'isVolume', 'isVip', 'isPay',
  'updateTime', 'nextTocUrl', 'nextContentUrl', 'webJs', 'sourceRegex',
  'replaceRegex', 'imageDecode', 'payAction', 'callBackJs', 'imageStyle',
  'canReName', 'downloadUrl', 'formatJs',
]);

const HTML_SAMPLE = '<html><body><div id="c" class="item"><h3><a href="/b/1">标题A</a></h3>'
  + '<p>正文一</p><p>正文二</p><img src="/i.jpg"></div>'
  + '<ul class="list"><li class="x">甲</li><li class="x">乙</li></ul></body></html>';
const JSON_SAMPLE = '{"code":0,"data":{"list":[{"name":"A","id":1}],"book":{"name":"书名"}}}';

function cut(s, n) {
  const t = String(s === undefined || s === null ? '' : s).replace(/[\r\n]+/g, ' ').trim();
  return t.length > n ? t.slice(0, n) + '…' : t;
}

/** 编译一条规则串，返回失败段列表 */
function compileRule(ruleStr) {
  const bad = [];
  if (typeof ruleStr !== 'string' || ruleStr.length === 0) {
    return bad;
  }
  let segs = [];
  try {
    segs = splitter.splitSourceRule(ruleStr, false);
  } catch (e) {
    return [{ engine: 'split', seg: cut(ruleStr, 60), err: cut(e.message || e, 100) }];
  }
  for (const sr of segs) {
    const seg = String(sr.rule === undefined ? '' : sr.rule).trim();
    if (seg.length === 0) {
      continue;
    }
    if (sr.mode === 5 || sr.mode === 3) {
      // JS / WebJs：按函数体编译
      try {
        new JsParser('(function(){' + seg + '\n})');
      } catch (e) {
        bad.push({ engine: sr.mode === 5 ? 'webjs' : 'js', seg: cut(seg, 80),
          err: cut(e.message || e, 100) });
      }
      continue;
    }
    // 组合符拆开，各自编译
    for (const one of splitTop(seg)) {
      const r = compileSelector(one);
      if (r !== null) {
        bad.push(r);
      }
    }
  }
  return bad;
}

function splitTop(seg) {
  const out = [];
  let buf = '', depth = 0, quote = '';
  for (let i = 0; i < seg.length; i++) {
    const c = seg.charAt(i);
    if (quote !== '') {
      buf += c;
      if (c === quote && seg.charAt(i - 1) !== '\\') quote = '';
      continue;
    }
    if (c === '"' || c === "'") { quote = c; buf += c; continue; }
    if (c === '[' || c === '(' || c === '{') depth++;
    else if (c === ']' || c === ')' || c === '}') depth--;
    if (depth === 0 && (seg.substr(i, 2) === '&&' || seg.substr(i, 2) === '||' || seg.substr(i, 2) === '%%')) {
      out.push(buf); buf = ''; i++; continue;
    }
    buf += c;
  }
  out.push(buf);
  return out.filter((x) => x.trim().length > 0);
}

const TAIL_FIELDS = new Set([
  'text', 'owntext', 'html', 'all', 'content', 'textnodes', 'owntextnodes',
  'href', 'src', 'value', 'title', 'alt', 'data', 'ownhtml',
]);

function compileSelector(raw) {
  let seg = raw.trim();
  if (seg.length === 0 || seg === '\u0001') return null;
  const low = seg.toLowerCase();
  // 与 rule_corpus_audit.js 一致的成熟口径：这些都不是选择器
  if (/^,\s*\{/.test(seg) || /^https?::?\/\//i.test(seg) || /^\{/.test(seg)) return null;
  if (/^(put|get)\s*:/.test(seg) || /@get\s*:/.test(seg) || /^\{\{/.test(seg)) return null;
  // `##正则##替换` / `##正则###`：纯替换链，按正则合法性审
  if (seg.startsWith('##')) {
    const parts = seg.split('##');
    try {
      for (let i = 1; i < parts.length; i++) { new RegExp(parts[i]); }
      return null;
    } catch (e) {
      return { engine: 'regex', seg: cut(seg, 80), err: cut(e.message || e, 110) };
    }
  }
  if (seg === '+' || seg === '-') return null;
  if (/^\$/.test(seg)) {
    // JSONPath：交给 JsonPath.compile
  }
  let engine = 'css';
  let body = seg;
  if (low.startsWith('@css:') || low.startsWith('css:')) { body = seg.replace(/^@?css:/i, ''); }
  else if (low.startsWith('@xpath:') || low.startsWith('xpath:')) { engine = 'xpath'; body = seg.replace(/^@?xpath:/i, ''); }
  else if (low.startsWith('@json:') || low.startsWith('json:')) { engine = 'json'; body = seg.replace(/^@?json:/i, ''); }
  else if (low.startsWith('//') || low.startsWith('(/') || low.startsWith('./')) { engine = 'xpath'; }
  else if (low.startsWith('$.') || low.startsWith('$[') || low.startsWith('$..')) { engine = 'json'; }
  else if (low.startsWith(':')) return null;
  // 字段链 / 占位符 / 模板串不是选择器
  if (engine === 'css') {
    const bare = body.replace(/^@/, '').replace(/##[\s\S]*$/, '').trim();
    if (TAIL_FIELDS.has(bare.toLowerCase())) return null;
    if (body === '+' || body === '-') return null;
    if (/\{[\$.]/.test(body)) return null;   // 模板串 连载中{$.status}已完结
  }
  let sel = body;
  const hash = sel.indexOf('##');
  if (hash > 0) sel = sel.slice(0, hash);
  const at = firstAt(sel);
  if (at === 0) return null;   // 以 @ 开头 = 字段访问链（@text/@onclick/@a@href），不是选择器
  if (at > 0) sel = sel.slice(0, at);
  sel = sel.trim();
  if (sel.length === 0 || sel.indexOf('\u0001') >= 0) return null;
  sel = sel.replace(/(!|\.)(-?\d+(:-?\d+)*(:-?\d+)?|\[-?\d*(:-?\d+)*(:-?\d+)?(,.*)?\])$/, '');
  if (sel.length === 0) return null;
  try {
    if (engine === 'css') CssSelector.compile(sel);
    else if (engine === 'xpath') XPath.compile(sel);
    else JsonPath.compile(sel);
    return null;
  } catch (e) {
    return { engine, seg: cut(seg, 80), err: cut(e.message || e, 110) };
  }
}

function firstAt(sel) {
  let depth = 0, quote = '';
  for (let i = 0; i < sel.length; i++) {
    const c = sel.charAt(i);
    if (quote !== '') { if (c === quote) quote = ''; continue; }
    if (c === '"' || c === "'") { quote = c; continue; }
    if (c === '[' || c === '(') depth++;
    else if (c === ']' || c === ')') depth--;
    else if (c === '@' && depth === 0) return i;
  }
  return -1;
}

/** 求值冒烟：同一规则在 HTML / JSON 两种内容上各跑一次，只记抛异常 */
function evalRule(analyzer, ruleStr) {
  const errs = [];
  for (const content of [HTML_SAMPLE, JSON_SAMPLE]) {
    try {
      analyzer.setContent(content, 'https://site.com/x');
      analyzer.getString(ruleStr);
    } catch (e) {
      errs.push(cut(e.message || e, 120));
    }
  }
  return errs;
}

function main() {
  if (!fs.existsSync(INPUT)) {
    console.error('书源文件不存在:', INPUT);
    process.exit(1);
  }
  const src = JSON.parse(fs.readFileSync(INPUT, 'utf8'));
  console.log('读入书源:', src.length, INPUT);
  const report = {
    input: path.basename(INPUT),
    total: src.length,
    stages: {},
    rows: [],
  };
  for (const t of TRIAD) {
    report.stages[t.stage] = { sources: 0, fields: 0, missing: 0, compileFail: 0, evalFail: 0,
      errors: {} };
  }
  const bumpErr = (stage, key) => {
    const m = report.stages[stage].errors;
    m[key] = (m[key] || 0) + 1;
  };
  const evaluator = new AnalyzeRule(new SyncJsEvaluator(false));
  const started = Date.now();

  for (let i = 0; i < src.length; i++) {
    const s = src[i];
    const row = { i, name: s.n || ('#' + i), stages: {} };
    for (const t of TRIAD) {
      const st = report.stages[t.stage];
      st.sources++;
      const rec = { missing: [], compile: [], eval: [] };
      let obj = s[t.raw];
      if (typeof obj === 'string') {
        try { obj = JSON.parse(obj); } catch (e) { obj = {}; }
      }
      if (!obj || typeof obj !== 'object') obj = {};
      for (const field of t.need) {
        const val = obj[field];
        if (typeof val !== 'string' || val.trim().length === 0) {
          rec.missing.push(field);
          st.missing++;
        }
      }
      // 可选字段单独记，不混入「真缺失」，避免把合规书源误报成坏源
      rec.optionalMissing = [];
      for (const field of (t.optional || [])) {
        const val = obj[field];
        if (typeof val !== 'string' || val.trim().length === 0) {
          rec.optionalMissing.push(field);
        }
      }
      for (const key of Object.keys(obj)) {
        const val = obj[key];
        if (typeof val !== 'string' || val.trim().length === 0) continue;
        // JS 钩子 / 正则替换 / 配置串不是选择器：既不做选择器编译，
        // 也不拿 getString 求值（否则「把整段 JS 当 CSS」抛异常属于审计误报）。
        if (NON_SELECTOR.has(key)) continue;
        st.fields++;
        const bad = compileRule(val);
        for (const b of bad) {
          rec.compile.push({ field: key, ...b });
          st.compileFail++;
          bumpErr(t.stage, b.engine + ' | ' + b.err);
        }
        const errs = evalRule(evaluator, val);
        for (const err of errs) {
          rec.eval.push({ field: key, err });
          st.evalFail++;
          bumpErr(t.stage, 'EVAL | ' + err);
        }
      }
      row.stages[t.stage] = rec;
    }
    if (Object.values(row.stages).some((r) => r.missing.length || r.compile.length || r.eval.length)) {
      report.rows.push(row);
    }
    if ((i + 1) % 500 === 0) {
      console.log('进度', i + 1, '/', src.length, Math.round((Date.now() - started) / 1000) + 's');
    }
  }
  report.elapsedMs = Date.now() - started;
  // 合规率：按「必填字段齐全」统计（可选字段空着不算坏源）
  const stagePass = {};
  let full = 0;
  for (const s of src) {
    let allOk = true;
    for (const t of TRIAD) {
      let obj = s[t.raw];
      if (typeof obj === 'string') { try { obj = JSON.parse(obj); } catch (e) { obj = {}; } }
      if (!obj || typeof obj !== 'object') obj = {};
      const ok = t.need.every((f) => typeof obj[f] === 'string' && obj[f].trim().length > 0);
      stagePass[t.stage] = (stagePass[t.stage] || 0) + (ok ? 1 : 0);
      if (!ok) allOk = false;
    }
    if (allOk) full++;
  }
  report.compliance = { full, total: src.length, byStage: stagePass };
  fs.writeFileSync(path.join(TMP, 'triad_report.json'), JSON.stringify(report));
  // failures.csv：只写失败项
  const q = (v) => '"' + String(v === undefined ? '' : v).replace(/"/g, '""') + '"';
  const lines = ['stage,source,field,kind,detail'];
  for (const row of report.rows) {
    for (const stage of Object.keys(row.stages)) {
      const rec = row.stages[stage];
      for (const f of rec.missing) lines.push([stage, row.name, f, 'MISSING', ''].map(q).join(','));
      for (const f of (rec.optionalMissing || [])) lines.push([stage, row.name, f, 'OPTIONAL_EMPTY', '引擎有回退'].map(q).join(','));
      for (const c of rec.compile) lines.push([stage, row.name, c.field, 'COMPILE', c.engine + ': ' + c.err].map(q).join(','));
      for (const e of rec.eval) lines.push([stage, row.name, e.field, 'EVAL', e.err].map(q).join(','));
    }
  }
  fs.writeFileSync(path.join(TMP, 'triad_failures.csv'), lines.join('\n'));
  console.log('\n════════ 汇总 ════════');
  for (const t of TRIAD) {
    const st = report.stages[t.stage];
    console.log(`${t.stage}: 源 ${st.sources} / 规则字段 ${st.fields} / 缺字段 ${st.missing}` +
      ` / 编译失败 ${st.compileFail} / 求值异常 ${st.evalFail}`);
    const top = Object.entries(st.errors).sort((a, b) => b[1] - a[1]).slice(0, 8);
    for (const [k, n] of top) console.log('   ×' + n + ' ' + cut(k, 130));
  }
  console.log('\n必填字段合规率（按引擎回退语义）：');
  for (const t of TRIAD) {
    console.log(`  ${t.stage}: ${stagePass[t.stage]} / ${src.length}`);
  }
  console.log(`  四段全齐: ${full} / ${src.length}`);
  console.log('有问题的源:', report.rows.length, '耗时:', Math.round(report.elapsedMs / 1000) + 's');
  console.log('报告:', path.join(TMP, 'triad_report.json'));
}
main();
