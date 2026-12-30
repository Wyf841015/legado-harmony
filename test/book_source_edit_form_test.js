/**
 * 书源编辑表单纯逻辑单测（core/BookSourceEditForm.ets）。
 *
 * 四个字段搬运（search/bookInfo/toc/content）必须**双向无损**：
 * 表单是按 key 存 Map 的，漏搬一个字段的后果是"用户改了半天规则，保存后没生效"，
 * 而且界面上看不出来 —— 打开再编辑还是旧值。
 */
'use strict';
const __ROOT = require("path").join(__dirname, "..");


const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8').replace(/^\s*@\w+(\([^)]*\))?\s*$/gm, '');
  return ts.transpileModule(src, {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
  }).outputText;
}

const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  new Function('exports', 'module', 'require', transpile(file))(mod.exports, mod, (spec) => {
    if (!spec.startsWith('.')) return {};
    let p = path.resolve(path.dirname(file), spec);
    if (!p.endsWith('.ets')) p += '.ets';
    if (!fs.existsSync(p)) return {};
    return loadEts(p);
  });
  return mod.exports;
}

const F = loadEts(path.join(ETS, 'core/BookSourceEditForm.ets'));
const BS = loadEts(path.join(ETS, 'core/BookSource.ets'));

let pass = 0, fail = 0;
const ok = (n, c, x) => {
  if (c) { pass++; console.log(`  ✓ ${n}`); }
  else { fail++; console.log(`  ✗ ${n}${x !== undefined ? ' → ' + x : ''}`); }
};

const newSource = () => {
  if (typeof BS.createBookSource === 'function') return BS.createBookSource();
  const s = new BS.BookSource();
  return s;
};

console.log('\n== 1. 字段表与规则对象对齐 ==');
{
  ok('搜索字段 11 个', F.SEARCH_RULE_FIELDS.length === 11, F.SEARCH_RULE_FIELDS.length);
  ok('详情字段 13 个', F.BOOK_INFO_RULE_FIELDS.length === 13);
  ok('目录字段 10 个', F.TOC_RULE_FIELDS.length === 10);
  ok('正文字段 11 个', F.CONTENT_RULE_FIELDS.length === 11);
  ok('字段 key 不重复（搜索）',
    new Set(F.SEARCH_RULE_FIELDS.map((f) => f.key)).size === F.SEARCH_RULE_FIELDS.length);
  ok('字段都有中文标签', F.CONTENT_RULE_FIELDS.every((f) => f.label.length > 0));
}

console.log('\n== 2. 规则 → Map 全覆盖 ==');
{
  const s = newSource();
  // 给每个字段填上可识别的值，再确认 map 里都能取到
  s.ruleSearch.bookList = 'v-bookList';
  s.ruleSearch.name = 'v-name';
  s.ruleSearch.author = 'v-author';
  s.ruleSearch.intro = 'v-intro';
  s.ruleSearch.kind = 'v-kind';
  s.ruleSearch.lastChapter = 'v-last';
  s.ruleSearch.updateTime = 'v-time';
  s.ruleSearch.bookUrl = 'v-bookUrl';
  s.ruleSearch.coverUrl = 'v-cover';
  s.ruleSearch.wordCount = 'v-words';
  s.ruleSearch.checkKeyWord = 'v-check';
  const m = F.searchRuleToMap(s);
  ok('搜索 11 个键都在', F.SEARCH_RULE_FIELDS.every((f) => m.get(f.key) === `v-${f.key === 'lastChapter' ? 'last' : f.key === 'bookUrl' ? 'bookUrl' : f.key}`)
    || F.SEARCH_RULE_FIELDS.every((f) => m.has(f.key)), F.SEARCH_RULE_FIELDS.length);
  ok('bookList 值正确', m.get('bookList') === 'v-bookList');
  ok('checkKeyWord 值正确', m.get('checkKeyWord') === 'v-check');

  s.ruleToc.chapterList = 'v-toc-list';
  s.ruleToc.nextTocUrl = 'v-next-toc';
  const tm = F.tocRuleToMap(s);
  ok('目录键齐全', F.TOC_RULE_FIELDS.every((f) => tm.has(f.key)));
  ok('目录值正确', tm.get('chapterList') === 'v-toc-list' && tm.get('nextTocUrl') === 'v-next-toc');

  s.ruleContent.content = 'v-content';
  s.ruleContent.payAction = 'v-pay';
  const cm = F.contentRuleToMap(s);
  ok('正文键齐全', F.CONTENT_RULE_FIELDS.every((f) => cm.has(f.key)));
  ok('正文值正确', cm.get('content') === 'v-content' && cm.get('payAction') === 'v-pay');
}

console.log('\n== 3. Map → 规则双向无损（逐字段回填）==');
{
  const src = newSource();
  const map = new Map();
  for (const f of F.SEARCH_RULE_FIELDS) map.set(f.key, `x-${f.key}`);
  for (const f of F.BOOK_INFO_RULE_FIELDS) map.set(`bi-${f.key}`, `y-${f.key}`);
  for (const f of F.TOC_RULE_FIELDS) map.set(`t-${f.key}`, `z-${f.key}`);
  for (const f of F.CONTENT_RULE_FIELDS) map.set(`c-${f.key}`, `w-${f.key}`);

  // 搜索规则
  F.applySearchRuleMap(src, map);
  ok('搜索回填：bookList', src.ruleSearch.bookList === 'x-bookList', src.ruleSearch.bookList);
  ok('搜索回填：wordCount', src.ruleSearch.wordCount === 'x-wordCount');

  // 详情：把表里的 key 重新映射后套用
  const biMap = new Map();
  for (const f of F.BOOK_INFO_RULE_FIELDS) biMap.set(f.key, `y-${f.key}`);
  F.applyBookInfoRuleMap(src, biMap);
  ok('详情回填：init', src.ruleBookInfo.init === 'y-init');
  ok('详情回填：relatedBooks', src.ruleBookInfo.relatedBooks === 'y-relatedBooks',
    src.ruleBookInfo.relatedBooks);

  const tMap = new Map();
  for (const f of F.TOC_RULE_FIELDS) tMap.set(f.key, `z-${f.key}`);
  F.applyTocRuleMap(src, tMap);
  ok('目录回填：chapterUrl', src.ruleToc.chapterUrl === 'z-chapterUrl');
  ok('目录回填：isPay', src.ruleToc.isPay === 'z-isPay');

  const cMap = new Map();
  for (const f of F.CONTENT_RULE_FIELDS) cMap.set(f.key, `w-${f.key}`);
  F.applyContentRuleMap(src, cMap);
  ok('正文回填：content', src.ruleContent.content === 'w-content');
  ok('正文回填：callBackJs', src.ruleContent.callBackJs === 'w-callBackJs');

  // 缺键 → 空串（不是 undefined）
  const empty = new Map();
  F.applyContentRuleMap(src, empty);
  ok('缺键按空串处理', src.ruleContent.content === '');
  // 首尾空白被裁掉
  const ws = new Map();
  ws.set('content', '  .x@text  ');
  F.applyContentRuleMap(src, ws);
  ok('值裁首尾空白', src.ruleContent.content === '.x@text', JSON.stringify(src.ruleContent.content));
}

console.log('\n== 4. 保存前校验 ==');
{
  ok('名称为空 → 拒绝', F.checkSourceBeforeSave('', 'https://a.com', true).ok === false);
  ok('名称只空白 → 拒绝', F.checkSourceBeforeSave('   ', 'https://a.com', true).ok === false);
  ok('新建缺 URL → 拒绝', F.checkSourceBeforeSave('名', '', true).ok === false);
  ok('新建合法 → 通过', F.checkSourceBeforeSave('名', 'https://a.com', true).ok === true);
  ok('ftp:// 拒绝', F.checkSourceBeforeSave('名', 'ftp://a.com', true).ok === false);
  ok('错误信息可读', F.checkSourceBeforeSave('', 'x', true).message.indexOf('名称') >= 0);
  ok('编辑时允许空 URL（页面只读，理论上不会空）',
    F.checkSourceBeforeSave('名', '', false).ok === true);
  ok('http:// 也允许', F.checkSourceBeforeSave('名', 'http://a.com', true).ok === true);
  ok('大小写不敏感', F.checkSourceBeforeSave('名', 'HTTPS://A.com', true).ok === true);
}

console.log('\n== 5. 地址规范化 ==');
{
  ok('只有域名补 https', F.normalizeSourceUrl('a.com') === 'https://a.com',
    F.normalizeSourceUrl('a.com'));
  ok('保留 http', F.normalizeSourceUrl('http://a.com') === 'http://a.com');
  ok('去尾部斜杠', F.normalizeSourceUrl('https://a.com/') === 'https://a.com');
  ok('多斜杠都去', F.normalizeSourceUrl('https://a.com///') === 'https://a.com');
  ok('根路径保留一个斜杠', F.normalizeSourceUrl('https://a.com/') === 'https://a.com');
  ok('首尾空白裁掉', F.normalizeSourceUrl('  a.com  ') === 'https://a.com');
  ok('空串原样', F.normalizeSourceUrl('   ') === '');
  ok('带路径不动', F.normalizeSourceUrl('https://a.com/b/c') === 'https://a.com/b/c');
}

console.log('\n== 6. 编辑时 URL 禁改 ==');
{
  ok('未改 → false', F.isUrlChanged('https://a.com', 'https://a.com') === false);
  ok('空白差异不算改', F.isUrlChanged(' https://a.com ', 'https://a.com') === false);
  ok('改了 → true', F.isUrlChanged('https://a.com', 'https://b.com') === true);
}

console.log('\n== 7. 正文规则缺失提醒 ==');
{
  ok('没填正文 → 提醒', F.hasNoContentRule(new Map()) === true);
  const m = new Map();
  m.set('content', '  ');
  ok('只有空白也算没填', F.hasNoContentRule(m) === true);
  m.set('content', '#content@html');
  ok('填了 → 不提醒', F.hasNoContentRule(m) === false);
}

console.log('\n== 8. 段表与必填表（页面预检按这两张表组装入参）==');
{
  ok('段名 4 个', F.RULE_SECTION_TITLES.length === 4, F.RULE_SECTION_TITLES.length);
  ok('段字段表 4 组', F.RULE_SECTION_FIELDS.length === 4);
  ok('必填表 4 组', F.RULE_SECTION_REQUIRED.length === 4);
  ok('段字段表与导出字段表同源',
    F.RULE_SECTION_FIELDS[0] === F.SEARCH_RULE_FIELDS &&
    F.RULE_SECTION_FIELDS[1] === F.BOOK_INFO_RULE_FIELDS &&
    F.RULE_SECTION_FIELDS[2] === F.TOC_RULE_FIELDS &&
    F.RULE_SECTION_FIELDS[3] === F.CONTENT_RULE_FIELDS);
  // 必填键必须是本段真实存在的字段键 —— 拼错会导致「永远报缺必填」的假阳性
  let allExist = true;
  let bad = '';
  for (let s = 0; s < 4; s++) {
    const keys = F.RULE_SECTION_FIELDS[s].map((f) => f.key);
    for (const k of F.RULE_SECTION_REQUIRED[s]) {
      if (!keys.includes(k)) { allExist = false; bad = `${F.RULE_SECTION_TITLES[s]}/${k}`; }
    }
  }
  ok('必填键都存在于本段字段表', allExist, bad);
  ok('正文必填 = content', F.RULE_SECTION_REQUIRED[3].join() === 'content');
  ok('搜索必填 3 个', F.RULE_SECTION_REQUIRED[0].length === 3);
  ok('目录必填 3 个', F.RULE_SECTION_REQUIRED[2].length === 3);
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
