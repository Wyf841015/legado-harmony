/**
 * 订阅源「网址回退成单网址源」断言测试
 *
 * 运行：node test/rss_web_source_test.js
 *
 * 守的是一条真实用户诉求：
 *   把一个**网页地址**（不是订阅源 JSON）填进「导入订阅源」，不该只报
 *   「不是合法的 JSON（应以 [ 或 { 开头）」然后拒绝，而应该存成单网址源，
 *   点开时像网页一样打开（对齐上游 singleUrl 语义）。
 *
 * 只测纯逻辑（不碰 relationalStore）：
 *   · looksLikeJson —— 判据必须是「内容以 [ 或 { 开头」，
 *     不能用「解析失败」代替，否则真正的 JSON 语法错误也会被当成网页源吞掉
 *   · hostOf —— 从网址取默认源名
 *   · 单网址源的关键契约：singleUrl=true 且 sortUrl='首页::<url>'，
 *     这样 resolveSingleUrl() 才能取回原网址
 */
'use strict';

const __ROOT = require("path").join(__dirname, "..");
const fs = require('fs');
const path = require('path');
const ts = require(__ROOT + '/.compiler/node_modules/ohos-typescript');

const ETS = __ROOT + '/entry/src/main/ets';
const cache = new Map();

/** `@kit.*` / `@ohos.*` 一律返回万能桩（本测试只调纯函数，不触发平台 API） */
function makeSystemStub() {
  return new Proxy({}, {
    get(t, k) {
      if (k === '__esModule') return true;
      const f = function () { return undefined; };
      return f;
    }
  });
}

function transpile(file) {
  const src = fs.readFileSync(file, 'utf8');
  return ts.transpileModule(src, {
    compilerOptions: {
      target: ts.ScriptTarget.ES2020,
      module: ts.ModuleKind.CommonJS,
      experimentalDecorators: true,
    },
  }).outputText;
}

function loadEts(file) {
  if (cache.has(file)) {
    return cache.get(file).exports;
  }
  const mod = { exports: {} };
  cache.set(file, mod);
  const code = transpile(file);
  const fn = new Function('exports', 'module', 'require', code);
  const req = (spec) => {
    if (spec.startsWith('@')) {
      return makeSystemStub(spec);
    }
    if (!spec.startsWith('.')) {
      // 系统库/native 模块（@kit.*、libentry.so）在 Node 里加载不到：
      // 给空对象，让被测模块能加载（用到具体 API 时由它自己的 try/catch 兜住）
      try {
        return require(spec);
      } catch (e) {
        return {};
      }
    }
    const abs = path.resolve(path.dirname(file), spec);
    const target = abs.endsWith('.ets') ? abs : abs + '.ets';
    if (!fs.existsSync(target)) {
      throw new Error('找不到模块: ' + spec + ' (from ' + file + ')');
    }
    return loadEts(target);
  };
  fn(mod.exports, mod, req);
  return mod.exports;
}

/* ArkUI 全局：@Observed 转译后是普通函数调用 */
globalThis.Observed = (target) => target;
globalThis.AppStorage = { get: () => undefined, set: () => true };

let pass = 0;
let fail = 0;

function ok(cond, label, extra) {
  if (cond) {
    pass++;
  } else {
    fail++;
    console.log('  FAIL: ' + label + (extra === undefined ? '' : ' -> ' +
      (typeof extra === 'string' ? extra : JSON.stringify(extra))));
  }
}

function eq(actual, expected, label) {
  ok(actual === expected, label, `期望 ${JSON.stringify(expected)}，实际 ${JSON.stringify(actual)}`);
}

/* ═══════════ 载入被测模块 ═══════════ */

const VM = loadEts(path.join(ETS, 'viewmodel/RssViewModel.ets')).RssViewModel;
const CoreSource = loadEts(path.join(ETS, 'core/RssSource.ets'));

/* ═══════════ looksLikeJson ═══════════ */

{
  ok(VM.looksLikeJson('[]'), '空数组算 JSON');
  ok(VM.looksLikeJson('[{"sourceUrl":"x"}]'), '数组算 JSON');
  ok(VM.looksLikeJson('{"sources":[]}'), '对象算 JSON');
  ok(VM.looksLikeJson('   {"a":1}   '), '前后空白不影响判断');

  ok(!VM.looksLikeJson('<!DOCTYPE html><html><body>hi</body></html>'), 'HTML 不算 JSON');
  ok(!VM.looksLikeJson('  <html></html>'), '带前导空白的 HTML 不算 JSON');
  ok(!VM.looksLikeJson('<?xml version="1.0"?><rss></rss>'), 'XML 不算 JSON');
  ok(!VM.looksLikeJson(''), '空串不算 JSON');
  ok(!VM.looksLikeJson('   '), '纯空白不算 JSON');
  ok(!VM.looksLikeJson('https://legado.aoaostar.com'), '裸网址不算 JSON');
  ok(!VM.looksLikeJson(null), 'null 不崩且不算 JSON');
  ok(!VM.looksLikeJson(undefined), 'undefined 不崩且不算 JSON');

  /* 关键：语法坏掉的 JSON 仍被判为「像 JSON」，
     这样调用方会走原来的报错路径，而不是悄悄存成网页源 */
  ok(VM.looksLikeJson('{bad json}'), '语法坏的 JSON 仍算 JSON（交给报错路径）');
  ok(VM.looksLikeJson('[1,2,'), '截断的数组仍算 JSON（交给报错路径）');
}

/* ═══════════ hostOf ═══════════ */

{
  eq(VM.hostOf('https://legado.aoaostar.com'), 'legado.aoaostar.com', '取主机名');
  eq(VM.hostOf('https://legado.aoaostar.com/'), 'legado.aoaostar.com', '去掉尾部斜杠');
  eq(VM.hostOf('https://legado.aoaostar.com/sources/x.json'), 'legado.aoaostar.com', '去掉路径');
  eq(VM.hostOf('http://a.com:8080/p?q=1'), 'a.com:8080', '保留端口');
  eq(VM.hostOf('http://a.com/p?q=1'), 'a.com', '去掉查询串');
  eq(VM.hostOf('  https://a.com/x  '), 'a.com', '前后空白');
  eq(VM.hostOf('a.com/x'), 'a.com', '无 scheme 也取第一段');
}

/* ═══════════ 单网址源契约：singleUrl + sortUrl 能让 resolveSingleUrl 取回原网址 ═══════════ */

{
  const URL0 = 'https://legado.aoaostar.com';
  const src = new CoreSource.RssSource();
  src.sourceUrl = URL0;
  src.sourceName = VM.hostOf(URL0);
  src.singleUrl = true;
  src.sortUrl = '首页::' + URL0;

  eq(src.singleUrl, true, '单网址源 singleUrl=true');
  eq(VM.resolveSingleUrl(src), URL0, 'resolveSingleUrl 取回原网址');
  ok(VM.resolveSingleUrl(src).toLowerCase().startsWith('http'),
    '取回的是 http 开头 → openSource 会走网页分支');

  /* 不带 :: 的 sortUrl 也能取回（直接当地址用） */
  const src2 = new CoreSource.RssSource();
  src2.sourceUrl = URL0;
  src2.sortUrl = URL0;
  eq(VM.resolveSingleUrl(src2), URL0, 'sortUrl 无 :: 时原样返回');

  /* sortUrl 为空 → 退回 sourceUrl */
  const src3 = new CoreSource.RssSource();
  src3.sourceUrl = URL0;
  src3.sortUrl = '';
  eq(VM.resolveSingleUrl(src3), URL0, 'sortUrl 为空时退回 sourceUrl');
}

/* ═══════════ 尾斜杠兼容与重复导入升级 ═══════════ */

{
  eq(VM.urlVariants('https://a.com').join('|'),
    'https://a.com|https://a.com/', '无尾斜杠时给出带斜杠变体');
  eq(VM.urlVariants('https://a.com/').join('|'),
    'https://a.com|https://a.com/', '有尾斜杠时给出无斜杠变体');
  eq(VM.urlVariants('https://a.com///').join('|'),
    'https://a.com|https://a.com/|https://a.com//|https://a.com///', '多个尾斜杠也能归一');
  eq(VM.urlVariants('  https://a.com/  ').join('|'),
    'https://a.com|https://a.com/', '先 trim 再生成变体');

  ok(VM.sameWebUrl('https://legado.aoaostar.com', 'https://legado.aoaostar.com/'),
    '尾斜杠差异视为同一网址');
  ok(VM.sameWebUrl('https://legado.aoaostar.com///', 'https://legado.aoaostar.com'),
    '多个尾斜杠视为同一网址');
  ok(!VM.sameWebUrl('https://a.com/x', 'https://a.com/y'), '不同路径不是同一网址');
  ok(!VM.sameWebUrl('https://a.com', 'https://b.com'), '不同主机不是同一网址');

  const URL0 = 'https://legado.aoaostar.com';
  const URL1 = URL0 + '/';
  const old = new CoreSource.RssSource();
  old.sourceUrl = URL1;
  old.sourceName = '我的订阅';
  old.sourceGroup = '收藏';
  old.customOrder = 7;
  old.enabled = true;
  old.singleUrl = false;
  old.sortUrl = '';

  ok(!VM.isWebSourceFor(old, URL0), '普通源不算目标网址的网页源');
  const upgraded = VM.upgradeToWebSource(old, URL0);
  eq(upgraded.sourceUrl, URL1, '升级保留原主键（不产生尾斜杠重复条目）');
  eq(upgraded.sourceName, '我的订阅', '升级保留用户自定义名称');
  eq(upgraded.sourceGroup, '收藏', '升级保留分组');
  eq(upgraded.customOrder, 7, '升级保留置顶顺序');
  eq(upgraded.enabled, true, '升级保留启用态');
  eq(upgraded.singleUrl, true, '升级置 singleUrl=true');
  eq(upgraded.sortUrl, '首页::' + URL1, '升级写入 首页::<原主键>');
  eq(VM.resolveSingleUrl(upgraded), URL1, '升级后 resolveSingleUrl 取回网页地址');
  ok(VM.isWebSourceFor(upgraded, URL0), '升级后按无斜杠网址也能识别为同一网页源');
  ok(VM.isWebSourceFor(upgraded, URL1), '升级后按带斜杠网址也能识别为同一网页源');

  const blank = new CoreSource.RssSource();
  blank.sourceUrl = URL0;
  VM.upgradeToWebSource(blank, URL0);
  eq(blank.sourceName, 'legado.aoaostar.com', '名称为空时补主机名');

  /* 旧数据/手工新建的纯网址源：没有文章规则也没有 startHtml，点开必须按网页打开 */
  const legacy = new CoreSource.RssSource();
  legacy.sourceUrl = 'https://legado.aoaostar.com/';
  legacy.singleUrl = false;
  legacy.sortUrl = '';
  legacy.ruleArticles = '';
  legacy.startHtml = '';
  ok(VM.shouldOpenAsWeb(legacy), '无规则无起始页的 http 源按网页打开');
  eq(VM.resolveSingleUrl(legacy), legacy.sourceUrl, '无规则旧源回退取主键地址');

  legacy.ruleArticles = 'a@css:li';
  ok(!VM.shouldOpenAsWeb(legacy), '配了文章规则的普通源仍走文章列表');

  legacy.ruleArticles = '';
  legacy.startHtml = '<html></html>';
  ok(!VM.shouldOpenAsWeb(legacy), '配了起始页的普通源仍走起始页模式');

  legacy.startHtml = '';
  legacy.sourceUrl = 'ftp://a.com/feed';
  ok(!VM.shouldOpenAsWeb(legacy), '非 http 地址不自动当网页源');

  legacy.sourceUrl = URL0;
  legacy.singleUrl = true;
  ok(VM.shouldOpenAsWeb(legacy), 'singleUrl=true 恒按网页打开');
}

/* ═══════════ 静态核对：importJson 确实接上了回退，且判据用的是 looksLikeJson ═══════════ */

{
  const vmSrc = fs.readFileSync(path.join(ETS, 'viewmodel/RssViewModel.ets'), 'utf8');
  ok(vmSrc.indexOf('importAsWebSource') >= 0, '存在网页源回退方法');
  ok(vmSrc.indexOf('RssViewModel.looksLikeJson(payload)') >= 0,
    '回退判据用 looksLikeJson 而非「解析失败」');
  ok(vmSrc.indexOf("src.sortUrl = '首页::' + src.sourceUrl") >= 0,
    '回退时写入 首页::<主键>，保证 resolveSingleUrl 取回原网址');
  ok(vmSrc.indexOf('src.singleUrl = true') >= 0, '回退时置 singleUrl=true');

  /* 重复导入必须能升级已有普通源，而不是一句 exists && !overwrite 直接跳过。
     只检查 importAsWebSource 函数体，JSON 导入路径仍保留 exists && !overwrite 去重。 */
  const fnStart = vmSrc.indexOf('private async importAsWebSource');
  const fnBody = vmSrc.substring(fnStart, vmSrc.indexOf('async importJson(', fnStart));
  ok(fnBody.indexOf('RssViewModel.urlVariants(url)') >= 0, '回退按尾斜杠变体查找已有源');
  ok(fnBody.indexOf('RssViewModel.upgradeToWebSource(src, url)') >= 0, '回退会就地升级已有源');
  ok(fnBody.indexOf('exists && !overwrite') < 0, '网页源回退已移除「存在即跳过」的旧分支');

  /* 编辑页必须有「单网址源」开关：
     否则手动新建的网页地址永远 singleUrl=false，点开仍会被当 RSS 解析 → 打不开 */
  const editSrc = fs.readFileSync(path.join(ETS, 'pages/RssSourceEditPage.ets'), 'utf8');
  ok(editSrc.indexOf('fSingleUrl') >= 0, '编辑页有 fSingleUrl 状态');
  ok(editSrc.indexOf('this.fSingleUrl = s.singleUrl') >= 0, '编辑页载入时回填 singleUrl');
  ok(editSrc.indexOf('s.singleUrl = this.fSingleUrl') >= 0, '编辑页保存时写回 singleUrl');
  ok(editSrc.indexOf("Text('单网址源')") >= 0, '编辑页有「单网址源」开关 UI');

  /* 订阅源地址是主键：新建时必须可编辑，编辑已有源时才锁定。
     这里曾写成 !this.isNew，导致新建页地址不可填、根本无法添加订阅源。 */
  ok(editSrc.indexOf("this.field('订阅源地址', this.fUrl, 'https://example.com/feed', this.isNew,") >= 0,
    '订阅源地址仅在新建时可编辑（isNew 而非 !isNew）');
  ok(editSrc.indexOf("this.field('订阅源地址', this.fUrl, 'https://example.com/feed', !this.isNew,") < 0,
    '订阅源地址不可被反向锁定');

  /* 新建纯网址源自动落 singleUrl，管理页写库后广播订阅页刷新 */
  ok(editSrc.indexOf('if (this.isNew && !s.singleUrl && s.ruleArticles.length === 0') >= 0,
    '新建无规则源自动升级为单网址源');
  ok(editSrc.indexOf("s.sortUrl = '首页::' + s.sourceUrl;") >= 0,
    '新建自动升级时写入 首页::<主键>');

  const rssPageSrc = fs.readFileSync(path.join(ETS, 'pages/RssPage.ets'), 'utf8');
  ok(rssPageSrc.indexOf('RssViewModel.shouldOpenAsWeb(src)') >= 0,
    '订阅页点击时用 shouldOpenAsWeb 兜底打开旧纯网址源');

  const manageSrc = fs.readFileSync(path.join(ETS, 'pages/RssSourceManagePage.ets'), 'utf8');
  ok(manageSrc.indexOf('DataChangeBus.bump(DataChangeDomain.RSS)') >= 0,
    '管理页改动后广播订阅页刷新');
}

console.log(`\n合计：${pass} 通过 / ${fail} 失败`);
process.exit(fail === 0 ? 0 : 1);
