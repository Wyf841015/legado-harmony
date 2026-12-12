/**
 * P2-2：8 个此前 0 覆盖的核心 ViewModel 补基础覆盖。
 *
 * 每个 VM 一组：能纯跑的跑行为（reasonOf / 值对象构造 / 静态工具），
 * 依赖平台能力（AppStorage / DAO / Preferences）的用静态接线断言锁住
 * 「方法存在且被页面调用」，避免用重实现的假行为测试骗自己。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const ROOT = path.join(__dirname, '..');
const ETS = path.join(ROOT, 'entry/src/main/ets');
const ts = require(path.join(ROOT, '.compiler/node_modules/ohos-typescript'));

const cache = new Map();
function loadEts(file) {
  if (cache.has(file)) return cache.get(file).exports;
  const mod = { exports: {} };
  cache.set(file, mod);
  const src = fs.readFileSync(file, 'utf8').replace(/^\s*@\w+(\([^)]*\))?\s*$/gm, '');
  const js = ts.transpileModule(src, {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
  }).outputText;
  new Function('exports', 'module', 'require', js)(mod.exports, mod, (spec) => {
    if (!spec.startsWith('.')) return {};
    let p = path.resolve(path.dirname(file), spec);
    if (!p.endsWith('.ets')) p += '.ets';
    if (!fs.existsSync(p)) return {};
    return loadEts(p);
  });
  return mod.exports;
}

let pass = 0, fail = 0;
function ok(name, cond, extra) {
  if (cond) { pass++; console.log(`  ✓ ${name}`); }
  else { fail++; console.log(`  ✗ ${name}${extra !== undefined ? ' → ' + extra : ''}`); }
}
function load(name) {
  try { return loadEts(path.join(ETS, 'viewmodel', name + '.ets')); }
  catch (e) { console.log(`  ! ${name} 加载失败: ${e.message}`); return {}; }
}

console.log('\n== 1. ReplaceRuleViewModel ==');
{
  const M = load('ReplaceRuleViewModel');
  ok('导出类', typeof M.ReplaceRuleViewModel === 'function');
  ok('reasonOf 取 Error.message', M.ReplaceRuleViewModel?.reasonOf(new Error('boom')) === 'boom');
  ok('reasonOf 兜底 String', M.ReplaceRuleViewModel?.reasonOf('x') === 'x');
  ok('空文案常量存在', typeof M.REPLACE_EMPTY_TEXT === 'string');
}

console.log('\n== 2. SmallRuleViewModels（字典/标签/TXT目录）==');
{
  const M = load('SmallRuleViewModels');
  ok('DictRuleViewModel', typeof M.DictRuleViewModel === 'function');
  ok('TxtTocRuleViewModel', typeof M.TxtTocRuleViewModel === 'function');
  ok('Dict.reasonOf', M.DictRuleViewModel?.reasonOf(new Error('d')) === 'd');
  ok('Toc.reasonOf', M.TxtTocRuleViewModel?.reasonOf('t') === 't');
  ok('3 个空态常量', ['DICT_EMPTY_TEXT', 'TAG_RULE_EMPTY_TEXT', 'TOC_EMPTY_TEXT']
    .every((k) => typeof M[k] === 'string'));
}

console.log('\n== 3. ExploreBooksViewModel ==');
{
  const M = load('ExploreBooksViewModel');
  ok('ExploreBookRow 值对象', typeof M.ExploreBookRow === 'function');
  const src = fs.readFileSync(path.join(ETS, 'viewmodel/ExploreBooksViewModel.ets'), 'utf8');
  ok('buildExploreRequest 存在', src.includes('static buildExploreRequest('));
  ok('parseExploreBooks 存在', src.includes('static parseExploreBooks('));
  ok('被发现页调用', fs.existsSync(path.join(ETS, 'pages/ExploreBooksPage.ets'))
    && fs.readFileSync(path.join(ETS, 'pages/ExploreBooksPage.ets'), 'utf8')
      .includes('ExploreBooksViewModel'));
}

console.log('\n== 4. FileManageViewModel ==');
{
  const M = load('FileManageViewModel');
  ok('FileGroup 构造', new M.FileGroup('k', '标签', '/p').path === '/p');
  ok('BreadcrumbItem 存在', typeof M.BreadcrumbItem === 'function');
  ok('FileRow 存在', typeof M.FileRow === 'function');
  ok('reasonOf', M.FileManageViewModel?.reasonOf(new Error('f')) === 'f');
}

console.log('\n== 5. RssArticleListViewModel ==');
{
  const M = load('RssArticleListViewModel');
  const src = fs.readFileSync(path.join(ETS, 'viewmodel/RssArticleListViewModel.ets'), 'utf8');
  ok('导出类', typeof M.RssArticleListViewModel === 'function');
  ok('isStarred 存在', src.includes('isStarred(article: RssArticle)'));
  ok('findByLink 存在', src.includes('findByLink(link: string)'));
}

console.log('\n== 6. MultiSourceRecommendViewModel ==');
{
  const src = fs.readFileSync(path.join(ETS, 'viewmodel/MultiSourceRecommendViewModel.ets'), 'utf8');
  for (const m of ['hasCache()', 'isFresh()', 'currentBooks()', 'categories()', 'okSourceCount()']) {
    ok(`${m} 存在`, src.includes(m));
  }
  const M = load('MultiSourceRecommendViewModel');
  ok('TTL 常量 30 分钟', M.MULTI_CACHE_TTL_MS === 30 * 60 * 1000);
}

console.log('\n== 7. QQRecommendViewModel ==');
{
  const src = fs.readFileSync(path.join(ETS, 'viewmodel/QQRecommendViewModel.ets'), 'utf8');
  for (const m of ['hasCache()', 'isFresh()', 'currentRankGroup()', 'hotBooks()', 'newsList()']) {
    ok(`${m} 存在`, src.includes(m));
  }
  const M = load('QQRecommendViewModel');
  ok('推荐入口常量', M.QQ_RECOMMEND_URL === 'https://book.qq.com/');
  ok('TTL 常量', M.QQ_CACHE_TTL_MS === 30 * 60 * 1000);
}

console.log('\n== 8. CustomThemeViewModel ==');
{
  const src = fs.readFileSync(path.join(ETS, 'viewmodel/CustomThemeViewModel.ets'), 'utf8');
  ok('CUSTOM_THEMES_KEY 存在', src.includes("CUSTOM_THEMES_KEY: string = 'customThemes'"));
  ok('applyCustomTheme 存在', src.includes('export function applyCustomTheme('));
  ok('调用 schemeNameOfSeed', src.includes('schemeNameOfSeed(seed)'));
}

console.log(`\n合计 ${pass + fail} 项：${pass} 通过 / ${fail} 失败\n`);
process.exit(fail > 0 ? 1 : 0);
