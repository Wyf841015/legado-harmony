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
const { AnalyzeRule } = loadEts('rule/engine/AnalyzeRule.ets');
const { SyncJsEvaluator } = loadEts('rule/js/JsEvaluatorAdapter.ets');
const { CssSelector } = loadEts('rule/html/CssSelector.ets');
const { XPath } = loadEts('rule/xpath/XPath.ets');
const { JsonPath } = loadEts('rule/jsonpath/JsonPath.ets');
const { JsParser } = loadEts('rule/js/interp/JsParser.ets');

/**
 * 语料列表。命令行传文件会**覆盖**默认列表：
 *   node test/rule_corpus_audit.js /tmp/srccorpus/xxx.json [...]
 */
const DEFAULT_CORPORA = [
  ['Orokapei/Legado', '/tmp/srccorpus/Legado.json'],
  ['rektparty/AllBooksource', '/tmp/srccorpus/AllBooksource.json'],
  ['legado/default', '/vol2/1000/legado-ref/app/src/main/assets/defaultData/bookSources.json'],
];
const CORPORA = process.argv.length > 2
  ? process.argv.slice(2).map((f) => [require('path').basename(f), f])
  : DEFAULT_CORPORA;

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

/**
 * 分段必须用**引擎自己的** splitSourceRule —— 它在按 '@' 切之前已经
 * absorbPutRules 抽走 `@put:{…}`、并抽出 `<js>` / `@js:` 段。
 * 审计脚本自己按 '@' 切的话，`ruleBookInfo.init` 那种多行 @put 会碎成几十片，
 * 满屏假失败（第一版就是这么翻的）。
 */
const auditEngine = new AnalyzeRule(new SyncJsEvaluator(false));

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
  // ① {{内嵌规则}}：我们引擎在 runString 层处理，分段器不拆，这里单独递归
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
    // `{{…}}` 里既可能是**规则**，也可能是 **JS 表达式**（这本书源合集两种都大量用）：
    //   {{@@.channel@text}}          规则（以 @ 开头）
    //   {{$.novelIntroShort##。$}}   JSONPath + 替换
    //   {{'\n'+'\u200b'}}          JS 字符串拼接
    //   {{/开启购买/.test(x)?a:b}}    JS 正则 + 三元
    // 判据：先当规则审，规则审不过再当 JS 审；两者都不过才算失败。
    const asRule = auditRule(text);
    if (asRule.length === 0) {
      continue;
    }
    try {
      new JsParser('(function(){return (' + text + ')\n})');
      bump(used, 'js-inline', text.slice(0, 48));
    } catch (e) {
      // 退一步：语句序列形态
      try {
        new JsParser('(function(){' + text + '\n})');
        bump(used, 'js-inline', text.slice(0, 48));
      } catch (e2) {
        for (const sub of asRule) {
          bad.push(sub);
        }
      }
    }
  }

  // ② 用真实引擎分段
  let segs = [];
  try {
    segs = auditEngine.splitSourceRule(masked, false);
  } catch (e) {
    return [{ engine: 'split', seg: masked.slice(0, 60), err: String((e && e.message) || e) }];
  }
  for (const sr of segs) {
    const seg = String(sr.rule === undefined ? '' : sr.rule).trim();
    if (seg.length === 0) {
      continue;
    }
    const mode = sr.mode;
    // Mode: Default=0 XPath=1 Json=2 Js=3 Regex=4 WebJs=5
    if (mode === 5) {
      stats.skipped++;
      continue;  // WebJs：鸿蒙侧无对应能力，文档已登记
    }
    stats.segments++;
    if (mode === 3) {
      // JS 段：当函数体解析（书源里多是语句序列 + 末尾表达式）
      try {
        new JsParser('(function(){' + seg + '\n})');
        bump(used, 'js', seg.slice(0, 48));
      } catch (e) {
        bad.push({ engine: 'js', seg: seg.slice(0, 90),
          err: String((e && e.message) || e).slice(0, 110) });
      }
      continue;
    }
    if (mode === 4) {
      // 正则链：只校验 `##` 之间的正则合法
      const parts = seg.split('##');
      try {
        for (let i = 1; i < parts.length; i += 2) {
          new RegExp(parts[i]);
        }
        bump(used, 'regex', seg.slice(0, 48));
      } catch (e) {
        bad.push({ engine: 'regex', seg: seg.slice(0, 90),
          err: String((e && e.message) || e).slice(0, 110) });
      }
      continue;
    }
    // ③ 选择器段：先按组合符拆（`&&` / `||` / `%%`），各自独立
    const parts = splitTopLevel(seg);
    for (const one of parts) {
      const r = auditSelector(one);
      if (r !== null) {
        bad.push(r);
      }
    }
  }
  return bad;
}

/** 按组合符拆（引号/括号内不拆） */
function splitTopLevel(seg) {
  const out = [];
  let buf = '';
  let depth = 0;
  let quote = '';
  for (let i = 0; i < seg.length; i++) {
    const c = seg.charAt(i);
    if (quote !== '') {
      buf += c;
      if (c === quote && seg.charAt(i - 1) !== '\\') {
        quote = '';
      }
      continue;
    }
    if (c === '"' || c === "'") {
      quote = c;
      buf += c;
      continue;
    }
    if (c === '[' || c === '(' || c === '{') {
      depth++;
    } else if (c === ']' || c === ')' || c === '}') {
      depth--;
    }
    if (depth === 0) {
      const two = seg.substr(i, 2);
      if (two === '&&' || two === '||' || two === '%%') {
        out.push(buf);
        buf = '';
        i++;
        continue;
      }
    }
    buf += c;
  }
  out.push(buf);
  return out.filter((x) => x.trim().length > 0);
}

/** 分析单个选择器段；返回失败对象或 null */
function auditSelector(rawSeg) {
  let seg = rawSeg.trim();
  if (seg.length === 0 || seg === '\u0001') {
    return null;
  }
  // 非选择器：URL 选项 JSON / 纯 URL / put,get / 模板串 / 宿主 JS 调用
  if (/^,\s*\{/.test(seg) || /^https?::?\/\//i.test(seg) || /^\{/.test(seg)) {
    stats.skipped++;
    return null;
  }
  if (/^(put|get)\s*:/.test(seg) || /^java\./.test(seg)) {
    return null;
  }
  // `##正则##替换###`：没有选择器部分，只有替换链 —— 按正则审，不按选择器审
  if (seg.startsWith('##')) {
    const parts = seg.split('##');
    try {
      for (let i = 1; i < parts.length; i += 2) {
        new RegExp(parts[i]);
      }
      bump(used, 'regex-only', seg.slice(0, 48));
      return null;
    } catch (e) {
      return { engine: 'regex', seg: seg.slice(0, 90),
        err: String((e && e.message) || e).slice(0, 110) };
    }
  }
  if (seg === '+' || seg === '-') {
    stats.skipped++;
    return null;
  }
  // 上游列表前导 `-` / `+` 控制符（引擎已剥，审计兜底）
  if (seg.length > 1 && (seg.startsWith('-') || seg.startsWith('+'))) {
    const rest = seg.substring(1).trimStart();
    if (rest.length > 0) {
      seg = rest;
    }
  }
  const low = seg.toLowerCase();
  let engine = 'css';
  let body = seg;
  if (low.startsWith('@css:') || low.startsWith('css:')) {
    engine = 'css';
    body = seg.replace(/^@?css:/i, '');
  } else if (low.startsWith('@xpath:') || low.startsWith('xpath:')) {
    engine = 'xpath';
    body = seg.replace(/^@?xpath:/i, '');
  } else if (low.startsWith('@json:') || low.startsWith('json:')) {
    engine = 'json';
    body = seg.replace(/^@?json:/i, '');
  } else if (low.startsWith('/') || low.startsWith('(/') || low.startsWith('./')) {
    engine = 'xpath';
  } else if (low.startsWith('$.') || low.startsWith('$[') || low.startsWith('$..')
    || low.startsWith('.[')) {
    engine = 'json';
  } else if (low.startsWith(':')) {
    return null;  // 正则链，由 mode 分支处理
  }
  if (engine === 'css' && (TAIL_FIELDS.has(low) || /\{\{/.test(seg))) {
    return null;
  }
  // 引擎 ElementStep.collect 原生处理 class./tag./id./text. 简写（含 Tailwind 冒号类名）
  if (engine === 'css' && /^(class|tag|id|text)\.[^.\s]/.test(body)) {
    return null;
  }
  // `##正则##替换` 的替换部分不参与选择器编译
  let selector = body;
  const hashIdx = selector.indexOf('##');
  if (hashIdx > 0) {
    selector = selector.slice(0, hashIdx);
  }
  // `@` 之后全是「后续段」：可能是字段访问符（@text/@href），
  // 也可能是多级元素链（`h3@a@href`、`h4@tag.a@href`）。
  // 所以从**第一个**顶层 @ 处截断 —— 只砍最后一个会把 `h3@a` 当选择器。
  if (engine === 'css' || engine === 'xpath' || engine === 'json') {
    const atIdx = firstTopLevelAt(selector);
    if (atIdx > 0) {
      selector = selector.slice(0, atIdx);
    }
    selector = selector.trim();
    if (selector.length === 0 || selector.indexOf('\u0001') >= 0) {
      return null;
    }
  }
  // 元素列表索引语法（`!0` / `.0` / `[0,2]` / `0:2` / `[0:3:2]`）不是选择器
  const idxExpr = /(!|\.)(-?\d+(:-?\d+)*(:-?\d+)?|\[-?\d*(:-?\d+)*(:-?\d+)?(,.*)?\])$/;
  if (engine === 'css' && idxExpr.test(selector)) {
    selector = selector.replace(idxExpr, '');
  }
  try {
    if (engine === 'css') {
      CssSelector.compile(selector);
    } else if (engine === 'xpath') {
      XPath.compile(selector);
    } else {
      JsonPath.compile(selector);
    }
    const token = engine === 'css' ? firstToken(selector) : '';
    bump(used, token.length === 0 ? engine : engine + '|' + token, selector.slice(0, 48));
    return null;
  } catch (e) {
    return { engine, seg: seg.slice(0, 90), err: String((e && e.message) || e).slice(0, 110) };
  }
}

/** 找第一个「不在引号/括号内」的 '@'；没有返回 -1 */
function firstTopLevelAt(sel) {
  let depth = 0;
  let quote = '';
  for (let i = 0; i < sel.length; i++) {
    const c = sel.charAt(i);
    if (quote !== '') {
      if (c === quote) {
        quote = '';
      }
      continue;
    }
    if (c === '"' || c === "'") {
      quote = c;
      continue;
    }
    if (c === '[' || c === '(') {
      depth++;
    } else if (c === ']' || c === ')') {
      depth--;
    } else if (c === '@' && depth === 0) {
      return i;
    }
  }
  return -1;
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

/**
 * 求值冒烟：把规则**真的求值**一遍（给一份通用 HTML/JSON 内容）。
 *
 * 为什么需要它：编译通过 ≠ 求值不崩。CSS/XPath/JSONPath 编译期能过的规则，
 * 求值期仍可能因为 IndexSelector 越界、JsonPath 脚本下标、JS 运行期错误而抛异常。
 * 这里不判对错（没有真实页面，取空是正常的），只看**有没有抛**。
 */
function evalSmoke(sources, samplePerSource) {
  const analyzer = new AnalyzeRule(new SyncJsEvaluator(false));
  const HTML = '<html><body><div id="c" class="item"><h3><a href="/b/1">标题A</a></h3>'
    + '<p>正文一</p><p>正文二</p><img src="/i.jpg"></div>'
    + '<ul class="list"><li class="x">甲</li><li class="x">乙</li></ul></body></html>';
  const JSONC = '{"code":0,"data":{"list":[{"name":"A","id":1},{"name":"B","id":2}],"total":2}}';
  let evaluated = 0;
  let thrown = 0;
  const errs = new Map();
  for (const src of sources) {
    const rules = collectRules(src).filter(([f]) => !SKIP_FIELD_RE.test(f));
    const picked = samplePerSource > 0 && rules.length > samplePerSource
      ? rules.slice(0, samplePerSource) : rules;
    for (const [field, ruleStr] of picked) {
      // 同一书源里既能是 HTML 也能是 JSON，两种都试（用书源名/字段记录来源）
      for (const content of [HTML, JSONC]) {
        evaluated++;
        try {
          analyzer.setContent(content, 'https://site.com/x');
          analyzer.getString(ruleStr);
        } catch (e) {
          thrown++;
          const msg = String((e && e.message) || e).slice(0, 100);
          const info = errs.get(msg);
          if (info === undefined) {
            errs.set(msg, { count: 1, sample: (src.bookSourceName || '?') + ' :: ' + field
              + ' :: ' + ruleStr.slice(0, 70) });
          } else {
            info.count++;
          }
        }
      }
    }
  }
  console.log('\n' + '═'.repeat(76));
  console.log(`求值冒烟：${evaluated} 次求值 / 抛异常 ${thrown} 次（${errs.size} 种）`);
  console.log('═'.repeat(76));
  if (errs.size > 0) {
    Array.from(errs.entries()).sort((a, b) => b[1].count - a[1].count).slice(0, 25)
      .forEach(([msg, info], i) => {
        console.log(`\n${i + 1}. ×${info.count}  ${msg}`);
        console.log('     · ' + info.sample);
      });
  }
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

  const evalArg = process.argv.find((a) => a.startsWith('--eval='));
  if (evalArg !== undefined) {
    const n = Number(evalArg.split('=')[1]) || 0;
    const all = [];
    for (const [, file] of CORPORA) {
      if (!fs.existsSync(file)) {
        continue;
      }
      const data = JSON.parse(fs.readFileSync(file, 'utf8'));
      const list = Array.isArray(data) ? data : (Array.isArray(data.bookSources) ? data.bookSources : [data]);
      for (const src of list) {
        if (src && typeof src === 'object') {
          all.push(src);
        }
      }
    }
    evalSmoke(all, n);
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
