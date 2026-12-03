/**
 * 真实书源规则 **编译审计**（第三轮核对）
 *
 * 前两轮的用例都是我挑的 —— 我挑的用例只能证明「我想到的写法支持」。
 * 这一轮换依据：拿真实书源合集里**全部**规则串，逐段喂给我们的真实引擎编译，
 * 编译不过的就是缺口，且天然带真实出现次数。
 *
 * 数据源：
 *   /tmp/srccorpus/Legado.json            (Orokapei/BookSource)
 *   /tmp/srccorpus/AllBooksource.json     (rektpartyaftermath/Legado-booksource-collection)
 *   legado 自带 defaultData/bookSources.json
 *
 * 分段与 legado 一致：`@` 切段 → 每段按前缀/首字符判引擎 →
 *   `@css:` / `@xpath:` / `@json:` / `@js:` / `//` / `$.` / 默认 CSS
 * 逐段 compile，不执行（不需要网络）。
 *
 * 运行：node test/rule_corpus_audit.js
 */
'use strict';
const fs = require('fs');
const path = require('path');
const U = require('./rule_test_util');
const { loadEts } = U;

const { RuleSplitter } = loadEts('rule/engine/RuleAnalyzer.ets');
const { RuleAnalyzer } = loadEts('rule/engine/RuleAnalyzer.ets');
const { CssSelector } = loadEts('rule/html/CssSelector.ets');
const { XPath } = loadEts('rule/xpath/XPath.ets');
const { JsonPath } = loadEts('rule/jsonpath/JsonPath.ets');
const { JsParser } = loadEts('rule/js/interp/JsParser.ets');

const CORPORA = [
  ['Orokapei/Legado', '/tmp/srccorpus/Legado.json'],
  ['rektparty/AllBooksource', '/tmp/srccorpus/AllBooksource.json'],
  ['legado/default', '/vol2/1000/legado-ref/app/src/main/assets/defaultData/bookSources.json'],
];

/** 需要审计的规则字段（URL 类单独处理） */
const RULE_FIELDS = [
  'ruleSearch', 'ruleExplore', 'ruleBookInfo', 'ruleToc', 'ruleContent',
];
const URL_FIELDS = ['searchUrl'];

/**
 * 这些字段的内容**不是选择器**，审计时要跳过，否则误判：
 *  · exploreUrl / loginUrl：`分类名::地址` 与纯 URL
 *  · replaceRegex / replaceFirst：纯正则替换
 *  · bookSourceComment / loginUi / loginCheckJs 等：说明文本或整段 JS
 */
const SKIP_FIELD_RE = /(exploreUrl|loginUrl|replaceRegex|replaceFirst|bookSourceComment|loginUi|loginCheckJs|comment|Js\.)/i;

/**
 * `@` 是分段符，所以 `@css:a @text` 会切成 `css:a ` 和 `text` ——
 * 后者是**字段访问符**而不是选择器。列全 legado 认的这些名字，避免误判。
 */
const TAIL_FIELDS = new Set([
  'text', 'owntext', 'html', 'all', 'content', 'textnodes', 'owntextnodes',
  'href', 'src', 'value', 'title', 'alt', 'data', 'ownhtml',
]);

const stats = {
  sources: 0,
  rules: 0,
  segments: 0,
  fail: 0,
  skipped: 0,
};
/** 失败聚合：key = 引擎 + 错误摘要 */
const failures = new Map();
/** 成功用到过的能力（用来证明覆盖面） */
const used = new Map();

function bump(map, key, sample) {
  const old = map.get(key);
  if (old === undefined) {
    map.set(key, { count: 1, samples: [sample] });
  } else {
    old.count++;
    if (old.samples.length < 3 && old.samples.indexOf(sample) < 0) {
      old.samples.push(sample);
    }
  }
}

/** 收集一个书源对象里所有规则串 */
function collectRules(source) {
  const out = [];
  for (const field of RULE_FIELDS) {
    const block = source[field];
    if (block === null || block === undefined) {
      continue;
    }
    if (typeof block === 'string') {
      out.push([field, block]);
      continue;
    }
    if (Array.isArray(block)) {
      block.forEach((item, i) => {
        if (typeof item === 'string') {
          out.push([field + '[' + i + ']', item]);
        } else if (item && typeof item === 'object') {
          flatten(item, field + '[' + i + ']', out);
        }
      });
      continue;
    }
    if (typeof block === 'object') {
      flatten(block, field, out);
    }
  }
  for (const field of URL_FIELDS) {
    const v = source[field];
    if (typeof v === 'string' && v.length > 0) {
      out.push([field, v]);
    } else if (Array.isArray(v)) {
      v.forEach((item, i) => {
        if (typeof item === 'string') {
          out.push([field + '[' + i + ']', item]);
        } else if (item && typeof item === 'object') {
          flatten(item, field + '[' + i + ']', out);
        }
      });
    } else if (v && typeof v === 'object') {
      flatten(v, field, out);
    }
  }
  return out;
}

function flatten(obj, prefix, out) {
  for (const key of Object.keys(obj)) {
    const v = obj[key];
    const name = prefix + '.' + key;
    if (typeof v === 'string') {
      if (v.length > 0) {
        out.push([name, v]);
      }
    } else if (Array.isArray(v)) {
      v.forEach((item, i) => {
        if (typeof item === 'string') {
          out.push([name + '[' + i + ']', item]);
        } else if (item && typeof item === 'object') {
          flatten(item, name + '[' + i + ']', out);
        }
      });
    } else if (v && typeof v === 'object') {
      flatten(v, name, out);
    }
  }
}

/**
 * 一条规则 → 若干段 → 每段判引擎并编译。
 * 返回失败的段列表 [{engine, seg, err}]
 */
function auditRule(rule) {
  const bad = [];
  // ① 先把 {{…}} 内嵌规则整块抽出来**再**按 '@' 切段。
  //    顺序反了就会被切成 `{{` / `css:meta[...] ` / `content}}` 三片（脚本第一版踩过）。
  //    内嵌规则本身还是一条规则，递归审计。
  let masked = String(rule);
  const inners = [];
  let guard = 0;
  while (masked.indexOf('{{') >= 0 && guard++ < 64) {
    const open = masked.indexOf('{{');
    const close = masked.indexOf('}}', open + 2);
    if (close < 0) {
      break;
    }
    inners.push(masked.slice(open + 2, close));
    masked = masked.slice(0, open) + '\u0001' + masked.slice(close + 2);
  }
  for (const inner of inners) {
    const text = inner.trim();
    if (text.length === 0) {
      continue;
    }
    for (const sub of auditRule(text)) {
      bad.push(sub);
    }
  }

  let segs = [];
  try {
    segs = RuleSplitter.split(masked, ['@'], false, true).rules;
  } catch (e) {
    return [{ engine: 'split', seg: masked.slice(0, 60), err: String(e && e.message) }];
  }
  if (segs.length === 0) {
    segs = [masked];
  }
  for (const raw of segs) {
    const seg = String(raw).trim();
    if (seg.length === 0 || seg === '\u0001') {
      continue;
    }
    // URL 的选项后缀 `,{"webView":true}`、纯 URL、`put:{...}` 都不是选择器
    if (/^,\s*\{/.test(seg) || /^https?::?\/\//i.test(seg) || /^\{/.test(seg)) {
      stats.skipped++;
      continue;
    }
    if (/^(put|get)\s*:/.test(seg)) {
      continue;
    }
    // 段里可能「选择器 + JS 段」粘连（`//h1/text()<js>…</js>`）。
    // JS 段单独当 JS 审，前面那截按选择器审。
    const jsInline = seg.match(/<js>([\s\S]*?)<\/js>/i);
    if (jsInline !== null) {
      const selPart = seg.slice(0, jsInline.index).trim();
      const jsPart = jsInline[1];
      if (selPart.length > 0) {
        for (const sub of auditRule(selPart)) {
          bad.push(sub);
        }
      }
      try {
        new JsParser('(function(){' + jsPart + '\n})');
        bump(used, 'js', jsPart.trim().slice(0, 48));
      } catch (e) {
        bad.push({ engine: 'js', seg: jsPart.trim().slice(0, 90),
          err: String((e && e.message) || e).slice(0, 110) });
      }
      continue;
    }
    const atJsIdx = seg.toLowerCase().indexOf('js:', Math.max(0, seg.indexOf('@')));
    if (seg.toLowerCase().indexOf('@js:') >= 0) {
      const cut = seg.toLowerCase().indexOf('@js:');
      const selPart = seg.slice(0, cut).trim();
      const jsPart = seg.slice(cut + 4);
      if (selPart.length > 0) {
        for (const sub of auditRule(selPart)) {
          bad.push(sub);
        }
      }
      try {
        new JsParser('(function(){' + jsPart + '\n})');
        bump(used, 'js', jsPart.trim().slice(0, 48));
      } catch (e) {
        bad.push({ engine: 'js', seg: jsPart.trim().slice(0, 90),
          err: String((e && e.message) || e).slice(0, 110) });
      }
      continue;
    }
    // 组合规则 `&&` / `||` / `%%` 各自是独立规则，拆开分别审
    if (/&&|\|\||%%/.test(seg)) {
      for (const part of seg.split(/&&|\|\||%%/)) {
        const one = part.trim();
        if (one.length > 0) {
          for (const sub of auditRule(one)) {
            bad.push(sub);
          }
        }
      }
      continue;
    }
    stats.segments++;
    const low = seg.toLowerCase();
    let engine = 'css';
    let body = seg;
    // 注意：RuleSplitter 的 trimFirst 会把前导 '@' 吃掉，所以既认 'css:' 也认 '@css:'
    if (low.startsWith('css:')) {
      engine = 'css';
      body = seg.slice(4);
    } else if (low.startsWith('xpath:')) {
      engine = 'xpath';
      body = seg.slice(6);
    } else if (low.startsWith('json:')) {
      engine = 'json';
      body = seg.slice(5);
    } else if (low.startsWith('js:')) {
      engine = 'js';
      body = seg.slice(3);
    } else if (low.startsWith('@js:')) {
      engine = 'js';
      body = seg.slice(4);
    } else if (low.startsWith('<js>')) {
      engine = 'js';
      body = seg;
    } else if (low.startsWith('//') || low.startsWith('(/') || low.startsWith('./')) {
      engine = 'xpath';
    } else if (low.startsWith('$.') || low.startsWith('$[') || low.startsWith('$..')) {
      engine = 'json';
    } else if (low.startsWith(':')) {
      engine = 'regex';
      body = seg;
    }
    // 字段访问符（`@css:a @text` 切出来的裸词）
    if (engine === 'css' && TAIL_FIELDS.has(low)) {
      continue;
    }
    // `XX##正则##替换`
    let selector = body;
    const hashIdx = selector.indexOf('##');
    if (hashIdx > 0) {
      selector = selector.slice(0, hashIdx);
    }
    // legado 的元素列表索引语法（AnalyzeByJSoup.ElementsSingle）：
    //   `rule!0` / `rule!-1`   排除
    //   `rule.0` / `rule.-1`   选择（结果集下标）
    //   `rule.0:2` / `rule[0,2]` / `rule[0:3:2]` / `rule[!0,1]`  区间/步长/多下标/排除
    // 这些都不是选择器的一部分，剥掉再编译。
    const idxExpr = /(!|\.)(-?\d+(:-?\d+)*(:-?\d+)?|\[-?\d*(:-?\d+)*(:-?\d+)?(,.*)?\])$/;
    if (engineHintCss(selector) && idxExpr.test(selector)) {
      selector = selector.replace(idxExpr, '');
    }
    // legado 的下标切片写法 `rule:0:2`（按结果集下标截取），剥掉再编译
    const sliceMatch = selector.match(/^(.*?):(-?\d+)(:(-?\d+))?$/);
    if (sliceMatch !== null && !/\]$/.test(sliceMatch[1])) {
      selector = sliceMatch[1];
    }
    if (engine === 'css' || engine === 'xpath' || engine === 'json') {
      const atIdx = selector.lastIndexOf('@');
      if (atIdx > 0) {
        selector = selector.slice(0, atIdx);
      }
      selector = selector.trim();
      if (selector.length === 0 || selector.indexOf('\u0001') >= 0) {
        continue;
      }
    }
    try {
      if (engine === 'css') {
        CssSelector.compile(selector);
      } else if (engine === 'xpath') {
        XPath.compile(selector);
      } else if (engine === 'json') {
        JsonPath.compile(selector);
      } else if (engine === 'js') {
        const src = body.indexOf('<js>') === 0
          ? body.replace(/^<js>/, '').replace(/<\/js>$/, '')
          : body;
        new JsParser('(function(){' + src + '\n})');
      } else if (engine === 'regex') {
        const parts = seg.split('##');
        for (let i = 1; i < parts.length; i += 2) {
          new RegExp(parts[i]);
        }
      }
      const token = engine === 'css' ? firstToken(selector) : '';
      bump(used, token.length === 0 ? engine : engine + '|' + token, selector.slice(0, 48));
    } catch (e) {
      const msg = String((e && e.message) || e);
      bad.push({ engine, seg: seg.slice(0, 90), err: msg.slice(0, 110) });
    }
  }
  return bad;
}

/** 这一段的写法看起来是不是 CSS 选择器（用于决定要不要剥索引后缀） */
function engineHintCss(sel) {
  return sel.indexOf('//') !== 0 && sel.indexOf('$') !== 0;
}

function firstToken(sel) {
  // 取选择器里出现的伪类，用来统计真实书源用到哪些伪类
  const m = sel.match(/:([a-zA-Z-]+)/g);
  return m === null ? '' : m.join(',');
}

function main() {
  for (const [name, file] of CORPORA) {
    if (!fs.existsSync(file)) {
      console.log('跳过（不存在）:', name, file);
      continue;
    }
    let data;
    try {
      data = JSON.parse(fs.readFileSync(file, 'utf8'));
    } catch (e) {
      console.log('跳过（解析失败）:', name, String(e.message).slice(0, 80));
      continue;
    }
    const list = Array.isArray(data) ? data : (Array.isArray(data.bookSources) ? data.bookSources : [data]);
    console.log('\n══ ' + name + '：' + list.length + ' 个书源');
    for (const src of list) {
      if (!src || typeof src !== 'object') {
        continue;
      }
      stats.sources++;
      const rules = collectRules(src);
      for (const [field, ruleStr] of rules) {
        if (SKIP_FIELD_RE.test(field)) {
          stats.skipped++;
          continue;
        }
        stats.rules++;
        const bad = auditRule(ruleStr);
        for (const b of bad) {
          stats.fail++;
          bump(failures, b.engine + ' | ' + b.err,
            (src.bookSourceName || '?') + ' :: ' + field + ' :: ' + b.seg);
        }
      }
    }
  }

  console.log('\n' + '═'.repeat(76));
  console.log(`书源 ${stats.sources} 个 / 规则串 ${stats.rules} 条 / 分段 ${stats.segments} 段`);
  console.log(`编译失败 ${stats.fail} 段（唯一错误类型 ${failures.size} 种）`);
  console.log('═'.repeat(76));

  if (failures.size > 0) {
    console.log('\n【失败明细】按出现次数排序');
    const arr = Array.from(failures.entries()).sort((a, b) => b[1].count - a[1].count);
    arr.forEach(([key, info], i) => {
      console.log(`\n${i + 1}. ×${info.count}  ${key}`);
      info.samples.forEach((s) => console.log('     · ' + s));
    });
  }

  console.log('\n【真实书源用到的 CSS 伪类】（证明覆盖面）');
  const pseudo = new Map();
  used.forEach((info, key) => {
    if (!key.startsWith('css|')) {
      return;
    }
    const token = key.slice(4);
    if (token.length === 0) {
      return;
    }
    token.split(',').forEach((p) => {
      pseudo.set(p, (pseudo.get(p) || 0) + info.count);
    });
  });
  Array.from(pseudo.entries()).sort((a, b) => b[1] - a[1]).forEach(([p, n]) => {
    console.log('  ' + p.padEnd(24) + ' ×' + n);
  });
}

main();
